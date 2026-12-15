import SwiftUI

/// 맥 서버 주소 입력 칸 (로그인 화면 설정 시트와 더보기 탭이 같이 쓴다)
struct ServerAddressSection: View {
    @Binding var baseURL: String

    var body: some View {
        Section("맥 서버 주소") {
            TextField(APIClient.defaultBaseURL, text: $baseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("기본 주소로") { baseURL = APIClient.defaultBaseURL }
        }
    }
}
