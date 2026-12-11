import XCTest
@testable import DifKit

final class WindowTests: XCTestCase {
    /// macOS 26.0's toolbar takes the clicks meant for the headers under it (#79); later versions keep the toolbar.
    func testOnlyMacOS26Point0GoesWithoutTheToolbar() {
        func takes(_ major: Int, _ minor: Int, _ patch: Int = 0) -> Bool {
            AppDelegate.toolbarTakesClicks(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
        }
        XCTAssertTrue(takes(26, 0))
        XCTAssertTrue(takes(26, 0, 1))
        XCTAssertFalse(takes(26, 1))
        XCTAssertFalse(takes(15, 7))
        XCTAssertFalse(takes(27, 0, 1))
    }
}
