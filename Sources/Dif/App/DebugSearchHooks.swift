#if DEBUG || DIF_HOOKS
import AppKit

@MainActor
enum DebugSearchHooks {
    static func perform(_ action: String, store: AppStore) -> Bool {
        let parts = action.split(separator: ":", maxSplits: 1).map(String.init)
        let value = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "quickmask": store.quickOpen.fileMask = value; store.quickOpen.update()
        case "findmask": store.finder.options.fileMask = value; store.finder.search()
        case "searchcompose": compose(value, store: store)
        case "searchstate": reportSearch(store)
        case "shortcutsettings": store.settingsPage = .shortcuts; store.present(.settings)
        case "shortcutfilter":
            let fields = views(store.window?.contentView).compactMap { $0 as? NSTextField }
            if let field = fields.first(where: { $0.placeholderString == L("Search actions or shortcuts", "搜索操作或快捷键") }) {
                field.window?.makeFirstResponder(field)
                if let editor = field.currentEditor() as? NSTextView {
                    editor.selectAll(nil)
                    editor.insertText(value, replacementRange: editor.selectedRange())
                }
            }
        case "shortcutrecord":
            let buttons = views(store.window?.contentView).compactMap { $0 as? ShortcutRecorder.Button }
            buttons.first { $0.identifier?.rawValue == value }?.performClick(nil)
        case "shortcutstate": reportShortcuts(store)
        case "shortcutreset": store.shortcuts.resetAll()
        default: return false
        }
        return true
    }

    private static func compose(_ text: String, store: AppStore) {
        guard let field = views(store.window?.contentView).compactMap({ $0 as? SearchField.Field }).first else { return }
        field.window?.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.selectAll(nil)
        editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.didChangeText()
    }

    private static func reportSearch(_ store: AppStore) {
        let paths = store.quickOpen.items.compactMap { item -> String? in
            if case .file(_, let path, _, _) = item { return path }
            return nil
        }
        let marked = (store.window?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
        let value = "search: query=\(store.quickOpen.query) mask=\(store.quickOpen.fileMask) marked=\(marked) files=\(paths) contentQuery=\(store.finder.query) contentFiles=\(Set(store.finder.hits.map(\.path)).sorted())\n"
        FileHandle.standardError.write(Data(value.utf8))
    }

    private static func reportShortcuts(_ store: AppStore) {
        for command in store.commands where ["nav.file", "nav.definitionBack", "nav.everywhere", "edit.find"].contains(command.id) {
            let item = menuItems(NSApp.mainMenu).first { $0.title == command.title || $0.title.hasPrefix(command.title + "    ") }
            let value = "shortcut: \(command.id)=\(command.shortcut) menuKey=\(item?.keyEquivalent ?? "nil") menuFlags=\(item?.keyEquivalentModifierMask.rawValue ?? 0)\n"
            FileHandle.standardError.write(Data(value.utf8))
        }
    }

    private static func views(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views($0) }
    }

    private static func menuItems(_ menu: NSMenu?) -> [NSMenuItem] {
        guard let menu else { return [] }
        return menu.items + menu.items.flatMap { menuItems($0.submenu) }
    }
}
#endif
