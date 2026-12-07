import XCTest
@testable import SwedbankPaySDK

/// A Klarna attempt must not outlive its failure, and a handed-off attempt must be retired
/// (view cancelled, attempt failed) when the merchant starts something else.
final class KlarnaLifecycleTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    private var fake: FakeKlarnaAuthorization!
    private let serverError: [String: Any] = ["type": "https://api.payex.com/psp/errordetail/systemerror",
                                              "title": "Error in system", "status": 500]
    private let problem: [String: Any] = ["type": "https://api.payex.com/psp/errordetail/paymentsessions/attemptfailed",
                                          "title": "Attempt failed", "status": 400,
                                          "operation": ["rel": "acknowledge-failed-attempt", "method": "POST",
                                                        "href": "mock://placeholder", "contentType": "application/json"]]

    override func setUp() {
        super.setUp()
        fake = FakeKlarnaAuthorization()
        session.klarna = fake
    }

    // MARK: - Klarna state is cleared after a failure (no customize-payment loop)

    /// Root operations that let the web flow run: customize-payment and view-payment.
    private var webOps: [[String: Any]] {
        [F.op("customize-payment"), F.op("view-payment", method: "GET")]
    }

    private var problemWithAck: [String: Any] {
        var problem = self.problem
        problem["operation"] = F.op("acknowledge-failed-attempt")
        return problem
    }

    /// After the Klarna attempt failed, open Swish in web instrument mode: exactly one customize-payment
    /// and the controller is shown.
    private func assertWebInstrumentModeWorksAfterKlarnaFailure(file: StaticString = #filePath, line: UInt = #line) {
        stub("customize-payment", F.session(root: webOps, klarnaOps: [F.op("expand-method")], instrumentMode: "Swish"))

        let shown = delegate.expect("showSDKController")
        DispatchQueue.main.async {
            self.session.createSwedbankPaySDKController(mode: .instrumentMode(instrument: .swish(prefills: nil)))
        }
        wait(for: [shown], timeout: timeout)
        settle(1.0)

        XCTAssertEqual(posts().filter { $0 == "customize-payment" }.count, 1, file: file, line: line)
    }

    func testApiFailureOnKlarnaStepThenWebInstrumentModeDoesNotLoop() {
        startSession(F.session(root: webOps, klarnaOps: [F.op("expand-method")]))
        stub("expand-method", serverError, statusCode: 500)

        let failed = delegate.expect("sdkProblem:paymentSessionAPIRequestFailed")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [failed], timeout: timeout)
        XCTAssertEqual(posts().filter { $0 == "expand-method" }.count, 2, "re-followed once after the re-fetch")

        assertWebInstrumentModeWorksAfterKlarnaFailure()
    }

    func testEndStateOnKlarnaAttemptThenWebInstrumentModeDoesNotLoop() {
        startSession(F.session(root: webOps, klarnaOps: [F.op("expand-method")]))
        stub("expand-method", F.session(root: webOps))

        let endState = delegate.expect("sdkProblem:paymentSessionEndStateReached")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [endState], timeout: timeout)

        assertWebInstrumentModeWorksAfterKlarnaFailure()
    }

    func testServerProblemOnKlarnaAttemptThenWebInstrumentModeDoesNotLoop() {
        startSession(F.session(root: webOps, klarnaOps: [F.op("expand-method")]))
        stub("expand-method", F.session(root: webOps, problem: problemWithAck))
        stub("acknowledge-failed-attempt", F.session(root: webOps))

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problemShown], timeout: timeout)
        settle()

        assertWebInstrumentModeWorksAfterKlarnaFailure()
    }

    // MARK: - Retiring a handed-off attempt

    private func startAndHandOff() {
        startSession(F.session(root: webOps, klarnaOps: [F.op("expand-method")]))
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", F.session(
            root: [F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: "tok")])] + webOps,
            klarnaOps: [F.op("fail-payment-attempt")]))
        stub("fail-payment-attempt", F.session(root: webOps, problem: problemWithAck))
        stub("acknowledge-failed-attempt", F.session(root: webOps))

        session.makeNativePaymentAttempt(instrument: .klarna)
        let handedOff = XCTNSPredicateExpectation(predicate: NSPredicate { [unowned self] _, _ in
            self.fake.authorizeCallCount > 0
        }, object: nil)
        wait(for: [handedOff], timeout: timeout)
    }

    private func assertRetiredAsUserCancelled(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(fake.cancelCallCount, 1, "Klarna view must be cancelled", file: file, line: line)
        XCTAssertEqual(delegate.events.filter { $0 == "dismissKlarna" }.count, 1, "Klarna view must be dismissed", file: file, line: line)
        XCTAssertEqual(body(ofPost: "fail-payment-attempt")?["problemType"] as? String, "UserCancelled", file: file, line: line)

        DispatchQueue.main.async { self.fake.complete(.approved) }
        settle()
        XCTAssertFalse(posts().contains("accomplish-authentication"), "late result must be ignored", file: file, line: line)
        XCTAssertEqual(fake.authorizeCallCount, 1, "no second Klarna view", file: file, line: line)
    }

    func testNewNativeAttemptDuringHandOffRetiresKlarnaAttempt() {
        startAndHandOff()

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .swish(msisdn: "46700000000"))
        wait(for: [problemShown], timeout: timeout)
        settle()

        assertRetiredAsUserCancelled()
    }

    func testRetiringDuringHandOffDismissesKlarnaView() {
        startAndHandOff()
        XCTAssertEqual(delegate.events.filter { $0 == "showKlarna" }.count, 1)

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .swish(msisdn: "46700000000"))
        wait(for: [problemShown], timeout: timeout)
        settle()

        XCTAssertEqual(delegate.events.filter { $0 == "dismissKlarna" }.count, 1)
        XCTAssertEqual(fake.cancelCallCount, 1)
        XCTAssertEqual(delegate.offMainKlarnaCallbacks, 0)
    }

    func testShowAfterRetiringIsIgnored() {
        fake.viewControllerToShow = nil // the add-on asks to show its view only later
        startAndHandOff()

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .swish(msisdn: "46700000000"))
        wait(for: [problemShown], timeout: timeout)
        settle()

        DispatchQueue.main.async { self.fake.show() }
        settle()

        XCTAssertFalse(delegate.events.contains("showKlarna"), "a retired attempt's view must not be shown")
        XCTAssertFalse(delegate.events.contains("dismissKlarna"), "nothing was shown, so nothing to dismiss")
        XCTAssertEqual(fake.cancelCallCount, 1)
    }

    func testResultDeliveredOffMainIsHandled() {
        startAndHandOff()
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))

        let complete = delegate.expect("complete")
        DispatchQueue.global().async { self.fake.complete(.approved) }
        wait(for: [complete], timeout: timeout)

        XCTAssertEqual(posts().filter { $0 == "accomplish-authentication" }.count, 1)
        XCTAssertEqual(delegate.events.filter { $0 == "dismissKlarna" }.count, 1)
        XCTAssertEqual(delegate.offMainKlarnaCallbacks, 0)
    }

    func testWebControllerDuringHandOffRetiresKlarnaAttempt() {
        startAndHandOff()

        let problemShown = delegate.expect("sessionProblem")
        session.createSwedbankPaySDKController(mode: .menu(restrictedToInstruments: nil))
        wait(for: [problemShown], timeout: timeout)
        settle()

        assertRetiredAsUserCancelled()
    }

    func testFetchingNewSessionDuringHandOffCancelsKlarnaView() {
        startAndHandOff()

        let fetched = delegate.expect("fetched")
        stub("session", F.session(klarnaOps: [F.op("expand-method")]))
        // The first "fetched" was consumed by startSession; wait for the second one.
        let refetched = XCTNSPredicateExpectation(predicate: NSPredicate { [unowned self] _, _ in
            self.delegate.events.filter { $0 == "fetched" }.count >= 2
        }, object: nil)
        session.fetchPaymentSession(sessionURL: sessionURL)
        wait(for: [fetched, refetched], timeout: timeout)
        settle()

        XCTAssertEqual(fake.cancelCallCount, 1)
        XCTAssertEqual(delegate.events.filter { $0 == "dismissKlarna" }.count, 1)
        XCTAssertFalse(posts().contains("fail-payment-attempt"), "the old session is abandoned, not failed")
    }

    // MARK: - Memory

    func testSessionKeepsNoExtraReferenceToKlarnaAfterTheAttempt() {
        weak var weakHandler: FakeKlarnaAuthorization?
        do {
            let handler = FakeKlarnaAuthorization(autoResult: .approved)
            weakHandler = handler
            session.klarna = handler
        }
        startSession(F.session(klarnaOps: [F.op("expand-method")]))
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", F.session(root: [
            F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: "tok")])
        ]))
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [complete], timeout: timeout)
        settle()

        session.klarna = nil
        XCTAssertNil(weakHandler, "the session must not keep the add-on alive after the attempt")
    }

    // MARK: - Attempt identity

    private func waitForAuthorizeCount(_ count: Int) {
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate { [unowned self] _, _ in
            self.fake.authorizeCallCount >= count
        }, object: nil)
        wait(for: [reached], timeout: timeout)
    }

    func testStaleResultFromPreviousAttemptIsIgnored() {
        startAndHandOff()
        waitForAuthorizeCount(1)

        // Retiring attempt 1 answers with a session where Klarna can be expanded again
        stub("fail-payment-attempt", F.session(root: webOps, klarnaOps: [F.op("expand-method")]))
        session.makeNativePaymentAttempt(instrument: .klarna)
        waitForAuthorizeCount(2)

        DispatchQueue.main.async { self.fake.complete(attempt: 0, with: .approved) }
        settle()
        XCTAssertFalse(posts().contains("accomplish-authentication"), "attempt 1's late result must be ignored")

        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        let complete = delegate.expect("complete")
        DispatchQueue.main.async { self.fake.complete(attempt: 1, with: .approved) }
        wait(for: [complete], timeout: timeout)
        XCTAssertEqual(posts().filter { $0 == "accomplish-authentication" }.count, 1)
    }

    func testClearingKlarnaDuringHandOffStillFinishesTheAttempt() {
        startAndHandOff()
        waitForAuthorizeCount(1)
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))

        session.klarna = nil
        let complete = delegate.expect("complete")
        DispatchQueue.main.async { self.fake.complete(.approved) }
        wait(for: [complete], timeout: timeout)

        XCTAssertTrue(posts().contains("accomplish-authentication"))
    }

    // MARK: - Return to the app during the Klarna step

    func testPaymentUrlCallbackDuringHandOffDoesNotRefetchOrCancelKlarna() {
        startSession(F.session(root: webOps, klarnaOps: [F.op("expand-method")]))
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        let handedOff = F.session(
            root: [F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: "tok")])],
            klarnaOps: [F.op("fail-payment-attempt"), F.op("get-payment", method: "GET")])
        stub("prepare-authentication", handedOff)
        stub("get-payment", handedOff)
        session.makeNativePaymentAttempt(instrument: .klarna)
        waitForAuthorizeCount(1)
        let requestsBefore = requests().count

        // Klarna's return URL is the order's paymentUrl; the app forwards it like any other callback
        let handled = SwedbankPaySDK.open(url: URL(string: "swedbankexample://payment/")!)
        settle(2.5)

        XCTAssertTrue(handled, "the payment URL is still claimed by the SDK")
        XCTAssertEqual(requests().count, requestsBefore, "no re-fetch while the Klarna view is up")
        XCTAssertEqual(fake.cancelCallCount, 0, "the payer's Klarna view must stay")

        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))
        let complete = delegate.expect("complete")
        DispatchQueue.main.async { self.fake.complete(.approved) }
        wait(for: [complete], timeout: timeout)
    }
}
