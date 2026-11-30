import XCTest
@testable import SwedbankPaySDK

final class PaymentSessionSmokeTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    func testFetchReportsKlarnaAsNativeInstrument() {
        session.klarna = FakeKlarnaAuthorization()
        startSession(F.session(klarnaOps: [F.op("expand-method")]))

        let instruments = delegate.fetchedInstruments ?? []
        XCTAssertTrue(instruments.contains(.klarna), "instruments: \(instruments)")
        XCTAssertFalse(instruments.contains(.webBased(paymentMethod: "Klarna")), "instruments: \(instruments)")
    }
}
