import XCTest
@testable import SwedbankPaySDK

final class PaymentSessionSmokeTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    func testFetchReportsKlarnaAsWebBasedToday() {
        startSession(F.session(klarnaOps: [F.op("expand-method")]))

        XCTAssertTrue(delegate.fetchedInstruments?.contains(.webBased(paymentMethod: "Klarna")) == true,
                      "instruments: \(String(describing: delegate.fetchedInstruments))")
    }
}
