import SwiftUI

/// 할 일 탭 (데스크 TasksView). 다음 묶음에서 /api/tasks 목록을 채운다
struct TasksTabView: View {
    var body: some View {
        PendingTabPage(title: "오늘 할 일", note: "오늘 할 일은 다음 업데이트에서 데스크와 같은 내용으로 채워집니다.")
    }
}
