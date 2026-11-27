import Foundation
@testable import SwedbankPaySDK

/// Test double for the native Klarna step. Either completes immediately with `autoResult`,
/// or stores the completion so the test can call `complete(_:)` (possibly several times).
final class FakeKlarnaAuthorization: KlarnaAuthorizing {
    var autoResult: KlarnaAuthorizationResult?

    private(set) var receivedClientToken: String?
    private(set) var receivedExpectations: [ExpectationModel] = []
    private(set) var authorizeCallCount = 0
    private(set) var cancelCallCount = 0
    private var completion: ((KlarnaAuthorizationResult) -> Void)?

    init(autoResult: KlarnaAuthorizationResult? = nil) {
        self.autoResult = autoResult
    }

    func authorize(clientToken: String,
                   expectations: [ExpectationModel],
                   completion: @escaping (KlarnaAuthorizationResult) -> Void) {
        authorizeCallCount += 1
        receivedClientToken = clientToken
        receivedExpectations = expectations
        self.completion = completion
        if let autoResult {
            completion(autoResult)
        }
    }

    func complete(_ result: KlarnaAuthorizationResult) {
        completion?(result)
    }

    func cancel() {
        cancelCallCount += 1
    }
}
