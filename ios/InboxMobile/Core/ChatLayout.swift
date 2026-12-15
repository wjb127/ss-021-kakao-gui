import Foundation

struct ChatRow: Identifiable, Equatable {
    let entry: Entry
    /// rows() 에서 한 번 파싱한 시각. 말풍선이 다시 그려질 때 또 파싱하지 않게 들고 다닌다
    let date: Date?
    let showDate: Bool
    let showSender: Bool
    let showTime: Bool
    var id: String { entry.id }
}

enum ChatLayout {
    /// entries 는 시간순(오래된 것 먼저). 날짜 파싱·포맷은 entry 마다 한 번만 한다
    static func rows(_ entries: [Entry]) -> [ChatRow] {
        let dates = entries.map(\.date)
        let days = entries.indices.map { i in
            dates[i].map { DateText.dayKey.string(from: $0) } ?? String(entries[i].timestamp.prefix(10))
        }
        let minutes = entries.indices.map { i in
            dates[i].map { DateText.minuteKey.string(from: $0) } ?? String(entries[i].timestamp.prefix(16))
        }
        let senders = entries.map(\.senderDisplay)
        func sameGroup(_ a: Int, _ b: Int) -> Bool {
            entries[a].is_from_me == entries[b].is_from_me && senders[a] == senders[b] && minutes[a] == minutes[b]
        }
        return entries.indices.map { i in
            let cur = entries[i]
            let hasPrev = i > 0
            let hasNext = i + 1 < entries.count
            let showDate = !hasPrev || days[i - 1] != days[i]
            // 시스템 메시지(입장·퇴장 등)는 가운데 회색 글자라 보낸 사람을 달지 않는다 (데스크와 같음)
            let showSender = !cur.is_from_me && cur.type != "system" && (showDate || !hasPrev || !sameGroup(i - 1, i))
            let showTime = !hasNext || days[i + 1] != days[i] || !sameGroup(i, i + 1)
            return ChatRow(entry: cur, date: dates[i], showDate: showDate, showSender: showSender, showTime: showTime)
        }
    }
}
