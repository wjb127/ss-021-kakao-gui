import SwiftUI
import AppKit

struct ChatPaneView: View {
    @ObservedObject var inbox: InboxStore
    let room: Room
    let onOpenRestore: () -> Void

    @AppStorage("desk.copyDays") private var copyDays: Int = 2
    @State private var copyDaysText = ""
    @State private var copyBusy = false
    @State private var bulkDownloading = false
    @State private var bulkProgressText = ""

    // In-chat search state
    @State private var searchQuery = ""
    @State private var searchHits: [SearchHit] = []
    @State private var searchIndex = 0
    @State private var searchLoading = false
    @State private var searchError = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var highlightedId: String?

    private var sortedEntries: [Entry] {
        inbox.entries.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
    }

    private var mediaEntries: [Entry] {
        sortedEntries.filter { $0.hasMedia }
    }

    private var downloadedCount: Int {
        mediaEntries.filter { !($0.localFilePath ?? "").isEmpty }.count
    }

    private var downloadableEntries: [Entry] {
        mediaEntries
            .filter { ($0.localFilePath ?? "").isEmpty && $0.hasDownloadUrl }
            .sorted { $0.timestamp > $1.timestamp }
    }

    private var activeHit: SearchHit? {
        guard !searchHits.isEmpty, searchIndex >= 0, searchIndex < searchHits.count else { return nil }
        return searchHits[searchIndex]
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(CraftTheme.border)

            if inbox.inChatSearchOpen {
                inChatSearchBar
                Divider().overlay(CraftTheme.border)
            }

            if inbox.textMode {
                PlainTextFeedView(room: room, entries: sortedEntries) {
                    inbox.textMode = false
                }
            } else {
                bubbleFeed
            }

            // 외부 묶음(크몽·숨고)을 고른 동안에는 카톡 작성창을 띄우지 않는다 (MainWindowView 분기에 더한 이중 차단)
            if inbox.admin && !room.id.hasPrefix("manual_") && inbox.selectedExternal == nil {
                DeskComposerBar(inbox: inbox, room: room)
                    .id(room.id)
            }
        }
        .background(CraftTheme.chatBg)
        .onChange(of: room.id) { _ in
            searchQuery = ""
            searchHits = []
            searchIndex = 0
            searchError = ""
            highlightedId = nil
        }
        .onChange(of: inbox.copyTrigger) { trigger in
            guard let trigger else { return }
            switch trigger {
            case .all:
                Task { await copyMessages(all: true, days: copyDays) }
            case .recent:
                Task { await copyMessages(all: false, days: copyDays) }
            }
        }
    }

    // MARK: - Header & Power Action Toolbar

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(room.safeName)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(CraftTheme.textPrimary)
                        .lineLimit(1)
                    if let catLabel = room.categoryLabel {
                        Text(catLabel)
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
                HStack(spacing: 5) {
                    Text("\(room.member_count)명")
                    Text("·")
                    Text("메시지 \(max(inbox.totalMessages, sortedEntries.count))개")
                    if !mediaEntries.isEmpty {
                        Text("·")
                        Text("첨부 \(downloadedCount)/\(mediaEntries.lengthCompat)")
                    }
                    if inbox.syncPending {
                        Text("· 동기화 중…")
                            .foregroundColor(CraftTheme.accent)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundColor(CraftTheme.textSecondary)
                .lineLimit(1)
            }
            // 창이 좁으면 왼쪽 제목·정보가 먼저 줄어들고 오른쪽 버튼 글자는 잘리지 않는다
            .layoutPriority(0)

            Spacer(minLength: 8)

            // Power Action Toolbar
            HStack(spacing: 6) {
                if !downloadableEntries.isEmpty || bulkDownloading {
                    Button {
                        Task { await downloadAllAttachments() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.circle.fill")
                            Text(bulkDownloading
                                 ? bulkProgressText
                                 : "전체다운로드 (\(min(downloadableEntries.count, 20)))")
                        }
                    }
                    .buttonStyle(CraftPrimaryButtonStyle())
                    .disabled(bulkDownloading)
                    .help("미다운로드 첨부 최대 20개 순차 다운로드")
                }

                Button {
                    inbox.textMode.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: inbox.textMode ? "bubble.left.and.bubble.right" : "doc.text")
                        Text(inbox.textMode ? "말풍선" : "텍스트")
                    }
                }
                .buttonStyle(CraftSecondaryButtonStyle(active: inbox.textMode))
                .help("텍스트 뷰 전환 (⌘T)")

                // N일 복사 + 전체복사 그룹
                HStack(spacing: 2) {
                    HStack(spacing: 2) {
                        TextField("", text: $copyDaysText)
                            .textFieldStyle(.plain)
                            .onAppear { copyDaysText = String(copyDays) }
                            .onChange(of: copyDaysText) { raw in
                                // 숫자만 남기고 바로 반영 (Enter 없이도 일복사에 적용)
                                let digits = String(raw.filter(\.isNumber).prefix(4))
                                if digits != raw { copyDaysText = digits; return }
                                if let n = Int(digits), n > 0 { copyDays = n }
                            }
                            .onSubmit { if Int(copyDaysText) != nil { Task { await copyMessages(all: false, days: copyDays) } } }
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .frame(width: 34)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(CraftTheme.border, lineWidth: 1))

                    Button("일복사") {
                        Task { await copyMessages(all: false, days: copyDays) }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .disabled(copyBusy || Int(copyDaysText) == nil || !(1...3650).contains(copyDays))
                    .help("최근 \(copyDays)일치 대화 복사 (⌘⌥C)")

                    Rectangle().fill(CraftTheme.border).frame(width: 1, height: 14)

                    Button("전체복사") {
                        Task { await copyMessages(all: true, days: copyDays) }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(CraftTheme.textPrimary)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .disabled(copyBusy)
                    .help("저장된 전체 대화 복사 (⌘⇧C)")
                }
                .padding(2)
                .background(CraftTheme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))

                Button {
                    inbox.inChatSearchOpen.toggle()
                    if !inbox.inChatSearchOpen {
                        searchQuery = ""
                        searchHits = []
                        highlightedId = nil
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(CraftIconButtonStyle(active: inbox.inChatSearchOpen))
                .help("대화 내 검색 (⌘F)")

                Button {
                    Task { await inbox.read(room.id, showSpinner: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(CraftIconButtonStyle())
                .help("현재 대화 새로고침")

                if inbox.admin {
                    Button("복원") {
                        onOpenRestore()
                    }
                    .buttonStyle(CraftSecondaryButtonStyle())
                    .help("크몽 등 외부 대화 붙여넣기 복원")
                }
            }
            // 버튼 묶음은 본래 너비를 유지한다 (좁은 창에서 "전체다…", "일" 처럼 잘리던 문제)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(CraftTheme.chatBg)
    }

    // MARK: - In-Chat Search Bar

    private var inChatSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundColor(CraftTheme.textMuted)
            TextField("현재 대화 내용 검색…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .onChange(of: searchQuery) { q in
                    runInChatSearch(q)
                }
                .onSubmit {
                    moveSearch(1)
                }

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
            Button("↓") { moveSearch(1) }
                .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                .disabled(searchHits.isEmpty)
            Button("✕") {
                inbox.inChatSearchOpen = false
                searchQuery = ""
                searchHits = []
                highlightedId = nil
            }
            .buttonStyle(CraftSecondaryButtonStyle(compact: true))

            if !searchError.isEmpty {
                Text(searchError)
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.badgeRed)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(CraftTheme.titlebarBg)
    }

    // MARK: - Bubble Feed

    private var bubbleFeed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if inbox.hasMore {
                        Button("이전 대화 300개 더 불러오기") {
                            Task { await inbox.read(room.id, older: true) }
                        }
                        .buttonStyle(CraftSecondaryButtonStyle())
                        .padding(.top, 8)
                    }

                    if inbox.messagesLoading && sortedEntries.isEmpty {
                        ProgressView("메시지를 불러오는 중…")
                            .padding(.vertical, 48)
                    } else if sortedEntries.isEmpty {
                        Text("표시할 메시지가 없습니다")
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textMuted)
                            .padding(.vertical, 48)
                    } else {
                        let list = sortedEntries
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                            let prev = index > 0 ? list[index - 1] : nil
                            let showDate = prev == nil || prev?.dateKey != entry.dateKey
                            let showSender = !entry.is_from_me && entry.type != "system" &&
                                (prev == nil || prev?.senderDisplay != entry.senderDisplay || prev?.is_from_me != entry.is_from_me || showDate)

                            if showDate {
                                Text(entry.displayDateLabel)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(CraftTheme.textSecondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 4)
                                    .background(CraftTheme.surfaceMuted, in: Capsule())
                                    .overlay(Capsule().stroke(CraftTheme.border, lineWidth: 1))
                                    .padding(.vertical, 6)
                            }

                            if entry.type == "system" {
                                Text(entry.text.isEmpty ? "[\(entry.type)]" : entry.text)
                                    .font(.system(size: 11))
                                    .foregroundColor(CraftTheme.textMuted)
                                    .padding(.vertical, 2)
                                    .id(entry.id)
                            } else {
                                messageRow(entry, showSender: showSender, proxy: proxy)
                                    .id(entry.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .background(CraftTheme.chatBg)
            .onChange(of: sortedEntries.last?.id) { lastId in
                guard highlightedId == nil, let lastId else { return }
                proxy.scrollTo(lastId, anchor: .bottom)
            }
            .onChange(of: inbox.jumpTarget?.nonce) { _ in
                guard let target = inbox.jumpTarget, target.roomId == room.id else { return }
                Task {
                    let ok = await inbox.loadAround(roomId: room.id, messageId: target.messageId)
                    if ok {
                        highlightedId = target.messageId
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(target.messageId, anchor: .center)
                        }
                    } else {
                        inbox.showToast("원본 메시지를 찾지 못했습니다")
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let lastId = sortedEntries.last?.id {
                    Button {
                        highlightedId = nil
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(CraftTheme.textPrimary)
                            .frame(width: 32, height: 32)
                            .background(CraftTheme.surfaceElevated, in: Circle())
                            .overlay(Circle().stroke(CraftTheme.borderStrong, lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help("최신 메시지로 이동")
                    .padding(14)
                }
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ entry: Entry, showSender: Bool, proxy: ScrollViewProxy) -> some View {
        let isHighlighted = highlightedId == entry.id || activeHit?.id == entry.id
        VStack(alignment: entry.is_from_me ? .trailing : .leading, spacing: 3) {
            if showSender {
                Text(entry.senderDisplay)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(CraftTheme.textSecondary)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
            }

            HStack(alignment: .bottom, spacing: 6) {
                if entry.is_from_me {
                    Spacer(minLength: 90)
                    Text(entry.displayTime)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(CraftTheme.textMuted)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if let quote = entry.reply {
                        Button {
                            Task {
                                let ok = await inbox.loadAround(roomId: room.id, messageId: quote.messageId)
                                if ok {
                                    highlightedId = quote.messageId
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        proxy.scrollTo(quote.messageId, anchor: .center)
                                    }
                                } else {
                                    inbox.showToast("원본 메시지를 찾지 못했습니다")
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("↪ \(quote.senderName ?? "원문")")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(quote.text)
                                    .font(.system(size: 11.5))
                                    .lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                entry.is_from_me ? Color(hex: 0x1E3A2F, alpha: 0.08) : CraftTheme.surfaceMuted,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(CraftTheme.accent)
                                    .frame(width: 3)
                                    .clipShape(RoundedRectangle(cornerRadius: 2))
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(CraftTheme.textSecondary)
                    }

                    if entry.is_deleted == true {
                        Text("삭제됨 · 원문 보존")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(CraftTheme.badgeRed)
                    }
                    if entry.is_edited == true {
                        Text("수정됨")
                            .font(.system(size: 10.5))
                            .foregroundColor(CraftTheme.textMuted)
                    }

                    if !entry.text.isEmpty || !entry.hasMedia {
                        Text(entry.text.isEmpty ? "[\(entry.mediaLabel)]" : entry.text)
                            .font(.system(size: 13))
                            .foregroundColor(entry.is_from_me ? CraftTheme.bubbleOutText : CraftTheme.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if entry.hasMedia {
                        AttachmentCardView(inbox: inbox, room: room, entry: entry)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    entry.is_from_me ? CraftTheme.bubbleOut : CraftTheme.bubbleIn,
                    in: RoundedRectangle(cornerRadius: 12)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(
                            isHighlighted ? Color(hex: 0xF59E0B) : (entry.is_from_me ? CraftTheme.bubbleOutBorder : CraftTheme.bubbleInBorder),
                            lineWidth: isHighlighted ? 2 : 1
                        )
                )

                if !entry.is_from_me {
                    Text(entry.displayTime)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(CraftTheme.textMuted)
                    Spacer(minLength: 90)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: entry.is_from_me ? .trailing : .leading)
    }

    // MARK: - Actions

    private func downloadAllAttachments() async {
        let batch = Array(downloadableEntries.prefix(20))
        guard !batch.isEmpty, !bulkDownloading else { return }
        bulkDownloading = true
        defer {
            bulkDownloading = false
            bulkProgressText = ""
        }
        var okCount = 0
        var failCount = 0
        for (idx, entry) in batch.enumerated() {
            guard inbox.selected == room.id else { break }
            bulkProgressText = "다운 \(idx + 1)/\(batch.count)"
            do {
                let data = try await inbox.request(
                    "/api/download-attachment",
                    body: ["chatId": room.id, "messageId": entry.id],
                    timeout: 180
                )
                let media = try JSONDecoder().decode(DownloadedMedia.self, from: data)
                if media.partial == true {
                    failCount += 1
                } else {
                    okCount += 1
                    inbox.updateAttachmentPath(roomId: room.id, messageId: entry.id, path: media.path)
                }
            } catch {
                failCount += 1
            }
        }
        if failCount > 0 {
            inbox.showToast("첨부 \(okCount)개 완료 · \(failCount)개 실패")
        } else {
            inbox.showToast("미다운로드 첨부 \(okCount)개 모두 다운로드 완료")
        }
    }

    private func copyMessages(all: Bool, days: Int) async {
        struct ExportResp: Decodable {
            let messages: [Entry]
            let sourceLine: String
            let since: String?
        }
        guard !copyBusy else { return }
        copyBusy = true
        defer { copyBusy = false }
        do {
            let scope = all ? "all" : "recent"
            let encoded = room.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? room.id
            let data = try await inbox.request("/api/messages/export?chatId=\(encoded)&scope=\(scope)&days=\(days)")
            let result = try JSONDecoder().decode(ExportResp.self, from: data)
            guard inbox.selected == room.id else { return }

            var merged: [String: Entry] = [:]
            for e in inbox.entries + result.messages {
                merged[e.id] = e
            }
            let filtered = merged.values
                .filter { entry in result.since.map { entry.timestamp >= $0 } ?? true }
                .sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }

            guard !filtered.isEmpty else {
                inbox.showToast("복사할 대화가 없습니다")
                return
            }

            let lines = filtered.map { entry -> String in
                let sender = entry.is_from_me ? "나" : (entry.sender_name ?? "상대")
                let deleted = entry.is_deleted == true ? " (삭제됨, 원문 보존)" : ""
                let body = entry.text.isEmpty ? "[\(entry.type)]" : entry.text
                let localNote = entry.localFilePath.map { " [다운로드됨: \($0)]" } ?? ""
                return "[\(entry.timestamp)] \(sender)\(deleted): \(body)\(localNote)"
            }

            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(lines.joined(separator: "\n") + "\n\n" + result.sourceLine, forType: .string)
            inbox.showToast(all ? "전체 대화 \(filtered.count)건 복사됨" : "최근 \(days)일치 \(filtered.count)건 복사됨")
        } catch {
            inbox.showToast(error.localizedDescription)
        }
    }

    private func runInChatSearch(_ query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchHits = []
            searchIndex = 0
            searchError = ""
            highlightedId = nil
            return
        }
        searchLoading = true
        searchError = ""
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled { return }
            do {
                var comp = URLComponents()
                comp.queryItems = [
                    URLQueryItem(name: "q", value: trimmed),
                    URLQueryItem(name: "chatId", value: room.id)
                ]
                let data = try await inbox.request("/api/search?\(comp.percentEncodedQuery ?? "")")
                if Task.isCancelled { return }
                let resp = try JSONDecoder().decode(SearchResponse.self, from: data)
                searchHits = resp.messages.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
                searchIndex = max(0, searchHits.count - 1)
                searchError = resp.error ?? ""
                if let hit = activeHit {
                    let nonce = (inbox.jumpTarget?.nonce ?? 0) + 1
                    inbox.jumpTarget = (room.id, hit.id, nonce)
                }
            } catch {
                if !Task.isCancelled { searchError = error.localizedDescription }
            }
            searchLoading = false
        }
    }

    private func moveSearch(_ delta: Int) {
        guard !searchHits.isEmpty else { return }
        searchIndex = (searchIndex + delta + searchHits.count) % searchHits.count
        if let hit = activeHit {
            let nonce = (inbox.jumpTarget?.nonce ?? 0) + 1
            inbox.jumpTarget = (room.id, hit.id, nonce)
        }
    }
}

private extension Array {
    var lengthCompat: Int { count }
}
