//
// Copyright 2026 Swedbank AB
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import UIKit
import SwedbankPaySDK

public extension SwedbankPaySDK {
    /// Runs the Klarna step of a native payment session with Klarna's payment view.
    ///
    /// Set an instance on the session before fetching the payment session to offer Klarna:
    /// ```
    /// session.klarna = SwedbankPaySDK.KlarnaAuthorization()
    /// ```
    /// Use one instance per session. Your app also needs to:
    /// - implement the session delegate's `showKlarnaViewController(viewController:)` (present it modally,
    ///   full screen) and `dismissKlarnaViewController()`; the default implementations do nothing, so without
    ///   them the payer never sees Klarna;
    /// - list `klarna` and `klarnaconsent` under `LSApplicationQueriesSchemes` in its Info.plist, so Klarna can
    ///   open its own app;
    /// - pass the payment order's `paymentUrl` to `SwedbankPaySDK.open(url:)`: Klarna returns to the app on it.
    ///
    /// Showing Klarna's view sets Klarna Mobile SDK's process-wide logging level to `.error` (Klarna's default),
    /// which also applies to any Klarna views your app shows itself.
    ///
    /// Main-actor isolated: the session calls it on the main queue (see `SwedbankPaySDKKlarnaAuthorizing`).
    /// It can be created anywhere.
    @MainActor
    final class KlarnaAuthorization: @preconcurrency SwedbankPaySDKKlarnaAuthorizing {
        private var current: KlarnaPaymentViewController?
        private var completion: ((SwedbankPaySDK.KlarnaAuthorizationResult) -> Void)?

        nonisolated public init() {}

        public func authorize(_ request: SwedbankPaySDK.KlarnaAuthorizationRequest,
                              show: @escaping (UIViewController) -> Void,
                              completion: @escaping (SwedbankPaySDK.KlarnaAuthorizationResult) -> Void) {
            cancel()

            let content = KlarnaPaymentViewController(request: request) { [weak self] event in
                self?.finish(with: klarnaResult(for: event))
            }
            current = content
            self.completion = completion

            let navigationController = UINavigationController(rootViewController: content)
            navigationController.modalPresentationStyle = .fullScreen
            if #available(iOS 13.0, *) {
                navigationController.isModalInPresentation = true // Cancel is the only way out
            }
            show(navigationController)
        }

        public func cancel() {
            current?.stopListening()
            current = nil
            completion = nil
        }

        private func finish(with result: SwedbankPaySDK.KlarnaAuthorizationResult) {
            guard let completion else {
                return
            }
            current = nil
            self.completion = nil
            completion(result)
        }
    }
}
