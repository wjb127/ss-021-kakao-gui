import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var baseURL = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("맥 서버 주소") {
                    TextField(APIClient.defaultBaseURL, text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("기본 주소로") { baseURL = APIClient.defaultBaseURL }
                }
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
            .navigationTitle("설정")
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
