import AppKit
import XCTest
@testable import DifKit

/// The user's own shortcuts (#74).
final class KeymapTests: XCTestCase {
    func testAShortcutReadsBackFromItsLabel() {
        let keys: [(String, NSEvent.ModifierFlags)] = [
            ("k", [.command, .shift]), (KeyLabel.function(4), []), (KeyLabel.function(12), [.command, .option, .shift, .control]),
            ("]", [.command, .option]), (",", [.control, .shift]), ("\r", .command), (" ", .control),
            (String(UnicodeScalar(UInt32(NSLeftArrowFunctionKey))!), .option), ("'", [.command, .shift]),
        ]
        for (key, modifiers) in keys {
            let label = KeyLabel.describe(key: key, modifiers: modifiers)
            let parsed = KeyLabel.parse(label)
            XCTAssertEqual(parsed?.key, key, label)
            XCTAssertEqual(parsed?.modifiers, modifiers, label)
        }
        XCTAssertNil(KeyLabel.parse("⌘F99"))
        XCTAssertNil(KeyLabel.parse("⌘Hyper"))
    }

    func testEditingKeysAndBareKeysAreRefused() {
        XCTAssertNotNil(Keymap.refusal(key: "c", modifiers: .command))
        XCTAssertNotNil(Keymap.refusal(key: "z", modifiers: [.command, .shift]))
        XCTAssertNotNil(Keymap.refusal(key: "q", modifiers: .command))
        XCTAssertNotNil(Keymap.refusal(key: "k", modifiers: .shift))
        XCTAssertNotNil(Keymap.refusal(key: "\r", modifiers: []))
        XCTAssertNil(Keymap.refusal(key: "c", modifiers: [.command, .shift]))
        XCTAssertNil(Keymap.refusal(key: KeyLabel.function(6), modifiers: .shift))
        XCTAssertNil(Keymap.refusal(key: "j", modifiers: .control))
    }

    func testAKeymapFileCarriesTheChangedShortcuts() {
        let mine = ["git.commit": "⌥⌘C", "view.log": ""]
        let text = Keymap.fileText(mine)
        XCTAssertEqual(Keymap.parseFile(text, known: ["git.commit", "view.log"]), mine)
        // Unknown commands, keys that aren't keys and comments are passed over; the last line for a command wins.
        let other = "# notes\nnot.here=⌘J\ngit.commit=⌘Hyper\ngit.commit=⌃J\n\nview.log = F9\nview.log=F8\n"
        XCTAssertEqual(Keymap.parseFile(other, known: ["git.commit", "view.log"]), ["git.commit": "⌃J", "view.log": "F8"])
    }

    func testAShortcutPutBackToItsDefaultLeavesNothingBehind() {
        let defaults = [AppCommand(id: "git.commit", title: "Commit", symbol: "", group: .git, key: "k", modifiers: .command) {}]
        var mine: [String: String] = [:]
        Keymap.put(&mine, defaults: defaults, id: "git.commit", key: "j", modifiers: .command)
        XCTAssertEqual(mine, ["git.commit": "⌘J"])
        Keymap.put(&mine, defaults: defaults, id: "git.commit", key: "", modifiers: [])
        XCTAssertEqual(mine, ["git.commit": ""])
        Keymap.put(&mine, defaults: defaults, id: "git.commit", key: "k", modifiers: .command)
        XCTAssertEqual(mine, [:])
        let applied = Keymap.apply(["git.commit": "⌥F7"], to: defaults)
        XCTAssertEqual(applied[0].key, KeyLabel.function(7))
        XCTAssertEqual(applied[0].modifiers, .option)
        XCTAssertEqual(Keymap.apply(["git.commit": ""], to: defaults)[0].shortcut, "")
    }
}
