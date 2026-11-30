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

/// Runs the Klarna step of a native payment session: shows Klarna's view for a `ClientToken` and reports
/// the outcome.
///
/// Implemented by the optional `SwedbankPaySDKKlarna` add-on. Set an instance on
/// `SwedbankPaySDK.SwedbankPayPaymentSession.klarna` before fetching the session; without it, Klarna is not
/// offered as an available instrument.
///
/// - `authorize(_:completion:)` is called on the main queue. Call `completion` exactly once per call, on the
///   main queue. Results after `cancel()`, or a second result for the same call, are ignored.
/// - `cancel()` tears down any Klarna UI shown for the current call.
/// - Never log the ClientToken or Klarna's authorization token.
public protocol SwedbankPaySDKKlarnaAuthorizing: AnyObject {
    func authorize(_ request: SwedbankPaySDK.KlarnaAuthorizationRequest,
                   completion: @escaping (SwedbankPaySDK.KlarnaAuthorizationResult) -> Void)

    func cancel()
}

public extension SwedbankPaySDK {
    /// What the Klarna step needs to start Klarna's view.
    struct KlarnaAuthorizationRequest {
        /// Klarna Payments client token from the session's `wallet-sdk` task. A credential: never log it.
        public let clientToken: String
        /// Where Klarna returns to after an external app or browser hand-over: the order's `paymentUrl`.
        /// `nil` when the order has none.
        public let returnURL: URL?

        init(clientToken: String, returnURL: URL?) {
            self.clientToken = clientToken
            self.returnURL = returnURL
        }
    }

    /// Outcome of the Klarna step.
    enum KlarnaAuthorizationResult: Equatable {
        /// The payer approved, Klarna returned an authorization token and any required finalization is done.
        case approved
        /// The payer cancelled or Klarna did not approve.
        case cancelled
        /// Klarna or its setup failed. `errorCode` is a short code sent to Swedbank Pay — never a provider
        /// message or a token.
        case failed(errorCode: String)
    }
}
