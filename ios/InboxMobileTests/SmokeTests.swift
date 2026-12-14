import XCTest
@testable import InboxMobile

final class SmokeTests: XCTestCase {
    func testBundleLoads() {
        XCTAssertNotNil(Bundle(for: SmokeTests.self))
    }
}
