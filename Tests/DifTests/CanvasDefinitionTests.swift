import AppKit
import XCTest
@testable import DifKit

final class CanvasDefinitionTests: XCTestCase {
    @MainActor
    private final class Harness {
        let window: NSWindow
        let container = CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 1056, height: 400))
        var canvas: CodeCanvasView { container.canvas }
        var hits: [(Side, TextPosition)] = []
        var implHits: [(Side, TextPosition)] = []

        init(mode: CodeCanvasView.Mode = .single) {
            window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = container
            container.layoutSubtreeIfNeeded()
            let doc = DiffDocument(left: TextBuffer(lines: ["old", "removed", "Helper.work();"]),
                                   right: TextBuffer(lines: ["new", "Helper.work();"]),
                                   hunks: [Hunk(leftStart: 0, leftCount: 2, rightStart: 0, rightCount: 1)],
                                   language: .detect(path: "A.java"), isPlainFile: mode == .single)
            container.show(doc, mode: mode, preserveScroll: false)
            canvas.onDefinition = { [weak self] side, position in self?.hits.append((side, position)) }
            canvas.onImplementation = { [weak self] side, position in self?.implHits.append((side, position)) }
        }

        func click(_ point: CGPoint, flags: NSEvent.ModifierFlags = .command) {
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: canvas.convert(point, to: nil),
                                          modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            canvas.handleMouseDown(event)
        }

        func symbolPoint() -> CGPoint {
            let rect = canvas.viewRect(line: 1, from: 7, to: 8)
            return CGPoint(x: rect.minX + 1, y: rect.midY)
        }

        deinit { MainActor.assumeIsolated { window.close() } }
    }

    @MainActor
    func testCommandClickUsesSourceLineInEveryMode() {
        for mode in [CodeCanvasView.Mode.single, .sideBySide, .unified] {
            let h = Harness(mode: mode)
            h.click(h.symbolPoint())
            XCTAssertEqual(1, h.hits.count)
            XCTAssertEqual(.right, h.hits.first?.0)
            XCTAssertEqual(TextPosition(row: 1, column: 7), h.hits.first?.1)
        }
    }

    @MainActor
    func testOrdinaryClickStillSelectsText() {
        let h = Harness()
        h.click(h.symbolPoint(), flags: [])
        XCTAssertTrue(h.hits.isEmpty)
        XCTAssertNotNil(h.canvas.selection)
    }

    @MainActor
    func testGutterAndEmptySpaceDoNotRequestDefinitions() {
        let h = Harness()
        h.click(CGPoint(x: 2, y: h.symbolPoint().y))
        h.click(CGPoint(x: h.canvas.bounds.width - 30, y: h.symbolPoint().y))
        h.click(CGPoint(x: h.symbolPoint().x, y: 380))
        XCTAssertTrue(h.hits.isEmpty)
    }

    @MainActor
    func testUnifiedRemovedLineIsIdentifiedAsHistorical() {
        let h = Harness(mode: .unified)
        let symbol = h.symbolPoint()
        let line = h.canvas.codeFont.lineHeight
        h.click(CGPoint(x: symbol.x - 7 * h.canvas.codeFont.charWidth, y: symbol.y - 2 * line))
        XCTAssertEqual(.left, h.hits.first?.0)
    }

    @MainActor
    func testBackShortcutAcceptsTheFunctionFlagOfArrowKeys() {
        let h = Harness()
        var returned = false
        h.canvas.onDefinitionBack = { returned = true }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option, .function, .numericPad],
                                    timestamp: 0, windowNumber: h.window.windowNumber, context: nil,
                                    characters: "\u{F702}", charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123)!
        h.canvas.keyDown(with: event)
        XCTAssertTrue(returned)
    }

    @MainActor
    func testRemappingBackDoesNotLeaveTheOldShortcutActive() {
        let h = Harness()
        var count = 0
        h.canvas.onDefinitionBack = { count += 1 }
        h.canvas.definitionBackShortcut = { ("b", [.command, .option]) }
        func key(_ text: String, code: UInt16) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
                             timestamp: 0, windowNumber: h.window.windowNumber, context: nil,
                             characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
        }
        h.canvas.keyDown(with: key("\u{F702}", code: 123))
        XCTAssertEqual(0, count)
        h.canvas.keyDown(with: key("b", code: 11))
        XCTAssertEqual(1, count)
        h.canvas.definitionBackShortcut = { nil }
        h.canvas.keyDown(with: key("b", code: 11))
        XCTAssertEqual(1, count)
    }

    @MainActor
    func testWrappedUnicodeLineKeepsUTF16Column() {
        let h = Harness()
        let text = "/* 😀 中文 */ " + String(repeating: " ", count: 130) + "Helper.work();"
        let column = (text as NSString).range(of: "work").location
        let doc = DiffDocument(left: .empty, right: TextBuffer(lines: [text]), hunks: [], language: .detect(path: "A.java"), isPlainFile: true)
        h.canvas.wrapsLines = true
        h.container.show(doc, mode: .single, preserveScroll: false)
        let rect = h.canvas.viewRect(line: 0, from: column, to: column + 1)
        h.click(CGPoint(x: rect.minX + 1, y: rect.midY))
        XCTAssertEqual(TextPosition(row: 0, column: column), h.hits.first?.1)
    }

    @MainActor
    func testOptionCommandClickRequestsImplementation() {
        let h = Harness()
        h.click(h.symbolPoint(), flags: [.command, .option])
        XCTAssertTrue(h.hits.isEmpty)
        XCTAssertEqual(1, h.implHits.count)
        XCTAssertEqual(.right, h.implHits.first?.0)
        XCTAssertEqual(TextPosition(row: 1, column: 7), h.implHits.first?.1)
    }
}
