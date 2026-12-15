import SwiftUI

@main
struct InboxMobileApp: App {
    @StateObject private var store = MobileStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        // 시뮬레이터 화면 확인 전용: 서버에서 만든 임시 세션을 환경변수로 받아 쿠키로 넣는다 (Release 빌드엔 없음)
        if let token = ProcessInfo.processInfo.environment["INBOX_DEBUG_SESSION"], !token.isEmpty,
           let host = URL(string: APIClient().baseURL)?.host,
           let cookie = HTTPCookie(properties: [
               .name: "kakao_team_session", .value: token, .domain: host, .path: "/", .secure: "TRUE",
           ]) {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            // Group 은 .task 를 자식마다 붙여 화면이 바뀔 때마다 restore 가 다시 돈다. ZStack 은 한 번만 돈다
            ZStack {
                if store.restoring {
                    VStack(spacing: 14) {
                        DeskMarkImage(size: 44, cornerRadius: 10)
                        ProgressView("맥 서버 확인 중")
                            .foregroundColor(CraftTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(CraftTheme.windowBg)
                } else if store.user == nil {
                    LoginView()
                } else {
                    // 하단 토스트 (복사·다운로드 진행/완료/실패)
                    MainTabView().deskToastHost()
                }
            }
            .environmentObject(store)
            // 데스크처럼 밝은 테마 고정, 강조색은 진한 초록
            .preferredColorScheme(.light)
            .tint(CraftTheme.accent)
            .task { await store.restore() }
            .onChange(of: scenePhase) { _, phase in
                // 앱으로 돌아올 때 목록을 새로 받는다. 연결 실패로 로그인 화면에 있으면 다시 연결해 본다
                guard phase == .active else { return }
                if store.user != nil {
                    Task { await store.loadRooms() }
                } else if !store.issue.isEmpty {
                    Task { await store.restore() }
                }
            }
        }
    }
}
