import SwiftUI

/// 인박스 탭: 데스크 사이드바(RoomListView)와 같은 필터·행 모양의 방 목록 → 대화창
struct RoomListView: View {
    @EnvironmentObject var store: MobileStore
    @State private var options = RoomFilterOptions()
    @State private var initializedFilter = false
    /// 거른 방 목록. 조건이나 목록(roomsVersion)이 바뀔 때만 다시 계산한다 (body 마다 거르고 정렬하지 않음)
    @State private var cached = RoomSnapshot()
    // 새 수동 대화 · 수동 대화 삭제 확인 (데스크 MainWindowView · RoomListView 알림창)
    @State private var newChatOpen = false
    @State private var queueOpen = false
    @State private var newRoomName = ""
    @State private var deleteTarget: Room?
    // 외부 묶음 제목 바꾸기 · 합치기 대상 (데스크 RoomListView 알림창)
    @State private var renameTarget: ExternalThread?
    @State private var renameText = ""
    @State private var mergeTarget: ExternalThread?
    /// 설정에서 단계 색을 바꾸면 행 아이콘 색을 바로 다시 그린다
    @ObservedObject private var stageColors = StageColors.shared

    private func refreshRooms() {
        cached = RoomSnapshot(token: cached.token &+ 1, rooms: options.apply(store.rooms))
    }

    /// AI 가 올린 보낼 문구가 있으면 목록 위에 띄운다 (누르면 승인 시트)
    private var sendQueueBanner: some View {
        let pending = store.pendingSendQueueCount
        return Button { queueOpen = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "paperplane.fill")
                Text(pending > 0 ? "보낼 문구 승인 대기 \(pending)건" : "보낼 문구 확인 필요 \(store.sendQueue.count)건")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(CraftTheme.accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("보낼 문구 승인")
    }

    var body: some View {
        let rooms = cached.rooms
        // 외부 보기 = 크몽·숨고 알림 묶음(위) + 붙여넣어 만든 수동 대화 방(아래), 관리자만
        let externals = options.channel == .external && store.isAdmin
            ? ExternalPaths.filter(store.externalThreads, query: options.query) : []
        NavigationStack(path: $store.inboxPath) {
            VStack(spacing: 0) {
                if !store.issue.isEmpty { IssueBanner(text: store.issue) }
                if store.isAdmin && !store.sendQueue.isEmpty { sendQueueBanner }
                filterHeader
                Rectangle().fill(CraftTheme.border).frame(height: 1)
                List {
                    ForEach(externals) { thread in
                        Button {
                            store.selectExternal(thread.id)
                        } label: {
                            HStack(spacing: 6) {
                                ExternalThreadRow(thread: thread)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(CraftTheme.borderStrong)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { externalMenu(thread) }
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                        .listRowBackground(CraftTheme.sidebarBg)
                        .listRowSeparatorTint(CraftTheme.border)
                    }
                    ForEach(rooms) { room in
                        NavigationLink(value: room) {
                            // Room 의 == 는 id 만 비교하므로 바뀌는 값은 따로 넘겨야 행이 다시 그려진다
                            RoomRow(
                                room: room,
                                unread: room.unread_count,
                                time: DateText.relative(room.last_message_at),
                                stage: room.stageEnum,
                                stageHex: stageColors.hex(for: room.stageEnum),
                                category: room.category
                            )
                        }
                        .contextMenu { roomMenu(room) }
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                        .listRowBackground(CraftTheme.sidebarBg)
                        .listRowSeparatorTint(CraftTheme.border)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(CraftTheme.sidebarBg)
                .overlay {
                    if rooms.isEmpty && externals.isEmpty {
                        Text(options.channel == .external ? "열린 외부 알림이 없습니다" : "일치하는 대화가 없습니다")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .refreshable {
                    await store.loadRooms()
                    if options.channel == .external { await store.loadExternal() }
                }
            }
            .background(CraftTheme.sidebarBg)
            .navigationTitle("인박스")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 서버 상태 점 (데스크 상단 서버 상태 캡슐). 누르면 다시 확인
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await store.pingServer() }
                    } label: {
                        Circle()
                            .fill(store.serverState.connected ? CraftTheme.serverOk : CraftTheme.serverWarn)
                            .frame(width: 9, height: 9)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(store.serverState.statusText)
                    .accessibilityHint("눌러서 다시 확인")
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 7) {
                        DeskMarkImage(size: 22, cornerRadius: 5)
                        Text("카카오 인박스")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(CraftTheme.textPrimary)
                    }
                }
                // 새 수동 대화 (관리자만, 데스크 툴바 + 버튼)
                if store.isAdmin {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { newChatOpen = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("새 대화 추가")
                    }
                }
            }
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            // 방이 바뀌면 대화창 상태(입력·검색·답장 대상 등)를 새로 만든다
            .navigationDestination(for: Room.self) { ChatView(room: $0).id($0.id) }
            // 외부 묶음 상세 (방 경로와 따로 잡는다. 완료하면 다음 묶음으로 바뀐다)
            .navigationDestination(item: $store.selectedExternal) { id in
                ExternalThreadView(threadId: id).id(id)
            }
            // 15초 갱신은 하단 탭(MainTabView)이 맡는다. 다른 탭에 있어도 안 읽음 배지가 갱신되게
        }
        .alert("새 수동 대화 추가", isPresented: $newChatOpen) {
            TextField("대화 이름 (예: 크몽 고객)", text: $newRoomName)
            Button("취소", role: .cancel) { newRoomName = "" }
            Button("추가") {
                let name = newRoomName
                newRoomName = ""
                Task { await store.createManualChat(name) }
            }
        }
        .alert("묶음 제목 바꾸기", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("고객 이름 등", text: $renameText)
            Button("취소", role: .cancel) { renameTarget = nil }
            Button("저장") {
                if let target = renameTarget {
                    let title = renameText
                    Task { await store.renameExternal(target.id, title: title) }
                }
                renameTarget = nil
            }
        } message: {
            Text("크몽 알림에는 보낸 사람이 없어 제목을 직접 달아 구분합니다.")
        }
        .sheet(isPresented: Binding(get: { queueOpen && store.isAdmin }, set: { queueOpen = $0 })) {
            SendQueueSheet().environmentObject(store)
        }
        .sheet(item: $mergeTarget) { target in
            ExternalMergeSheet(target: target).environmentObject(store)
        }
        .alert("수동 대화를 삭제할까요?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("취소", role: .cancel) { deleteTarget = nil }
            Button("삭제", role: .destructive) {
                if let target = deleteTarget {
                    Task { await store.deleteManualChat(target.id) }
                }
                deleteTarget = nil
            }
        } message: {
            Text("\(deleteTarget?.name ?? "") 대화와 메시지가 삭제됩니다.")
        }
        .onAppear {
            if !initializedFilter {
                initializedFilter = true
                options.category = store.isAdmin ? .client : .all
            }
            takeChannelRequest()
            refreshRooms()
        }
        .onChange(of: store.isAdmin) { _, isAdmin in
            if !isAdmin {
                options.category = .all
                if options.channel == .external { options.channel = .all }
            }
        }
        // 더보기의 '외부 알림 묶음'
        .onChange(of: store.inboxChannelRequest) { _, _ in takeChannelRequest() }
        .onChange(of: options.channel) { _, channel in
            // 외부 보기를 떠나면 열린 외부 묶음을 닫는다
            if channel != .external && store.selectedExternal != nil { store.selectedExternal = nil }
        }
        // 외부 보기일 때만 /api/external 을 15초마다 읽는다 (관리자만). 상세를 밀어도 멈추지 않게 NavigationStack 바깥에 둔다
        .task(id: options.channel == .external && store.isAdmin) {
            guard options.channel == .external, store.isAdmin else { return }
            while !Task.isCancelled {
                await store.loadExternal()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onChange(of: options) { _, _ in refreshRooms() }
        .onChange(of: store.roomsVersion) { _, _ in refreshRooms() }
    }

    private func takeChannelRequest() {
        guard let channel = store.inboxChannelRequest else { return }
        store.inboxChannelRequest = nil
        guard channel != .external || store.isAdmin else { return }
        store.inboxPath = []
        options.channel = channel
    }

    // MARK: 외부 묶음 길게 누르기 메뉴 (데스크 우클릭: 합치기 · 제목 바꾸기 · 완료)

    @ViewBuilder
    private func externalMenu(_ thread: ExternalThread) -> some View {
        // 아이폰은 '열어 둔 묶음'이 목록 옆에 없어서, 이 묶음으로 다른 묶음을 골라 합쳐 넣는다
        Button("다른 묶음 합쳐 넣기…") { mergeTarget = thread }
        Button("제목 바꾸기…") {
            renameText = thread.title
            renameTarget = thread
        }
        Divider()
        Button("완료") {
            Task { await store.completeExternal(thread.id) }
        }
    }

    // MARK: 방 길게 누르기 메뉴 (데스크 우클릭 메뉴: 분류 변경 · 진행 단계 이동 · 수동 대화 삭제, 관리자만)

    @ViewBuilder
    private func roomMenu(_ room: Room) -> some View {
        if store.isAdmin {
            Menu("분류 변경") {
                Button("고객") { Task { await store.setCategory(room.id, category: "client") } }
                Button("잡담") { Task { await store.setCategory(room.id, category: "casual") } }
                Button("봇") { Task { await store.setCategory(room.id, category: "bot") } }
                Divider()
                Button("분류 해제") { Task { await store.setCategory(room.id, category: nil) } }
            }
            Menu("진행 단계 이동") {
                ForEach(Stage.allCases, id: \.self) { st in
                    Button(st.title) { Task { await store.moveStage(room, to: st) } }
                }
            }
            if room.id.hasPrefix("manual_") {
                Divider()
                Button("수동 대화 삭제", role: .destructive) { deleteTarget = room }
            }
        }
    }

    // MARK: 필터 머리 (데스크 사이드바 머리와 같은 순서: 분류 탭 → 검색 → 채널·단계·안 읽음)

    private var filterHeader: some View {
        VStack(spacing: 8) {
            if store.isAdmin {
                HStack(spacing: 2) {
                    ForEach(RoomCategoryFilter.allCases) { tab in
                        Button {
                            // '전체'는 카카오톡 방부터 보여 준다. 이미 고른 채널이 있으면 그대로 둔다
                            if tab == .all && options.channel == .all { options.channel = .kakao }
                            options.category = tab
                        } label: {
                            let on = options.category == tab
                            Text(tab.rawValue)
                                .font(.system(size: 13, weight: on ? .semibold : .medium))
                                .foregroundColor(on ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(on ? CraftTheme.surfaceElevated : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .shadow(color: on ? CraftTheme.cardShadow : .clear, radius: 1, y: 1)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundColor(CraftTheme.textMuted)
                TextField("대화방 이름 검색", text: $options.query)
                    .font(.system(size: 14))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !options.query.isEmpty {
                    Button { options.query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(CraftTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("검색어 지우기")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))

            HStack(spacing: 6) {
                channelMenu
                // 외부 보기에는 단계·안 읽음이 없다 (데스크와 같음)
                if options.channel != .external {
                    stageMenu
                    Button("안 읽음") { options.unreadOnly.toggle() }
                        .buttonStyle(CraftChipButtonStyle(selected: options.unreadOnly))
                }
            }
        }
        .padding(12)
        .background(CraftTheme.sidebarBg)
    }

    private func channelTitle(_ channel: MessageChannel) -> String {
        if !channel.connected { return "\(channel.title) (연결 전)" }
        let n = channel == .external ? 0 : store.roomSummary.unreadRooms(category: options.category, channel: channel)
        return n > 0 ? "\(channel.title)  \(n)" : channel.title
    }

    // 닫힌 메뉴 글자: 모든 채널이면 '채널', 고르면 채널 이름 (안 읽은 방이 있으면 숫자)
    private var channelLabel: String {
        if options.channel == .all { return "채널" }
        let n = options.channel == .external ? 0 : store.roomSummary.unreadRooms(category: options.category, channel: options.channel)
        return n > 0 ? "\(options.channel.title) \(n)" : options.channel.title
    }

    private var channelMenu: some View {
        Menu {
            // 외부는 관리자만
            ForEach(MessageChannel.allCases.filter { $0 != .external || store.isAdmin }, id: \.self) { ch in
                Button {
                    options.channel = ch
                } label: {
                    if options.channel == ch {
                        Label(channelTitle(ch), systemImage: "checkmark")
                    } else {
                        Text(channelTitle(ch))
                    }
                }
                .disabled(!ch.connected)
                if ch == .all { Divider() }
            }
        } label: {
            menuLabel(channelLabel, active: options.channel != .all)
        }
        .accessibilityLabel("채널 고르기")
    }

    private var stageMenu: some View {
        Menu {
            Button("전체 단계") { options.stage = nil }
            Divider()
            ForEach(Stage.allCases, id: \.self) { st in
                Button(st.title) { options.stage = st }
            }
        } label: {
            menuLabel(options.stage?.title ?? "전체 단계", active: false)
        }
    }

    private func menuLabel(_ text: String, active: Bool) -> some View {
        HStack {
            Text(text)
                .font(.system(size: 13))
                .foregroundColor(active ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(CraftTheme.textMuted)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
    }
}

/// 방 행: [단계 색 아이콘] [분류 배지 · 채널 배지 · 이름 · 안 읽음] / [인원 · 시간]
private struct RoomRow: View {
    let room: Room
    let unread: Int
    let time: String
    let stage: Stage
    /// 단계 색 (설정에서 바꾼 색). 값으로 받아야 색만 바뀐 경우에도 다시 그려진다
    let stageHex: UInt32
    let category: String?

    var body: some View {
        HStack(spacing: 10) {
            let color = CraftTheme.stageColor(hex: stageHex)
            Image(systemName: room.avatarSymbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel(stage.title)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let label = room.categoryLabel {
                        Text(label)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(CraftTheme.categorySolid(category), in: RoundedRectangle(cornerRadius: 4))
                    }
                    ChannelBadge(channel: room.channel, size: 16)
                    Text(room.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(CraftTheme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if unread > 0 { UnreadCapsule(count: unread) }
                }
                HStack(spacing: 4) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 10))
                    Text(String(room.member_count))
                        .font(.system(size: 12))
                    Spacer()
                    Text(time)
                        .font(.system(size: 12))
                }
                .foregroundColor(CraftTheme.textMuted)
            }
        }
        .padding(.vertical, 9)
    }
}

/// 거른 방 목록 꾸러미. Room == 는 id 만 비교해서 배열을 그대로 두면 안읽음·시간·단계만 바뀐 갱신을
/// SwiftUI 가 "같은 값"으로 보고 버릴 수 있다 → 다시 계산할 때마다 올리는 token 으로만 비교한다
struct RoomSnapshot: Equatable {
    var token = 0
    var rooms: [Room] = []
    static func == (a: RoomSnapshot, b: RoomSnapshot) -> Bool { a.token == b.token }
}
