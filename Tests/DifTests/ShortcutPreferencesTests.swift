import AppKit
import XCTest
@testable import DifKit

final class ShortcutPreferencesTests: XCTestCase {
    @MainActor
    func testOverridesPersistAndCanBeClearedOrRestored() throws {
        let name = "dif-shortcuts-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = ShortcutPreferences(defaults: defaults)
        let command = AppCommand(id: "nav.file", title: "Go to File", symbol: "doc", group: .navigate,
                                 key: "o", modifiers: [.command, .shift], action: {})
        let binding = KeyboardBinding(key: "p", modifiers: [.command, .option])
        XCTAssertNil(preferences.assign(binding, to: command.id, among: [command]))
        XCTAssertEqual(binding, ShortcutPreferences(defaults: defaults).binding(for: command))
        XCTAssertEqual("⌥⌘P", preferences.apply(command).shortcut)
        XCTAssertNil(preferences.assign(.unassigned, to: command.id, among: [preferences.apply(command)]))
        XCTAssertEqual("", preferences.apply(command).key)
        XCTAssertNil(preferences.restore(command, among: [preferences.apply(command)]))
        XCTAssertEqual("⇧⌘O", preferences.apply(command).shortcut)
    }

    @MainActor
    func testConflictsAndSystemShortcutsAreRejectedWithoutSaving() {
        let name = "dif-shortcuts-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = ShortcutPreferences(defaults: defaults)
        let commands = [
            AppCommand(id: "one", title: "One", symbol: "doc", group: .navigate, key: "o", modifiers: .command, action: {}),
            AppCommand(id: "two", title: "Two", symbol: "doc", group: .navigate, key: "f", modifiers: .command, action: {})
        ]
        XCTAssertNotNil(preferences.assign(.init(key: "f", modifiers: .command), to: "one", among: commands))
        XCTAssertNotNil(preferences.assign(.init(key: "q", modifiers: .command), to: "one", among: commands))
        XCTAssertNotNil(preferences.assign(.init(key: "a", modifiers: []), to: "one", among: commands))
        XCTAssertEqual("o", preferences.apply(commands[0]).key)
    }

    @MainActor
    func testDoubleShiftCanBeReplacedAndRestored() {
        let name = "dif-shortcuts-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = ShortcutPreferences(defaults: defaults)
        let command = AppCommand(id: "nav.everywhere", title: "Search", symbol: "doc", group: .navigate, shortcutLabel: "⇧⇧", action: {})
        XCTAssertEqual(.doubleShift, preferences.binding(for: command))
        XCTAssertNil(preferences.assign(.init(key: "p", modifiers: .command), to: command.id, among: [command]))
        XCTAssertEqual("p", preferences.apply(command).key)
        preferences.resetAll()
        XCTAssertEqual(.doubleShift, preferences.binding(for: command))
    }

    func testArrowFlagsAndShiftedPunctuationNormalizeForMatching() {
        let binding = KeyboardBinding(key: String(UnicodeScalar(NSLeftArrowFunctionKey)!), modifiers: [.command, .option])
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option, .function, .numericPad],
                                    timestamp: 0, windowNumber: 0, context: nil, characters: "\u{F702}",
                                    charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: 123)!
        XCTAssertTrue(binding.matches(event))
        XCTAssertEqual(KeyboardBinding(key: "]", modifiers: [.command, .shift]), KeyboardBinding(key: "}", modifiers: [.command, .shift]))
        XCTAssertEqual("⌥⌘←", binding.label)
    }
}
