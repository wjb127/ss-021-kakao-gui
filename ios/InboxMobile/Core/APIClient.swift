import Foundation

enum APIError: LocalizedError, Equatable {
    case badPath
    case unauthorized
    case forbidden(String)
    case server(Int, String)

    var errorDescription: String? {
        switch self {
        case .badPath: return "잘못된 요청 경로"
        case .unauthorized: return "다시 로그인해 주세요."
        case .forbidden(let message): return message
        case .server(_, let message): return message
        }
    }
}

/// 맥 서버(Tailscale) 호출. 로그인 쿠키는 URLSession 이 HTTPCookieStorage 에 알아서 보관한다
final class APIClient {
    static let defaultBaseURL = "https://seungbeen-macbookpro.tail779c73.ts.net"
    private static let baseURLKey = "mobile.baseURL"

    private let session: URLSession
    private let defaults: UserDefaults

    init(session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
    }

    var baseURL: String {
        get { defaults.string(forKey: Self.baseURLKey) ?? Self.defaultBaseURL }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed, forKey: Self.baseURLKey)
        }
    }

    /// body 가 있으면 POST(또는 method). 서버가 POST 출처를 Origin 으로 확인하므로 꼭 붙인다
    func data(
        _ path: String,
        body: [String: Any]? = nil,
        method: String = "POST",
        timeout: TimeInterval = 15
    ) async throws -> Data {
        try await response(path, body: body, method: method, timeout: timeout).data
    }

    /// GET 을 메모리 대신 임시 파일로 받는다 (동영상·큰 파일). 파일 이름은 응답 헤더 Content-Disposition 에 있다.
    /// 돌려준 임시 파일은 부른 쪽이 옮기거나 지운다
    func download(_ path: String, timeout: TimeInterval = 15) async throws -> (file: URL, http: HTTPURLResponse?) {
        guard let url = URL(string: baseURL + path) else { throw APIError.badPath }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (temp, response) = try await session.download(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) {
            // 시스템 임시 파일은 언제 지워질지 몰라 바로 내 임시 위치로 옮긴다
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: temp, to: kept)
            return (kept, response as? HTTPURLResponse)
        }
        // 오류 응답은 작은 JSON 이라 읽어서 data() 와 같은 오류로 바꾼다
        let data = (try? Data(contentsOf: temp)) ?? Data()
        try? FileManager.default.removeItem(at: temp)
        throw Self.error(status: status, data: data)
    }

    private static func error(status: Int, data: Data) -> APIError {
        let serverMessage = (try? JSONDecoder().decode(ServerError.self, from: data))?.error
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden(serverMessage ?? "권한이 없어요.")
        default: return .server(status, serverMessage ?? "연결을 확인해 주세요.")
        }
    }

    /// data 와 같지만 응답 헤더도 돌려준다
    func response(
        _ path: String,
        body: [String: Any]? = nil,
        method: String = "POST",
        timeout: TimeInterval = 15
    ) async throws -> (data: Data, http: HTTPURLResponse?) {
        guard let url = URL(string: baseURL + path) else { throw APIError.badPath }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let body {
            req.httpMethod = method
            req.setValue(baseURL, forHTTPHeaderField: "Origin")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.error(status: status, data: data) }
        return (data, response as? HTTPURLResponse)
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String) async throws -> T {
        try decode(type, from: await data(path))
    }

    func post<T: Decodable>(_ type: T.Type, _ path: String, body: [String: Any], timeout: TimeInterval = 15) async throws -> T {
        try decode(type, from: await data(path, body: body, timeout: timeout))
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw APIError.server(0, "응답 형식이 달라요")
        }
    }
}
