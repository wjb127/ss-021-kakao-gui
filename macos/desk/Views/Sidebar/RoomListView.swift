import SwiftUI

enum RoomCategoryFilter: String, CaseIterable {
    case all = "전체"
    case client = "고객"
    case casual = "잡담"
    case sms = "문자"       // 아이폰 문자 전달로 들어온 문자 방(manual_sms_*). 분류와 무관하게 모아 본다
    case external = "외부"   // 크몽·숨고 알림 묶음 (관리자만. 필터 줄 자체가 관리자 전용)
}

struct RoomListView: View {
    @ObservedObject var inbox: InboxStore
    var onNewChat: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    @ObservedObject private var stageColors = StageColors.shared
    @AppStorage("desk.sidebarCollapsed") private var collapsed = false
    @State private var catFilter: RoomCategoryFilter = .client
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

    private var filteredRooms: [Room] {
        if catFilter == .external { return [] }
        return inbox.rooms.filter { room in
            if catFilter == .client && room.category != "client" { return false }
            if catFilter == .casual && room.category != "casual" { return false }
            if catFilter == .sms && !room.id.hasPrefix("manual_sms_") { return false }
            if !query.isEmpty && !room.safeName.localizedCaseInsensitiveContains(query) &&
                !(room.last_message_preview ?? "").localizedCaseInsensitiveContains(query) {
                return false
            }
            if unreadOnly && room.unread_count <= 0 { return false }
            if let stageFilter, room.stageEnum != stageFilter { return false }
            return true
        }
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
        .onAppear { inbox.setExternalFilter(catFilter == .external) }
        .onChange(of: catFilter) { filter in inbox.setExternalFilter(filter == .external) }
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
                    if catFilter == .external {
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
        VStack(spacing: 0) {
            // Sidebar Header
            VStack(spacing: 8) {
                if inbox.admin {
                    HStack(spacing: 2) {
                        ForEach(RoomCategoryFilter.allCases, id: \.self) { tab in
                            Button {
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
                if catFilter != .external {
                HStack(spacing: 6) {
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
                    if catFilter == .external {
                        if filteredExternal.isEmpty {
                            Text("열린 외부 알림이 없습니다")
                                .font(.system(size: 12))
                                .foregroundColor(CraftTheme.textMuted)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(filteredExternal) { thread in
                                externalRow(thread)
                            }
                        }
                    } else if filteredRooms.isEmpty {
                        Text("일치하는 대화가 없습니다")
                            .font(.system(size: 12))
                            .foregroundColor(CraftTheme.textMuted)
                            .padding(.vertical, 32)
                    } else {
                        ForEach(filteredRooms) { room in
                            roomRow(room)
                            // 행 사이 얇은 구분선 (마지막 행 아래는 생략)
                            if room.id != filteredRooms.last?.id {
                                Rectangle()
                                    .fill(CraftTheme.border)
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
            if !isAdmin { catFilter = .all }
        }
        .onChange(of: catFilter) { filter in
            // 외부 보기를 떠나면 외부 선택을 풀어 카톡 방 선택이 다시 잡히게 한다
            // (완료 처리로 외부 선택이 이미 비어 카톡 방도 비어 있으면 같이 다시 고른다)
            if filter != .external && (inbox.selectedExternal != nil || inbox.selected == nil) {
                inbox.selectedExternal = nil
                inbox.externalDetail = nil
                if let first = filteredRooms.first { inbox.selectRoom(first.id) }
            }
        }
        .task(id: catFilter) {
            // 외부 보기일 때만 /api/external 을 15초마다 읽는다 (관리자만 — loadExternal 안에서도 확인)
            guard catFilter == .external, inbox.admin else { return }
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
