import XCTest
@testable import SwedbankPaySDK

final class KlarnaModelTests: XCTestCase {
    typealias F = KlarnaSessionFixtures

    private func decode<T: Decodable>(_ type: T.Type, _ json: Any) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: json, options: .fragmentsAllowed)
        return try JSONDecoder().decode(type, from: data)
    }

    func testKlarnaMethodDecodesWithOperations() throws {
        let method = try decode(MethodBaseModel.self, [
            "paymentMethod": "Klarna",
            "instrument": "Klarna",
            "amount": 500,
            "operations": [F.op("expand-method")]
        ])

        guard case .klarna = method else {
            return XCTFail("expected .klarna, got \(method)")
        }
        XCTAssertEqual(method.name, "Klarna")
        XCTAssertEqual(method.operations?.first?.rel, .expandMethod)
    }

    func testNewOperationRelsDecode() throws {
        let expected: [String: OperationRel] = [
            "create-assessment": .createAssessment,
            "prepare-authentication": .prepareAuthentication,
            "accomplish-authentication": .accomplishAuthentication,
            "create-authorization": .createAuthorization,
            "finalize-payment-attempt": .finalizePaymentAttempt
        ]
        for (raw, rel) in expected {
            let decoded = try decode(OperationRel.self, raw)
            XCTAssertEqual(decoded, rel, raw)
            XCTAssertFalse(decoded.isUnknown, raw)
            XCTAssertEqual(decoded.rawValue, raw)
        }
    }

    func testKlarnaInstrumentsReportPaymentMethodKlarna() {
        XCTAssertEqual(SwedbankPaySDK.AvailableInstrument.klarna.paymentMethod, "Klarna")
        XCTAssertEqual(SwedbankPaySDK.PaymentAttemptInstrument.klarna.paymentMethod, "Klarna")
        XCTAssertFalse(SwedbankPaySDK.PaymentAttemptInstrument.klarna.instrumentModeRequired)
    }
}
