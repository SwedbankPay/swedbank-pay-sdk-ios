import XCTest
@testable import SwedbankPaySDK
@testable import SwedbankPaySDKKlarna

/// The optional SwedbankPaySDKKlarna add-on: how Klarna's view events map to the Klarna step's result
/// (Klarna's view itself needs a window and the network, so it's exercised on a device).
final class KlarnaAddOnTests: PaymentSessionTestCase {
    typealias F = KlarnaSessionFixtures

    func testApprovedWithTokenIsApproved() {
        XCTAssertEqual(klarnaResult(for: .authorized(approved: true, hasToken: true)), .approved)
    }

    func testApprovedWithoutTokenFails() {
        XCTAssertEqual(klarnaResult(for: .authorized(approved: true, hasToken: false)),
                       .failed(errorCode: "KlarnaMissingAuthToken"))
    }

    func testNotApprovedIsCancelled() {
        XCTAssertEqual(klarnaResult(for: .authorized(approved: false, hasToken: false)), .cancelled)
    }

    func testClosedByPayerIsCancelled() {
        XCTAssertEqual(klarnaResult(for: .closedByPayer), .cancelled)
    }

    func testKlarnaErrorFailsWithShortCode() {
        XCTAssertEqual(klarnaResult(for: .failed(name: "InvalidClientTokenError")),
                       .failed(errorCode: "KlarnaInvalidClientTokenError"))
    }

    // MARK: - After Klarna's authorize

    func testApprovedNeedingFinalizationFinalisesFirst() {
        XCTAssertEqual(klarnaStepAfterAuthorized(approved: true, hasToken: true, finalizeRequired: true), .finalise)
    }

    func testApprovedWithoutFinalizationReportsAuthorized() {
        XCTAssertEqual(klarnaStepAfterAuthorized(approved: true, hasToken: true, finalizeRequired: false),
                       .report(.authorized(approved: true, hasToken: true)))
    }

    func testNotApprovedIsReportedEvenIfFinalizationIsFlagged() {
        XCTAssertEqual(klarnaStepAfterAuthorized(approved: false, hasToken: false, finalizeRequired: true),
                       .report(.authorized(approved: false, hasToken: false)))
    }

    func testSessionWithAddOnReportsKlarna() {
        session.klarna = SwedbankPaySDK.KlarnaAuthorization()
        startSession(F.session(klarnaOps: [F.op("expand-method")]))
        XCTAssertTrue((delegate.fetchedInstruments ?? []).contains(.klarna))
    }
}
