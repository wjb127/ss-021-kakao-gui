import Foundation

struct ChatRow: Identifiable, Equatable {
    let entry: Entry
    let showDate: Bool
    let showSender: Bool
    let showTime: Bool
    var id: String { entry.id }
}

enum ChatLayout {
    private static func minute(_ e: Entry) -> String {
        e.date.map { DateText.minuteKey.string(from: $0) } ?? String(e.timestamp.prefix(16))
    }
    private static func day(_ e: Entry) -> String {
        e.date.map { DateText.dayKey.string(from: $0) } ?? String(e.timestamp.prefix(10))
    }
    private static func sameGroup(_ a: Entry, _ b: Entry) -> Bool {
        a.is_from_me == b.is_from_me && a.senderDisplay == b.senderDisplay && minute(a) == minute(b)
    }

    /// entries 는 시간순(오래된 것 먼저)
    static func rows(_ entries: [Entry]) -> [ChatRow] {
        entries.indices.map { i in
            let cur = entries[i]
            let prev = i > 0 ? entries[i - 1] : nil
            let next = i + 1 < entries.count ? entries[i + 1] : nil
            let showDate = prev.map { day($0) != day(cur) } ?? true
            let showSender = !cur.is_from_me && (showDate || prev.map { !sameGroup($0, cur) } ?? true)
            let showTime = next.map { day($0) != day(cur) || !sameGroup(cur, $0) } ?? true
            return ChatRow(entry: cur, showDate: showDate, showSender: showSender, showTime: showTime)
        }
    }
}
