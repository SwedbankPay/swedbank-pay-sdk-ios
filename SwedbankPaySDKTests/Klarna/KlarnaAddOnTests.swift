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

    private func jsonObject(_ jsonData: String?) throws -> [String: [String: String]] {
        let data = try XCTUnwrap(jsonData?.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: String]])
    }

    func testAuthorizeDataCarriesBothAddressesWithKlarnasKeys() throws {
        let billing = SwedbankPaySDK.KlarnaAddress(givenName: "Testperson-se", familyName: "Approved",
                                                   email: "customer@email.se", phone: "+46765260000",
                                                   streetAddress: "Stårgatan 1", postalCode: "12345",
                                                   city: "Ankeborg", country: "SE")
        let shipping = SwedbankPaySDK.KlarnaAddress(city: "Ankeborg", country: "SE")

        let object = try jsonObject(klarnaAuthorizeJSONData(billingAddress: billing, shippingAddress: shipping))

        XCTAssertEqual(object, [
            "billing_address": [
                "given_name": "Testperson-se", "family_name": "Approved", "email": "customer@email.se",
                "phone": "+46765260000", "street_address": "Stårgatan 1", "postal_code": "12345",
                "city": "Ankeborg", "country": "SE"
            ],
            "shipping_address": ["city": "Ankeborg", "country": "SE"]
        ])
    }

    func testAuthorizeDataLeavesOutAMissingAddress() throws {
        let object = try jsonObject(klarnaAuthorizeJSONData(billingAddress: nil,
                                                            shippingAddress: SwedbankPaySDK.KlarnaAddress(country: "SE")))
        XCTAssertEqual(object, ["shipping_address": ["country": "SE"]])
    }

    func testNoAddressesMeansNoAuthorizeData() {
        XCTAssertNil(klarnaAuthorizeJSONData(billingAddress: nil, shippingAddress: nil))
    }

    func testAuthorizeDataSummaryListsFieldNamesNotValues() {
        let billing = SwedbankPaySDK.KlarnaAddress(givenName: "Secret-name", email: "secret@email.se",
                                                   city: "Secret-city", country: "SE")

        let summary = klarnaAuthorizeDataSummary(billingAddress: billing, shippingAddress: nil)

        XCTAssertEqual(summary, "billing_address: city, country, email, given_name; shipping_address: none")
        XCTAssertFalse(summary.lowercased().contains("secret"))
    }

    func testSessionWithAddOnReportsKlarna() {
        session.klarna = SwedbankPaySDK.KlarnaAuthorization()
        startSession(F.session(klarnaOps: [F.op("expand-method")]))
        XCTAssertTrue((delegate.fetchedInstruments ?? []).contains(.klarna))
    }
}
