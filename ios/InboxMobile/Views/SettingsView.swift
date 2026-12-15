import SwiftUI

/// 로그인 화면의 설정 시트: 맥 서버 주소 (로그인 뒤에는 더보기 탭에서 같은 칸을 쓴다)
struct SettingsView: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var baseURL = ""

    var body: some View {
        NavigationStack {
            Form {
                ServerAddressSection(baseURL: $baseURL)
                if store.user != nil {
                    Section {
                        Button("로그아웃", role: .destructive) {
                            Task {
                                await store.logout()
                                dismiss()
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CraftTheme.windowBg)
            .navigationTitle("설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("저장") {
                    store.api.baseURL = baseURL
                    dismiss()
                }
            }
            .onAppear { baseURL = store.api.baseURL }
        }
    }
}
