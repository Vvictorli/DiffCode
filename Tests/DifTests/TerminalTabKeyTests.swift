import AppKit
import XCTest
@testable import DifKit

/// The keys that pick terminal tabs while a terminal has the keyboard, as in Terminal: ⌘1–⌘9, ⌃Tab and ⌃⇧Tab.
final class TerminalTabKeyTests: XCTestCase {
    func testCommandDigitsPickByPlace() {
        // Key codes of the digit row, whatever the layout types there.
        XCTAssertEqual(DifTerminalView.tabSwitch(keyCode: 18, flags: .command), .number(1))
        XCTAssertEqual(DifTerminalView.tabSwitch(keyCode: 23, flags: .command), .number(5))
        XCTAssertEqual(DifTerminalView.tabSwitch(keyCode: 25, flags: .command), .number(9))
        // ⌘0 is not a tab, and other modifiers leave the digits to the shell or the menus.
        XCTAssertNil(DifTerminalView.tabSwitch(keyCode: 29, flags: .command))
        XCTAssertNil(DifTerminalView.tabSwitch(keyCode: 18, flags: [.command, .shift]))
        XCTAssertNil(DifTerminalView.tabSwitch(keyCode: 18, flags: .option))
    }

    func testControlTabSteps() {
        XCTAssertEqual(DifTerminalView.tabSwitch(keyCode: 48, flags: .control), .step(1))
        XCTAssertEqual(DifTerminalView.tabSwitch(keyCode: 48, flags: [.control, .shift]), .step(-1))
        // Caps Lock and the like do not count; plain Tab completes in the shell.
        XCTAssertEqual(DifTerminalView.tabSwitch(keyCode: 48, flags: [.control, .capsLock]), .step(1))
        XCTAssertNil(DifTerminalView.tabSwitch(keyCode: 48, flags: []))
        XCTAssertNil(DifTerminalView.tabSwitch(keyCode: 48, flags: .command))
    }
}
