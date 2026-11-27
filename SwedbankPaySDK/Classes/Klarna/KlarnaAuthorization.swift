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

/// Outcome of the native Klarna step (the `wallet-sdk` task under `accomplish-authentication`).
enum KlarnaAuthorizationResult: Equatable {
    /// Payer approved, an authorization token was present and any required finalization is done.
    case approved
    /// Payer explicitly cancelled.
    case cancelled
    /// Not approved, missing token, invalid input or provider error.
    case failed(errorCode: String)
}

/// Runs the native Klarna view for a payment session.
///
/// The session hands over the validated `ClientToken` and the task's raw expectations, and gets
/// exactly one result back. The authorization token never leaves the implementation
/// (it is not sent to the Session API and must not be logged).
protocol KlarnaAuthorizing: AnyObject {
    func authorize(clientToken: String,
                   expectations: [ExpectationModel],
                   completion: @escaping (KlarnaAuthorizationResult) -> Void)

    /// Tears down any presented Klarna UI. Results delivered after this are ignored by the session.
    func cancel()
}

/// Placeholder until the Klarna Mobile SDK view is integrated: fails explicitly.
final class UnsupportedKlarnaAuthorization: KlarnaAuthorizing {
    func authorize(clientToken: String,
                   expectations: [ExpectationModel],
                   completion: @escaping (KlarnaAuthorizationResult) -> Void) {
        completion(.failed(errorCode: "KlarnaNotSupported"))
    }

    func cancel() {}
}
