import XCTest
@testable import SwedbankPaySDK

/// Without the Klarna add-on set on the session, Klarna is not offered and can't be started.
final class KlarnaAvailabilityTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    func testKlarnaIsLeftOutWithoutAddOn() {
        startSession(F.session(klarnaOps: [F.op("expand-method")]))

        let instruments = delegate.fetchedInstruments ?? []
        XCTAssertFalse(instruments.contains(.klarna), "instruments: \(instruments)")
        XCTAssertFalse(instruments.contains(.webBased(paymentMethod: "Klarna")), "instruments: \(instruments)")
    }

    func testKlarnaAttemptWithoutAddOnIsInternalInconsistency() {
        startSession(F.session(klarnaOps: [F.op("expand-method")]))

        let problem = delegate.expect("sdkProblem:internalInconsistencyError")
        session.makeNativePaymentAttempt(instrument: .klarna)
        wait(for: [problem], timeout: timeout)
        settle()

        XCTAssertEqual(posts(), [])
    }
}
