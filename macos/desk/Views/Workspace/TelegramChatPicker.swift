import SwiftUI

/// 설정 > 텔레그램 수집 대화 고르기 (웹 components/TelegramChatPicker.tsx 와 같은 동작)
/// 체크 즉시 /api/telegram/chats 에 저장 → 수집기가 1분 안에 반영. 봇·구독 채널은 수집기가 목록에서 뺀다
struct TelegramChatPicker: View {
    @ObservedObject var inbox: InboxStore

    struct Chat: Decodable, Identifiable {
        let id: String
        let title: String
        let kind: String
        let lastAt: String?
        var allowed: Bool
    }
    struct Collector: Decodable { let running: Bool; let error: String }
    struct State: Decodable { var chats: [Chat]; let collector: Collector }

    @SwiftUI.State private var state: State?
    @SwiftUI.State private var query = ""
    @SwiftUI.State private var note = ""
    @SwiftUI.State private var saving = false

    private var shown: [Chat] {
        guard let state else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? state.chats : state.chats.filter { $0.title.lowercased().contains(q) }
        return list.filter(\.allowed) + list.filter { !$0.allowed }
    }

    private func day(_ iso: String?) -> String {
        guard let iso, let d = ISO8601DateFormatter().date(from: iso) else { return "" }
        let c = Calendar.current.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("텔레그램 수집 대화 (\(state?.chats.filter(\.allowed).count ?? 0)개)")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let c = state?.collector {
                    Text(c.running ? "수집기 동작 중" : (c.error == "unauthorized" ? "로그인 끊김" : "수집기 꺼짐"))
                        .font(.system(size: 11))
                        .foregroundColor(c.running ? .green : .orange)
                }
            }
            Text("체크한 대화만 인박스로 가져와요. 봇·구독 채널은 빠져 있어요. 처음 고른 대화는 최근 30일치를 가져와요")
                .font(.system(size: 11))
                .foregroundColor(CraftTheme.textSecondary)
            TextField("대화 이름 검색", text: $query)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { chat in
                        Toggle(isOn: Binding(get: { chat.allowed }, set: { _ in toggle(chat.id) })) {
                            HStack {
                                Text(chat.title).font(.system(size: 12)).lineLimit(1)
                                Spacer()
                                Text("\(chat.kind == "group" ? "그룹" : "1:1") \(day(chat.lastAt))")
                                    .font(.system(size: 11))
                                    .foregroundColor(CraftTheme.textSecondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(saving)
                        .padding(.vertical, 3)
                    }
                    if state != nil && shown.isEmpty {
                        Text(state?.chats.isEmpty == true ? "아직 수집기가 대화 목록을 올리지 않았어요." : "검색 결과가 없어요.")
                            .font(.system(size: 11))
                            .foregroundColor(CraftTheme.textSecondary)
                    }
                }
            }
            .frame(height: 180)
            if !note.isEmpty {
                Text(note).font(.system(size: 11)).foregroundColor(.red)
            }
        }
        .craftCard()
        .task { await load() }
    }

    private func load() async {
        do {
            state = try JSONDecoder().decode(State.self, from: await inbox.request("/api/telegram/chats"))
        } catch { note = "대화 목록을 불러오지 못했어요." }
    }

    private func toggle(_ id: String) {
        guard var next = state, !saving else { return }
        guard let i = next.chats.firstIndex(where: { $0.id == id }) else { return }
        next.chats[i].allowed.toggle()
        saving = true
        note = ""
        Task {
            do {
                _ = try await inbox.request("/api/telegram/chats", body: ["allow": next.chats.filter(\.allowed).map(\.id)])
                state = next
            } catch { note = "저장하지 못했어요. 다시 눌러 주세요." }
            saving = false
        }
    }
}
