import AppKit
import Observation

extension Notification.Name {
    static let difShortcutsChanged = Notification.Name("DiffCode.shortcutsChanged")
}

@MainActor
@Observable
final class ShortcutPreferences {
    static let shared = ShortcutPreferences()
    private(set) var overrides: [String: KeyboardBinding]
    @ObservationIgnored private let defaults: UserDefaults
    private static let storageKey = "keyboardShortcutOverrides"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        overrides = defaults.data(forKey: Self.storageKey).flatMap {
            try? JSONDecoder().decode([String: KeyboardBinding].self, from: $0)
        } ?? [:]
    }

    func binding(for command: AppCommand) -> KeyboardBinding {
        resolve(command.id, fallback: command.shortcutLabel == "⇧⇧" ? .doubleShift : KeyboardBinding(key: command.key, modifiers: command.modifiers))
    }

    func resolve(_ id: String, fallback: KeyboardBinding) -> KeyboardBinding { overrides[id] ?? fallback }

    func apply(_ command: AppCommand) -> AppCommand {
        guard let binding = overrides[command.id] else { return command }
        var command = command
        command.key = binding.key
        command.modifiers = binding.modifiers
        command.shortcutLabel = binding == .doubleShift ? "⇧⇧" : nil
        return command
    }

    func assign(_ binding: KeyboardBinding, to id: String, among commands: [AppCommand]) -> String? {
        guard let command = commands.first(where: { $0.id == id }) else { return L("Command is unavailable", "操作不可用") }
        if binding == self.binding(for: command) { return nil }
        guard binding.isRecordable else { return L("Use ⌘, ⌥ or ⌃ with a key, or a function key", "请使用 ⌘、⌥ 或 ⌃ 加一个按键，或使用功能键") }
        guard !binding.isSystemReserved else { return L("This shortcut is used by macOS or standard editing", "此快捷键用于 macOS 或标准编辑操作") }
        if let error = conflict(binding, for: id, among: commands) { return error }
        overrides[id] = binding
        save()
        return nil
    }

    func restore(_ command: AppCommand, among commands: [AppCommand]) -> String? {
        let binding = command.shortcutLabel == "⇧⇧" ? KeyboardBinding.doubleShift : KeyboardBinding(key: command.key, modifiers: command.modifiers)
        if let error = conflict(binding, for: command.id, among: commands) { return error }
        overrides.removeValue(forKey: command.id)
        save()
        return nil
    }

    func resetAll() {
        overrides = [:]
        save()
    }

    private func conflict(_ binding: KeyboardBinding, for id: String, among commands: [AppCommand]) -> String? {
        guard binding != .unassigned else { return nil }
        let collision = commands.first { other in
            guard other.id != id else { return false }
            // 默认 ⌘K 在终端聚焦时清屏，其余情况下提交；两者本来就按上下文共用。
            if Set([id, other.id]) == Set(["git.commit", "term.clear"]) { return false }
            return self.binding(for: other) == binding
        }
        return collision.map { L("Already used by “\($0.title)”", "已被“\($0.title)”使用") }
    }

    private func save() {
        if overrides.isEmpty { defaults.removeObject(forKey: Self.storageKey) }
        else if let data = try? JSONEncoder().encode(overrides) { defaults.set(data, forKey: Self.storageKey) }
        NotificationCenter.default.post(name: .difShortcutsChanged, object: self)
    }
}
