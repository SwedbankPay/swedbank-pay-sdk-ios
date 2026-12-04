import XCTest
@testable import SwedbankPaySDK

/// The Klarna step decision on its own: which advertised operation a Klarna attempt follows next.
final class KlarnaAttemptTests: XCTestCase {
    typealias F = KlarnaSessionFixtures

    private func model(_ json: [String: Any]) throws -> PaymentOutputModel {
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(PaymentOutputModel.self, from: data)
    }

    private let accomplishAuthentication = OperationOutputModel(rel: .accomplishAuthentication, href: "mock://session.invalid/accomplish-authentication",
                                                                method: "POST", next: true, tasks: nil, expects: nil)

    private func handOff(id: UUID = UUID()) -> KlarnaAttempt.HandOff {
        KlarnaAttempt.HandOff(id: id, authorization: FakeKlarnaAuthorization(), accomplishAuthentication: accomplishAuthentication)
    }

    /// An attempt brought to `phase` the way the session does it.
    private func attempt(_ phase: KlarnaAttempt.Phase) -> KlarnaAttempt {
        var attempt = KlarnaAttempt()
        switch phase {
        case .started:
            break
        case .expanded:
            attempt.expand()
        case .taskHandedOff:
            attempt.expand()
            attempt.startHandOff(handOff())
        case .taskCompleted:
            attempt.expand()
            attempt.startHandOff(handOff())
            attempt.completeHandOff()
        }
        return attempt
    }

    func testHandOffIsKeptExactlyWhileHandedOff() {
        let id = UUID()
        var attempt = attempt(.expanded)
        XCTAssertNil(attempt.handOff)

        attempt.startHandOff(handOff(id: id))
        XCTAssertEqual(attempt.phase, .taskHandedOff)
        XCTAssertEqual(attempt.handOff?.id, id)

        attempt.completeHandOff()
        XCTAssertEqual(attempt.phase, .taskCompleted)
        XCTAssertNil(attempt.handOff)
    }

    func testViewShownIsTrackedOnTheCurrentHandOff() {
        var attempt = attempt(.expanded)
        attempt.setViewShown(true)
        XCTAssertNil(attempt.handOff, "no hand-off, nothing to mark")

        attempt.startHandOff(handOff())
        XCTAssertEqual(attempt.handOff?.viewShown, false)
        attempt.setViewShown(true)
        XCTAssertEqual(attempt.handOff?.viewShown, true)
        attempt.setViewShown(false)
        XCTAssertEqual(attempt.handOff?.viewShown, false)
    }

    private func followedRel(_ step: KlarnaStep?, file: StaticString = #filePath, line: UInt = #line) -> OperationRel? {
        guard case .follow(let operation)? = step else {
            XCTFail("expected .follow, got \(String(describing: step))", file: file, line: line)
            return nil
        }
        return operation.rel
    }

    private func walletSdkSession(clientToken: Any?, extra: [String: String] = [:]) -> [String: Any] {
        F.session(root: [F.op("accomplish-authentication", next: true,
                              tasks: [F.walletSdkTask(clientToken: clientToken, extra: extra)])])
    }

    func testStartedFollowsCreateAssessment() throws {
        let step = attempt(.started).nextStep(in: try model(F.session(root: [F.op("create-assessment", next: true)])))
        XCTAssertEqual(followedRel(step), .createAssessment)
    }

    func testExpandedFollowsPrepareAuthentication() throws {
        let step = attempt(.expanded).nextStep(in: try model(F.session(root: [F.op("prepare-authentication", next: true)])))
        XCTAssertEqual(followedRel(step), .prepareAuthentication)
    }

    func testWalletSdkTaskWithTokenHandsOff() throws {
        for phase in [KlarnaAttempt.Phase.started, .expanded] {
            let step = attempt(phase).nextStep(in: try model(walletSdkSession(clientToken: "tok")))
            guard case .handOff(let accomplishAuthentication, let clientToken, let billing, let shipping)? = step else {
                return XCTFail("\(phase): expected .handOff, got \(String(describing: step))")
            }
            XCTAssertEqual(accomplishAuthentication.rel, .accomplishAuthentication, "\(phase)")
            XCTAssertEqual(clientToken, "tok", "\(phase)")
            XCTAssertNil(billing, "\(phase): the order has no billing address")
            XCTAssertNil(shipping, "\(phase): the order has no shipping address")
        }
    }

    func testWalletSdkTaskHandsOffThePayersAddresses() throws {
        let extra = [
            "BillingFirstName": "Testperson-se", "BillingLastName": "Approved", "BillingEmail": "customer@email.se",
            "BillingMsisdn": "+46765260000", "BillingStreetAddress": "Stårgatan 1", "BillingZipCode": "12345",
            "BillingCity": "Ankeborg", "BillingCountryCode": "SE",
            "ShippingCity": "Ankeborg", "ShippingZipCode": "", "ShippingCountryCode": "SE"
        ]
        let step = attempt(.expanded).nextStep(in: try model(walletSdkSession(clientToken: "tok", extra: extra)))
        guard case .handOff(_, _, let billing, let shipping)? = step else {
            return XCTFail("expected .handOff, got \(String(describing: step))")
        }
        XCTAssertEqual(billing, SwedbankPaySDK.KlarnaAddress(givenName: "Testperson-se", familyName: "Approved",
                                                             email: "customer@email.se", phone: "+46765260000",
                                                             streetAddress: "Stårgatan 1", postalCode: "12345",
                                                             city: "Ankeborg", country: "SE"))
        XCTAssertEqual(shipping, SwedbankPaySDK.KlarnaAddress(city: "Ankeborg", country: "SE"),
                       "only the fields set on the order; empty ones are left out")
    }

    func testAddressWithOnlyEmptyFieldsIsLeftOut() throws {
        let extra = ["BillingFirstName": "", "BillingCity": "", "ShippingCity": "Ankeborg"]
        let step = attempt(.expanded).nextStep(in: try model(walletSdkSession(clientToken: "tok", extra: extra)))
        guard case .handOff(_, _, let billing, let shipping)? = step else {
            return XCTFail("expected .handOff, got \(String(describing: step))")
        }
        XCTAssertNil(billing)
        XCTAssertEqual(shipping, SwedbankPaySDK.KlarnaAddress(city: "Ankeborg"))
    }

    func testStartedDoesNotRefollowExpandMethod() throws {
        var attempt = attempt(.started)
        attempt.recordFollowed(.expandMethod)
        attempt.markUncertain(.expandMethod)

        XCTAssertNil(attempt.nextStep(in: try model(F.session(klarnaOps: [F.op("expand-method")]))),
                     "expand-method is followed once more only after the attempt has expanded")
    }

    func testWalletSdkTaskWithEmptyOrMissingTokenFails() throws {
        for token in ["", nil] as [String?] {
            let step = attempt(.expanded).nextStep(in: try model(walletSdkSession(clientToken: token)))
            XCTAssertEqual(step, .fail(errorCode: "KlarnaInvalidClientToken"), String(describing: token))
        }
    }

    func testCreateAssessmentWinsOverPrepareAuthentication() throws {
        let step = attempt(.expanded).nextStep(in: try model(F.session(root: [
            F.op("prepare-authentication", next: true), F.op("create-assessment", next: true)
        ])))
        XCTAssertEqual(followedRel(step), .createAssessment)
    }

    func testFollowedStepIsNotFollowedAgain() throws {
        var attempt = attempt(.expanded)
        attempt.recordFollowed(.createAssessment)

        XCTAssertNil(attempt.nextStep(in: try model(F.session(root: [F.op("create-assessment", next: true)]))))
    }

    func testUncertainStepIsFollowedOnceMore() throws {
        let session = try model(F.session(root: [F.op("create-assessment", next: true)]))
        var attempt = attempt(.expanded)
        attempt.recordFollowed(.createAssessment)
        attempt.markUncertain(.createAssessment)

        XCTAssertEqual(followedRel(attempt.nextStep(in: session)), .createAssessment)

        attempt.recordFollowed(.createAssessment)
        XCTAssertTrue(attempt.hasRefollowed(.createAssessment))
        XCTAssertNil(attempt.uncertainRel)
        attempt.markUncertain(.createAssessment)
        XCTAssertNil(attempt.nextStep(in: session), "a step is followed at most twice")
    }

    func testExpandedRefollowsExpandMethodOnlyWhenUncertain() throws {
        let session = try model(F.session(klarnaOps: [F.op("expand-method")]))
        var attempt = attempt(.expanded)
        attempt.recordFollowed(.expandMethod)

        XCTAssertNil(attempt.nextStep(in: session))

        attempt.markUncertain(.expandMethod)
        XCTAssertEqual(followedRel(attempt.nextStep(in: session)), .expandMethod)
    }

    func testTaskCompletedFollowsCreateAuthorizationThenFinalize() throws {
        var attempt = attempt(.taskCompleted)
        attempt.recordFollowed(.accomplishAuthentication)

        let authorization = attempt.nextStep(in: try model(F.session(root: [F.op("create-authorization", next: true)])))
        XCTAssertEqual(followedRel(authorization), .createAuthorization)

        attempt.recordFollowed(.createAuthorization)
        let finalize = attempt.nextStep(in: try model(F.session(klarnaOps: [F.op("finalize-payment-attempt", next: true)])))
        XCTAssertEqual(followedRel(finalize), .finalizePaymentAttempt)
    }

    func testTaskCompletedRefollowsAccomplishAuthenticationOnlyWhenUncertain() throws {
        let session = try model(F.session(root: [F.op("accomplish-authentication", next: true)]))
        var attempt = attempt(.taskCompleted)
        attempt.recordFollowed(.accomplishAuthentication)

        XCTAssertNil(attempt.nextStep(in: session))

        attempt.markUncertain(.accomplishAuthentication)
        XCTAssertEqual(followedRel(attempt.nextStep(in: session)), .accomplishAuthentication)
    }

    func testHandedOffTakesNoStep() throws {
        let session = try model(F.session(root: [
            F.op("create-assessment", next: true),
            F.op("accomplish-authentication", next: true, tasks: [F.walletSdkTask(clientToken: "tok")]),
            F.op("create-authorization", next: true)
        ]))
        XCTAssertNil(attempt(.taskHandedOff).nextStep(in: session))
    }

    func testRouterMapsEveryKlarnaRel() {
        guard case .expandMethod(instrument: .klarna)? = KlarnaAttempt.router(for: .expandMethod) else {
            return XCTFail("expand-method must expand Klarna")
        }
        guard case .createAssessment? = KlarnaAttempt.router(for: .createAssessment),
              case .prepareAuthentication? = KlarnaAttempt.router(for: .prepareAuthentication),
              case .accomplishAuthentication? = KlarnaAttempt.router(for: .accomplishAuthentication),
              case .createAuthorization? = KlarnaAttempt.router(for: .createAuthorization),
              case .finalizePaymentAttempt? = KlarnaAttempt.router(for: .finalizePaymentAttempt) else {
            return XCTFail("every Klarna step rel must map to its router")
        }
        XCTAssertNil(KlarnaAttempt.router(for: .getPayment))
    }
}
