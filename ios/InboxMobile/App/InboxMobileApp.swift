import SwiftUI

@main
struct InboxMobileApp: App {
    @StateObject private var store = MobileStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // Group 은 .task 를 자식마다 붙여 화면이 바뀔 때마다 restore 가 다시 돈다. ZStack 은 한 번만 돈다
            ZStack {
                if store.restoring {
                    ProgressView("맥 서버 확인 중")
                } else if store.user == nil {
                    LoginView()
                } else {
                    RoomListView()
                }
            }
            .environmentObject(store)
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
