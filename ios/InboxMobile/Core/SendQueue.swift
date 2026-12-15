import Foundation

/// 보낼 문구 승인 대기열 한 건 (서버 /api/send-queue 의 open 항목)
struct SendQueueItem: Decodable, Identifiable, Equatable {
    let id: Int
    let chatId: String
    let roomName: String
    let text: String
    /// 화면에 보인 원문 확인용. 보낼 때 그대로 돌려준다 (서버 원문과 다르면 거절)
    let textHash: String
    let source: String
    /// pending · sending(결과 모름) · failed(결과 모름)
    let status: String
    let createdAt: String
    let error: String?

    var isPending: Bool { status == "pending" }
}

struct SendQueueResponse: Decodable {
    let open: [SendQueueItem]
    let sendEnabled: Bool
}

enum SendQueuePaths {
    static let queue = "/api/send-queue"

    static func sendBody(_ item: SendQueueItem, text: String) -> [String: Any] {
        ["action": "send", "id": item.id, "shownHash": item.textHash, "text": text, "confirmed": true]
    }

    static func discardBody(_ item: SendQueueItem) -> [String: Any] {
        ["action": "discard", "id": item.id]
    }
}

extension MobileStore {
    /// 관리자만 읽는다. 실패하면 그대로 둔다 (다음 주기에 다시)
    func loadSendQueue() async {
        guard isAdmin else {
            if !sendQueue.isEmpty { sendQueue = [] }
            return
        }
        guard let res = try? await api.get(SendQueueResponse.self, SendQueuePaths.queue) else { return }
        if sendQueue != res.open { sendQueue = res.open }
        if sendQueueSendEnabled != res.sendEnabled { sendQueueSendEnabled = res.sendEnabled }
    }

    var pendingSendQueueCount: Int { sendQueue.filter(\.isPending).count }

    /// 확인창의 '보내기' 에서만 부른다. 결과 판정은 일반 발송과 같다 (응답을 못 받으면 결과 모름, 자동 재시도 없음)
    func sendQueued(_ item: SendQueueItem, text: String) async -> SendOutcome {
        defer { Task { await loadSendQueue() } }
        do {
            _ = try await api.data(SendQueuePaths.queue, body: SendQueuePaths.sendBody(item, text: text), timeout: 75)
            return .sent
        } catch APIError.server(let code, _) where code == 0 || code >= 500 {
            return .unknown
        } catch let error as APIError {
            return .failed(error.localizedDescription)
        } catch {
            return .unknown
        }
    }

    func discardQueued(_ item: SendQueueItem) async -> String? {
        defer { Task { await loadSendQueue() } }
        do {
            _ = try await api.data(SendQueuePaths.queue, body: SendQueuePaths.discardBody(item))
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
