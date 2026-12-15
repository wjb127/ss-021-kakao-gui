import XCTest
@testable import InboxMobile

final class StubProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?
    /// 값을 돌려주면 HTTP 응답 대신 그 네트워크 오류로 실패시킨다
    static var failure: ((URLRequest) -> URLError?)?
    /// 응답 헤더 (첨부 Content-Disposition 등)
    static var headers: ((URLRequest) -> [String: String]?)?
    static var requests: [URLRequest] = []
    static var lastRequest: URLRequest? { requests.last }

    static func reset() {
        handler = nil
        failure = nil
        headers = nil
        requests = []
    }

    /// URLProtocol 에서는 httpBody 가 비고 httpBodyStream 으로 온다
    static func bodyData(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            out.append(buffer, count: n)
        }
        return out
    }

    static func bodyJSON(_ request: URLRequest) -> [String: Any]? {
        guard let data = bodyData(request) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        StubProtocol.requests.append(request)
        if let error = StubProtocol.failure?(request) {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let (status, data) = StubProtocol.handler?(request) ?? (200, Data("{}".utf8))
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: StubProtocol.headers?(request))!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class APIClientTests: XCTestCase {
    private var api: APIClient!

    override func setUp() {
        StubProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let defaults = UserDefaults(suiteName: "APIClientTests")!
        defaults.removePersistentDomain(forName: "APIClientTests")
        api = APIClient(session: URLSession(configuration: config), defaults: defaults)
        api.baseURL = "https://example.test"
    }

    override func tearDown() {
        StubProtocol.reset()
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
        XCTAssertEqual(StubProtocol.bodyJSON(req)?["a"] as? Int, 1)
    }

    func testGetHasNoOrigin() async throws {
        StubProtocol.handler = { _ in (200, Data("[]".utf8)) }
        _ = try await api.data("/api/chats")
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "GET")
        XCTAssertNil(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Origin"))
    }

    func test2xxIsSuccess() async throws {
        StubProtocol.handler = { _ in (201, Data("{}".utf8)) }
        _ = try await api.data("/api/x", body: [:])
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

    func test403KeepsServerMessage() async {
        StubProtocol.handler = { _ in (403, Data(#"{"error":"발송이 꺼져 있어요"}"#.utf8)) }
        do {
            _ = try await api.data("/api/send-message", body: [:])
            XCTFail("throw 해야 함")
        } catch {
            XCTAssertEqual(error as? APIError, .forbidden("발송이 꺼져 있어요"))
            XCTAssertEqual(error.localizedDescription, "발송이 꺼져 있어요")
        }
    }

    func test403WithoutBodyUsesDefaultMessage() async {
        StubProtocol.handler = { _ in (403, Data("x".utf8)) }
        do {
            _ = try await api.data("/api/chats")
            XCTFail("throw 해야 함")
        } catch {
            XCTAssertEqual(error.localizedDescription, "권한이 없어요.")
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

    func testDecodeFailureBecomesServerError() async {
        StubProtocol.handler = { _ in (200, Data(#"{"nope":1}"#.utf8)) }
        do {
            _ = try await api.get(MessagePage.self, "/api/messages")
            XCTFail("throw 해야 함")
        } catch {
            XCTAssertEqual(error as? APIError, .server(0, "응답 형식이 달라요"))
        }
        do {
            _ = try await api.post(MessagePage.self, "/api/messages", body: [:])
            XCTFail("throw 해야 함")
        } catch {
            XCTAssertEqual(error as? APIError, .server(0, "응답 형식이 달라요"))
        }
    }
}
