import Foundation

/// JSON fixtures for Session API responses, shaped after the stage `prepare-payment`
/// response and the ESY-9014 Klarna sequence. Hrefs use the `mock` scheme so
/// `MockURLProtocol` serves them. No real tokens.
enum KlarnaSessionFixtures {
    /// Unique per test (set by PaymentSessionTestCase), so late requests from an earlier
    /// test's session can't be mistaken for this test's.
    static var host = "session.invalid"
    static var baseUrl: String { "mock://\(host)/" }
    static let completeUrl = "https://example.com/complete"
    static let cancelUrl = "https://example.com/cancel"

    static func url(_ rel: String) -> URL {
        URL(string: baseUrl + rel)!
    }

    static func op(_ rel: String,
                   method: String = "POST",
                   next: Bool? = nil,
                   tasks: [[String: Any]]? = nil) -> [String: Any] {
        var operation: [String: Any] = [
            "rel": rel,
            "method": method,
            "href": baseUrl + rel,
            "contentType": "application/json"
        ]
        if let next { operation["next"] = next }
        if let tasks { operation["tasks"] = tasks }
        return operation
    }

    /// `extra`: more string entries, e.g. the payer's `BillingCity`; sorted by name for a stable order.
    static func walletSdkTask(clientToken: Any?, extra: [String: String] = [:]) -> [String: Any] {
        var expects: [[String: Any]] = []
        if let clientToken {
            expects.append(["name": "ClientToken", "type": "string", "value": clientToken])
        }
        for (name, value) in extra.sorted(by: { $0.key < $1.key }) {
            expects.append(["name": name, "type": "string", "value": value])
        }
        return [
            "rel": "wallet-sdk",
            "method": "POST",
            "href": baseUrl + "wallet-sdk",
            "contentType": "application/json",
            "expects": expects
        ]
    }

    static func redirectPayer(to url: String) -> [String: Any] {
        [
            "rel": "redirect-payer",
            "method": "GET",
            "href": url,
            "contentType": "text/html"
        ]
    }

    /// `paymentUrl`: the order's payment URL, `nil` for an order without one.
    /// `extraMethods`: more payment methods after Swish and Klarna, e.g. ApplePay.
    static func session(root: [[String: Any]] = [],
                        klarnaOps: [[String: Any]] = [],
                        extraMethods: [[String: Any]] = [],
                        problem: [String: Any]? = nil,
                        instrumentMode: String? = nil,
                        paymentUrl: String? = "swedbankexample://payment/") -> [String: Any] {
        var urls: [String: Any] = [
            "completeUrl": completeUrl,
            "cancelUrl": cancelUrl,
            "hostUrls": ["https://example.com"]
        ]
        if let paymentUrl { urls["paymentUrl"] = paymentUrl }
        var paymentSession: [String: Any] = [
            "culture": "sv-SE",
            "methods": [
                ["paymentMethod": "Swish", "instrument": "Swish", "prefills": [], "operations": []],
                ["paymentMethod": "Klarna", "instrument": "Klarna", "amount": 500, "operations": klarnaOps]
            ] + extraMethods,
            "urls": urls
        ]
        if let instrumentMode { paymentSession["instrumentModePaymentMethod"] = instrumentMode }
        var json: [String: Any] = [
            "paymentSession": paymentSession,
            "operations": root
        ]
        if let problem { json["problem"] = problem }
        return json
    }
}
