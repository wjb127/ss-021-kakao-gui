import SwiftUI

/// 더보기 탭 (데스크 상단 … 메뉴): 계정 · 설정(관리자) · 외부 알림 묶음(관리자) · 웹 페이지(요청 목록 · 내 계정 · 팀 관리) ·
/// 맥 서버 주소 · 로그아웃
struct MoreView: View {
    @EnvironmentObject var store: MobileStore
    @State private var baseURL = ""
    @State private var saved = false
    @State private var settingsOpen = false
    @State private var webPage: WorkspaceWebPage?
    @State private var queueOpen = false

    var body: some View {
        NavigationStack {
            Form {
                if let user = store.user {
                    Section("내 계정") {
                        HStack(spacing: 10) {
                            DeskMarkImage(size: 34, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.displayName ?? user.username ?? "팀 계정")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(CraftTheme.textPrimary)
                                Text(store.isAdmin ? "관리자" : "팀원")
                                    .font(.system(size: 12))
                                    .foregroundColor(CraftTheme.textSecondary)
                            }
                        }
                    }
                }
                // 관리자 전용 (데스크 … 메뉴의 설정·팀 관리, 채널 메뉴의 외부)
                if store.isAdmin {
                    Section("관리") {
                        menuRow("설정…", symbol: "gearshape") { settingsOpen = true }
                        menuRow(store.pendingSendQueueCount > 0 ? "보낼 문구 승인 (대기 \(store.pendingSendQueueCount))" : "보낼 문구 승인",
                                symbol: "paperplane") { queueOpen = true }
                        menuRow("외부 알림 묶음 (크몽·숨고)", symbol: "bell.badge") {
                            store.inboxChannelRequest = .external
                            store.selectedTab = .inbox
                        }
                        menuRow(WorkspaceWebPage.admin.title, symbol: "person.3") { webPage = .admin }
                    }
                }
                Section("웹 페이지") {
                    ForEach(WorkspaceWebPage.allCases.filter { !$0.adminOnly }) { page in
                        menuRow(page.title, symbol: page == .requests ? "tray.full" : "person.crop.circle") { webPage = page }
                    }
                }
                ServerAddressSection(baseURL: $baseURL)
                Section {
                    Button(saved ? "저장했어요" : "주소 저장") {
                        store.api.baseURL = baseURL
                        saved = true
                    }
                    .disabled(baseURL == store.api.baseURL)
                }
                Section {
                    Button("로그아웃", role: .destructive) {
                        Task { await store.logout() }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CraftTheme.windowBg)
            .navigationTitle("더보기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .onAppear { baseURL = store.api.baseURL }
            .onChange(of: baseURL) { _, _ in saved = false }
            .sheet(isPresented: Binding(get: { settingsOpen && store.isAdmin }, set: { settingsOpen = $0 })) {
                DeskSettingsView().environmentObject(store)
            }
            .sheet(isPresented: Binding(get: { queueOpen && store.isAdmin }, set: { queueOpen = $0 })) {
                SendQueueSheet().environmentObject(store)
            }
            .sheet(item: $webPage) { page in
                WorkspacePageSheet(page: page).environmentObject(store)
            }
        }
        .toolbarBackground(CraftTheme.titlebarBg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }

    private func menuRow(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol)
                    .foregroundColor(CraftTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(CraftTheme.textMuted)
            }
            .contentShape(Rectangle())
        }
    }
}
