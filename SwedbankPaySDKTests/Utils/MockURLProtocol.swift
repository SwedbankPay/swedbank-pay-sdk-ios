import Foundation
import XCTest

class MockURLProtocol: URLProtocol {
    static let scheme = "mock"
    
    static var urlSessionConfiguration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [MockURLProtocol.self]
        return configuration
    }
    
    private struct Stub {
        let handler: (URLRequest) -> MockURLResult
        var used = false
    }
    
    private static var stubs: [String: Stub] = [:]

    struct RecordedRequest {
        let method: String
        let url: String
        /// JSON body as a dictionary, or nil when the request had no (JSON object) body
        let body: [String: Any]?
    }

    /// Every request that reached the protocol, in order. Accessed on the main queue.
    private(set) static var recordedRequests: [RecordedRequest] = []

    static func assertNoUnusedStubs() {
        for (url, stub) in stubs {
            XCTAssert(stub.used, "Unused stub \(url)")
        }
    }
    
    static func reset() {
        stubs.removeAll()
        recordedRequests.removeAll()
    }
    
    static func stub(url: URL, handler: @escaping (URLRequest) -> MockURLResult) {
        XCTAssert(url.scheme == scheme, "\(url) has wrong scheme (expected \(scheme))")
        stubs[url.absoluteString] = Stub(handler: handler)
    }
    
    static func stubError(url: URL, error: Error = StubbedURLError()) {
        stub(url: url) { _ in MockURLResult(error: error) }
    }
    
    static func stubJson(url: URL, json: Any, contentType: String = "application/json", statusCode: Int = 200) {
        stub(url: url, handler: { _ -> MockURLResult in
            let data = try! JSONSerialization.data(withJSONObject: json)
            let headers = ["Content-Type": contentType]
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
            return MockURLResult(response: response, data: data)
        })
    }
        
    override class func canInit(with request: URLRequest) -> Bool {
        return request.url?.scheme == scheme
    }
    
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }
        
    override func startLoading() {
        let request = self.request
        DispatchQueue.main.async {
            MockURLProtocol.recordedRequests.append(RecordedRequest(
                method: request.httpMethod ?? "GET",
                url: request.url?.absoluteString ?? "",
                body: MockURLProtocol.jsonBody(of: request)
            ))
            let result = self.getResult() ?? .missingStub
            self.reportResult(result)
        }
    }
    override func stopLoading() {}

    /// URLSession moves `httpBody` into `httpBodyStream` before it reaches a URLProtocol, so read either.
    private static func jsonBody(of request: URLRequest) -> [String: Any]? {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var collected = Data()
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                collected.append(buffer, count: read)
            }
            data = collected.isEmpty ? nil : collected
        }
        guard let data = data else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    
    private func getResult() -> MockURLResult? {
        let request = self.request
        guard
            let url = request.url?.absoluteString,
            var stub = MockURLProtocol.stubs[url]
            else {
                print("No stub for \(request.url?.absoluteString ?? "")")
                return nil
        }
        if !stub.used {
            stub.used = true
            MockURLProtocol.stubs[url] = stub
        }
        return stub.handler(request)
    }
    
    private func reportResult(_ result: MockURLResult) {
        if let client = self.client {
            if let response = result.response {
                client.urlProtocol(self, didReceive: response.0, cacheStoragePolicy: response.1)
            }
            if let data = result.data {
                client.urlProtocol(self, didLoad: data)
            }
            if let error = result.error {
                client.urlProtocol(self, didFailWithError: error)
            }
            client.urlProtocolDidFinishLoading(self)
        }
    }
}
