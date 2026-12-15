import SwiftUI

/// 검색 탭 (데스크 GlobalSearchModal): 대화방 · 메시지 · 고객 메모 통합 검색. 메시지를 누르면 그 방 그 메시지로 이동
struct SearchTabView: View {
    @EnvironmentObject var store: MobileStore
    @State private var query = ""
    @State private var loading = false
    @State private var error = ""
    @State private var response: GlobalSearchResponse?
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var matchingRooms: [Room] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return Array(store.rooms.filter { $0.name.localizedCaseInsensitiveContains(q) }.prefix(8))
    }

    var body: some View {
        let rooms = matchingRooms
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                Rectangle().fill(CraftTheme.border).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !error.isEmpty {
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundColor(CraftTheme.badgeRed)
                        }
                        if !rooms.isEmpty {
                            sectionHeader("대화방 (\(rooms.count))")
                            ForEach(rooms) { room in
                                resultButton { Task { await store.openRoom(room.id) } } content: {
                                    HStack {
                                        Text(room.name)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(CraftTheme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(room.stageEnum.title)
                                            .font(.system(size: 12))
                                            .foregroundColor(CraftTheme.textSecondary)
                                    }
                                }
                            }
                        }
                        if let resp = response {
                            if !resp.messages.isEmpty {
                                sectionHeader("메시지 (\(resp.messages.count)\(resp.truncated == true ? "+" : ""))")
                                ForEach(resp.messages.prefix(40)) { hit in
                                    resultButton { Task { await store.openRoom(hit.chatId, messageId: hit.id) } } content: {
                                        messageHit(hit)
                                    }
                                }
                            }
                            if !resp.memos.isEmpty {
                                sectionHeader("고객 메모 (\(resp.memos.count))")
                                ForEach(resp.memos) { memo in
                                    resultButton { Task { await store.openRoom(memo.chatId) } } content: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(roomName(memo.chatId))
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(CraftTheme.accent)
                                            Text(memo.snippet)
                                                .font(.system(size: 13))
                                                .foregroundColor(CraftTheme.textPrimary)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            if rooms.isEmpty && resp.messages.isEmpty && resp.memos.isEmpty && error.isEmpty {
                                Text("검색 결과가 없습니다.")
                                    .font(.system(size: 13))
                                    .foregroundColor(CraftTheme.textMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 24)
                            }
                        } else if rooms.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("검색어를 입력하면 대화방, 캐시된 메시지, 메모를 한 번에 찾습니다.")
                                .font(.system(size: 13))
                                .foregroundColor(CraftTheme.textMuted)
                                .frame(maxWidth: .infinity)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 24)
                        }
                    }
                    .padding(14)
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .background(CraftTheme.windowBg)
            .navigationTitle("통합 검색")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundColor(CraftTheme.textMuted)
            TextField("대화방 · 메시지 · 메모 통합 검색 (2글자 이상)", text: $query)
                .font(.system(size: 14))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onChange(of: query) { _, q in scheduleSearch(q) }
            if loading { ProgressView().controlSize(.small) }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(CraftTheme.textMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("검색어 지우기")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
        .padding(12)
        .background(CraftTheme.titlebarBg)
    }

    private func messageHit(_ hit: SearchHit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(roomName(hit.chatId))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(CraftTheme.accent)
                    .lineLimit(1)
                Text("· \(hit.isFromMe ? "나" : (hit.senderName ?? "상대"))")
                    .font(.system(size: 12))
                    .foregroundColor(CraftTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text(String(hit.timestamp.prefix(16).replacingOccurrences(of: "T", with: " ")))
                    .font(.system(size: 11))
                    .foregroundColor(CraftTheme.textMuted)
            }
            Text(hit.snippet.isEmpty ? hit.text : hit.snippet)
                .font(.system(size: 13))
                .foregroundColor(CraftTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func roomName(_ chatId: String) -> String {
        store.rooms.first(where: { $0.id == chatId })?.name ?? chatId
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(CraftTheme.textSecondary)
            .padding(.top, 4)
    }

    private func resultButton<Content: View>(_ action: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 220ms 뒤 검색, 2글자 미만이면 안내만 (데스크 scheduleSearch)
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
                let resp = try await store.globalSearch(trimmed)
                if Task.isCancelled { return }
                response = resp
                error = resp.error ?? ""
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { loading = false }
        }
    }
}
