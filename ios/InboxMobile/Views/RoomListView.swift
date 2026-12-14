import SwiftUI

enum RoomFilter: String, CaseIterable, Identifiable {
    case all = "전체"
    case client = "고객"
    case unread = "안읽음"
    var id: String { rawValue }
}

struct RoomListView: View {
    @EnvironmentObject var store: MobileStore
    @State private var filter: RoomFilter = .client
    @State private var query = ""
    @State private var showSettings = false

    private var visible: [Room] {
        store.rooms.filter { room in
            switch filter {
            case .all: break
            case .client: if !room.isClient { return false }
            case .unread: if room.unread_count == 0 { return false }
            }
            return query.isEmpty || room.name.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        // 필터 결과는 한 번만 계산한다
        let v = visible
        NavigationStack {
            List(v) { room in
                NavigationLink(value: room) {
                    // Room 의 == 는 id 만 비교하므로 바뀌는 값은 따로 넘겨야 행이 다시 그려진다
                    RoomRow(room: room, unread: room.unread_count, preview: room.last_message_preview, at: room.last_message_at)
                }
            }
            .listStyle(.plain)
            .navigationTitle("인박스")
            .navigationDestination(for: Room.self) { ChatView(room: $0) }
            .searchable(text: $query, prompt: "방 이름")
            .refreshable { await store.loadRooms() }
            .safeAreaInset(edge: .top) {
                VStack(spacing: 0) {
                    if !store.issue.isEmpty { IssueBanner(text: store.issue) }
                    Picker("필터", selection: $filter) {
                        ForEach(RoomFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.top, store.issue.isEmpty ? 0 : 6)
                    .padding(.bottom, 6)
                }
                .background(.bar)
            }
            .overlay {
                if v.isEmpty { ContentUnavailableView("방이 없어요", systemImage: "tray") }
            }
            .toolbar {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("설정")
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .task {
                // 목록 화면이 떠 있는 동안 먼저 한 번 받고, 이후 15초마다 새로 받는다
                while !Task.isCancelled {
                    await store.loadRooms()
                    try? await Task.sleep(for: .seconds(15))
                    if Task.isCancelled { break }
                }
            }
        }
    }
}

private struct RoomRow: View {
    let room: Room
    let unread: Int
    let preview: String?
    let at: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(room.name.prefix(1)))
                .font(.headline)
                .frame(width: 40, height: 40)
                .background(Color(red: 0.98, green: 0.88, blue: 0), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(room.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(DateText.relative(at)).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(MessageText.normalized(preview ?? ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    if unread > 0 {
                        Text("\(unread)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.red, in: Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// 서버·연결 오류를 화면 위에 한 줄로 보여준다 (서버 메시지 그대로)
struct IssueBanner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .lineLimit(1)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange)
    }
}
