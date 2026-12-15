import Foundation

/// 고객 메모 1초 자동 저장 (데스크 InspectorView.scheduleMemoSave).
/// 불러온 값을 화면에 넣을 때 생기는 변경은 저장하지 않고, 시트를 닫을 때는 대기 중인 저장을 바로 보낸다
@MainActor
final class MemoAutosaver: ObservableObject {
    /// "" = 1초 자동저장 안내, "저장 대기…", "저장됨", "저장 실패" (데스크와 같은 문구)
    @Published private(set) var label = ""
    var delay: Duration = .seconds(1)

    private let save: (String, String) async throws -> Void
    private var task: Task<Void, Never>?
    private var pending: (chatId: String, text: String)?
    /// 서버에 있는 것으로 아는 값 (불러온 값 또는 마지막으로 저장한 값)
    private var baseline: String?

    init(save: @escaping (String, String) async throws -> Void) {
        self.save = save
    }

    /// 새로 불러온 값. 대기 중인 저장은 버리지 않고 먼저 보낸다
    func loaded(_ text: String) {
        flush()
        baseline = text
        label = ""
    }

    func changed(chatId: String, text: String) {
        // 불러온 값과 같으면(불러오기로 생긴 변경) 저장하지 않는다
        if pending == nil, text == baseline { return }
        task?.cancel()
        pending = (chatId, text)
        label = "저장 대기…"
        let delay = delay
        task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if Task.isCancelled { return }
            await self?.commit()
        }
    }

    /// 기다리지 않고 지금 저장 (시트 닫기·방 바뀜)
    func flush() {
        guard pending != nil else { return }
        task?.cancel()
        // 시트가 닫혀 이 객체가 풀려도 저장은 끝까지 가게 강하게 잡는다
        task = Task { await self.commit() }
    }

    private func commit() async {
        guard let job = pending else { return }
        pending = nil
        do {
            try await save(job.chatId, job.text)
            baseline = job.text
            // 저장하는 사이 새로 입력했으면 대기 표시를 덮지 않는다
            if pending == nil { label = "저장됨" }
        } catch {
            if pending == nil { label = "저장 실패" }
        }
    }
}
