import AppKit

enum KeyboardBinding: Codable, Equatable, Sendable {
    case combination(key: String, modifiers: UInt)
    case doubleShift
    case unassigned

    static let modifierKeys: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    static let shifted: [String: String] = ["]": "}", "[": "{", ".": ">", ",": "<", "/": "?", ";": ":", "'": "\"",
                                           "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&",
                                           "8": "*", "9": "(", "0": ")", "-": "_", "=": "+", "`": "~"]

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        guard !key.isEmpty else { self = .unassigned; return }
        let flags = modifiers.intersection(Self.modifierKeys)
        let lower = key.lowercased()
        let normalized = flags.contains(.shift) ? Self.shifted.first(where: { $0.value == lower })?.key ?? lower : lower
        self = .combination(key: normalized, modifiers: flags.rawValue)
    }

    var key: String {
        if case .combination(let key, _) = self { return key }
        return ""
    }

    var modifiers: NSEvent.ModifierFlags {
        if case .combination(_, let flags) = self { return NSEvent.ModifierFlags(rawValue: flags).intersection(Self.modifierKeys) }
        return []
    }

    var label: String {
        self == .doubleShift ? "⇧⇧" : KeyLabel.describe(key: key, modifiers: modifiers)
    }

    var isRecordable: Bool {
        if self == .unassigned || self == .doubleShift { return true }
        guard key.count == 1 else { return false }
        let function = key.unicodeScalars.first.map { Int($0.value) >= NSF1FunctionKey && Int($0.value) <= NSF35FunctionKey } ?? false
        return function || !modifiers.intersection([.command, .option, .control]).isEmpty
    }

    var isSystemReserved: Bool {
        let keys = ["q", "h", "m", "w", ",", "c", "v", "x", "a", "z", "`"]
        return modifiers == .command && keys.contains(key)
            || modifiers == [.command, .shift] && key == "z"
            || modifiers == [.command, .option] && key == "h"
            || modifiers == [.command, .control] && key == "f"
    }

    func matches(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !key.isEmpty, let typed = event.charactersIgnoringModifiers else { return false }
        return self == KeyboardBinding(key: typed, modifiers: event.modifierFlags)
    }
}
