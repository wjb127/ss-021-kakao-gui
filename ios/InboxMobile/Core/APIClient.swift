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

    /// data 와 같지만 응답 헤더도 돌려준다 (첨부 파일 이름은 Content-Disposition 에 있다)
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
        let serverMessage = (try? JSONDecoder().decode(ServerError.self, from: data))?.error
        switch status {
        case 200..<300: return (data, response as? HTTPURLResponse)
        case 401: throw APIError.unauthorized
        case 403: throw APIError.forbidden(serverMessage ?? "권한이 없어요.")
        default: throw APIError.server(status, serverMessage ?? "연결을 확인해 주세요.")
        }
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
