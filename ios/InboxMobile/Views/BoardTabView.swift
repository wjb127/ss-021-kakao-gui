import SwiftUI

/// 보드 탭 (데스크 BoardView). 다음 묶음에서 단계별 칸을 채운다
struct BoardTabView: View {
    var body: some View {
        PendingTabPage(title: "보드", note: "진행 단계 보드는 다음 업데이트에서 데스크와 같은 내용으로 채워집니다.")
    }
}
