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
import SwedbankPaySDK

/// What happened in Klarna's view, reduced to what decides the Klarna step's result (no tokens).
enum KlarnaEvent: Equatable {
    /// Klarna finished authorizing (and finalizing, if it was required).
    case authorized(approved: Bool, hasToken: Bool)
    /// The payer closed the view before Klarna finished.
    case closedByPayer
    /// Klarna reported an error; `name` is Klarna's short error name.
    case failed(name: String)
}

/// The Klarna step's result for a Klarna view event (as on Android).
func klarnaResult(for event: KlarnaEvent) -> SwedbankPaySDK.KlarnaAuthorizationResult {
    switch event {
    case .authorized(approved: true, hasToken: true):
        return .approved
    case .authorized(approved: true, hasToken: false):
        // Klarna said approved but gave no authorization token: nothing Swedbank Pay can authorize
        return .failed(errorCode: "KlarnaMissingAuthToken")
    case .authorized(approved: false, _), .closedByPayer:
        return .cancelled
    case .failed(let name):
        return .failed(errorCode: "Klarna" + name)
    }
}
