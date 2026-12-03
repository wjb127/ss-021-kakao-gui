import SwiftUI

struct DeskSettings: View {
    @ObservedObject var inbox: InboxStore
    @Environment(\.dismiss) var dismiss
    @State private var values: [String: String] = [:]
    @State private var ready = false
    @State private var note = ""
    @ObservedObject private var stageColors = StageColors.shared

    private func field(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func toggle(_ key: String) -> Binding<Bool> {
        Binding(get: { values[key] == "1" }, set: { values[key] = $0 ? "1" : "0" })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("인박스 설정")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Button("닫기") { dismiss() }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle("답변 전송 허용 (카카오톡·메일)", isOn: toggle("send_enabled"))
                Toggle("백그라운드 워커 활성화", isOn: toggle("worker_enabled"))
                // 고객 방 새 메시지를 5분 모아 프로젝트 Claude 세션에 /st (세션 없으면 새로 띄워 /km)
                Toggle("고객 메시지 자동 처리 (허용한 방만)", isOn: toggle("auto_dispatch_enabled"))
                Toggle("자동 처리 때 배포까지 (끄면 배포는 내가 승인)", isOn: toggle("auto_deploy_enabled"))
                    .disabled(values["auto_dispatch_enabled"] != "1")
                HStack {
                    Text("확인 주기(초)")
                        .font(.system(size: 12))
                        .frame(width: 110, alignment: .leading)
                    TextField("30", text: field("poll_interval_sec"))
                        .textFieldStyle(.roundedBorder)
                }
            }
            .craftCard()

            VStack(alignment: .leading, spacing: 10) {
                Toggle("텔레그램 알림", isOn: toggle("telegram_enabled"))
                // 기본 꺼짐. Reply Radar 병행 기간에는 꺼 두어 같은 알림이 두 번 오지 않게 한다
                Toggle("외부 알림(크몽·숨고·미분류 카톡) 텔레그램 전송", isOn: toggle("external_notify_enabled"))
                HStack {
                    Text("봇 토큰")
                        .font(.system(size: 12))
                        .frame(width: 110, alignment: .leading)
                    SecureField("Telegram Bot Token", text: field("telegram_bot_token"))
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    Text("채팅 ID")
                        .font(.system(size: 12))
                        .frame(width: 110, alignment: .leading)
                    TextField("Chat ID", text: field("telegram_chat_id"))
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    Text("인박스 URL")
                        .font(.system(size: 12))
                        .frame(width: 110, alignment: .leading)
                    TextField("http://localhost:3032", text: field("app_url"))
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 8) {
                    Button("채팅 ID 감지") {
                        Task {
                            do {
                                let data = try await inbox.request("/api/telegram/init", body: [:])
                                struct Result: Decodable { let chatId: String }
                                values["telegram_chat_id"] = try JSONDecoder().decode(Result.self, from: data).chatId
                                note = "채팅 ID를 감지했습니다."
                            } catch { note = error.localizedDescription }
                        }
                    }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))

                    Button("테스트 알림 보내기") {
                        Task {
                            do {
                                let result = try JSONDecoder().decode([String: Bool].self, from: await inbox.request("/api/test-push", body: [:]))
                                note = result["ok"] == true ? "테스트 알림을 보냈습니다." : "전송 실패"
                            } catch { note = error.localizedDescription }
                        }
                    }
                    .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                }
                .disabled(!ready)
            }
            .craftCard()

            // 단계별 색상 (바로 적용, 이 맥에만 저장)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("단계별 색상")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button("기본 색상으로") { stageColors.resetAll() }
                        .buttonStyle(CraftSecondaryButtonStyle(compact: true))
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(Stage.allCases, id: \.self) { stage in
                        ColorPicker(selection: Binding(
                            get: { Color(hex: stageColors.hex(for: stage)) },
                            set: { stageColors.set($0, for: stage) }
                        ), supportsOpacity: false) {
                            Text(stage.title)
                                .font(.system(size: 12))
                        }
                    }
                }
            }
            .craftCard()

            if !note.isEmpty {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundColor(CraftTheme.textSecondary)
            }

            HStack {
                Spacer()
                Button("취소") { dismiss() }
                    .buttonStyle(CraftSecondaryButtonStyle())
                Button("저장") {
                    Task {
                        do {
                            _ = try await inbox.request("/api/settings", body: values)
                            inbox.showToast("설정을 저장했습니다")
                            dismiss()
                        } catch { note = error.localizedDescription }
                    }
                }
                .buttonStyle(CraftPrimaryButtonStyle())
                .disabled(!ready)
            }
        }
        .padding(18)
        .frame(width: 480)
        .background(CraftTheme.windowBg)
        .task {
            do {
                let settings = try JSONDecoder().decode([String: String].self, from: await inbox.request("/api/settings"))
                let allowed = ["send_enabled", "worker_enabled", "poll_interval_sec", "telegram_enabled", "telegram_bot_token", "telegram_chat_id", "app_url", "external_notify_enabled", "auto_dispatch_enabled", "auto_deploy_enabled"]
                values = settings.filter { allowed.contains($0.key) }
                ready = true
            } catch {
                note = error.localizedDescription
            }
        }
    }
}
