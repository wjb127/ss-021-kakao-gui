import SwiftUI

/// 데스크 로그인 화면 모양: 로고 + "카카오 인박스" + 카드 안 입력칸
struct LoginView: View {
    @EnvironmentObject var store: MobileStore
    @State private var username = UserDefaults.standard.string(forKey: "mobile.username") ?? ""
    @State private var password = ""
    @State private var busy = false
    @State private var reconnecting = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        DeskMarkImage(size: 40, cornerRadius: 9)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("카카오 인박스")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundColor(CraftTheme.textPrimary)
                            Text("팀 계정으로 로그인")
                                .font(.system(size: 13.5))
                                .foregroundColor(CraftTheme.textSecondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        field {
                            TextField("아이디", text: $username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.username)
                        }
                        field {
                            SecureField("비밀번호", text: $password)
                                .textContentType(.password)
                        }
                        if !store.issue.isEmpty {
                            Text(store.issue)
                                .font(.system(size: 13))
                                .foregroundColor(CraftTheme.badgeRed)
                            Button(reconnecting ? "연결 중" : "다시 연결") {
                                reconnecting = true
                                Task {
                                    await store.restore()
                                    reconnecting = false
                                }
                            }
                            .buttonStyle(CraftSecondaryButtonStyle())
                            .disabled(reconnecting || busy)
                        }
                        Button {
                            busy = true
                            UserDefaults.standard.set(username, forKey: "mobile.username")
                            Task {
                                await store.login(username: username, password: password)
                                busy = false
                            }
                        } label: {
                            Text(busy ? "로그인 중" : "로그인").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CraftPrimaryButtonStyle())
                        .disabled(busy || username.isEmpty || password.isEmpty)
                    }
                    .craftCard(padding: 16)

                    Text("맥이 켜져 있고 폰의 Tailscale 이 켜져 있어야 해요.")
                        .font(.system(size: 12.5))
                        .foregroundColor(CraftTheme.textMuted)
                }
                .padding(.horizontal, 24)
                .padding(.top, 48)
            }
            .background(CraftTheme.windowBg)
            .toolbar {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("설정")
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
        }
    }

    private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.system(size: 15))
            .padding(.horizontal, 11)
            .frame(minHeight: 44)
            .background(CraftTheme.windowBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(CraftTheme.border, lineWidth: 1))
    }
}
