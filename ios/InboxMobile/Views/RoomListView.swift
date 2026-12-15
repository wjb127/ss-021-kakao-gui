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
    @State private var newRoomName = ""
    @State private var deleteTarget: Room?

    private func refreshRooms() {
        cached = RoomSnapshot(token: cached.token &+ 1, rooms: options.apply(store.rooms))
    }

    var body: some View {
        let rooms = cached.rooms
        NavigationStack(path: $store.inboxPath) {
            VStack(spacing: 0) {
                if !store.issue.isEmpty { IssueBanner(text: store.issue) }
                filterHeader
                Rectangle().fill(CraftTheme.border).frame(height: 1)
                List(rooms) { room in
                    NavigationLink(value: room) {
                        // Room 의 == 는 id 만 비교하므로 바뀌는 값은 따로 넘겨야 행이 다시 그려진다
                        RoomRow(
                            room: room,
                            unread: room.unread_count,
                            time: DateText.relative(room.last_message_at),
                            stage: room.stageEnum,
                            category: room.category
                        )
                    }
                    .contextMenu { roomMenu(room) }
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowBackground(CraftTheme.sidebarBg)
                    .listRowSeparatorTint(CraftTheme.border)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(CraftTheme.sidebarBg)
                .overlay {
                    if rooms.isEmpty {
                        Text(options.channel == .external ? "열린 외부 알림이 없습니다" : "일치하는 대화가 없습니다")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .refreshable { await store.loadRooms() }
            }
            .background(CraftTheme.sidebarBg)
            .navigationTitle("인박스")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
            .navigationDestination(for: Room.self) { ChatView(room: $0) }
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
            refreshRooms()
        }
        .onChange(of: store.isAdmin) { _, isAdmin in
            if !isAdmin {
                options.category = .all
                if options.channel == .external { options.channel = .all }
            }
        }
        .onChange(of: options) { _, _ in refreshRooms() }
        .onChange(of: store.roomsVersion) { _, _ in refreshRooms() }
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
        let n = channel == .external ? 0 : options.unreadRooms(store.rooms, channel: channel)
        return n > 0 ? "\(channel.title)  \(n)" : channel.title
    }

    // 닫힌 메뉴 글자: 모든 채널이면 '채널', 고르면 채널 이름 (안 읽은 방이 있으면 숫자)
    private var channelLabel: String {
        if options.channel == .all { return "채널" }
        let n = options.channel == .external ? 0 : options.unreadRooms(store.rooms, channel: options.channel)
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
    let category: String?

    var body: some View {
        HStack(spacing: 10) {
            let color = CraftTheme.stageColor(stage)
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
