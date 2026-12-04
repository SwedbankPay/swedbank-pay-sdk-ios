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

/// Runs the Klarna step of a native payment session: shows Klarna's view for a `ClientToken` and reports
/// the outcome.
///
/// Implemented by the optional `SwedbankPaySDKKlarna` add-on. Set an instance on
/// `SwedbankPaySDK.SwedbankPayPaymentSession.klarna` before fetching the session; without it, Klarna is not
/// offered as an available instrument.
///
/// - Use one instance per session; the session runs at most one call at a time.
/// - `authorize(_:show:completion:)` is called on the main queue. Pass Klarna's view controller to `show`
///   (the session asks its delegate to present it with `showKlarnaViewController(viewController:)` and to
///   dismiss it when the step ends). Call `completion` exactly once per call, on the main queue, and release
///   the view controller after completing. Results after `cancel()`, or a second result for the same call,
///   are ignored.
/// - `cancel()` ends the running call: stop listening to Klarna and drop its completion.
/// - Never log the ClientToken, Klarna's authorization token or the payer's addresses.
public protocol SwedbankPaySDKKlarnaAuthorizing: AnyObject {
    func authorize(_ request: SwedbankPaySDK.KlarnaAuthorizationRequest,
                   show: @escaping (UIViewController) -> Void,
                   completion: @escaping (SwedbankPaySDK.KlarnaAuthorizationResult) -> Void)

    func cancel()
}

public extension SwedbankPaySDK {
    /// What the Klarna step needs to start Klarna's view. Its descriptions never include the ClientToken or
    /// the addresses.
    struct KlarnaAuthorizationRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        /// Klarna Payments client token from the session's `wallet-sdk` task. A credential: never log it.
        public let clientToken: String
        /// Where Klarna returns to after an external app or browser hand-over: the order's `paymentUrl`.
        /// `nil` when the order has none.
        public let returnURL: URL?
        /// The payer's billing address from the payment order, for Klarna to prefill. `nil` when the order has none.
        public let billingAddress: KlarnaAddress?
        /// The payer's shipping address from the payment order, for Klarna to prefill. `nil` when the order has none.
        public let shippingAddress: KlarnaAddress?

        init(clientToken: String, returnURL: URL?,
             billingAddress: KlarnaAddress? = nil, shippingAddress: KlarnaAddress? = nil) {
            self.clientToken = clientToken
            self.returnURL = returnURL
            self.billingAddress = billingAddress
            self.shippingAddress = shippingAddress
        }

        public var description: String {
            "KlarnaAuthorizationRequest(clientToken: <redacted>, returnURL: \(returnURL.map(\.absoluteString) ?? "nil"), "
            + "billingAddress: \(billingAddress == nil ? "nil" : "<redacted>"), "
            + "shippingAddress: \(shippingAddress == nil ? "nil" : "<redacted>"))"
        }

        public var debugDescription: String { description }

        public var customMirror: Mirror {
            Mirror(self, children: ["clientToken": "<redacted>", "returnURL": returnURL as Any,
                                    "billingAddress": billingAddress == nil ? "nil" : "<redacted>",
                                    "shippingAddress": shippingAddress == nil ? "nil" : "<redacted>"])
        }
    }

    /// A payer address from the payment order (the `wallet-sdk` task's `Billing*` or `Shipping*` entries).
    /// Only the fields set on the order are non-nil. Personal data: never log it; its descriptions never
    /// include the values.
    struct KlarnaAddress: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let givenName: String?
        public let familyName: String?
        public let email: String?
        /// Phone number as set on the order (`Msisdn`), e.g. `+46765260000`.
        public let phone: String?
        public let streetAddress: String?
        public let postalCode: String?
        public let city: String?
        /// ISO 3166-1 alpha-2 country code, e.g. `SE`.
        public let country: String?

        init(givenName: String? = nil, familyName: String? = nil, email: String? = nil, phone: String? = nil,
             streetAddress: String? = nil, postalCode: String? = nil, city: String? = nil, country: String? = nil) {
            self.givenName = givenName
            self.familyName = familyName
            self.email = email
            self.phone = phone
            self.streetAddress = streetAddress
            self.postalCode = postalCode
            self.city = city
            self.country = country
        }

        /// Reads `<prefix>FirstName`, `<prefix>LastName`, … from a task's entries; empty values count as unset.
        /// `nil` when none is set.
        init?(expects: [ExpectationModel], prefix: String) {
            func value(_ field: String) -> String? {
                guard let value = expects.value(for: prefix + field), !value.isEmpty else {
                    return nil
                }
                return value
            }
            self.init(givenName: value("FirstName"), familyName: value("LastName"), email: value("Email"),
                      phone: value("Msisdn"), streetAddress: value("StreetAddress"), postalCode: value("ZipCode"),
                      city: value("City"), country: value("CountryCode"))
            if self == KlarnaAddress() {
                return nil
            }
        }

        public var description: String { "KlarnaAddress(<redacted>)" }

        public var debugDescription: String { description }

        public var customMirror: Mirror { Mirror(self, children: ["fields": "<redacted>"]) }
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
