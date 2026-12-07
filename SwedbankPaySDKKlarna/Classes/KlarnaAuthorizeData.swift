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

/// The `jsonData` for Klarna's `authorize`: the payer's addresses from the payment order, so Klarna can prefill
/// them. Only the fields set on the order are included; `nil` when the order has no addresses. Personal data:
/// never log it.
func klarnaAuthorizeJSONData(billingAddress: SwedbankPaySDK.KlarnaAddress?,
                             shippingAddress: SwedbankPaySDK.KlarnaAddress?) -> String? {
    var object: [String: [String: String]] = [:]
    if let billingAddress {
        object["billing_address"] = klarnaAddressFields(billingAddress)
    }
    if let shippingAddress {
        object["shipping_address"] = klarnaAddressFields(shippingAddress)
    }
    guard !object.isEmpty,
          let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
        return nil
    }
    return String(data: data, encoding: .utf8)
}

/// Which address fields go to Klarna's `authorize`, by Klarna key, for a debug log — never the values,
/// e.g. `billing_address: city, country; shipping_address: none`.
func klarnaAuthorizeDataSummary(billingAddress: SwedbankPaySDK.KlarnaAddress?,
                                shippingAddress: SwedbankPaySDK.KlarnaAddress?) -> String {
    func keys(_ address: SwedbankPaySDK.KlarnaAddress?) -> String {
        guard let address else {
            return "none"
        }
        return klarnaAddressFields(address).keys.sorted().joined(separator: ", ")
    }
    return "billing_address: \(keys(billingAddress)); shipping_address: \(keys(shippingAddress))"
}

/// Klarna Payments' address keys for the fields that are set.
private func klarnaAddressFields(_ address: SwedbankPaySDK.KlarnaAddress) -> [String: String] {
    let fields: [String: String?] = [
        "given_name": address.givenName,
        "family_name": address.familyName,
        "email": address.email,
        "phone": address.phone,
        "street_address": address.streetAddress,
        "postal_code": address.postalCode,
        "city": address.city,
        "country": address.country
    ]
    return fields.compactMapValues { $0 }
}
