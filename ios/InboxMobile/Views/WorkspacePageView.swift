import SwiftUI
import WebKit

/// 웹 페이지 시트 (데스크 WorkspacePage: 요청 목록 · 내 계정 · 팀 관리).
/// 앱의 로그인 쿠키를 기록이 남지 않는 웹 저장소에 넣고 앱의 맥 서버 주소로 띄운다
struct WorkspacePageSheet: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    let page: WorkspaceWebPage

    var body: some View {
        NavigationStack {
            WorkspaceWebView(page: page, baseURL: store.api.baseURL, cookies: Self.sessionCookies(baseURL: store.api.baseURL)) { chatId in
                dismiss()
                // 웹에서 대화방 링크를 누르면 앱 인박스의 그 방을 연다
                if let chatId {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        await store.openRoom(chatId)
                    }
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .background(CraftTheme.windowBg)
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
        }
        // 로그아웃·세션 만료면 닫는다
        .onChange(of: store.user == nil) { _, loggedOut in if loggedOut { dismiss() } }
    }

    /// 이 서버의 로그인 세션 쿠키만 넘긴다
    static func sessionCookies(baseURL: String, storage: HTTPCookieStorage = .shared) -> [HTTPCookie] {
        guard let url = URL(string: baseURL + "/") else { return [] }
        return (storage.cookies(for: url) ?? []).filter { $0.name == "kakao_team_session" }
    }
}

struct WorkspaceWebView: UIViewRepresentable {
    let page: WorkspaceWebPage
    let baseURL: String
    let cookies: [HTTPCookie]
    let openRoom: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(baseURL: baseURL, openRoom: openRoom) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.backgroundColor = .clear
        view.isOpaque = false
        let store = config.websiteDataStore.httpCookieStore
        let url = page.url(baseURL: baseURL)
        // 쿠키를 다 넣은 뒤에 불러온다 (먼저 부르면 로그인 화면이 뜬다)
        Task { @MainActor in
            for cookie in cookies { await store.setCookie(cookie) }
            if let url { view.load(URLRequest(url: url)) }
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let baseURL: String
        let openRoom: (String?) -> Void

        init(baseURL: String, openRoom: @escaping (String?) -> Void) {
            self.baseURL = baseURL
            self.openRoom = openRoom
        }

        // 같은 서버 안에서만 이동한다. 인박스 첫 화면(/?chat=)으로 가면 앱의 그 방을 연다 (데스크와 같음)
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            switch WebNavigation.decide(action.request.url, baseURL: baseURL) {
            case .allow:
                decisionHandler(.allow)
            case .cancel:
                decisionHandler(.cancel)
            case .openRoom(let chatId):
                decisionHandler(.cancel)
                openRoom(chatId)
            }
        }
    }
}
