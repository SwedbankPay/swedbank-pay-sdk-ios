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

    func testNewKlarnaRoutersAreBodyless() {
        for router: EndpointRouter in [.createAssessment, .prepareAuthentication, .accomplishAuthentication, .createAuthorization] {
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
                                        .failPaymentAttempt(problemType: .userCancelled, errorCode: nil), .preparePayment]
        for router in others {
            XCTAssertFalse(router.isKlarnaOperation, "\(router)")
        }
    }

    func testUnsupportedKlarnaAuthorizationFailsExplicitly() {
        let done = expectation(description: "completion")
        UnsupportedKlarnaAuthorization().authorize(clientToken: "token", expectations: []) { result in
            XCTAssertEqual(result, .failed(errorCode: "KlarnaNotSupported"))
            done.fulfill()
        }
        wait(for: [done], timeout: 1)
    }
}
