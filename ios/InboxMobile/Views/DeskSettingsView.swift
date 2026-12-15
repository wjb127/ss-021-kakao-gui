import SwiftUI
import UIKit

/// 인박스 설정 (데스크 DeskSettings 이식, 관리자만 연다). 값은 '저장'을 눌러야 서버에 반영되고,
/// 단계 색은 바꾸는 즉시 이 기기에만 저장된다
struct DeskSettingsView: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var stageColors = StageColors.shared
    @State private var values: [String: String] = [:]
    @State private var ready = false
    @State private var note = ""
    @State private var saving = false

    private func field(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func toggle(_ key: String) -> Binding<Bool> {
        Binding(get: { values[key] == "1" }, set: { values[key] = $0 ? "1" : "0" })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("답변 전송 허용 (카카오톡·메일)", isOn: toggle("send_enabled"))
                    Toggle("백그라운드 워커 활성화", isOn: toggle("worker_enabled"))
                    // 방별 켜기·자동배포는 대화창 '정보'에서. 이 스위치는 전체 비상 정지
                    Toggle("고객 메시지 자동 처리 (전체 스위치)", isOn: toggle("auto_dispatch_enabled"))
                    labeled("확인 주기(초)") {
                        TextField("30", text: field("poll_interval_sec"))
                            .keyboardType(.numberPad)
                    }
                }

                Section {
                    Toggle("텔레그램 알림", isOn: toggle("telegram_enabled"))
                    // 기본 꺼짐. Reply Radar 병행 기간에는 꺼 두어 같은 알림이 두 번 오지 않게 한다
                    Toggle("외부 알림(크몽·숨고·미분류 카톡) 텔레그램 전송", isOn: toggle("external_notify_enabled"))
                    labeled("봇 토큰") {
                        SecureField("Telegram Bot Token", text: field("telegram_bot_token"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeled("채팅 ID") {
                        TextField("Chat ID", text: field("telegram_chat_id"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeled("인박스 URL") {
                        TextField("http://localhost:3032", text: field("app_url"))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                    HStack(spacing: 8) {
                        Button("채팅 ID 감지") { detectChatId() }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                        Button("테스트 알림 보내기") { sendTestPush() }
                            .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                    }
                    .disabled(!ready)
                }

                // 단계별 색상 (바로 적용, 이 기기에만 저장)
                Section {
                    ForEach(Stage.allCases, id: \.self) { stage in
                        ColorPicker(selection: colorBinding(stage), supportsOpacity: false) {
                            HStack(spacing: 8) {
                                Circle().fill(CraftTheme.stageColor(stage)).frame(width: 10, height: 10)
                                Text(stage.title).font(.system(size: 14))
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("단계별 색상")
                        Spacer()
                        Button("기본 색상으로") { stageColors.resetAll() }
                            .font(.system(size: 12, weight: .semibold))
                            .textCase(nil)
                    }
                }

                if !note.isEmpty {
                    Section {
                        Text(note)
                            .font(.system(size: 13))
                            .foregroundColor(CraftTheme.textSecondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(CraftTheme.windowBg)
            .navigationTitle("인박스 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(CraftTheme.titlebarBg, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                // 데스크와 같은 아래 버튼: 취소 · 저장
                HStack(spacing: 8) {
                    Spacer()
                    Button("취소") { dismiss() }
                        .buttonStyle(CraftSecondaryButtonStyle())
                    Button("저장") { save() }
                        .buttonStyle(CraftPrimaryButtonStyle())
                        .disabled(!ready || saving)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(CraftTheme.titlebarBg)
            }
            .task {
                do {
                    values = try await store.loadSettings()
                    ready = true
                } catch {
                    note = error.localizedDescription
                }
            }
        }
        .deskToastHost(bottomPadding: 70)
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(CraftTheme.textSecondary)
                .frame(width: 92, alignment: .leading)
            content()
        }
    }

    private func colorBinding(_ stage: Stage) -> Binding<Color> {
        Binding(
            get: { CraftTheme.stageColor(stage) },
            set: { color in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
                stageColors.set(red: Double(r), green: Double(g), blue: Double(b), for: stage)
            }
        )
    }

    private func detectChatId() {
        Task {
            do {
                values["telegram_chat_id"] = try await store.telegramInit()
                note = "채팅 ID를 감지했습니다."
            } catch { note = error.localizedDescription }
        }
    }

    private func sendTestPush() {
        Task {
            do {
                note = try await store.testPush() ? "테스트 알림을 보냈습니다." : "전송 실패"
            } catch { note = error.localizedDescription }
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.saveSettings(values)
                store.showToast("설정을 저장했습니다")
                dismiss()
            } catch { note = error.localizedDescription }
        }
    }
}
