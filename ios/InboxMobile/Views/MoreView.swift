import SwiftUI

/// 더보기 탭: 계정 · 맥 서버 주소 · 로그아웃 (설정 전체·외부 알림·웹 페이지는 다음 묶음)
struct MoreView: View {
    @EnvironmentObject var store: MobileStore
    @State private var baseURL = ""
    @State private var saved = false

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
        }
        .toolbarBackground(CraftTheme.titlebarBg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}
