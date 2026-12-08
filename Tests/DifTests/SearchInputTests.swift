import AppKit
import SwiftUI
import XCTest
@testable import DifKit

final class SearchInputTests: XCTestCase {
    @MainActor
    func testCompositionUpdatesWithoutACommittedTextNotification() async throws {
        _ = NSApplication.shared
        var query = "Health"
        let parent = SearchField(text: Binding(get: { query }, set: { query = $0 }), placeholder: "", focusToken: 0)
        let coordinator = SearchField.Coordinator(parent)
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 400, height: 30))
        field.stringValue = query
        field.delegate = coordinator
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(field)
        coordinator.wantsFocus = true
        coordinator.focusIfWanted(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        for text in ["device", "deviceser", "deviceService"] {
            editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            // 输入法只更新 marked text；不额外补发 didChangeText 或 controlTextDidChange。
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(text, editor.string)
            XCTAssertEqual(text, query)
            XCTAssertTrue(editor.hasMarkedText())
        }
    }

    @MainActor
    func testMarkedTextUpdatesQueryWithoutEndingComposition() throws {
        _ = NSApplication.shared
        var query = "Health"
        let parent = SearchField(text: Binding(get: { query }, set: { query = $0 }), placeholder: "", focusToken: 0)
        let coordinator = SearchField.Coordinator(parent)
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 400, height: 30))
        field.stringValue = query
        field.delegate = coordinator
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: 0, length: query.utf16.count))
        editor.setMarkedText("deviceser", selectedRange: NSRange(location: 9, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.didChangeText()
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual("deviceser", field.stringValue)
        XCTAssertEqual("deviceser", query)
        XCTAssertTrue(editor.hasMarkedText(), "Live search must preserve the input method's composition")
        editor.unmarkText()
        editor.didChangeText()
        XCTAssertEqual("deviceser", query)
    }
}
