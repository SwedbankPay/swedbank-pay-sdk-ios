import XCTest
@testable import SwedbankPaySDK

/// Base class for tests that drive a real `SwedbankPayPaymentSession` against
/// `MockURLProtocol` stubs. The session uses `URLSession.shared`, so the protocol
/// is registered globally for the duration of each test.
class PaymentSessionTestCase: XCTestCase {
    let timeout: TimeInterval = 5
    var sessionURL: URL { KlarnaSessionFixtures.url("session") }

    var session: SwedbankPaySDK.SwedbankPayPaymentSession!
    var delegate: MockPaymentSessionDelegate!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        KlarnaSessionFixtures.host = "\(UUID().uuidString.lowercased()).invalid"
        URLProtocol.registerClass(MockURLProtocol.self)
        delegate = MockPaymentSessionDelegate()
        session = SwedbankPaySDK.SwedbankPayPaymentSession()
        session.delegate = delegate
    }

    override func tearDown() {
        URLProtocol.unregisterClass(MockURLProtocol.self)
        MockURLProtocol.reset()
        session = nil
        delegate = nil
        super.tearDown()
    }

    /// Requests made to this test's host so far, in order.
    func requests() -> [MockURLProtocol.RecordedRequest] {
        MockURLProtocol.recordedRequests.filter { URL(string: $0.url)?.host == KlarnaSessionFixtures.host }
    }

    /// Rels (last path component) of this test's POST requests so far, in order.
    func posts() -> [String] {
        requests()
            .filter { $0.method == "POST" }
            .compactMap { URL(string: $0.url)?.lastPathComponent }
    }

    /// The JSON body of the first POST to `rel`, or nil.
    func body(ofPost rel: String) -> [String: Any]? {
        requests()
            .first { $0.method == "POST" && URL(string: $0.url)?.lastPathComponent == rel }?
            .body
    }

    /// Stubs `rel`'s URL to answer with `json`.
    func stub(_ rel: String, _ json: [String: Any], statusCode: Int = 200) {
        MockURLProtocol.stubJson(url: KlarnaSessionFixtures.url(rel), json: json, statusCode: statusCode)
    }

    /// Stubs `rel`'s URL to answer successive requests with successive (statusCode, json)
    /// responses; the last one repeats.
    func stubSequence(_ rel: String, _ responses: [(Int, [String: Any])]) {
        let url = KlarnaSessionFixtures.url(rel)
        var index = 0
        MockURLProtocol.stub(url: url) { _ in
            let (statusCode, json) = responses[min(index, responses.count - 1)]
            index += 1
            let data = try! JSONSerialization.data(withJSONObject: json)
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            return MockURLResult(response: response, data: data)
        }
    }

    /// "GET session" / "POST <rel>" for this test's requests, in order.
    func requestLog() -> [String] {
        requests().map { "\($0.method) \(URL(string: $0.url)?.lastPathComponent ?? "")" }
    }

    /// Stubs the session GET with `json`, starts the session and waits for `paymentSessionFetched`.
    func startSession(_ json: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        stub("session", json)
        let fetched = delegate.expect("fetched")
        session.fetchPaymentSession(sessionURL: sessionURL)
        wait(for: [fetched], timeout: timeout)
    }

    /// Waits until the main queue has processed pending stub responses and the session settled.
    func settle(_ seconds: TimeInterval = 0.5) {
        let settled = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { settled.fulfill() }
        wait(for: [settled], timeout: seconds + timeout)
    }
}
