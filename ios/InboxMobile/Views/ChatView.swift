import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: MobileStore
    let room: Room
    @State private var draft = ""
    /// 보내기 버튼을 누른 순간의 글. 확인창 문구와 실제 발송은 이것만 쓴다
    @State private var pendingText = ""
    @State private var confirmSend = false
    @State private var sendError = ""
    @State private var sendWarning = ""
    /// 정보 시트 (데스크 오른쪽 패널: 자동 처리 · 할 일 · 메모)
    @State private var showInfo = false
    /// 외부 대화 붙여넣기 복원 시트 (관리자만, 데스크 머리 '복원' 버튼)
    @State private var restoreOpen = false
    /// store.entries 가 바뀔 때만 다시 계산한다 (body 마다 날짜 파싱 방지)
    @State private var rows: [ChatRow] = []
    /// 맨 아래 표식이 보이는지. 위로 올려 읽는 중이면 새 메시지가 와도 끌어내리지 않는다
    @State private var atBottom = true
    /// 대화창 너비. 말풍선 최대 너비(약 75%)를 행마다 재지 않고 여기서 한 번 잰다
    @State private var feedWidth: CGFloat = 390
    /// 사진·파일이 있는 메시지 (entries 가 바뀔 때만 다시 고른다)
    @State private var mediaEntries: [Entry] = []

    // 첨부 화면 (사진 크게 보기)
    @StateObject private var presenter = MediaPresenter()
    @State private var bulkDownloading = false
    @State private var bulkProgressText = ""

    // 텍스트 모드 · 복사 (데스크 ChatPaneView)
    @State private var textMode = false
    @AppStorage("mobile.copyDays") private var copyDays = 2
    @State private var copyBusy = false
    @State private var showDaysPrompt = false
    @State private var daysText = ""

    // 대화 내 검색 · 메시지로 이동
    @State private var searchOpen = false
    @State private var searchQuery = ""
    @State private var searchHits: [SearchHit] = []
    @State private var searchIndex = 0
    @State private var searchLoading = false
    @State private var searchError = ""
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var searchFocused: Bool
    @State private var highlightedId: String?
    /// 이동할 메시지. 행(rows)이 갱신된 뒤에 스크롤한다
    @State private var pendingJump: String?
    @State private var jumpNonce = 0

    // 메일 방 답장 대상
    @State private var mailReplyTo: String?

    var body: some View {
        Group {
            if textMode {
                PlainTextFeedView(chatId: room.id, entries: store.currentRoomID == room.id ? store.entries : []) {
                    textMode = false
                }
            } else if room.channel == .mail {
                // 메일 방은 말풍선 대신 메일 카드
                MailFeedView(
                    room: room,
                    entries: store.currentRoomID == room.id ? store.entries : [],
                    highlightedId: highlightedId,
                    replyTo: $mailReplyTo,
                    jumpNonce: jumpNonce
                )
            } else {
                bubbleFeed
            }
        }
        .onChange(of: store.entries, initial: true) { _, e in
            mediaEntries = store.currentRoomID == room.id ? e.filter(\.hasMedia) : []
            startAutoPhotos()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if !store.issue.isEmpty { IssueBanner(text: store.issue) }
                if searchOpen { searchBar }
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            ToolbarItemGroup(placement: .topBarTrailing) {
                // 데스크 오른쪽 패널처럼 누구나 본다. 바꾸는 동작만 관리자
                Button { showInfo = true } label: {
                    Image(systemName: room.category == "client" ? "bolt.horizontal.circle" : "info.circle")
                }
                .accessibilityLabel(room.category == "client" ? "자동 처리" : "정보")
                headerMenu
            }
        }
        .toolbarBackground(CraftTheme.chatBg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // 대화창에서는 작성창 자리를 위해 하단 탭을 숨긴다
        .toolbar(.hidden, for: .tabBar)
        .environmentObject(presenter)
        .sheet(isPresented: $showInfo) {
            InspectorSheet(room: room, store: store) { messageId in
                // 시트가 닫힌 뒤 이동한다 ('원문 보기')
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    jump(to: messageId)
                }
            }
        }
        .sheet(isPresented: $restoreOpen) {
            RestoreChatSheet(room: room).environmentObject(store)
        }
        .fullScreenCover(item: $presenter.gallery) { item in
            PhotoGalleryView(item: item).environmentObject(store)
        }
        .task {
            // 방 전환 시 목록 비우기·늦게 온 다른 방 응답 버리기는 store 가 맡는다
            await store.loadMessages(room: room)
            // 떠났다 돌아온 경우 메시지가 그대로면 onChange 가 안 오므로 여기서도 자동 사진 받기를 다시 건다
            startAutoPhotos()
            // 보드·할 일·검색 탭에서 고른 메시지로 이동 (첫 메시지를 받은 뒤에)
            if let messageId = store.takeJump(for: room.id) { jump(to: messageId) }
            // 대화창이 떠 있는 동안 5초마다 새 메시지를 받는다 (이전 메시지·발송 중에는 그 회차를 건너뜀)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { break }
                if store.loadingOlder || store.sending { continue }
                await store.loadMessages(room: room)
            }
        }
        .onDisappear {
            searchTask?.cancel()
            // 다른 화면으로 가면 이 방의 동기화 대기 재조회·자동 사진 받기를 멈춘다.
            // 정보·복원 시트는 onDisappear 를 부르지 않고, 사진 크게 보기(전체 화면)는 이 방 위에 뜨는 것이라 멈추지 않는다
            if presenter.gallery == nil { store.leaveRoom(room.id) }
        }
        // 이미 열린 이 방으로 다른 탭에서 메시지 이동이 온 경우
        .onChange(of: store.jumpRequest) { _, request in
            guard let request, request.roomId == room.id, store.currentRoomID == room.id,
                  let messageId = store.takeJump(for: room.id) else { return }
            jump(to: messageId)
        }
        .confirmationDialog("이 방에 카톡으로 보낼까요?", isPresented: $confirmSend, titleVisibility: .visible) {
            Button("보내기", role: .destructive) { send() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(Self.preview(pendingText))
        }
        .alert("복사할 일수", isPresented: $showDaysPrompt) {
            TextField("1~3650", text: $daysText)
                .keyboardType(.numberPad)
            Button("취소", role: .cancel) {}
            Button("복사") {
                if let n = Int(daysText.filter(\.isNumber).prefix(4)), (1...3650).contains(n) {
                    copyDays = n
                    Task { await copyMessages(all: false) }
                } else {
                    store.showToast("복사 일수는 1~3650 사이의 정수로 입력해 주세요.", style: .error)
                }
            }
        } message: {
            Text("최근 며칠치 대화를 복사할까요?")
        }
    }

    /// 말풍선 대화 (이전 대화 더 불러오기 · 인용·검색 이동 · 첨부)
    private var bubbleFeed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    // 방을 옮긴 직후 첫 프레임에 이전 방 메시지가 보이지 않게, 이 방이 현재 방일 때만 그린다
                    if store.currentRoomID == room.id {
                        if store.hasMore {
                            Button(store.loadingOlder ? "불러오는 중" : "이전 대화 300개 더 불러오기") {
                                Task { await store.loadMessages(room: room, older: true) }
                            }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                            .padding(.vertical, 8)
                            .disabled(store.loadingOlder)
                        }
                        ForEach(rows) { row in
                            BubbleRow(
                                row: row,
                                chatId: room.id,
                                maxBubbleWidth: max(220, feedWidth * 0.75),
                                highlighted: highlightedId == row.id,
                                onJump: jump(to:)
                            )
                            .id(row.id)
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                        .onAppear { atBottom = true }
                        .onDisappear { atBottom = false }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .background(CraftTheme.chatBg)
            .overlay(alignment: .bottomTrailing) {
                // 최신 메시지로 이동 (데스크 ScrollToBottomButton: 강조도 지운다). 아이폰은 맨 아래가 아닐 때만 보인다
                if !atBottom && !rows.isEmpty {
                    Button {
                        highlightedId = nil
                        pendingJump = nil
                        withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(CraftTheme.textPrimary)
                            .frame(width: 36, height: 36)
                            .background(CraftTheme.surfaceElevated, in: Circle())
                            .overlay(Circle().stroke(CraftTheme.borderStrong, lineWidth: 1))
                            .shadow(color: CraftTheme.cardShadow, radius: 4, y: 2)
                    }
                    .accessibilityLabel("최신 메시지로 이동")
                    .padding(14)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { feedWidth = $0 }
            // 다른 방 entries 로 rows 를 채우지 않는다 (방 전환 직후 이전 방 메시지가 비치지 않게)
            .onChange(of: store.entries, initial: true) { _, e in
                rows = store.currentRoomID == room.id ? ChatLayout.rows(e) : []
            }
            // rows 가 갱신된 뒤에 스크롤해야 새 행 id 가 화면에 있다
            .onChange(of: rows.last?.id) { _, last in
                guard let last, !store.loadingOlder, pendingJump == nil else { return }
                if atBottom || rows.last?.entry.is_from_me == true {
                    proxy.scrollTo(last, anchor: .bottom)
                }
            }
            // 인용·검색 결과로 이동: 앞뒤 메시지를 합친 뒤 행이 갱신되면 그 메시지를 가운데로
            .onChange(of: rows) { _, _ in scrollToPendingJump(proxy) }
            .onChange(of: jumpNonce) { _, _ in scrollToPendingJump(proxy) }
            // 텍스트 모드에서 고른 이동을 말풍선으로 돌아왔을 때 마저 한다 (남아 있으면 자동 스크롤이 막힌다)
            .onAppear { scrollToPendingJump(proxy) }
        }
    }

    private func scrollToPendingJump(_ proxy: ScrollViewProxy) {
        guard let target = pendingJump, rows.contains(where: { $0.id == target }) else { return }
        pendingJump = nil
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
    }

    // MARK: 머리 메뉴 (데스크 대화창 머리 버튼 묶음: 전체다운로드 · 텍스트/말풍선 · N일 복사 · 전체복사 · 대화 내 검색 · 새로고침)

    private var bulkTargets: [Entry] { MobileStore.bulkDownloadTargets(mediaEntries) }

    /// 방을 열 때 최근 사진을 조용히 받아 말풍선에 바로 그린다 (말풍선 화면에서만, 데스크와 같음)
    private func startAutoPhotos() {
        if !textMode && room.channel != .mail && store.currentRoomID == room.id {
            store.startAutoPhotoDownload(room: room)
        }
    }

    private var headerMenu: some View {
        Menu {
            // 자동 처리·할 일·메모(데스크 오른쪽 패널)를 … 메뉴에서도 바로 연다
            Section {
                Button {
                    showInfo = true
                } label: {
                    Label(room.category == "client" ? "자동 처리 · 할 일 · 메모" : "할 일 · 메모", systemImage: "bolt.horizontal.circle")
                }
            }
            if !bulkTargets.isEmpty || bulkDownloading {
                Button {
                    Task { await downloadAllAttachments() }
                } label: {
                    Label(bulkDownloading ? bulkProgressText : "전체다운로드 (\(bulkTargets.count))", systemImage: "arrow.down.circle.fill")
                }
                .disabled(bulkDownloading)
            }
            Button {
                textMode.toggle()
            } label: {
                Label(textMode ? "말풍선" : "텍스트", systemImage: textMode ? "bubble.left.and.bubble.right" : "doc.text")
            }
            Section {
                Button {
                    Task { await copyMessages(all: false) }
                } label: {
                    Label("최근 \(copyDays)일 복사", systemImage: "doc.on.doc")
                }
                .disabled(copyBusy)
                Button {
                    daysText = String(copyDays)
                    showDaysPrompt = true
                } label: {
                    Label("복사 일수 바꾸기…", systemImage: "calendar")
                }
                .disabled(copyBusy)
                Button {
                    Task { await copyMessages(all: true) }
                } label: {
                    Label("전체복사", systemImage: "doc.on.doc.fill")
                }
                .disabled(copyBusy)
            }
            Section {
                Button {
                    if searchOpen {
                        closeSearch()
                    } else {
                        searchOpen = true
                        // 검색칸이 그려진 뒤에 포커스를 준다
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(150))
                            searchFocused = true
                        }
                    }
                } label: {
                    Label(searchOpen ? "대화 내 검색 닫기" : "대화 내 검색", systemImage: "magnifyingglass")
                }
                Button {
                    Task { await store.loadMessages(room: room) }
                } label: {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
            }
            // 크몽 등 외부 대화 붙여넣기 복원 (데스크와 같은 조건: 관리자)
            if store.isAdmin {
                Section {
                    Button {
                        restoreOpen = true
                    } label: {
                        Label("복원", systemImage: "square.and.arrow.down.on.square")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("대화 메뉴")
    }

    // MARK: 대화 내 검색 (데스크 inChatSearchBar: 200ms 뒤 검색, 결과는 시간순, 처음엔 가장 최근 결과)

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundColor(CraftTheme.textMuted)
            TextField("현재 대화 내용 검색…", text: $searchQuery)
                .font(.system(size: 14))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { moveSearch(1) }
                .onChange(of: searchQuery) { _, q in runSearch(q) }
            if searchLoading {
                ProgressView().controlSize(.small)
            } else {
                Text(searchHits.isEmpty ? "0 / 0" : "\(searchIndex + 1) / \(searchHits.count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(CraftTheme.textSecondary)
            }
            Button("↑") { moveSearch(-1) }
                .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                .disabled(searchHits.isEmpty)
                .accessibilityLabel("이전 결과")
            Button("↓") { moveSearch(1) }
                .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                .disabled(searchHits.isEmpty)
                .accessibilityLabel("다음 결과")
            Button("✕") { closeSearch() }
                .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                .accessibilityLabel("검색 닫기")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(CraftTheme.titlebarBg)
        .overlay(alignment: .bottomLeading) {
            if !searchError.isEmpty {
                Text(searchError)
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.badgeRed)
                    .padding(.horizontal, 12)
                    .offset(y: 14)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(CraftTheme.border).frame(height: 1) }
    }

    private func closeSearch() {
        searchTask?.cancel()
        searchOpen = false
        searchFocused = false
        searchQuery = ""
        searchHits = []
        searchIndex = 0
        searchError = ""
        searchLoading = false
        highlightedId = nil
    }

    private func runSearch(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchHits = []
            searchIndex = 0
            searchError = ""
            searchLoading = false
            highlightedId = nil
            return
        }
        searchLoading = true
        searchError = ""
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            do {
                let result = try await store.searchInChat(room: room, query: trimmed)
                if Task.isCancelled { return }
                searchHits = result.hits
                searchIndex = max(0, result.hits.count - 1)
                searchError = result.error ?? ""
                if let hit = activeHit { jump(to: hit.id) }
            } catch {
                if !Task.isCancelled { searchError = error.localizedDescription }
            }
            if !Task.isCancelled { searchLoading = false }
        }
    }

    private var activeHit: SearchHit? {
        guard searchHits.indices.contains(searchIndex) else { return nil }
        return searchHits[searchIndex]
    }

    private func moveSearch(_ delta: Int) {
        guard !searchHits.isEmpty else { return }
        searchIndex = (searchIndex + delta + searchHits.count) % searchHits.count
        if let hit = activeHit { jump(to: hit.id) }
    }

    /// 인용(↪)·검색 결과로 이동. 화면에 없으면 앞뒤 60개를 받아 합친다 (데스크 jumpToMessage)
    private func jump(to messageId: String) {
        Task {
            let ok = await store.loadAround(room: room, messageId: messageId)
            if ok {
                highlightedId = messageId
                // 메일 방은 MailFeedView 가 jumpNonce 로 스크롤한다
                if room.channel != .mail { pendingJump = messageId }
                jumpNonce += 1
            } else {
                store.showToast("원본 메시지를 찾지 못했습니다", style: .error)
            }
        }
    }

    // MARK: 복사 · 전체다운로드 (데스크 copyMessages · downloadAllAttachments 와 같은 문구)

    private func copyMessages(all: Bool) async {
        guard !copyBusy else { return }
        copyBusy = true
        defer { copyBusy = false }
        let days = copyDays
        store.showToast(all ? "전체 대화 복사 중…" : "최근 \(days)일 대화 복사 중…", style: .loading)
        do {
            guard let out = try await store.exportText(room: room, all: all, days: days) else {
                store.showToast("복사할 대화가 없습니다", style: .info)
                return
            }
            UIPasteboard.general.string = out.text
            store.showToast(all ? "전체 대화 \(out.count)건 복사 완료" : "최근 \(days)일 대화 \(out.count)건 복사 완료")
        } catch is CancellationError {
            store.hideToast()
        } catch {
            store.showToast(error.localizedDescription, style: .error)
        }
    }

    private func downloadAllAttachments() async {
        let batch = bulkTargets
        guard !batch.isEmpty, !bulkDownloading else { return }
        bulkDownloading = true
        defer {
            bulkDownloading = false
            bulkProgressText = ""
        }
        var okCount = 0
        var failCount = 0
        for (idx, entry) in batch.enumerated() {
            guard store.currentRoomID == room.id else { break }
            bulkProgressText = "다운 \(idx + 1)/\(batch.count)"
            do {
                let media = try await store.attachments.download(chatId: room.id, messageId: entry.id)
                if media.partial == true {
                    failCount += 1
                } else {
                    okCount += 1
                    store.updateAttachmentPath(roomId: room.id, messageId: entry.id, path: media.path)
                }
            } catch {
                failCount += 1
            }
        }
        if failCount > 0 {
            store.showToast("첨부 \(okCount)개 완료 · \(failCount)개 실패", style: .error)
        } else {
            store.showToast("미다운로드 첨부 \(okCount)개 모두 다운로드 완료")
        }
    }

    /// 확인창 문구: 200자 넘으면 앞 200자 + 전체 글자 수
    static func preview(_ text: String) -> String {
        text.count > 200 ? String(text.prefix(200)) + "… (전체 \(text.count)자)" : text
    }

    /// 대화창 머리: 채널 배지 · 방 이름 · 분류 배지 / "N명 · 메시지 N개"
    private var header: some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                ChannelBadge(channel: room.channel, size: 20)
                Text(room.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1)
                if let label = room.categoryLabel {
                    Text(label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(room.category == "client" ? CraftTheme.badgeBlueText : CraftTheme.badgeGreenText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            room.category == "client" ? CraftTheme.badgeBlueBg : CraftTheme.badgeGreenBg,
                            in: RoundedRectangle(cornerRadius: 4)
                        )
                }
            }
            HStack(spacing: 4) {
                // 메시지 수·동기화 표시는 이 방이 store 의 현재 방일 때만 (방 전환 직후 이전 방 값이 보이지 않게)
                let isCurrent = store.currentRoomID == room.id
                Text("\(room.member_count)명 · 메시지 \(isCurrent ? max(store.totalMessages, store.entries.count) : 0)개")
                if bulkDownloading {
                    Text("· \(bulkProgressText)").foregroundColor(CraftTheme.accent)
                } else if !mediaEntries.isEmpty {
                    Text("· 첨부 \(mediaEntries.filter(\.isDownloaded).count)/\(mediaEntries.count)")
                }
                if isCurrent && store.syncPending {
                    Text("· 동기화 중…").foregroundColor(CraftTheme.accent)
                }
            }
            .font(.system(size: 11.5))
            .foregroundColor(CraftTheme.textSecondary)
            .lineLimit(1)
        }
    }

    /// 하단: 카톡 작성창(관리자·카톡 방), 메일 답장창(관리자·메일 방), 문자 방 읽기 전용 안내
    @ViewBuilder private var bottomBar: some View {
        if store.isAdmin && room.canSendKakao {
            composer
        } else if room.channel == .mail && store.isAdmin {
            MailComposerBar(room: room, replyTo: $mailReplyTo)
                .id(room.id)
        } else if room.channel == .sms {
            HStack(spacing: 6) {
                ChannelBadge(channel: room.channel, size: 15)
                Text("문자 방은 읽기 전용 · 답장은 아이폰 메시지 앱에서")
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textMuted)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(CraftTheme.surfaceElevated)
            .overlay(alignment: .top) { Rectangle().fill(CraftTheme.border).frame(height: 1) }
        }
    }

    /// 데스크 DeskComposerBar 모양. 발송은 보내기 버튼 → 확인창 경로로만 간다
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !sendError.isEmpty {
                Text(sendError)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.badgeRed)
                    .textSelection(.enabled)
                    .padding(.horizontal, 4)
            }
            if !sendWarning.isEmpty {
                Text(sendWarning)
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.badgeAmberText)
                    .padding(.horizontal, 4)
            }
            VStack(spacing: 6) {
                // 엔터는 줄바꿈만 한다
                TextField("\(room.name)에게 답변 입력…", text: $draft, axis: .vertical)
                    .font(.system(size: 15))
                    .foregroundColor(CraftTheme.textPrimary)
                    .lineLimit(1...5)
                    .padding(.vertical, 4)
                HStack(spacing: 6) {
                    ChannelBadge(channel: .kakao, size: 15)
                    Text("카카오톡으로 보냄")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                    Text("· 발송 전 확인창")
                        .font(.system(size: 11))
                        .foregroundColor(CraftTheme.textMuted)
                        .lineLimit(1)
                    Spacer()
                    Button(store.sending ? "보내는 중" : "보내기") {
                        pendingText = draft
                        confirmSend = true
                    }
                    .buttonStyle(CraftPrimaryButtonStyle(compact: true))
                    .disabled(store.sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(CraftTheme.borderStrong, lineWidth: 1))
            .shadow(color: CraftTheme.cardShadow, radius: 2, y: 1)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(CraftTheme.chatBg)
        .overlay(alignment: .top) { Rectangle().fill(CraftTheme.border).frame(height: 1) }
    }

    /// 확인창의 "보내기" 에서만 호출된다
    private func send() {
        let text = pendingText
        sendError = ""
        sendWarning = ""
        Task {
            switch await store.send(room: room, text: text) {
            case .sent:
                // 발송 중에 새로 쓴 글은 지우지 않는다
                if draft == text { draft = "" }
            case .failed(let message):
                sendError = message
            case .unknown:
                // 서버는 확실한 실패도 500 으로 주므로 글은 남긴다. 다시 보내도 확인창을 거친다
                sendWarning = "보냈는지 확인하지 못했어요. 대화에 보이면 글을 지우고, 안 보이면 다시 보내 주세요."
            }
        }
    }
}

/// 데스크 BubbleFeedView 모양의 말풍선 한 줄
private struct BubbleRow: View {
    @EnvironmentObject var store: MobileStore
    @EnvironmentObject var presenter: MediaPresenter
    let row: ChatRow
    let chatId: String
    let maxBubbleWidth: CGFloat
    /// 검색·인용 이동으로 고른 메시지 (주황 테두리)
    let highlighted: Bool
    let onJump: (String) -> Void

    var body: some View {
        let e = row.entry
        VStack(alignment: e.is_from_me ? .trailing : .leading, spacing: 3) {
            if row.showDate, let d = row.date {
                Text(DateText.dayLabel.string(from: d))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(CraftTheme.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(CraftTheme.surfaceMuted, in: Capsule())
                    .overlay(Capsule().stroke(CraftTheme.border, lineWidth: 1))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            if e.type == "system" {
                Text(e.text.isEmpty ? "[\(e.type)]" : MessageText.normalized(e.text))
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            } else {
                if row.showSender {
                    Text(e.senderDisplay)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(CraftTheme.textSecondary)
                        .padding(.leading, 4)
                        .padding(.top, 6)
                }
                bubble(e)
                    .frame(maxWidth: maxBubbleWidth, alignment: e.is_from_me ? .trailing : .leading)
                if row.showTime {
                    // 시각은 말풍선 밖 아래
                    Text(row.date.map { DateText.time.string(from: $0) } ?? "")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(CraftTheme.textMuted)
                        .padding(.horizontal, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: e.is_from_me ? .trailing : .leading)
        .padding(.top, 3)
    }

    private func bubble(_ e: Entry) -> some View {
        let textColor = e.is_from_me ? CraftTheme.bubbleOutText : CraftTheme.textPrimary
        let body = e.bubbleText
        return VStack(alignment: .leading, spacing: 4) {
            if let quote = e.reply {
                // 인용을 누르면 원문 메시지로 이동 (데스크 kakao-quote 링크)
                Button {
                    onJump(quote.messageId)
                } label: {
                    Text("↪ \(quote.senderName ?? "원문"): \(Self.clippedQuote(quote.text))")
                        .font(.system(size: 12))
                        .foregroundColor(CraftTheme.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .accessibilityHint("원문 메시지로 이동")
            }
            if e.is_deleted == true {
                Text("삭제됨 · 원문 보존")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.badgeRed)
            }
            if e.is_edited == true {
                Text("수정됨")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textMuted)
            }
            if !body.isEmpty {
                Text(body)
                    .font(.system(size: 15))
                    .foregroundColor(textColor)
                    .textSelection(.enabled)
            }
            if e.hasMedia {
                AttachmentBlock(chatId: chatId, entry: e)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(e.is_from_me ? CraftTheme.bubbleOut : CraftTheme.bubbleIn, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    highlighted ? CraftTheme.highlight : (e.is_from_me ? CraftTheme.bubbleOutBorder : CraftTheme.bubbleInBorder),
                    lineWidth: highlighted ? 2 : 1
                )
        )
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button {
                UIPasteboard.general.string = Self.copyText(e)
            } label: {
                Label("복사", systemImage: "doc.on.doc")
            }
            // 첨부 메뉴 (데스크 MediaActions.menu. 맥 전용 'Finder에서 보기·경로 복사'는 뺐다)
            if e.hasMedia {
                let canGet = e.isDownloaded || e.hasDownloadUrl
                Button { media(.primary, e) } label: {
                    Label(e.isPhoto ? "크게 보기" : "열기", systemImage: e.isPhoto ? "photo" : "doc")
                }
                .disabled(!canGet)
                Button { media(.share, e) } label: { Label("공유", systemImage: "square.and.arrow.up") }
                    .disabled(!canGet)
                if e.isPhoto {
                    Button { media(.copyImage, e) } label: { Label("사진 복사", systemImage: "doc.on.clipboard") }
                        .disabled(!canGet)
                }
                Button { media(e.isDownloaded ? .redownload : .download, e) } label: {
                    Label(e.isDownloaded ? "다시 다운로드" : "다운로드", systemImage: "arrow.down.circle")
                }
                .disabled(!e.hasDownloadUrl)
            }
        }
    }

    private func media(_ kind: MediaActions.Kind, _ e: Entry) {
        MediaActions.perform(kind, store: store, presenter: presenter, chatId: chatId, entry: e)
    }

    /// 인용 한 줄: 줄바꿈을 공백으로, 90자 넘으면 89자 + …
    static func clippedQuote(_ text: String) -> String {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ")
        return flat.count > 90 ? String(flat.prefix(89)) + "…" : flat
    }

    /// 복사할 글: 본문, 첨부만 있으면 [첨부 이름]
    static func copyText(_ e: Entry) -> String {
        let body = e.bubbleText
        if e.hasMedia { return body.isEmpty ? "[\(e.mediaTitle)]" : body + "\n[\(e.mediaTitle)]" }
        return body
    }
}
