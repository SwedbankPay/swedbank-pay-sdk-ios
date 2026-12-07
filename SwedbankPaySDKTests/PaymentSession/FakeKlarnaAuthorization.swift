import Foundation
import UIKit
@testable import SwedbankPaySDK

/// Test double for the native Klarna step. Either completes immediately with `autoResult`,
/// or stores each completion so the test can call `complete(_:)` (possibly several times)
/// or `complete(attempt:with:)` for an earlier attempt's completion. Shows `viewControllerToShow`
/// (when set) through `show` before completing, like the add-on's Klarna view.
final class FakeKlarnaAuthorization: SwedbankPaySDKKlarnaAuthorizing {
    typealias Result = SwedbankPaySDK.KlarnaAuthorizationResult

    var autoResult: Result?
    var viewControllerToShow: UIViewController? = UIViewController()

    private(set) var receivedRequests: [SwedbankPaySDK.KlarnaAuthorizationRequest] = []
    private(set) var authorizeCallCount = 0
    private(set) var cancelCallCount = 0
    private var completions: [(Result) -> Void] = []
    private var shows: [(UIViewController) -> Void] = []

    /// ClientToken of the latest request.
    var receivedClientToken: String? { receivedRequests.last?.clientToken }

    init(autoResult: Result? = nil) {
        self.autoResult = autoResult
    }

    func authorize(_ request: SwedbankPaySDK.KlarnaAuthorizationRequest,
                   show: @escaping (UIViewController) -> Void,
                   completion: @escaping (Result) -> Void) {
        authorizeCallCount += 1
        receivedRequests.append(request)
        completions.append(completion)
        shows.append(show)
        if let viewControllerToShow {
            show(viewControllerToShow)
        }
        if let autoResult {
            completion(autoResult)
        }
    }

    /// Delivers `result` through the latest attempt's completion.
    func complete(_ result: Result) {
        completions.last?(result)
    }

    /// Delivers `result` through the completion of the `index`th `authorize` call (0-based).
    func complete(attempt index: Int, with result: Result) {
        completions[index](result)
    }

    /// Asks to show `viewController` through the latest attempt's `show`, e.g. late, after
    /// `viewControllerToShow = nil` kept `authorize` from showing it.
    func show(_ viewController: UIViewController = UIViewController()) {
        shows.last?(viewController)
    }

    func cancel() {
        cancelCallCount += 1
    }
}
