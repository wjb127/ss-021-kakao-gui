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
        NavigationStack {
            List(visible) { room in
                NavigationLink(value: room) { RoomRow(room: room) }
            }
            .listStyle(.plain)
            .navigationTitle("인박스")
            .navigationDestination(for: Room.self) { ChatView(room: $0) }
            .searchable(text: $query, prompt: "방 이름")
            .refreshable { await store.loadRooms() }
            .safeAreaInset(edge: .top) {
                Picker("필터", selection: $filter) {
                    ForEach(RoomFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 6)
                .background(.bar)
            }
            .overlay {
                if visible.isEmpty { ContentUnavailableView("방이 없어요", systemImage: "tray") }
            }
            .toolbar {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .task {
                // 목록 화면이 떠 있는 동안 15초마다 새로 받는다
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    await store.loadRooms()
                }
            }
        }
    }
}

private struct RoomRow: View {
    let room: Room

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
                    Text(DateText.relative(room.last_message_at)).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(MessageText.normalized(room.last_message_preview ?? ""))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    if room.unread_count > 0 {
                        Text("\(room.unread_count)")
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
