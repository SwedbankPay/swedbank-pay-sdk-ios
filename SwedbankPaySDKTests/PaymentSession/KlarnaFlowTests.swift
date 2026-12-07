import XCTest
@testable import SwedbankPaySDK

/// ESY-9014 Klarna sequence: expand-method → create-assessment → prepare-authentication →
/// accomplish-authentication (wallet-sdk task → Klarna handler) → accomplish-authentication →
/// create-authorization, following only advertised operations.
final class KlarnaFlowTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    private var fake: FakeKlarnaAuthorization!

    override func setUp() {
        super.setUp()
        fake = FakeKlarnaAuthorization()
        session.klarna = fake
    }

    private func startKlarnaSession() {
        startSession(F.session(klarnaOps: [F.op("expand-method")]))
    }

    private func stubUpToWalletSdkTask(clientToken: Any? = "tok", extra: [String: String] = [:]) {
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", F.session(root: [
            F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: clientToken, extra: extra)])
        ]))
    }

    func testHappyPathFollowsEsy9014SequenceOnce() {
        startKlarnaSession()
        stubUpToWalletSdkTask()
        stub("accomplish-authentication", F.session(root: [F.op("create-authorization", next: true)]))
        stub("create-authorization", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        fake.autoResult = .approved

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(posts(), ["expand-method", "create-assessment", "prepare-authentication",
                                 "accomplish-authentication", "create-authorization"])
        XCTAssertEqual(fake.receivedClientToken, "tok")
        XCTAssertEqual(fake.authorizeCallCount, 1)

        let expandBody = body(ofPost: "expand-method")
        XCTAssertEqual(expandBody?["paymentMethod"] as? String, "Klarna")
        XCTAssertEqual(expandBody?["isAdapterInstrument"] as? Bool, true)
        XCTAssertEqual(body(ofPost: "create-assessment")?.keys.sorted(), ["instrumentPayload"])
        XCTAssertEqual(body(ofPost: "create-assessment")?["instrumentPayload"] as? String, "eyJ2ZXJzaW9uIjoxfQ==")
        for rel in ["prepare-authentication", "accomplish-authentication", "create-authorization"] {
            XCTAssertNil(body(ofPost: rel), "\(rel) must be bodyless")
        }
    }

    /// Stage (Android notes v2, 2026-12-01): after create-authorization the Klarna method advertises
    /// finalize-payment-attempt (not in ESY-9014) as the last, bodyless step.
    func testFinalizePaymentAttemptAfterCreateAuthorizationCompletesPayment() {
        startKlarnaSession()
        stubUpToWalletSdkTask()
        stub("accomplish-authentication", F.session(root: [F.op("create-authorization", next: true)]))
        stub("create-authorization", F.session(klarnaOps: [F.op("finalize-payment-attempt", next: true)]))
        stub("finalize-payment-attempt", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        fake.autoResult = .approved

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(posts(), ["expand-method", "create-assessment", "prepare-authentication",
                                 "accomplish-authentication", "create-authorization", "finalize-payment-attempt"])
        XCTAssertNil(body(ofPost: "finalize-payment-attempt"), "finalize-payment-attempt must be bodyless")
    }

    func testFinalizePaymentAttemptAdvertisedOnRootIsFollowed() {
        startKlarnaSession()
        stubUpToWalletSdkTask()
        stub("accomplish-authentication", F.session(root: [F.op("create-authorization", next: true)]))
        stub("create-authorization", F.session(root: [F.op("finalize-payment-attempt", next: true)]))
        stub("finalize-payment-attempt", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        fake.autoResult = .approved

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(posts().last, "finalize-payment-attempt")
    }

    func testFinalizePaymentAttemptWithoutKlarnaAttemptIsNotFollowed() {
        startSession(F.session(root: [F.op("finalize-payment-attempt", next: true)],
                               klarnaOps: [F.op("expand-method")]))
        settle()

        XCTAssertEqual(posts(), [])
    }

    func testKlarnaViewIsShownThenDismissedOnApproval() {
        startKlarnaSession()
        stubUpToWalletSdkTask()
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        fake.autoResult = .approved

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        let events = delegate.events
        XCTAssertEqual(events.filter { $0 == "showKlarna" }.count, 1)
        XCTAssertEqual(events.filter { $0 == "dismissKlarna" }.count, 1)
        if let show = events.firstIndex(of: "showKlarna"),
           let dismiss = events.firstIndex(of: "dismissKlarna"),
           let complete = events.firstIndex(of: "complete") {
            XCTAssertLessThan(show, dismiss)
            XCTAssertLessThan(dismiss, complete)
        }
        XCTAssertEqual(delegate.offMainKlarnaCallbacks, 0)
    }

    func testRequestCarriesClientTokenAndOrderPaymentUrl() {
        startKlarnaSession()
        stubUpToWalletSdkTask()
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        fake.autoResult = .approved

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(fake.receivedRequests.last?.clientToken, "tok")
        XCTAssertEqual(fake.receivedRequests.last?.returnURL, URL(string: "swedbankexample://payment/"))
    }

    func testOrderWithoutPaymentUrlHandsOffWithoutReturnURL() {
        startSession(F.session(klarnaOps: [F.op("expand-method")], paymentUrl: nil))
        stubUpToWalletSdkTask()
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        fake.autoResult = .approved

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(fake.authorizeCallCount, 1)
        XCTAssertNil(fake.receivedRequests.last?.returnURL, "no payment URL on the order: the add-on gets none")
    }

    func testRequestCarriesThePayersAddresses() {
        startKlarnaSession()
        stubUpToWalletSdkTask(extra: ["BillingCity": "Ankeborg", "ShippingCountryCode": "SE"])
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        fake.autoResult = .approved

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(fake.receivedRequests.last?.billingAddress, SwedbankPaySDK.KlarnaAddress(city: "Ankeborg"))
        XCTAssertEqual(fake.receivedRequests.last?.shippingAddress, SwedbankPaySDK.KlarnaAddress(country: "SE"))
    }

    func testAbsentStepStopsSequence() {
        startKlarnaSession()
        stub("expand-method", F.session())

        let endState = delegate.expect("sdkProblem:paymentSessionEndStateReached")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [endState], timeout: timeout)

        XCTAssertEqual(posts(), ["expand-method"])
        XCTAssertEqual(fake.authorizeCallCount, 0)
    }

    func testExpandMethodIsNotFollowedTwice() {
        startKlarnaSession()
        stub("expand-method", F.session(klarnaOps: [F.op("expand-method")]))

        session.makeNativePaymentAttempt(instrument: .klarna)
        settle(1.0)

        XCTAssertEqual(posts(), ["expand-method"])
    }

    func testStepsAdvertisedOnMethodAreFollowed() {
        startKlarnaSession()
        stub("expand-method", F.session(klarnaOps: [F.op("create-assessment")]))
        stub("create-assessment", F.session(klarnaOps: [F.op("prepare-authentication")]))
        stub("prepare-authentication", F.session())

        let endState = delegate.expect("sdkProblem:paymentSessionEndStateReached")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [endState], timeout: timeout)

        XCTAssertEqual(posts(), ["expand-method", "create-assessment", "prepare-authentication"])
    }

    func testWalletSdkWithoutKlarnaAttemptDoesNotInvokeHandler() {
        startSession(F.session(root: [F.op("accomplish-authentication", tasks: [F.walletSdkTask(clientToken: "tok")])],
                               klarnaOps: [F.op("expand-method")]))
        settle()

        XCTAssertEqual(fake.authorizeCallCount, 0)
        XCTAssertEqual(posts(), [])
    }

    /// Apple Pay's wallet-sdk task comes under attempt-payload, Klarna's under accomplish-authentication. If a
    /// session answering a Klarna attempt carries Apple Pay's, it goes to the Apple Pay path, never to Klarna.
    func testApplePayAttemptPayloadDuringKlarnaAttemptGoesToApplePay() {
        startKlarnaSession()
        let applePay: [String: Any] = ["paymentMethod": "ApplePay", "instrument": "ApplePay",
                                       "operations": [F.op("fail-payment-attempt")]]
        stub("expand-method", F.session(root: [F.op("attempt-payload", next: true, tasks: [F.walletSdkTask(clientToken: "tok")])],
                                        extraMethods: [applePay]))

        // No Apple Pay attempt was made, so there is no merchant identifier: the Apple Pay path reports
        // internalInconsistencyError (the Klarna path would have handed off or reached an end state)
        let problem = delegate.expect("sdkProblem:internalInconsistencyError")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problem], timeout: timeout)
        settle()

        XCTAssertEqual(fake.authorizeCallCount, 0, "Apple Pay's task must not reach Klarna")
        XCTAssertEqual(posts(), ["expand-method"])
    }
}
