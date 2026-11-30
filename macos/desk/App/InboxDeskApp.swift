import SwiftUI
import AppKit

@main
struct DeskApp: App {
    @StateObject private var inbox = InboxStore()
    @StateObject private var server = ServerManager()

    var body: some Scene {
        Window("카카오 인박스", id: "main") {
            MainWindowView(inbox: inbox, server: server)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1400, height: 880)
        .commands {
            CommandMenu("이동") {
                Button("인박스") { inbox.activeTab = .inbox }
                    .keyboardShortcut("1", modifiers: .command)
                Button("보드") { inbox.activeTab = .board }
                    .keyboardShortcut("2", modifiers: .command)
                Button("오늘 할 일") { inbox.activeTab = .tasks }
                    .keyboardShortcut("3", modifiers: .command)
                Divider()
                Button("통합 검색…") {
                    if inbox.logged { inbox.globalSearchOpen = true }
                }
                .keyboardShortcut("k", modifiers: .command)
            }

            CommandMenu("대화") {
                Button("대화 내 검색") {
                    if inbox.logged && inbox.activeTab == .inbox {
                        inbox.inChatSearchOpen = true
                        inbox.inChatSearchFocusNonce += 1
                    }
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("텍스트 뷰 전환") {
                    if inbox.logged && inbox.activeTab == .inbox {
                        inbox.textMode.toggle()
                    }
                }
                .keyboardShortcut("t", modifiers: .command)

                Divider()

                Button("전체 대화 복사") {
                    if inbox.logged && inbox.activeTab == .inbox {
                        inbox.copyTrigger = .all(UUID())
                    }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("최근 N일 대화 복사") {
                    if inbox.logged && inbox.activeTab == .inbox {
                        inbox.copyTrigger = .recent(UUID())
                    }
                }
                .keyboardShortcut("c", modifiers: [.command, .option])

                Divider()

                Button("새로고침") {
                    Task {
                        await inbox.refresh()
                        await inbox.read(inbox.selected)
                    }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
