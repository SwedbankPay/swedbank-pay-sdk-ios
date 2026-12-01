import XCTest
@testable import SwedbankPaySDK
import SwedbankPaySDKKlarna

/// The optional SwedbankPaySDKKlarna add-on: a placeholder until Klarna's Mobile SDK is added.
final class KlarnaAddOnTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    func testPlaceholderFailsWithKlarnaNotSupported() {
        let done = expectation(description: "completion")
        SwedbankPaySDK.KlarnaAuthorization().authorize(.init(clientToken: "token", returnURL: nil), show: { _ in }) { result in
            XCTAssertEqual(result, .failed(errorCode: "KlarnaNotSupported"))
            done.fulfill()
        }
        wait(for: [done], timeout: 1)
    }

    func testSessionWithAddOnReportsKlarnaAndFailsAttemptWithKlarnaNotSupported() {
        session.klarna = SwedbankPaySDK.KlarnaAuthorization()
        startSession(F.session(klarnaOps: [F.op("expand-method")]))
        XCTAssertTrue((delegate.fetchedInstruments ?? []).contains(.klarna))

        stub("expand-method", F.session(root: [F.op("create-assessment", next: true)]))
        stub("create-assessment", F.session(root: [F.op("prepare-authentication", next: true)]))
        stub("prepare-authentication", F.session(
            root: [F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: "tok")])],
            klarnaOps: [F.op("fail-payment-attempt")]))
        stub("fail-payment-attempt", F.session(problem: [
            "type": "https://api.payex.com/psp/errordetail/paymentsessions/attemptfailed",
            "title": "Attempt failed", "status": 400, "operation": F.op("acknowledge-failed-attempt")]))
        stub("acknowledge-failed-attempt", F.session())

        let problemShown = delegate.expect("sessionProblem")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problemShown], timeout: timeout)

        XCTAssertEqual(body(ofPost: "fail-payment-attempt")?["problemType"] as? String, "TechnicalError")
        XCTAssertEqual(body(ofPost: "fail-payment-attempt")?["errorCode"] as? String, "KlarnaNotSupported")
    }
}
