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
        session.makeKlarnaAuthorization = { [unowned self] in self.fake }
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

    func testKlarnaOperationsDoNotAutoRetry() {
        typealias Session = SwedbankPaySDK.SwedbankPayPaymentSession
        XCTAssertFalse(Session.automaticRetry(for: .createAssessment, isRecovery: false))
        XCTAssertFalse(Session.automaticRetry(for: .expandMethod(instrument: .klarna), isRecovery: false))
        XCTAssertTrue(Session.automaticRetry(for: .expandMethod(instrument: .swish(msisdn: nil)), isRecovery: false))
        XCTAssertTrue(Session.automaticRetry(for: .getPayment, isRecovery: false))
        XCTAssertFalse(Session.automaticRetry(for: .getPayment, isRecovery: true))
    }
}
