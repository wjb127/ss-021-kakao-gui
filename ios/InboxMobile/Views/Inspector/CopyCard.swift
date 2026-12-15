import SwiftUI
import UIKit

/// 정보 시트의 '대화 복사' 카드: 최근 N일 복사(일수는 칸에서 바로 바꿈) · 전체복사
/// 데스크 대화창 머리의 N일 복사 · 전체복사와 같은 API·문구. 시트 위라 결과는 토스트 대신 카드 안에 표시한다
struct CopyCard: View {
    @EnvironmentObject var store: MobileStore
    let room: Room

    @AppStorage("mobile.copyDays") private var copyDays = 2
    @State private var daysText = ""
    @State private var busy = false
    @State private var notice = ""
    @State private var noticeIsError = false
    @FocusState private var daysFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("대화 복사")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(CraftTheme.textSecondary)

            HStack(spacing: 8) {
                Text("최근")
                    .foregroundStyle(CraftTheme.textPrimary)
                TextField("2", text: $daysText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.center)
                    .focused($daysFocused)
                    .frame(width: 64, height: 36)
                    .background(CraftTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(daysValid ? CraftTheme.border : CraftTheme.badgeRed, lineWidth: 1))
                    .onChange(of: daysText) { _, value in
                        // 숫자만, 최대 4자리
                        let digits = String(value.filter(\.isNumber).prefix(4))
                        if digits != value { daysText = digits }
                        if let n = Int(digits), (1...3650).contains(n), n != copyDays { copyDays = n }
                    }
                Text("일")
                    .foregroundStyle(CraftTheme.textPrimary)
                Spacer(minLength: 0)
                Button("복사") {
                    daysFocused = false
                    Task { await copy(all: false) }
                }
                .buttonStyle(CraftPrimaryButtonStyle())
                .disabled(busy || !daysValid)
            }

            Button {
                daysFocused = false
                Task { await copy(all: true) }
            } label: {
                Label("전체복사", systemImage: "doc.on.doc.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CraftSecondaryButtonStyle())
            .disabled(busy)

            if !notice.isEmpty {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(noticeIsError ? CraftTheme.badgeRed : CraftTheme.textSecondary)
            } else if !daysValid {
                Text("복사 일수는 1~3650 사이의 정수로 입력해 주세요.")
                    .font(.footnote)
                    .foregroundStyle(CraftTheme.badgeRed)
            }
        }
        .craftCard()
        .onAppear { if daysText.isEmpty { daysText = String(copyDays) } }
    }

    private var daysValid: Bool {
        guard let n = Int(daysText) else { return false }
        return (1...3650).contains(n)
    }

    private func copy(all: Bool) async {
        guard !busy else { return }
        if !all {
            guard let n = Int(daysText), (1...3650).contains(n) else { return }
            copyDays = n
        }
        busy = true
        defer { busy = false }
        let days = copyDays
        noticeIsError = false
        notice = all ? "전체 대화 복사 중…" : "최근 \(days)일 대화 복사 중…"
        do {
            guard let out = try await store.exportText(room: room, all: all, days: days) else {
                notice = "복사할 대화가 없습니다"
                return
            }
            UIPasteboard.general.string = out.text
            notice = all ? "전체 대화 \(out.count)건 복사 완료" : "최근 \(days)일 대화 \(out.count)건 복사 완료"
        } catch is CancellationError {
            notice = ""
        } catch {
            noticeIsError = true
            notice = error.localizedDescription
        }
    }
}
