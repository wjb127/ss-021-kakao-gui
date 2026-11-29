import Foundation

enum Channel: String {
    case kmong, soomgo, kakao
}

/// 세 채널 중 하나로 분류된 알림. 수집기 DB events 표 한 행이 된다
struct CollectorEvent {
    let recId: Int64
    let appId: String
    let channel: Channel
    let title: String
    let body: String
    /// 유닉스 초
    let at: Double
    /// 카톡 방 번호. 크몽·숨고 알림에는 대화 식별자가 없어 nil 이다
    let chatId: String?
    /// 레이더 wants_draft 와 같은 판정. 광고·공지성 알림은 false.
    /// 카톡은 여기서 늘 false 이고, 고객방·잡담방 판단은 인박스(Node)가 categories 로 한다
    let actionable: Bool
}

/// 레이더 Classifier.swift 규칙을 그대로 옮긴다 (포함·제외 규칙이 같아야 병행 관찰 건수가 맞는다)
enum Classifier {
    static let kakaoApp = "com.kakao.kakaotalkmac"
    static let browserApps: Set<String> = [
        "com.citrolabs.ego.lite",
        "com.citrolabs.ego.lite.framework.alertnotificationservice",
        "com.google.chrome",
        "com.google.chrome.framework.alertnotificationservice",
        "at.studio.asidebrowser",
        "at.studio.asidebrowser.framework.alertnotificationservice",
    ]
    /// 카톡으로 오는 플랫폼 알림톡. 크몽·숨고는 각자 사이트 알림으로 받으므로 카톡 건은 버린다
    static let kakaoSystemSenders: Set<String> = ["크몽 kmong", "크몽", "숨고"]

    static let watchedApps: [String] = [kakaoApp] + browserApps.sorted()

    static func classify(_ record: NotificationRecord) -> CollectorEvent? {
        if record.appId == kakaoApp { return classifyKakao(record) }
        guard browserApps.contains(record.appId) else { return nil }
        switch siteHost(record) {
        case "kmong.com":
            return CollectorEvent(
                recId: record.recId, appId: record.appId, channel: .kmong,
                title: "크몽 새 메시지", body: record.body, at: record.at, chatId: nil,
                actionable: record.title.contains("메시지") && !record.body.hasPrefix("(광고)")
            )
        case "soomgo.com":
            return CollectorEvent(
                recId: record.recId, appId: record.appId, channel: .soomgo,
                title: record.title.isEmpty ? "숨고 새 알림" : record.title, body: record.body, at: record.at, chatId: nil,
                actionable: !isAd(record)
            )
        default:
            return nil
        }
    }

    private static func classifyKakao(_ record: NotificationRecord) -> CollectorEvent? {
        guard !kakaoSystemSenders.contains(record.title), !record.body.hasPrefix("(광고)") else { return nil }
        let head = record.identifier.split(separator: "_").first.map(String.init) ?? ""
        let chatId = head.allSatisfy(\.isNumber) && !head.isEmpty ? head : nil
        return CollectorEvent(
            recId: record.recId, appId: record.appId, channel: .kakao,
            title: record.title.isEmpty ? "카톡 새 메시지" : record.title, body: record.body, at: record.at, chatId: chatId,
            actionable: false
        )
    }

    private static func isAd(_ record: NotificationRecord) -> Bool {
        record.title.hasPrefix("(광고)") || record.body.hasPrefix("(광고)")
    }

    /// 브라우저 알림은 부제에 사이트 주소가 온다. 없으면 식별자의 출처에서 찾는다
    static func siteHost(_ record: NotificationRecord) -> String {
        let candidates = [record.subtitle, record.identifier]
        for text in candidates {
            for host in ["kmong.com", "soomgo.com"] where text.lowercased().contains(host) {
                return host
            }
        }
        return ""
    }
}
