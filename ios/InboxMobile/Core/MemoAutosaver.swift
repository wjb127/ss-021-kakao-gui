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
    /// 서버에 보내는 중인 저장 수
    private var saving = 0
    /// 마지막 저장이 실패했다 (새로고침이 사용자 글을 서버 값으로 덮지 않게)
    private var lastFailed = false
    /// 서버에 있는 것으로 아는 값 (불러온 값 또는 마지막으로 저장한 값)
    private var baseline: String?

    init(save: @escaping (String, String) async throws -> Void) {
        self.save = save
    }

    /// 처음 불러온 값 (대기 중인 저장이 없을 때). 새로고침은 reload 를 쓴다
    func loaded(_ text: String) {
        baseline = text
        label = ""
    }

    /// 새로고침: 대기·진행 중인 저장을 끝까지 기다린 뒤 서버 값을 받는다.
    /// 저장이 실패했거나, 받는 사이 새로 입력했거나 저장이 생겼으면 nil (편집칸을 덮지 않는다).
    /// 값을 돌려주면 그 값을 불러온 값으로 기억하므로 화면에 넣어도 다시 저장되지 않는다
    func reload(current: () -> String, load: () async throws -> String) async throws -> String? {
        await settle()
        if Task.isCancelled || lastFailed { return nil }
        let before = current()
        let text = try await load()
        guard !Task.isCancelled, pending == nil, saving == 0, !lastFailed, current() == before else { return nil }
        baseline = text
        label = ""
        return text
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

    /// 대기 중인 저장은 바로 보내고, 보내는 중인 저장까지 끝날 때까지 기다린다.
    /// 기다리는 사이 새 입력이 생기면 그것도 보낸 뒤 끝난다
    func settle() async {
        while !Task.isCancelled {
            if pending != nil { flush() }
            if let current = task {
                await current.value
                if task == current { task = nil }
                continue
            }
            // 바뀐 입력 때문에 취소된 타이머 안에서 이미 보내는 중인 저장이 있으면 끝날 때까지 기다린다
            guard saving > 0 else { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func commit() async {
        guard let job = pending else { return }
        pending = nil
        saving += 1
        defer { saving -= 1 }
        do {
            try await save(job.chatId, job.text)
            baseline = job.text
            lastFailed = false
            // 저장하는 사이 새로 입력했으면 대기 표시를 덮지 않는다
            if pending == nil { label = "저장됨" }
        } catch {
            lastFailed = true
            if pending == nil { label = "저장 실패" }
        }
    }
}
