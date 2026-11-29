import Foundation

@MainActor
final class ServerManager: ObservableObject {
    enum State: Equatable {
        case checking
        case connected
        case recovering(Int)
        case failed(String)
    }

    @Published private(set) var state: State = .checking

    private let baseURL = URL(string: "http://localhost:3032/api/auth/me")!
    private let launchAgentLabel = "com.kakao-gui"
    private let maxRetry = 30
    private var monitorTask: Task<Void, Never>?

    var isConnected: Bool {
        state == .connected
    }

    var statusText: String {
        switch state {
        case .checking: return "서버 확인 중"
        case .connected: return "로컬 서버 연결됨"
        case .recovering(let n): return "서버 시작 중 (\(n)s)"
        case .failed: return "서버 연결 끊김"
        }
    }

    func ensureServer(onReady: (() -> Void)? = nil) {
        monitorTask?.cancel()
        state = .checking
        monitorTask = Task { [weak self] in
            guard let self else { return }
            var attemptedRestart = false
            for attempt in 0...self.maxRetry {
                if Task.isCancelled { return }
                if await self.checkHealth() {
                    self.state = .connected
                    onReady?()
                    return
                }
                if !attemptedRestart {
                    attemptedRestart = true
                    self.restartLaunchAgent()
                }
                if attempt < self.maxRetry {
                    self.state = .recovering(attempt + 1)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            self.state = .failed("로컬 서버(localhost:3032)가 30초 안에 시작되지 않았습니다.")
        }
    }

    func pingOnce() async -> Bool {
        let healthy = await checkHealth()
        if healthy {
            state = .connected
        } else if case .connected = state {
            state = .failed("로컬 서버 연결이 끊어졌습니다.")
        }
        return healthy
    }

    private func checkHealth() async -> Bool {
        var req = URLRequest(url: baseURL)
        req.timeoutInterval = 2.5
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<500).contains(code)
        } catch {
            return false
        }
    }

    private func restartLaunchAgent() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k", "gui/\(getuid())/\(launchAgentLabel)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
