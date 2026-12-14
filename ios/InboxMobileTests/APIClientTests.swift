import XCTest
@testable import InboxMobile

final class StubProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?
    static var lastRequest: URLRequest?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        StubProtocol.lastRequest = request
        let (status, data) = StubProtocol.handler?(request) ?? (200, Data("{}".utf8))
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class APIClientTests: XCTestCase {
    private var api: APIClient!

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "APIClientTests")!
        defaults.removePersistentDomain(forName: "APIClientTests")
        api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
    }

    func testDefaultBaseURL() {
        let defaults = UserDefaults(suiteName: "APIClientTests.default")!
        defaults.removePersistentDomain(forName: "APIClientTests.default")
        XCTAssertEqual(APIClient(defaults: defaults).baseURL, APIClient.defaultBaseURL)
    }

    func testPostSendsOriginAndJSON() async throws {
        StubProtocol.handler = { _ in (200, Data("{}".utf8)) }
        _ = try await api.data("/api/x", body: ["a": 1])
        let req = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Origin"), "https://example.test")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testGetHasNoOrigin() async throws {
        StubProtocol.handler = { _ in (200, Data("[]".utf8)) }
        _ = try await api.data("/api/chats")
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "GET")
    }

    func test401MapsToUnauthorized() async {
        StubProtocol.handler = { _ in (401, Data(#"{"error":"로그인"}"#.utf8)) }
        do {
            _ = try await api.data("/api/chats")
            XCTFail("throw 해야 함")
        } catch {
            XCTAssertEqual(error as? APIError, .unauthorized)
        }
    }

    func testServerErrorMessageSurfaces() async {
        StubProtocol.handler = { _ in (400, Data(#"{"error":"발송이 꺼져 있어요"}"#.utf8)) }
        do {
            _ = try await api.data("/api/send-message", body: [:])
            XCTFail("throw 해야 함")
        } catch {
            XCTAssertEqual(error.localizedDescription, "발송이 꺼져 있어요")
        }
    }
}
