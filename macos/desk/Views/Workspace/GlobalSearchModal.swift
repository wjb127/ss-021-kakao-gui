import SwiftUI

struct GlobalSearchModal: View {
    @ObservedObject var inbox: InboxStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var loading = false
    @State private var error = ""
    @State private var response: SearchResponse?
    @State private var searchTask: Task<Void, Never>?

    private var matchingRooms: [Room] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return inbox.rooms.filter { $0.safeName.localizedCaseInsensitiveContains(q) }.prefix(8).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundColor(CraftTheme.textMuted)
                AutoFocusSearchField(
                    text: $query,
                    placeholder: "대화방 · 메시지 · 메모 통합 검색 (2글자 이상)",
                    fontSize: 14,
                    focusNonce: 1,
                    onSubmit: { _ in },
                    onEscape: { dismiss() }
                )
                .frame(height: 24)
                .onChange(of: query) { q in
                    scheduleSearch(q)
                }
                if loading { ProgressView().controlSize(.small) }
                Button("닫기") { dismiss() }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(14)
            .background(CraftTheme.titlebarBg)

            Divider().overlay(CraftTheme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !error.isEmpty {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundColor(CraftTheme.badgeRed)
                    }

                    if !matchingRooms.isEmpty {
                        sectionHeader("대화방 (\(matchingRooms.count))")
                        ForEach(matchingRooms) { room in
                            Button {
                                inbox.selectRoom(room.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(room.safeName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Spacer()
                                    Text(room.stageEnum.title)
                                        .font(.system(size: 11))
                                        .foregroundColor(CraftTheme.textSecondary)
                                }
                                .padding(8)
                                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let resp = response {
                        if !resp.messages.isEmpty {
                            sectionHeader("메시지 (\(resp.messages.count)\(resp.truncated == true ? "+" : ""))")
                            ForEach(resp.messages.prefix(40)) { hit in
                                let roomName = inbox.rooms.first(where: { $0.id == hit.chatId })?.safeName ?? hit.chatId
                                Button {
                                    inbox.selectRoom(hit.chatId, jumpToMessageId: hit.id)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(roomName)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(CraftTheme.accent)
                                            Text("· \(hit.isFromMe ? "나" : (hit.senderName ?? "상대"))")
                                                .font(.system(size: 11))
                                                .foregroundColor(CraftTheme.textSecondary)
                                            Spacer()
                                            Text(String(hit.timestamp.prefix(16).replacingOccurrences(of: "T", with: " ")))
                                                .font(.system(size: 10.5))
                                                .foregroundColor(CraftTheme.textMuted)
                                        }
                                        Text(hit.snippet.isEmpty ? hit.text : hit.snippet)
                                            .font(.system(size: 12))
                                            .foregroundColor(CraftTheme.textPrimary)
                                            .lineLimit(2)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(9)
                                    .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !resp.memos.isEmpty {
                            sectionHeader("고객 메모 (\(resp.memos.count))")
                            ForEach(resp.memos) { memo in
                                let roomName = inbox.rooms.first(where: { $0.id == memo.chatId })?.safeName ?? memo.chatId
                                Button {
                                    inbox.selectRoom(memo.chatId)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(roomName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundColor(CraftTheme.accent)
                                        Text(memo.snippet)
                                            .font(.system(size: 12))
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(9)
                                    .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(CraftTheme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if matchingRooms.isEmpty && resp.messages.isEmpty && resp.memos.isEmpty && error.isEmpty {
                            Text("검색 결과가 없습니다.")
                                .font(.system(size: 13))
                                .foregroundColor(CraftTheme.textMuted)
                                .padding(.vertical, 24)
                        }
                    } else if matchingRooms.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("검색어를 입력하면 대화방, 캐시된 메시지, 메모를 한 번에 찾습니다.")
                            .font(.system(size: 12.5))
                            .foregroundColor(CraftTheme.textMuted)
                            .padding(.vertical, 24)
                    }
                }
                .padding(16)
            }
            .background(CraftTheme.windowBg)
        }
        .frame(width: 680, height: 500)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .bold))
            .foregroundColor(CraftTheme.textSecondary)
    }

    private func scheduleSearch(_ q: String) {
        searchTask?.cancel()
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            response = nil
            error = trimmed.isEmpty ? "" : "2글자 이상 입력하세요"
            loading = false
            return
        }
        loading = true
        error = ""
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 220_000_000)
            if Task.isCancelled { return }
            do {
                var comp = URLComponents()
                comp.queryItems = [URLQueryItem(name: "q", value: trimmed)]
                let data = try await inbox.request("/api/search?\(comp.percentEncodedQuery ?? "")")
                if Task.isCancelled { return }
                response = try JSONDecoder().decode(SearchResponse.self, from: data)
                error = response?.error ?? ""
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            loading = false
        }
    }
}
