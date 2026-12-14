import XCTest
@testable import InboxMobile

final class MessageTextTests: XCTestCase {
    func testBareCarriageReturnBecomesNewline() {
        XCTAssertEqual(MessageText.normalized("가\r나\r다"), "가\n나\n다")
    }
    func testCRLFBecomesSingleNewline() {
        XCTAssertEqual(MessageText.normalized("가\r\n나"), "가\n나")
    }
    func testParagraphSeparatorBecomesNewline() {
        XCTAssertEqual(MessageText.normalized("가\u{2029}나\u{2028}다"), "가\n나\n다")
    }
    func testPlainTextUnchanged() {
        XCTAssertEqual(MessageText.normalized("가 나"), "가 나")
    }
}
