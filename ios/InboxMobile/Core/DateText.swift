import Foundation

enum DateText {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = format
        return f
    }
    static let time = formatter("HH:mm")
    static let shortDate = formatter("M/d")
    static let dayKey = formatter("yyyy-MM-dd")
    static let dayLabel = formatter("yyyy년 M월 d일 EEEE")
    static let minuteKey = formatter("yyyy-MM-dd HH:mm")
    /// 메일 카드 시각 (데스크 MailCardView)
    static let mailWhen = formatter("M월 d일 HH:mm")
    /// 자동 처리 기록 시각 (데스크 AutoDispatchCard.clock)
    static let autoLogClock = formatter("M/d HH:mm")

    // 같은 시각 문자열을 다시 풀지 않게 결과를 기억한다 (방 1,200여 개 × 갱신마다 ISO 풀기 방지, 데스크 DateParsing 과 같은 방식)
    private static let parseLock = NSLock()
    private static var parsed: [String: Date] = [:]

    static func parse(_ iso: String) -> Date? {
        parseLock.lock()
        if let hit = parsed[iso] { parseLock.unlock(); return hit }
        parseLock.unlock()
        guard let date = fractional.date(from: iso) ?? plain.date(from: iso) else { return nil }
        parseLock.lock()
        if parsed.count > 50_000 { parsed.removeAll(keepingCapacity: true) }
        parsed[iso] = date
        parseLock.unlock()
        return date
    }

    /// 방 목록 오른쪽 시각: 오늘은 시:분, 어제는 "어제", 그 전은 월/일
    static func relative(_ iso: String?) -> String {
        guard let iso, let d = parse(iso) else { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return time.string(from: d) }
        if cal.isDateInYesterday(d) { return "어제" }
        return shortDate.string(from: d)
    }
}
