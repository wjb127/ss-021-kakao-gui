import Foundation

// 정보 패널(할 일·메모·자동 처리)·보드·할 일 탭·통합 검색의 응답 모델과 경로·본문 조립.
// 데스크 Models.swift · InspectorView · AutoDispatchCard · BoardView · TasksView · GlobalSearchModal 과 같은 API·형식

// MARK: - 할 일 체크리스트 (GET/POST /api/work)

struct WorkItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var done: Bool
    var sourceId: String?
}

/// 데스크처럼 담당자·다음 연락·마감·대기는 화면에 없지만 받은 값 그대로 다시 보낸다
struct ChatWork: Codable, Equatable {
    var revision = 0
    var assigneeId = ""
    var nextContact = ""
    var deadline = ""
    var waitingFor = ""
    var items: [WorkItem] = []
}

struct WorkPerson: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
}

struct WorkResponse: Decodable {
    let work: ChatWork
    let board: Board?
    let assignees: [WorkPerson]?
}

struct MemoResponse: Decodable {
    let content: String?
}

// MARK: - 할 일 탭 (GET /api/tasks)

struct TaskAgendaItem: Decodable, Identifiable, Equatable {
    let id: String
    let chatId: String
    let chatName: String
    let title: String
    let kind: String?
    let date: String
    let overdue: Bool?
    let assigneeId: String?
    let assigneeName: String
    let stage: String
}

struct TasksResponse: Decodable {
    let today: String
    let tasks: [TaskAgendaItem]
}

/// 할 일 탭 필터 (데스크 TasksView filterMode)
enum TaskFilter: String, CaseIterable {
    case all, mine, overdue
}

enum TaskAgenda {
    static func filter(_ tasks: [TaskAgendaItem], mode: TaskFilter, userId: String?) -> [TaskAgendaItem] {
        switch mode {
        case .mine: return tasks.filter { $0.assigneeId == (userId ?? "") }
        case .overdue: return tasks.filter { $0.overdue == true }
        case .all: return tasks
        }
    }

    /// 오늘·지연 묶음에 들어가는지 (데스크와 같은 판정: 지연이거나 날짜가 오늘 이전·오늘)
    static func isDue(_ item: TaskAgendaItem, today: String) -> Bool {
        item.overdue == true || (!today.isEmpty && !item.date.isEmpty && item.date <= today)
    }
}

// MARK: - 통합 검색 (GET /api/search?q)

struct SearchMemoHit: Decodable, Identifiable, Equatable {
    var id: String { chatId }
    let chatId: String
    let snippet: String
    let updatedAt: String
}

struct SearchRequestHit: Decodable, Identifiable, Equatable {
    let id: String
    let chatId: String
    let title: String
    let kind: String
    let status: String
    let createdAt: String
}

/// 데스크 SearchResponse. requests 는 데스크처럼 받기만 하고 화면에는 그리지 않는다
struct GlobalSearchResponse: Decodable {
    let query: String
    let error: String?
    let messages: [SearchHit]
    let memos: [SearchMemoHit]
    let requests: [SearchRequestHit]
    let truncated: Bool?
}

// MARK: - 자동 처리 상태 (데스크 AutoDispatchCard 의 Status)

struct AutoQueue: Decodable, Equatable {
    let firstSeenAt: String
    let dueAt: String
    let attempts: Int
    let spawnedAt: String?
    let busyNoticed: Bool
}

struct AutoLogEntry: Decodable, Hashable {
    let at: String
    let outcome: String
    let label: String
    let detail: String
}

struct AutoStatus: Decodable, Equatable {
    let waitSec: Int
    let lastTickAt: String?
    let running: Bool
    let session: String
    let queue: AutoQueue?
    let log: [AutoLogEntry]
}

/// 대기열 상태 한 줄 (데스크 statusBox 와 같은 문구)
enum AutoStatusText {
    static func headline(_ st: AutoStatus, now: Date) -> String {
        let q = st.queue
        let due = q.flatMap { DateText.parse($0.dueAt) }
        let left = due.map { max(0, Int(ceil($0.timeIntervalSince(now)))) } ?? 0
        if st.running { return "지금 세션에 넣는 중" }
        if q != nil && left > 0 { return "\(left / 60)분 \(String(format: "%02d", left % 60))초 뒤 처리" }
        if q?.spawnedAt != nil { return "새 세션 준비 기다리는 중" }
        if q != nil && st.session == "busy" { return "세션 작업 끝나길 기다리는 중 (끝나면 후속까지 합쳐 넣음)" }
        if q != nil { return "다음 확인 때 처리" }
        return "대기 없음"
    }

    static func detail(_ st: AutoStatus, now: Date) -> String {
        let sessionLabel = ["idle": "쉬는 중", "busy": "일하는 중"][st.session] ?? "없음"
        let tickAgo = st.lastTickAt.flatMap { DateText.parse($0) }.map { "\(Int(now.timeIntervalSince($0)))초 전" } ?? "기록 없음"
        return "세션 \(sessionLabel) · 모으는 시간 \(st.waitSec / 60)분 · 워커 확인 \(tickAgo)"
    }
}

// MARK: - 보드 순서 (데스크 BoardView 정렬 · InboxStore.move(before:))

enum BoardOrder {
    /// 보드 칸 안 순서: position 오름차순, 같으면 최근 메시지 먼저.
    /// 데스크 비교식(position < 또는 최근 >)은 순서가 일관되지 않아 같은 뜻의 일관된 비교로 바꿨다
    static func sorted(_ rooms: [Room]) -> [Room] {
        rooms.sorted { a, b in
            let pa = a.board?.position ?? 0, pb = b.board?.position ?? 0
            if pa != pb { return pa < pb }
            let la = a.last_message_at ?? "", lb = b.last_message_at ?? ""
            if la != lb { return la > lb }
            return a.id < b.id
        }
    }

    /// 보드에 올라가는 방 (관리자는 고객 방만, 데스크와 같음)
    static func boardRooms(_ rooms: [Room], admin: Bool) -> [Room] {
        sorted(rooms.filter { !admin || $0.category == "client" })
    }

    static func column(_ rooms: [Room], stage: Stage, admin: Bool) -> [Room] {
        boardRooms(rooms, admin: admin).filter { $0.stageEnum == stage }
    }

    /// 같은 단계의 다른 카드 사이에 moving 을 target 앞(또는 뒤)에 끼운 그 단계 보드 카드 순서. target 이 그 단계에 없으면 nil.
    /// 보드에 안 보이는 방(관리자의 잡담·미분류 방)은 넣지 않는다. 단계가 없는 방은 '응대필요'로 읽혀 수백 개가 섞이면
    /// 서버 상한(1,000)을 넘거나 보드와 무관한 방 순서까지 바뀐다. 서버는 일부만 보내도 받는다
    static func order(all rooms: [Room], admin: Bool, moving: Room, stage: Stage, target: Room, after: Bool) -> [Room]? {
        var order = boardRooms(rooms, admin: admin).filter { $0.id != moving.id && $0.stageEnum == stage }
        guard let index = order.firstIndex(where: { $0.id == target.id }) else { return nil }
        order.insert(moving, at: after ? index + 1 : index)
        return order
    }

    /// POST /api/board 본문. order 가 있으면 그 단계 카드 전체의 id·revision 을 함께 보낸다
    static func body(room: Room, stage: Stage, order: [Room]?) -> [String: Any] {
        var body: [String: Any] = [
            "chatId": room.id,
            "stage": stage.rawValue,
            "revision": room.board?.revision ?? 0,
        ]
        if let order {
            body["order"] = order.map { ["id": $0.id, "revision": $0.board?.revision ?? 0] as [String: Any] }
        }
        return body
    }
}

// MARK: - 경로·본문

enum WorkPaths {
    static let workPath = "/api/work"
    static let memoPath = "/api/memo"
    static let boardPath = "/api/board"
    static let categorizePath = "/api/categorize"
    static let manualChatPath = "/api/manual-chat"
    static let autoPath = "/api/auto-dispatch"

    static func work(chatId: String) -> String {
        workPath + "?" + ChatPaths.query([URLQueryItem(name: "chatId", value: chatId)])
    }

    static func memo(chatId: String) -> String {
        memoPath + "?" + ChatPaths.query([URLQueryItem(name: "chatId", value: chatId)])
    }

    static func auto(chatId: String) -> String {
        autoPath + "?" + ChatPaths.query([URLQueryItem(name: "chatId", value: chatId)])
    }

    static func globalSearch(query q: String) -> String {
        "/api/search?" + ChatPaths.query([URLQueryItem(name: "q", value: q)])
    }

    static func mappingPrompt(chatId: String, name: String) -> String {
        "/api/project-mapping?" + ChatPaths.query([
            URLQueryItem(name: "chatId", value: chatId),
            URLQueryItem(name: "prompt", value: "1"),
            URLQueryItem(name: "name", value: name),
        ])
    }

    /// 서버는 항목마다 sourceId 키가 있어야 받는다(없으면 null). 담당자·날짜 필드도 받은 값 그대로
    static func workBody(chatId: String, work: ChatWork) -> [String: Any] {
        let items: [[String: Any]] = work.items.map {
            ["id": $0.id, "title": $0.title, "done": $0.done, "sourceId": $0.sourceId.map { $0 as Any } ?? NSNull()]
        }
        return [
            "chatId": chatId,
            "work": [
                "revision": work.revision,
                "assigneeId": work.assigneeId,
                "nextContact": work.nextContact,
                "deadline": work.deadline,
                "waitingFor": work.waitingFor,
                "items": items,
            ] as [String: Any],
        ]
    }

    /// 분류 해제는 category 를 null 로 보낸다
    static func categorizeBody(chatId: String, category: String?) -> [String: Any] {
        ["chatId": chatId, "category": category.map { $0 as Any } ?? NSNull()]
    }

    /// 지금 실행만 roomName 을 붙인다 (데스크와 같음)
    static func autoBody(chatId: String, change: [String: Any], roomName: String) -> [String: Any] {
        var body = change
        body["chatId"] = chatId
        if (change["action"] as? String) == "run_now" { body["roomName"] = roomName }
        return body
    }
}

// MARK: - 탭 사이 이동

enum MainTab: Hashable {
    case inbox, board, tasks, search, more
}

/// 다른 탭에서 고른 메시지로 이동 요청. 대화창이 첫 메시지를 받은 뒤 한 번만 쓴다
struct JumpRequest: Equatable {
    let roomId: String
    let messageId: String
    let nonce: Int
}
