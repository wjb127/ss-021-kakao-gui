import SwiftUI

/// 하단 탭: 인박스 · 보드 · 할 일 · 검색 · 더보기
struct MainTabView: View {
    @EnvironmentObject var store: MobileStore

    var body: some View {
        // 인박스 탭 배지: 관리자는 고객 방, 아니면 모든 방의 안 읽음 합 (데스크 탭 배지와 같은 수)
        let unread = RoomFilterOptions.totalUnread(store.rooms, admin: store.isAdmin)
        TabView {
            RoomListView()
                .tabItem { Label("인박스", systemImage: "tray") }
                .badge(unread)
            BoardTabView()
                .tabItem { Label("보드", systemImage: "rectangle.split.3x1") }
            TasksTabView()
                .tabItem { Label("할 일", systemImage: "checklist") }
            SearchTabView()
                .tabItem { Label("검색", systemImage: "magnifyingglass") }
            MoreView()
                .tabItem { Label("더보기", systemImage: "ellipsis.circle") }
        }
        .toolbarBackground(CraftTheme.titlebarBg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}

/// 다음 묶음에서 채울 탭의 공통 틀 (데스크 테마 바탕 + 안내 한 줄)
struct PendingTabPage: View {
    let title: String
    let note: String

    var body: some View {
        NavigationStack {
            Text(note)
                .font(.system(size: 14))
                .foregroundColor(CraftTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CraftTheme.windowBg)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .toolbarBackground(CraftTheme.titlebarBg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}
