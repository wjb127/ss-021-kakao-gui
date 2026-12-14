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

    static func parse(_ iso: String) -> Date? {
        fractional.date(from: iso) ?? plain.date(from: iso)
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
