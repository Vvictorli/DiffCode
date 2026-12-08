import SwiftUI

enum SettingsPage: String, CaseIterable {
    case general, fonts, viewer, git, ai, shortcuts

    var title: String {
        switch self {
        case .general: L("General", "通用")
        case .fonts: L("Fonts", "字体")
        case .viewer: L("Code View", "代码视图")
        case .git: L("Git & Tools", "Git 与工具")
        case .ai: "AI"
        case .shortcuts: L("Shortcuts", "快捷键")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .fonts: "textformat.size"
        case .viewer: "doc.text.magnifyingglass"
        case .git: "arrow.triangle.branch"
        case .ai: "sparkles"
        case .shortcuts: "keyboard"
        }
    }
}

struct ShortcutSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var query = ""
    @State private var error: String?
    @State private var hoveredID: String?

    private enum Layout {
        static let rowHeight: CGFloat = 32
        static let headerHeight: CGFloat = 24
        static let groupSpacing: CGFloat = 16
        static let listInset: CGFloat = 8
        static let minimumListHeight: CGFloat = 64
        static let maximumListHeight: CGFloat = 400
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.ui(size: 12)).foregroundStyle(Color.difText3)
                    SearchField(text: $query, placeholder: L("Search actions or shortcuts", "搜索操作或快捷键"),
                                font: .systemFont(ofSize: 12 * UI.scale), focusToken: 0,
                                onCancel: { store.dismissPopup() })
                }
                .padding(.horizontal, 8)
                .frame(height: UI.s(28))
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.difChip))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.difHairline, lineWidth: 1))
                BannerButton(title: L("Restore Defaults", "恢复默认"), prominent: false) {
                    store.shortcuts.resetAll()
                    error = nil
                }
            }
            Text(L("Click a shortcut, then press its new keys. Esc cancels. Changes apply immediately.",
                   "点击快捷键后按下新的组合键，Esc 取消。修改立即生效。"))
                .font(.ui(size: 11.5)).foregroundStyle(Color.difText3)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(AppCommand.Group.allCases, id: \.self) { group in
                        let commands = filtered.filter { $0.group == group }
                        if !commands.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                SectionLabel(text: group.title)
                                    .frame(height: UI.s(16), alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.bottom, 8)
                                ForEach(commands) { command in shortcutRow(command) }
                            }
                        }
                    }
                    if filtered.isEmpty {
                        Text(L("No matching actions", "没有匹配的操作")).foregroundStyle(Color.difText3)
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(height: UI.s(listHeight))
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.ui(size: 12)).foregroundStyle(Color.difRemoved)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.difRemoved.opacity(0.08)))
            }
        }
        .padding(20)
    }

    private var listHeight: CGFloat {
        let groups = Set(filtered.map(\.group)).count
        let rows = CGFloat(filtered.count) * Layout.rowHeight
        let headings = CGFloat(groups) * Layout.headerHeight
        let gaps = CGFloat(max(0, groups - 1)) * Layout.groupSpacing
        return min(Layout.maximumListHeight, max(Layout.minimumListHeight, rows + headings + gaps + Layout.listInset))
    }

    private var filtered: [AppCommand] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return store.defaultCommands.filter {
            needle.isEmpty || $0.title.lowercased().contains(needle) || store.shortcuts.binding(for: $0).label.lowercased().contains(needle)
        }
    }

    private func shortcutRow(_ command: AppCommand) -> some View {
        HStack(spacing: 12) {
            Text(command.title).font(.ui(size: 12.5)).foregroundStyle(Color.difText2).lineLimit(1).help(command.title)
            Spacer(minLength: 8)
            ShortcutRecorder(commandID: command.id, binding: store.shortcuts.binding(for: command)) {
                error = store.shortcuts.assign($0, to: command.id, among: store.commands)
            }
            .frame(width: UI.s(112), height: UI.s(24))
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.difChip))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.difHairline, lineWidth: 1))
            Menu {
                Button(L("Clear Shortcut", "清除快捷键")) {
                    error = store.shortcuts.assign(.unassigned, to: command.id, among: store.commands)
                }
                Button(L("Restore Default", "恢复默认")) {
                    error = store.shortcuts.restore(command, among: store.commands)
                }
                if command.id == "nav.everywhere" {
                    Button(L("Double Shift", "双击 Shift")) {
                        error = store.shortcuts.assign(.doubleShift, to: command.id, among: store.commands)
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.ui(size: 12)).foregroundStyle(Color.difText3)
                    .frame(width: UI.s(24), height: UI.s(24))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Clear or restore this shortcut", "清除或恢复此快捷键"))
        }
        .padding(.horizontal, 8)
        .frame(height: UI.s(Layout.rowHeight))
        .background(RoundedRectangle(cornerRadius: 8).fill(hoveredID == command.id ? Color.difHover : Color.clear))
        .onHover { hoveredID = $0 ? command.id : nil }
    }
}
