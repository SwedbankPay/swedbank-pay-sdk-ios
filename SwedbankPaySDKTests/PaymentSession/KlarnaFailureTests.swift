import XCTest
@testable import SwedbankPaySDK

/// Klarna cancel/failure handling: fail-payment-attempt (never abort-payment) after preparation,
/// explicit failure on invalid input, one result per hand-off.
final class KlarnaFailureTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    private var fake: FakeKlarnaAuthorization!

    override func setUp() {
        super.setUp()
        fake = FakeKlarnaAuthorization()
        session.klarna = fake
    }

    private var problem: [String: Any] {
        ["type": "https://api.payex.com/psp/errordetail/paymentsessions/attemptfailed",
         "title": "Attempt failed",
         "status": 400,
         "detail": "The payment attempt failed",
         "operation": F.op("acknowledge-failed-attempt")]
    }

    /// Stubs the sequence up to accomplish-authentication with a wallet-sdk task.
    /// `failOn`: where fail-payment-attempt is advertised in that response ("method", "root" or nil).
    private func startAndStubUpToTask(clientToken: Any? = "tok", failOn: String? = "method",
                                      failResponse: [String: Any]? = nil) {
        startSession(F.session(klarnaOps: [F.op("expand-method")]))
        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))

        var root = [F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: clientToken)]),
                    F.op("abort-payment")]
        var klarnaOps: [[String: Any]] = []
        switch failOn {
        case "method": klarnaOps.append(F.op("fail-payment-attempt"))
        case "root": root.append(F.op("fail-payment-attempt"))
        default: break
        }
        stub("prepare-authentication", F.session(root: root, klarnaOps: klarnaOps))
        stub("fail-payment-attempt", failResponse ?? F.session(problem: problem))
        stub("acknowledge-failed-attempt", F.session())
        stub("abort-payment", F.session(root: [F.redirectPayer(to: F.cancelUrl)]))
    }

    private func waitForHandOff(file: StaticString = #filePath, line: UInt = #line) {
        let handedOff = XCTNSPredicateExpectation(predicate: NSPredicate { [unowned self] _, _ in
            self.fake.authorizeCallCount > 0
        }, object: nil)
        wait(for: [handedOff], timeout: timeout)
    }

    private func failBody() -> [String: Any]? { body(ofPost: "fail-payment-attempt") }

    func testCancelSendsUserCancelledNotAbort() {
        startAndStubUpToTask()
        fake.autoResult = .cancelled

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problemShown], timeout: timeout)

        XCTAssertEqual(failBody()?["problemType"] as? String, "UserCancelled")
        XCTAssertFalse(posts().contains("abort-payment"))
        XCTAssertFalse(posts().contains("accomplish-authentication"))
    }

    func testHandlerFailureSendsTechnicalErrorWithCode() {
        startAndStubUpToTask()
        fake.autoResult = .failed(errorCode: "X1")

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problemShown], timeout: timeout)

        XCTAssertEqual(failBody()?["problemType"] as? String, "TechnicalError")
        XCTAssertEqual(failBody()?["errorCode"] as? String, "X1")
    }

    func testMissingClientTokenFailsWithInvalidClientToken() {
        startAndStubUpToTask(clientToken: nil)

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problemShown], timeout: timeout)

        XCTAssertEqual(failBody()?["problemType"] as? String, "TechnicalError")
        XCTAssertEqual(failBody()?["errorCode"] as? String, "KlarnaInvalidClientToken")
        XCTAssertEqual(fake.authorizeCallCount, 0)
    }

    func testEmptyClientTokenFailsWithInvalidClientToken() {
        startAndStubUpToTask(clientToken: "")

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problemShown], timeout: timeout)

        XCTAssertEqual(failBody()?["errorCode"] as? String, "KlarnaInvalidClientToken")
        XCTAssertEqual(fake.authorizeCallCount, 0)
    }

    func testFailOperationFoundAtRoot() {
        startAndStubUpToTask(failOn: "root")
        fake.autoResult = .cancelled

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problemShown], timeout: timeout)

        XCTAssertEqual(failBody()?["problemType"] as? String, "UserCancelled")
    }

    func testMissingFailOperationReportsEndState() {
        startAndStubUpToTask(failOn: nil)
        fake.autoResult = .cancelled

        let endState = delegate.expect("sdkProblem:paymentSessionEndStateReached")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [endState], timeout: timeout)

        XCTAssertFalse(posts().contains("fail-payment-attempt"))
        XCTAssertFalse(posts().contains("abort-payment"))
    }

    func testClearingKlarnaBeforeHandOffFailsWithKlarnaNotAvailable() {
        startAndStubUpToTask()

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        session.klarna = nil // the app removes the add-on while the attempt's first requests run
        wait(for: [problemShown], timeout: timeout)

        XCTAssertEqual(failBody()?["problemType"] as? String, "TechnicalError")
        XCTAssertEqual(failBody()?["errorCode"] as? String, "KlarnaNotAvailable")
        XCTAssertEqual(fake.authorizeCallCount, 0)
        XCTAssertFalse(delegate.events.contains("showKlarna"))
    }

    func testDuplicateHandlerResultIsIgnored() {
        startAndStubUpToTask()
        stub("accomplish-authentication", F.session(root: [F.redirectPayer(to: F.completeUrl)]))

        let complete = delegate.expect("complete")
        session.makeNativePaymentAttempt(instrument: .klarna)
        waitForHandOff()
        DispatchQueue.main.async {
            self.fake.complete(.approved)
            self.fake.complete(.failed(errorCode: "late"))
            self.fake.complete(.approved)
        }
        wait(for: [complete], timeout: timeout)
        settle()

        XCTAssertEqual(posts().filter { $0 == "accomplish-authentication" }.count, 1)
        XCTAssertFalse(posts().contains("fail-payment-attempt"))
    }

    func testAbortDuringHandOffSendsUserCancelled() {
        startAndStubUpToTask()

        session.makeNativePaymentAttempt(instrument: .klarna)
        waitForHandOff()
        let problemShown = delegate.expect("sessionProblem")
        session.abortPaymentSession()
        wait(for: [problemShown], timeout: timeout)
        settle()

        XCTAssertEqual(failBody()?["problemType"] as? String, "UserCancelled")
        XCTAssertFalse(posts().contains("abort-payment"))
        XCTAssertEqual(fake.cancelCallCount, 1)
        XCTAssertEqual(delegate.events.filter { $0 == "dismissKlarna" }.count, 1)

        // A late result from the cancelled handler must not continue the attempt
        DispatchQueue.main.async { self.fake.complete(.approved) }
        settle()
        XCTAssertFalse(posts().contains("accomplish-authentication"))
    }

    func testFailureClearsAttemptSoSequenceDoesNotRestart() {
        // Invalid token fails before hand-off, while the instrument is still set
        startAndStubUpToTask(clientToken: nil, failResponse: F.session(klarnaOps: [F.op("expand-method")]))

        session.makeNativePaymentAttempt(instrument: .klarna)
        settle(1.0)

        XCTAssertTrue(posts().contains("fail-payment-attempt"))
        XCTAssertEqual(posts().filter { $0 == "expand-method" }.count, 1)
    }
}
