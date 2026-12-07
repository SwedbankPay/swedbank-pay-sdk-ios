import XCTest
@testable import SwedbankPaySDK

/// Uncertain results on Klarna operations: re-fetch state, never blindly replay (ESY-9014).
final class KlarnaRecoveryTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    private var fake: FakeKlarnaAuthorization!
    private let serverError: [String: Any] = ["type": "https://api.payex.com/psp/errordetail/systemerror",
                                              "title": "Error in system", "status": 500]

    override func setUp() {
        super.setUp()
        fake = FakeKlarnaAuthorization(autoResult: .approved)
        session.klarna = fake
    }

    private var initialSession: [String: Any] { F.session(klarnaOps: [F.op("expand-method")]) }
    private var accomplishSession: [String: Any] {
        F.session(root: [F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: "tok")])])
    }

    /// Starts the session; `sessionResponses` are served for GETs after the initial one (recovery fetches).
    private func start(recoveryResponses: [[String: Any]]) {
        stubSequence("session", [(200, initialSession)] + recoveryResponses.map { (200, $0) })
        let fetched = delegate.expect("fetched")
        session.fetchPaymentSession(sessionURL: sessionURL)
        wait(for: [fetched], timeout: timeout)
    }

    func testServerErrorOnKlarnaStepTriggersRecoveryGetNotReplay() {
        start(recoveryResponses: [F.session(root: [F.op("prepare-authentication", next: true)])])
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", serverError, statusCode: 500)
        stub("prepare-authentication", F.session())

        session.makeNativePaymentAttempt(instrument: .klarna)
        settle(1.5)

        XCTAssertEqual(requestLog(), ["GET session", "POST expand-method", "POST create-assessment",
                                      "GET session", "POST prepare-authentication"])
    }

    /// No HTTP response at all (e.g. the connection dropped) is as uncertain as a 500: re-fetch, don't replay.
    func testTransportErrorOnKlarnaStepTriggersRecoveryGetNotReplay() {
        start(recoveryResponses: [F.session(root: [F.op("prepare-authentication", next: true)])])
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        MockURLProtocol.stubError(url: F.url("create-assessment"))
        stub("prepare-authentication", F.session())

        session.makeNativePaymentAttempt(instrument: .klarna)
        settle(1.5)

        XCTAssertEqual(requestLog(), ["GET session", "POST expand-method", "POST create-assessment",
                                      "GET session", "POST prepare-authentication"])
    }

    func testSecondTransportErrorReportsProblem() {
        start(recoveryResponses: [accomplishSession])
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", accomplishSession)
        MockURLProtocol.stubError(url: F.url("accomplish-authentication"))

        let failed = delegate.expect("sdkProblem:paymentSessionAPIRequestFailed")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [failed], timeout: timeout)
        settle()

        XCTAssertEqual(posts().filter { $0 == "accomplish-authentication" }.count, 2, "followed once more after the re-fetch, then given up")
        XCTAssertEqual(fake.authorizeCallCount, 1, "the Klarna view must not be shown again")
    }

    func testReAdvertisedParentAccomplishIsFollowedOnceMore() {
        start(recoveryResponses: [accomplishSession])
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", accomplishSession)
        stubSequence("accomplish-authentication", [
            (500, serverError),
            (200, F.session(root: [F.op("create-authorization", next: true)]))
        ])
        stub("create-authorization", F.session(root: [F.redirectPayer(to: F.completeUrl)]))

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(posts().filter { $0 == "accomplish-authentication" }.count, 2)
        XCTAssertEqual(fake.authorizeCallCount, 1, "the Klarna view must not be shown again")
    }

    func testSecondFailureReportsProblemWithRefetchRetry() {
        start(recoveryResponses: [accomplishSession])
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", accomplishSession)
        stub("accomplish-authentication", serverError, statusCode: 500)

        let failed = delegate.expect("sdkProblem:paymentSessionAPIRequestFailed")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [failed], timeout: timeout)
        settle()
        XCTAssertEqual(posts().filter { $0 == "accomplish-authentication" }.count, 2)

        guard case .paymentSessionAPIRequestFailed(_, let retry)? = delegate.lastSdkProblem else {
            return XCTFail("expected paymentSessionAPIRequestFailed, got \(String(describing: delegate.lastSdkProblem))")
        }
        let getsBefore = requestLog().filter { $0 == "GET session" }.count
        DispatchQueue.main.async { retry?() }
        settle()

        XCTAssertEqual(requestLog().filter { $0 == "GET session" }.count, getsBefore + 1, "retry must re-fetch the session")
        XCTAssertEqual(posts().filter { $0 == "accomplish-authentication" }.count, 2, "retry must not replay the POST")
    }

    /// Stubs the Klarna steps up to an advertised finalize-payment-attempt; the caller stubs finalize itself.
    private func stubUpToFinalize() {
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", accomplishSession)
        stub("accomplish-authentication", F.session(root: [F.op("create-authorization", next: true)]))
        stub("create-authorization", F.session(klarnaOps: [F.op("finalize-payment-attempt", next: true)]))
    }

    /// Backend (2026-12-02): finalize-payment-attempt may be called more than once and doesn't affect the
    /// transaction, so a server error is retried like an ordinary request instead of re-fetching the session.
    func testFinalizePaymentAttemptIsRetriedAutomaticallyOnServerError() {
        start(recoveryResponses: [])
        stubUpToFinalize()
        stubSequence("finalize-payment-attempt", [
            (500, serverError),
            (200, F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        ])

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(posts().filter { $0 == "finalize-payment-attempt" }.count, 2)
        XCTAssertEqual(requestLog().filter { $0 == "GET session" }.count, 1, "no recovery fetch for finalize")
    }

    func testRetryAfterFinalizePaymentAttemptFailureSendsItAgain() {
        start(recoveryResponses: [])
        stubUpToFinalize()
        let badRequest: [String: Any] = ["type": "https://api.payex.com/psp/errordetail/inputerror",
                                         "title": "Error in input data", "status": 400]
        stubSequence("finalize-payment-attempt", [
            (400, badRequest),
            (200, F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        ])

        let failed = delegate.expect("sdkProblem:paymentSessionAPIRequestFailed")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [failed], timeout: timeout)
        guard case .paymentSessionAPIRequestFailed(_, let retry)? = delegate.lastSdkProblem else {
            return XCTFail("expected paymentSessionAPIRequestFailed, got \(String(describing: delegate.lastSdkProblem))")
        }

        let complete = delegate.expect("complete")
        DispatchQueue.main.async { retry?() }
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(posts().filter { $0 == "finalize-payment-attempt" }.count, 2, "retry must send finalize again")
    }

    func testKlarnaOperationsDoNotAutoRetry() {
        typealias Session = SwedbankPaySDK.SwedbankPayPaymentSession
        XCTAssertFalse(Session.automaticRetry(for: .createAssessment, isRecovery: false))
        XCTAssertFalse(Session.automaticRetry(for: .expandMethod(instrument: .klarna), isRecovery: false))
        XCTAssertTrue(Session.automaticRetry(for: .expandMethod(instrument: .swish(msisdn: nil)), isRecovery: false))
        XCTAssertTrue(Session.automaticRetry(for: .getPayment, isRecovery: false))
        XCTAssertFalse(Session.automaticRetry(for: .getPayment, isRecovery: true))
        XCTAssertTrue(Session.automaticRetry(for: .finalizePaymentAttempt, isRecovery: false), "finalize is safe to repeat")
    }
}
