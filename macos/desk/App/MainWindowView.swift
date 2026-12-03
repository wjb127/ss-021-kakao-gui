import SwiftUI

struct MainWindowView: View {
    @ObservedObject var inbox: InboxStore
    @ObservedObject var server: ServerManager

    @State private var username = UserDefaults.standard.string(forKey: "rememberedUsername") ?? ""
    @State private var rememberMe = UserDefaults.standard.string(forKey: "rememberedUsername") != nil
    @State private var password = ""

    @State private var settingsOpen = false
    @AppStorage("desk.sidebarCollapsed") private var sidebarCollapsed = false
    @State private var restoreOpen = false
    @State private var newChatOpen = false
    @State private var newRoomName = ""
    @State private var webSheetTitle: String?

    private var selectedRoom: Room? {
        inbox.rooms.first { $0.id == inbox.selected }
    }

    private var totalClientUnread: Int {
        let base = inbox.admin ? inbox.rooms.filter { $0.category == "client" } : inbox.rooms
        return base.reduce(0) { $0 + max(0, $1.unread_count) }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if !server.isConnected && !inbox.logged {
                    serverBootstrapView
                } else if inbox.logged {
                    unifiedTitlebar
                    Divider().overlay(CraftTheme.border)
                    mainWorkspace
                } else {
                    loginView
                }

                if !inbox.issue.isEmpty {
                    HStack {
                        Text(inbox.issue)
                            .font(.system(size: 11.5))
                            .foregroundColor(CraftTheme.badgeRed)
                        Spacer()
                        Button("닫기") { inbox.issue = "" }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Color(hex: 0xFEE2E2))
                }
            }

            if let viewer = inbox.photoViewer, !viewer.files.isEmpty {
                PhotoViewerOverlay(inbox: inbox, state: viewer)
                    .transition(.opacity)
            }

            if let toast = inbox.toastMessage {
                DeskToast(message: toast, style: inbox.toastStyle)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: inbox.toastMessage)
        .animation(.easeOut(duration: 0.15), value: inbox.photoViewer == nil)
        .background(CraftTheme.windowBg)
        .preferredColorScheme(.light)
        .tint(CraftTheme.accent)
        .frame(minWidth: 960, minHeight: 620)
        .task {
            server.ensureServer {
                Task { await inbox.restoreLogin() }
            }
        }
        .sheet(isPresented: $settingsOpen) {
            DeskSettings(inbox: inbox)
        }
        .sheet(isPresented: $inbox.globalSearchOpen) {
            GlobalSearchModal(inbox: inbox)
        }
        .sheet(isPresented: $restoreOpen) {
            if let room = selectedRoom {
                RestoreChatSheet(inbox: inbox, room: room)
            }
        }
        .sheet(isPresented: Binding(get: { webSheetTitle != nil && inbox.logged }, set: { if !$0 { webSheetTitle = nil } })) {
            if let title = webSheetTitle {
                VStack(spacing: 0) {
                    HStack {
                        Text(title).font(.system(size: 14, weight: .bold))
                        Spacer()
                        Button("닫기") { webSheetTitle = nil }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                    .padding(12)
                    .background(CraftTheme.titlebarBg)
                    Divider().overlay(CraftTheme.border)
                    WorkspacePage(title: title, cookies: inbox.cookies) { id in
                        if let id { inbox.selectRoom(id) }
                        webSheetTitle = nil
                    }
                }
                .frame(minWidth: 820, minHeight: 580)
            }
        }
        .alert("새 수동 대화 추가", isPresented: $newChatOpen) {
            TextField("대화 이름 (예: 크몽 고객)", text: $newRoomName)
            Button("취소", role: .cancel) { newRoomName = "" }
            Button("추가") {
                let name = newRoomName
                newRoomName = ""
                Task { await inbox.createManualChat(name) }
            }
        }
    }

    // MARK: - Unified macOS Titlebar

    private var unifiedTitlebar: some View {
        VStack(spacing: 0) {
            titlebarTopRow
            // 인박스·보드·오늘 할 일 탭과 목록 도구 버튼을 헤더 아래 한 줄로
            HStack {
                workspaceTabs
                Spacer()
                RoomListToolbar(
                    inbox: inbox,
                    onNewChat: { newChatOpen = true },
                    onOpenSettings: { settingsOpen = true }
                )
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .background(CraftTheme.titlebarBg)
    }

    private var workspaceTabs: some View {
        HStack(spacing: 2) {
            ForEach(WorkspaceTab.allCases, id: \.self) { tab in
                Button {
                    inbox.activeTab = tab
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.rawValue)
                        if tab == .inbox && totalClientUnread > 0 {
                            Text(String(totalClientUnread))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(CraftTheme.accent)
                                .padding(.horizontal, 5)
                                .background(CraftTheme.accentSoft, in: Capsule())
                        }
                    }
                    .font(.system(size: 12, weight: inbox.activeTab == tab ? .semibold : .medium))
                    .foregroundColor(inbox.activeTab == tab ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(
                        inbox.activeTab == tab ? CraftTheme.surfaceElevated : .clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .shadow(color: inbox.activeTab == tab ? Color.black.opacity(0.05) : .clear, radius: 1, y: 1)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
    }

    private var titlebarTopRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                DeskMarkImage(size: 22, cornerRadius: 5)
                Text("카카오 인박스")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
            }

            Spacer()

            Button {
                inbox.globalSearchOpen = true
            } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                    Text("대화방 · 메시지 · 메모 통합 검색")
                        .font(.system(size: 12))
                    Spacer()
                    Text("⌘K")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(CraftTheme.border, lineWidth: 1))
                }
                .foregroundColor(CraftTheme.textMuted)
                .padding(.horizontal, 10)
                .frame(width: 280, height: 30)
                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(server.isConnected ? Color(hex: 0x22C55E) : Color(hex: 0xF59E0B))
                        .frame(width: 7, height: 7)
                    Text(server.statusText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(CraftTheme.textSecondary)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(CraftTheme.surfaceElevated, in: Capsule())
                .overlay(Capsule().stroke(CraftTheme.border, lineWidth: 1))

                Button {
                    Task {
                        _ = await server.pingOnce()
                        await inbox.refresh()
                        await inbox.read(inbox.selected)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(CraftIconButtonStyle())
                .help("새로고침 (⌘R)")

                Menu {
                    if inbox.admin {
                        Button("새 수동 대화…") { newChatOpen = true }
                        Button("설정…") { settingsOpen = true }
                        Button("팀 관리") { webSheetTitle = "팀 관리" }
                        Divider()
                    }
                    Button("요청 목록") { webSheetTitle = "요청 목록" }
                    Button("내 계정") { webSheetTitle = "내 계정" }
                    Divider()
                    Button("로그아웃", role: .destructive) {
                        Task { await inbox.logout() }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundColor(CraftTheme.textSecondary)
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("메뉴")

                if inbox.activeTab == .inbox {
                    Button {
                        inbox.inspectorVisible.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                    }
                    .buttonStyle(CraftIconButtonStyle(active: inbox.inspectorVisible))
                    .help("우측 업무 패널 토글")
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    // MARK: - Main Workspace

    @ViewBuilder
    private var mainWorkspace: some View {
        Group {
            switch inbox.activeTab {
            case .inbox:
                HSplitView {
                    RoomListView(
                        inbox: inbox,
                        onNewChat: { newChatOpen = true },
                        onOpenSettings: { settingsOpen = true }
                    )
                    .frame(
                        minWidth: sidebarCollapsed ? 52 : 245,
                        idealWidth: sidebarCollapsed ? 52 : 274,
                        maxWidth: sidebarCollapsed ? 52 : 340
                    )

                    Group {
                        // 외부 묶음(크몽·숨고)을 고르면 전용 화면. ChatPaneView·작성창을 쓰지 않는다
                        if let externalId = inbox.selectedExternal {
                            ExternalThreadView(inbox: inbox, threadId: externalId)
                                .id(externalId)
                        } else if let room = selectedRoom {
                            ChatPaneView(
                                inbox: inbox,
                                room: room,
                                onOpenRestore: { restoreOpen = true }
                            )
                            .id(room.id)
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.system(size: 28))
                                    .foregroundColor(CraftTheme.textMuted)
                                Text("왼쪽에서 대화방을 선택해 주세요")
                                    .font(.system(size: 13))
                                    .foregroundColor(CraftTheme.textSecondary)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(CraftTheme.chatBg)
                        }
                    }
                    .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)

                    if inbox.inspectorVisible {
                        Group {
                            if let room = selectedRoom {
                                InspectorView(inbox: inbox, room: room)
                            } else {
                                Text("대화를 선택하면 업무 정보가 표시됩니다")
                                    .font(.system(size: 12))
                                    .foregroundColor(CraftTheme.textMuted)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(CraftTheme.inspectorBg)
                            }
                        }
                        .frame(minWidth: 275, idealWidth: 300, maxWidth: 360)
                    }
                }
            case .board:
                BoardView(inbox: inbox)
            case .tasks:
                TasksView(inbox: inbox)
            }
        }
        .task(id: inbox.selected) {
            await inbox.read(inbox.selected, showSpinner: true)
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
                await inbox.refresh()
                await inbox.read(inbox.selected)
            }
        }
    }

    // MARK: - Login & Server Recovery Views

    private var loginView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                DeskMarkImage(size: 34, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("카카오 인박스")
                        .font(.system(size: 22, weight: .bold))
                    Text("팀 계정으로 로그인")
                        .font(.system(size: 12.5))
                        .foregroundColor(CraftTheme.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                TextField("아이디", text: $username)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.username)
                SecureField("비밀번호", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.password)
                Toggle("이 Mac에서 30일간 로그인 유지", isOn: $rememberMe)
                    .font(.system(size: 12))
                Button(inbox.loading ? "로그인 중…" : "로그인") {
                    let pw = password
                    password = ""
                    Task { await inbox.login(username, pw, remember: rememberMe) }
                }
                .buttonStyle(CraftPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(username.isEmpty || password.isEmpty || inbox.loading)
            }
            .craftCard(padding: 16)
        }
        .frame(width: 310)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CraftTheme.windowBg)
    }

    private var serverBootstrapView: some View {
        VStack(spacing: 14) {
            DeskMarkImage(size: 44, cornerRadius: 10)
            if case .failed(let message) = server.state {
                Text("로컬 서버를 시작할 수 없습니다")
                    .font(.system(size: 17, weight: .bold))
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundColor(CraftTheme.textSecondary)
                Button("다시 시도") {
                    server.ensureServer {
                        Task { await inbox.restoreLogin() }
                    }
                }
                .buttonStyle(CraftPrimaryButtonStyle())
            } else {
                ProgressView()
                Text(server.statusText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(CraftTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CraftTheme.windowBg)
    }
}


// MARK: - 하단 알림 (복사·다운로드 진행/완료/실패)

struct DeskToast: View {
    let message: String
    let style: ToastStyle

    private var tint: Color {
        switch style {
        case .success: return Color(hex: 0x4ADE80)
        case .error: return Color(hex: 0xF87171)
        case .loading, .info: return Color.white.opacity(0.85)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 26, height: 26)
                switch style {
                case .loading:
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.8)
                        .colorScheme(.dark)
                case .success:
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(tint)
                case .error:
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(tint)
                case .info:
                    Image(systemName: "info")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(tint)
                }
            }
            Text(message)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .animation(nil, value: message)
        }
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: 420)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(hex: 0x1B231F).opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 14, y: 6)
        .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
    }
}
