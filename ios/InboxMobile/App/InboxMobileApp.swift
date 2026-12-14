import SwiftUI

@main
struct InboxMobileApp: App {
    @StateObject private var store = MobileStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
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
                // 앱으로 돌아올 때 목록을 새로 받는다
                if phase == .active, store.user != nil {
                    Task { await store.loadRooms() }
                }
            }
        }
    }
}
