import SwiftUI

struct LoginView: View {
    @EnvironmentObject var store: MobileStore
    @State private var username = UserDefaults.standard.string(forKey: "mobile.username") ?? ""
    @State private var password = ""
    @State private var busy = false
    @State private var reconnecting = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("아이디", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("비밀번호", text: $password)
                        .textContentType(.password)
                }
                if !store.issue.isEmpty {
                    Section {
                        Text(store.issue).foregroundStyle(.red)
                        Button(reconnecting ? "연결 중" : "다시 연결") {
                            reconnecting = true
                            Task {
                                await store.restore()
                                reconnecting = false
                            }
                        }
                        .disabled(reconnecting || busy)
                    }
                }
                Section {
                    Button(busy ? "로그인 중" : "로그인") {
                        busy = true
                        UserDefaults.standard.set(username, forKey: "mobile.username")
                        Task {
                            await store.login(username: username, password: password)
                            busy = false
                        }
                    }
                    .disabled(busy || username.isEmpty || password.isEmpty)
                }
                Section {
                    Text("맥이 켜져 있고 폰의 Tailscale 이 켜져 있어야 해요.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("인박스")
            .toolbar {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("설정")
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }
}
