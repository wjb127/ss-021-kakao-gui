import SwiftUI
import AppKit

enum RoomCategoryFilter: String, CaseIterable {
    case all = "전체"
    case client = "고객"
    case casual = "잡담"
}

struct RoomListView: View {
    @ObservedObject var inbox: InboxStore
    var onNewChat: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    @ObservedObject private var stageColors = StageColors.shared
    @AppStorage("desk.sidebarCollapsed") private var collapsed = false
    @State private var catFilter: RoomCategoryFilter = .client
    // 성능 측정: 탭을 누른 시각 (화면 반영까지 걸린 시간을 ~/.kakaocli/desk-perf.log 에 남긴다)
    @State private var filterTapAt: CFAbsoluteTime?
    // 채널 드롭다운 (모든 채널·카카오톡·문자·텔레그램·메일·외부). 외부는 관리자만
    @State private var channelFilter: MessageChannel = .all
    @State private var query = ""
    @State private var stageFilter: Stage?
    @State private var unreadOnly = false
    @State private var initializedFilter = false
    @State private var deleteTarget: Room?
    // 외부 묶음 제목 바꾸기 대상과 입력값
    @State private var renameTarget: ExternalThread?
    @State private var renameText = ""

    private var filteredExternal: [ExternalThread] {
        inbox.externalThreads.filter { thread in
            query.isEmpty || thread.safeTitle.localizedCaseInsensitiveContains(query) ||
                thread.preview.localizedCaseInsensitiveContains(query)
        }
    }

    // 거른 방 목록은 저장해 두고 조건(탭·채널·검색·단계·안 읽음·방 목록)이 바뀔 때만 다시 계산한다.
    // body 에서 매번 거르고 정렬하지 않는다 (WWDC23 Demystify SwiftUI performance: 필터는 모델 단계에서 캐시)
    @State private var cachedRooms: [Room] = []

    private var filteredRooms: [Room] { cachedRooms }

    private func refreshRooms() {
        cachedRooms = computeFilteredRooms()
    }

    private func computeFilteredRooms() -> [Room] {
        return inbox.rooms.filter { room in
            if catFilter == .client && room.category != "client" { return false }
            if catFilter == .casual && room.category != "casual" { return false }
            if channelFilter != .all && room.channel != channelFilter { return false }
            if !query.isEmpty && !room.safeName.localizedCaseInsensitiveContains(query) &&
                !(room.last_message_preview ?? "").localizedCaseInsensitiveContains(query) {
                return false
            }
            if unreadOnly && room.unread_count <= 0 { return false }
            if let stageFilter, room.stageEnum != stageFilter { return false }
            return true
        }
        // 서버는 카톡 방 뒤에 문자·수동 방을 붙여 보낸다 → 웹 목록처럼 최근 메시지 순으로 섞어 정렬
        .sorted { ($0.last_message_at ?? "") > ($1.last_message_at ?? "") }
    }

    var body: some View {
        Group {
            if collapsed {
                collapsedStrip
            } else {
                expandedList
            }
        }
        // 외부 필터 여부는 접힘과 무관하게 늘 붙어 있는 이 자리에서 InboxStore 에 알린다
        .onAppear {
            DeskPerf.startHangWatch()
            inbox.setExternalFilter(channelFilter == .external)
            refreshRooms()
        }
        .onChange(of: channelFilter) { filter in
            refreshRooms()
            inbox.setExternalFilter(filter == .external)
        }
        .onChange(of: catFilter) { _ in refreshRooms() }
        // 성능 측정 모드 (--perf-bench 로 실행했을 때만): 방 목록이 다 오면 전체↔고객을 번갈아 바꾸며 멈춤을 기록
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--perf-bench") else { return }
            while inbox.rooms.count < 500 { try? await Task.sleep(nanoseconds: 500_000_000) }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            // 다른 데스크톱에 있으면 화면을 안 그려 측정이 안 되므로 지금 데스크톱으로 끌어온다
            if let window = NSApp.windows.first(where: { $0.isVisible || $0.canBecomeMain }) {
                window.collectionBehavior.insert(.moveToActiveSpace)
                NSApp.activate(ignoringOtherApps: true)
                window.orderFrontRegardless()
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            DeskPerf.log("측정 시작 (방 \(inbox.rooms.count)개, 창 보임 \(NSApp.windows.contains { $0.isOnActiveSpace && $0.isVisible }))")
            for _ in 0..<4 {
                DeskPerf.log("측정 탭 → 전체")
                catFilter = .all
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                DeskPerf.log("측정 탭 → 고객")
                catFilter = .client
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            DeskPerf.log("측정 끝")
        }
        .onChange(of: query) { _ in refreshRooms() }
        .onChange(of: unreadOnly) { _ in refreshRooms() }
        .onChange(of: stageFilter) { _ in refreshRooms() }
        .onChange(of: inbox.rooms) { _ in refreshRooms() }
    }

    // 접힌 상태: 펼치기 버튼 + 단계 색 아이콘 목록
    private var collapsedStrip: some View {
        VStack(spacing: 0) {
            Button { collapsed = false } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(CraftTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("목록 펼치기")

            Divider().overlay(CraftTheme.border)

            ScrollView {
                LazyVStack(spacing: 4) {
                    if channelFilter == .external {
                        ForEach(filteredExternal) { thread in
                            Button { inbox.selectExternal(thread.id) } label: {
                                externalAvatar(thread)
                                    .padding(5)
                                    .background(inbox.selectedExternal == thread.id ? CraftTheme.surfaceActive : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .help("\(thread.channelLabel) · \(thread.safeTitle)")
                        }
                    }
                    ForEach(filteredRooms) { room in
                        Button { inbox.selectRoom(room.id) } label: {
                            roomAvatar(room)
                                .overlay(alignment: .topTrailing) {
                                    if room.unread_count > 0 {
                                        Text(room.unread_count > 9 ? "9+" : String(room.unread_count))
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(.white)
                                            .frame(minWidth: 14, minHeight: 14)
                                            .background(CraftTheme.badgeRed, in: Capsule())
                                            .offset(x: 4, y: -4)
                                    }
                                }
                                .padding(5)
                                .background(inbox.selected == room.id ? CraftTheme.surfaceActive : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .help(room.safeName)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .background(CraftTheme.sidebarBg)
    }

    // 대화방 아이콘: 1:1은 사람, 단톡은 여러 사람, 문자(SMS)는 문자, 수동 대화는 말풍선. 색은 진행 단계 색
    private func roomAvatar(_ room: Room) -> some View {
        let color = room.stageEnum.accentColor
        let symbol: String = room.id.hasPrefix("manual_sms_")
            ? "message.fill"
            : room.id.hasPrefix("manual_mail_")
            ? "envelope.fill"
            : room.id.hasPrefix("manual_")
            ? "bubble.left.fill"
            : (room.member_count > 2 ? "person.2.fill" : "person.fill")
        return Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(color)
            .frame(width: 34, height: 34)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            .help(room.stageEnum.title)
    }

    // 채널 별 안 읽은 방 수 (지금 고른 고객·잡담 구분 안에서)
    private func unreadRooms(_ channel: MessageChannel) -> Int {
        inbox.rooms.filter { room in
            if catFilter == .client && room.category != "client" { return false }
            if catFilter == .casual && room.category != "casual" { return false }
            if channel != .all && room.channel != channel { return false }
            return room.unread_count > 0
        }.count
    }

    private func channelTitle(_ channel: MessageChannel) -> String {
        if !channel.connected { return "\(channel.title) (연결 전)" }
        let n = channel == .external ? 0 : unreadRooms(channel)
        return n > 0 ? "\(channel.title)  \(n)" : channel.title
    }

    // 닫힌 메뉴 글자: 모든 채널이면 '채널', 고르면 채널 이름 (안 읽은 방이 있으면 숫자)
    private var channelLabel: String {
        if channelFilter == .all { return "채널" }
        let n = channelFilter == .external ? 0 : unreadRooms(channelFilter)
        return n > 0 ? "\(channelFilter.title) \(n)" : channelFilter.title
    }

    // 채널 드롭다운: 지금 "전체 단계 / 안 읽음" 줄 맨 앞
    private var channelMenu: some View {
        Menu {
            ForEach(MessageChannel.allCases.filter { $0 != .external || inbox.admin }, id: \.self) { ch in
                Button {
                    channelFilter = ch
                } label: {
                    if channelFilter == ch {
                        Label(channelTitle(ch), systemImage: "checkmark")
                    } else {
                        Text(channelTitle(ch))
                    }
                }
                .disabled(!ch.connected)
                if ch == .all { Divider() }
            }
        } label: {
            // 메뉴 단추 안에서는 색 아이콘·여러 글자가 안 그려져서 '전체 단계' 메뉴와 같은 글자 + 화살표 구조로 둔다
            HStack {
                Text(channelLabel)
                    .font(.system(size: 11.5))
                    .foregroundColor(channelFilter == .all ? CraftTheme.textSecondary : CraftTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(CraftTheme.textMuted)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(CraftTheme.border, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .help("채널 고르기")
    }

    // 외부 묶음 아이콘: 채널 글자 원형 + 채널 색
    private func externalAvatar(_ thread: ExternalThread) -> some View {
        Image(systemName: thread.channelSymbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(thread.channelColor)
            .frame(width: 34, height: 34)
            .background(thread.channelColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            .help(thread.channelLabel)
    }

    private var expandedList: some View {
        let rooms = filteredRooms
        let lastRoomId = rooms.last?.id
        return VStack(spacing: 0) {
            // Sidebar Header
            VStack(spacing: 8) {
                if inbox.admin {
                    HStack(spacing: 2) {
                        ForEach(RoomCategoryFilter.allCases, id: \.self) { tab in
                            Button {
                                filterTapAt = CFAbsoluteTimeGetCurrent()
                                DeskPerf.log("탭 누름 \(tab.rawValue) (방 \(inbox.rooms.count)개)")
                                // '전체'는 카카오톡 방부터 보여 준다 (모든 채널을 한 번에 그리지 않게).
                                // 문자·메일 등은 채널 메뉴에서 직접 바꿀 때만. 이미 고른 채널이 있으면 그대로 둔다
                                if tab == .all && channelFilter == .all { channelFilter = .kakao }
                                catFilter = tab
                            } label: {
                                Text(tab.rawValue)
                                    .font(.system(size: 11.5, weight: catFilter == tab ? .semibold : .medium))
                                    .foregroundColor(catFilter == tab ? CraftTheme.textPrimary : CraftTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 24)
                                    .background(
                                        catFilter == tab ? CraftTheme.surfaceElevated : .clear,
                                        in: RoundedRectangle(cornerRadius: 5)
                                    )
                                    .shadow(color: catFilter == tab ? Color.black.opacity(0.05) : .clear, radius: 1, y: 1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 7))
                }

                // Search
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundColor(CraftTheme.textMuted)
                    TextField("대화방 이름 검색", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(CraftTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))

                // Stage & Unread Filter (외부 묶음에는 단계·안 읽음이 없어 외부 보기에서는 숨김)
                HStack(spacing: 6) {
                    channelMenu
                    if channelFilter != .external {
                    Menu {
                        Button("전체 단계") { stageFilter = nil }
                        Divider()
                        ForEach(Stage.allCases, id: \.self) { st in
                            Button(st.title) { stageFilter = st }
                        }
                    } label: {
                        HStack {
                            Text(stageFilter?.title ?? "전체 단계")
                                .font(.system(size: 11.5))
                                .foregroundColor(CraftTheme.textSecondary)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(CraftTheme.textMuted)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(CraftTheme.border, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton)

                    Button("안 읽음") {
                        unreadOnly.toggle()
                    }
                    .buttonStyle(CraftChipButtonStyle(selected: unreadOnly))
                    }
                }
            }
            .padding(12)

            Divider().overlay(CraftTheme.border)

            // Room List
            ScrollView {
                LazyVStack(spacing: 2) {
                    if channelFilter == .external {
                        // 외부 = 크몽·숨고 알림 묶음 + 붙여넣어 만든 수동 대화 방
                        if filteredExternal.isEmpty && rooms.isEmpty {
                            Text("열린 외부 알림이 없습니다")
                                .font(.system(size: 12))
                                .foregroundColor(CraftTheme.textMuted)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(filteredExternal) { thread in
                                externalRow(thread)
                            }
                            ForEach(rooms) { room in
                                roomRow(room)
                            }
                        }
                    } else if rooms.isEmpty {
                        Text("일치하는 대화가 없습니다")
                            .font(.system(size: 12))
                            .foregroundColor(CraftTheme.textMuted)
                            .padding(.vertical, 32)
                    } else {
                        // 방 하나 = 화면 조각 하나. 구분선을 ForEach 안에 if 로 따로 두면 원소당 뷰 개수가 1~2개로 바뀌어
                        // LazyVStack 이 방 1,200여 개를 전부 만들어야 한다 (WWDC26 Dive into lazy stacks). 그래서 행 안쪽에 겹쳐 그린다
                        ForEach(rooms) { room in
                            roomRow(room)
                                .padding(.bottom, 3)
                                .overlay(alignment: .bottom) {
                                    Rectangle()
                                        .fill(room.id == lastRoomId ? Color.clear : CraftTheme.border)
                                        .frame(height: 1)
                                        .padding(.horizontal, 9)
                                }
                        }
                    }
                }
                .padding(6)
            }
        }
        .background(CraftTheme.sidebarBg)
        .onAppear {
            if !initializedFilter {
                initializedFilter = true
                catFilter = inbox.admin ? .client : .all
            }
        }
        .onChange(of: inbox.admin) { isAdmin in
            if !isAdmin {
                catFilter = .all
                if channelFilter == .external { channelFilter = .all }
            }
        }
        .onChange(of: channelFilter) { filter in
            // 외부 보기를 떠나면 외부 선택을 풀어 카톡 방 선택이 다시 잡히게 한다
            // (완료 처리로 외부 선택이 이미 비어 카톡 방도 비어 있으면 같이 다시 고른다)
            if filter != .external && (inbox.selectedExternal != nil || inbox.selected == nil) {
                inbox.selectedExternal = nil
                inbox.externalDetail = nil
                if let first = computeFilteredRooms().first { inbox.selectRoom(first.id) }
            }
        }
        .task(id: catFilter) {
            guard let t = filterTapAt else { return }
            filterTapAt = nil
            DeskPerf.log("화면 반영 \(catFilter.rawValue) \(DeskPerf.ms(since: t))ms")
        }
        .task(id: channelFilter) {
            // 외부 보기일 때만 /api/external 을 15초마다 읽는다 (관리자만 — loadExternal 안에서도 확인)
            guard channelFilter == .external, inbox.admin else { return }
            while !Task.isCancelled {
                await inbox.loadExternal()
                do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            }
        }
        .alert("묶음 제목 바꾸기", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("고객 이름 등", text: $renameText)
            Button("취소", role: .cancel) { renameTarget = nil }
            Button("저장") {
                if let target = renameTarget {
                    let title = renameText
                    Task { await inbox.renameExternal(target.id, title: title) }
                }
                renameTarget = nil
            }
        } message: {
            Text("크몽 알림에는 보낸 사람이 없어 제목을 직접 달아 구분합니다.")
        }
        .alert("수동 대화를 삭제할까요?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("취소", role: .cancel) { deleteTarget = nil }
            Button("삭제", role: .destructive) {
                if let target = deleteTarget {
                    Task { await inbox.deleteManualChat(target.id) }
                }
                deleteTarget = nil
            }
        } message: {
            Text("\(deleteTarget?.safeName ?? "") 대화와 메시지가 삭제됩니다.")
        }
    }

    // 외부 묶음 행: 채널 아이콘 · 제목 · 마지막 메시지 · 시간. 고르면 selectExternal (카톡 작성창 안 뜸)
    @ViewBuilder
    private func externalRow(_ thread: ExternalThread) -> some View {
        let isSelected = inbox.selectedExternal == thread.id

        Button {
            inbox.selectExternal(thread.id)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                externalAvatar(thread)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(thread.safeTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(CraftTheme.textPrimary)
                            .lineLimit(1)

                        Text(thread.channelLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(thread.channelColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(thread.channelColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))

                        if !thread.actionable {
                            Text("공지")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(CraftTheme.textSecondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 4))
                        }

                        Spacer(minLength: 4)

                        Text(thread.relativeTime)
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.textMuted)
                    }

                    Text(thread.preview.isEmpty ? "메시지 미리보기 없음" : thread.preview)
                        .font(.system(size: 11.5))
                        .foregroundColor(CraftTheme.textSecondary)
                        .lineLimit(1)

                    Text("메시지 \(thread.messageCount)건")
                        .font(.system(size: 10.5))
                        .foregroundColor(CraftTheme.textMuted)
                        .padding(.top, 1)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(isSelected ? CraftTheme.surfaceActive : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            // 지금 열어 둔 묶음(같은 채널)에 이 묶음을 합친다. 열어 둔 묶음이 없거나 자기 자신이면 안내만
            if let openId = inbox.selectedExternal, openId != thread.id,
               let open = inbox.externalThreads.first(where: { $0.id == openId }),
               open.channel == thread.channel {
                Button("지금 연 묶음에 합치기") {
                    Task { await inbox.mergeExternal(into: openId, from: thread.id) }
                }
            } else {
                Text("합칠 묶음을 먼저 열고, 합쳐 넣을 묶음에서 우클릭")
            }
            Button("제목 바꾸기…") {
                renameText = thread.title
                renameTarget = thread
            }
            Divider()
            Button("완료") {
                Task { await inbox.completeExternal(thread.id) }
            }
        }
    }

    @ViewBuilder
    private func roomRow(_ room: Room) -> some View {
        let isSelected = inbox.selected == room.id

        Button {
            inbox.selectRoom(room.id)
        } label: {
            // 단순 2줄: [분류 배지 · 이름 · 안 읽은 수] / [인원 · 시간]
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let catLabel = room.categoryLabel {
                        Text(catLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                room.category == "client" ? CraftTheme.badgeBlueText : (room.category == "casual" ? CraftTheme.badgeGreenText : CraftTheme.textMuted),
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                    }

                    ChannelBadge(channel: room.channel, size: 16)

                    Text(room.safeName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(CraftTheme.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if room.unread_count > 0 {
                        Text(room.unread_count > 99 ? "99+" : String(room.unread_count))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 18, minHeight: 18)
                            .fixedSize()
                            .background(CraftTheme.badgeRed, in: Capsule())
                    }
                }

                HStack(spacing: 4) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 9.5))
                    Text(String(room.member_count))
                        .font(.system(size: 11))
                    Spacer()
                    Text(room.relativeTime)
                        .font(.system(size: 11))
                }
                .foregroundColor(CraftTheme.textMuted)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(isSelected ? CraftTheme.surfaceActive : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if inbox.admin {
                Menu("분류 변경") {
                    Button("고객") { Task { await inbox.setCategory(room.id, category: "client") } }
                    Button("잡담") { Task { await inbox.setCategory(room.id, category: "casual") } }
                    Button("봇") { Task { await inbox.setCategory(room.id, category: "bot") } }
                    Divider()
                    Button("분류 해제") { Task { await inbox.setCategory(room.id, category: nil) } }
                }
                Menu("진행 단계 이동") {
                    ForEach(Stage.allCases, id: \.self) { st in
                        Button(st.title) { Task { await inbox.move(room, to: st) } }
                    }
                }
                if room.id.hasPrefix("manual_") {
                    Divider()
                    Button("수동 대화 삭제", role: .destructive) {
                        deleteTarget = room
                    }
                }
            }
        }
    }
}

// 탭 줄 오른쪽 도구 버튼: 새 대화 · 화면 전환 · 새로고침 · 설정 · 목록 접기/펼치기
struct RoomListToolbar: View {
    @ObservedObject var inbox: InboxStore
    var onNewChat: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    @AppStorage("desk.sidebarCollapsed") private var collapsed = false
    @State private var refreshing = false

    var body: some View {
        HStack(spacing: 2) {
            if inbox.admin {
                toolButton("plus", help: "새 대화 추가") { onNewChat() }
            }
            Menu {
                ForEach(WorkspaceTab.allCases, id: \.self) { tab in
                    Button {
                        inbox.activeTab = tab
                    } label: {
                        if inbox.activeTab == tab {
                            Label(tab.rawValue, systemImage: "checkmark")
                        } else {
                            Text(tab.rawValue)
                        }
                    }
                }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(CraftTheme.textSecondary)
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("화면 전환")
            toolButton("arrow.triangle.2.circlepath", help: "채팅 목록 새로고침", spinning: refreshing) {
                guard !refreshing else { return }
                refreshing = true
                Task {
                    await inbox.refresh()
                    await inbox.read(inbox.selected)
                    if inbox.externalFilterOn { await inbox.loadExternal() }
                    refreshing = false
                }
            }
            if inbox.admin {
                toolButton("gearshape", help: "설정") { onOpenSettings() }
            }
            if inbox.activeTab == .inbox {
                toolButton(collapsed ? "chevron.right" : "chevron.left", help: collapsed ? "목록 펼치기" : "목록 접기") {
                    collapsed.toggle()
                }
            }
        }
    }

    private func toolButton(_ symbol: String, help: String, spinning: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(spinning ? CraftTheme.accent : CraftTheme.textSecondary)
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: spinning)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// 연락이 들어온 채널. 방 목록·채팅 머리·입력창에 글자 아이콘으로 표시한다
enum MessageChannel: String, CaseIterable {
    case all, kakao, sms, telegram, mail, external

    var title: String {
        switch self {
        case .all: return "모든 채널"
        case .kakao: return "카카오톡"
        case .sms: return "문자"
        case .telegram: return "텔레그램"
        case .mail: return "메일"
        case .external: return "외부"
        }
    }

    var letter: String {
        switch self {
        case .all: return "全"
        case .kakao: return "K"
        case .sms: return "S"
        case .telegram: return "T"
        case .mail: return "@"
        case .external: return "外"
        }
    }

    var color: Color {
        switch self {
        case .all: return Color(red: 0.29, green: 0.32, blue: 0.30)
        case .kakao: return Color(red: 0.95, green: 0.77, blue: 0.0)
        case .sms: return Color(red: 0.20, green: 0.66, blue: 0.33)
        case .telegram: return Color(red: 0.16, green: 0.64, blue: 0.88)
        case .mail: return Color(red: 0.54, green: 0.36, blue: 0.84)
        case .external: return Color(red: 0.88, green: 0.44, blue: 0.23)
        }
    }

    var textColor: Color {
        self == .kakao ? Color(red: 0.23, green: 0.18, blue: 0.0) : .white
    }

    /// 아직 수집을 안 붙인 채널은 드롭다운에서 고를 수 없다
    var connected: Bool { self != .telegram }
}

struct ChannelBadge: View {
    let channel: MessageChannel
    var size: CGFloat = 16

    var body: some View {
        Text(channel.letter)
            .font(.system(size: size * 0.52, weight: .heavy))
            .foregroundColor(channel.textColor)
            .frame(width: size, height: size)
            .background(channel.color, in: RoundedRectangle(cornerRadius: size * 0.28))
            .help(channel.title)
    }
}

/** 간단한 성능 기록 (~/.kakaocli/desk-perf.log). 고객 정보는 남기지 않는다 */
enum DeskPerf {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kakaocli/desk-perf.log")
    static func ms(since t: CFAbsoluteTime) -> Int { Int((CFAbsoluteTimeGetCurrent() - t) * 1000) }
    private static var watching = false
    /** 메인 스레드 멈춤 감시: 16ms 마다 메인에 신호를 보내 80ms 넘게 늦으면 기록한다 (사용자가 느끼는 렉 그대로) */
    static func startHangWatch() {
        guard !watching else { return }
        watching = true
        Thread.detachNewThread {
            while true {
                let sent = CFAbsoluteTimeGetCurrent()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let waited = Int((CFAbsoluteTimeGetCurrent() - sent) * 1000)
                if waited >= 80 { log("메인 스레드 멈춤 \(waited)ms") }
                Thread.sleep(forTimeInterval: 0.016)
            }
        }
    }
    static func log(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "\(stamp) \(line)\n".data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
