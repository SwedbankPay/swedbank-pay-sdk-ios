import XCTest
@testable import SwedbankPaySDK

final class KlarnaRouterTests: XCTestCase {
    private func body(_ router: EndpointRouter) -> [String: Any?]? {
        SwedbankPayAPIEndpointRouter(endpoint: Endpoint(router: router, href: "mock://session.invalid/x", method: "POST"),
                                     sessionStartTimestamp: Date()).body
    }

    func testExpandMethodBodyForKlarnaHasAdapterFlag() {
        let body = body(.expandMethod(instrument: .klarna))
        XCTAssertEqual((body?["paymentMethod"] ?? nil) as? String, "Klarna")
        XCTAssertEqual((body?["isAdapterInstrument"] ?? nil) as? Bool, true)
        XCTAssertEqual(body?.keys.sorted(), ["isAdapterInstrument", "paymentMethod"])
    }

    func testExpandMethodBodyForSwishUnchanged() {
        let body = body(.expandMethod(instrument: .swish(msisdn: nil)))
        XCTAssertEqual(body?.keys.sorted(), ["paymentMethod"])
        XCTAssertEqual((body?["paymentMethod"] ?? nil) as? String, "Swish")
    }

    func testCreateAssessmentBodyIsTheKlarnaEntryViewInstrumentPayload() {
        let body = body(.createAssessment)
        XCTAssertEqual(body?.keys.sorted(), ["instrumentPayload"])
        let payload = (body?["instrumentPayload"] ?? nil) as? String
        XCTAssertEqual(payload, "eyJ2ZXJzaW9uIjoxfQ==")
        let decoded = payload.flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertEqual(decoded, #"{"version":1}"#)
    }

    func testOtherNewKlarnaRoutersAreBodyless() {
        for router: EndpointRouter in [.prepareAuthentication, .accomplishAuthentication, .createAuthorization,
                                       .finalizePaymentAttempt] {
            XCTAssertNil(body(router), "\(router)")
        }
    }

    func testIsKlarnaOperation() {
        let klarna: [EndpointRouter] = [.expandMethod(instrument: .klarna), .createAssessment, .prepareAuthentication,
                                        .accomplishAuthentication, .createAuthorization]
        for router in klarna {
            XCTAssertTrue(router.isKlarnaOperation, "\(router)")
        }
        let others: [EndpointRouter] = [.expandMethod(instrument: .swish(msisdn: nil)), .getPayment,
                                        .failPaymentAttempt(problemType: .userCancelled, errorCode: nil), .preparePayment,
                                        .finalizePaymentAttempt]
        for router in others {
            XCTAssertFalse(router.isKlarnaOperation, "\(router)")
        }
    }

    func testRequestDescriptionHidesClientTokenAndAddresses() {
        let address = SwedbankPaySDK.KlarnaAddress(givenName: "Secret-name", email: "secret@email.se", city: "Secret-city")
        let request = SwedbankPaySDK.KlarnaAuthorizationRequest(clientToken: "secret-token",
                                                                returnURL: URL(string: "swedbankexample://payment/"),
                                                                billingAddress: address,
                                                                shippingAddress: address)
        var dumped = ""
        dump(request, to: &dumped)
        var dumpedAddress = ""
        dump(address, to: &dumpedAddress)
        for text in [String(describing: request), String(reflecting: request), dumped,
                     String(describing: address), String(reflecting: address), dumpedAddress] {
            XCTAssertFalse(text.lowercased().contains("secret"), text)
            XCTAssertTrue(text.contains("<redacted>"), text)
        }
    }
}
