import SwiftUI

/// 하단 탭: 인박스 · 보드 · 할 일 · 검색 · 더보기
struct MainTabView: View {
    @EnvironmentObject var store: MobileStore

    var body: some View {
        // 인박스 탭 배지: 관리자는 고객 방, 아니면 모든 방의 안 읽음 합 (데스크 탭 배지와 같은 수)
        // 목록이 바뀔 때 store 가 한 번 계산해 둔 값
        let unread = store.roomSummary.totalUnread
        TabView(selection: $store.selectedTab) {
            RoomListView()
                .tabItem { Label("인박스", systemImage: "tray") }
                .badge(unread)
                .tag(MainTab.inbox)
            BoardTabView()
                .tabItem { Label("보드", systemImage: "rectangle.split.3x1") }
                .tag(MainTab.board)
            TasksTabView()
                .tabItem { Label("할 일", systemImage: "checklist") }
                .tag(MainTab.tasks)
            SearchTabView()
                .tabItem { Label("검색", systemImage: "magnifyingglass") }
                .tag(MainTab.search)
            MoreView()
                .tabItem { Label("더보기", systemImage: "ellipsis.circle") }
                .tag(MainTab.more)
        }
        .toolbarBackground(CraftTheme.titlebarBg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .task {
            // 어느 탭에 있든 방 목록(안 읽음 배지·보드)을 먼저 한 번 받고 이후 15초마다 새로 받는다 (데스크와 같은 간격)
            while !Task.isCancelled {
                await store.loadRooms()
                await store.loadSendQueue()
                try? await Task.sleep(for: .seconds(15))
                if Task.isCancelled { break }
            }
        }
    }
}
