import Foundation

/// 카톡 원문에는 \r 단독·\u{2028}·\u{2029} 줄바꿈이 섞여 온다. 화면에 쓰기 전에 \n 하나로 통일한다
enum MessageText {
    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .joined(separator: "\n")
    }
}
