import AppKit
import SwiftUI

/// Multi-row or single-row open file tabs bar placed below `ViewerHeader` (aligned with IDEA Editor Tabs).
struct FileTabBar: View {
    let project: Project
    @Environment(AppStore.self) private var store
    @State private var measuredHeight: CGFloat = 0

    private var rowHeight: CGFloat { UI.s(25) }
    private let rowSpacing: CGFloat = 5
    private let verticalPadding: CGFloat = 6

    private var maxMultiRowHeight: CGFloat {
        let rows = max(1, store.settings.fileTabMaxRows)
        return CGFloat(rows) * rowHeight + CGFloat(rows - 1) * rowSpacing + verticalPadding * 2
    }

    var body: some View {
        let tabs = store.fileTabs.tabs(for: project.url)
        let activeID = store.fileTabs.activeTabID(for: project.url)
        Group {
            if store.settings.fileTabsMode == .singleRow {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(tabs) { tab in
                                FileTabPill(tab: tab, isActive: tab.id == activeID, isDirty: tab.id == activeID && store.viewer.isDirty,
                                            hasOthers: tabs.count > 1, hasRight: tabs.last?.id != tab.id)
                                    .id(tab.id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, verticalPadding)
                    }
                    .onChange(of: activeID) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
                    }
                }
            } else {
                let singleRowHeight = rowHeight + verticalPadding * 2
                let displayHeight = measuredHeight > 0 ? min(measuredHeight, maxMultiRowHeight) : singleRowHeight
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        TabFlowLayout(horizontalSpacing: 5, verticalSpacing: rowSpacing) {
                            ForEach(tabs) { tab in
                                FileTabPill(tab: tab, isActive: tab.id == activeID, isDirty: tab.id == activeID && store.viewer.isDirty,
                                            hasOthers: tabs.count > 1, hasRight: tabs.last?.id != tab.id)
                                    .id(tab.id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, verticalPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: FileTabBarHeightKey.self, value: geo.size.height)
                            }
                        )
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: displayHeight)
                    .onPreferenceChange(FileTabBarHeightKey.self) { height in
                        if height > 0, abs(height - measuredHeight) > 0.5 {
                            measuredHeight = height
                        }
                    }
                    .onChange(of: activeID) { _, id in
                        if let id { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
                    }
                }
            }
        }
        .background(Color.difSidebar.opacity(0.45))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.difHairline).frame(height: 1) }
    }
}

private struct FileTabBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct FileTabPill: View {
    let tab: FileTab
    let isActive: Bool
    let isDirty: Bool
    let hasOthers: Bool
    let hasRight: Bool
    @Environment(AppStore.self) private var store
    @State private var hovering = false
    @State private var closeHovering = false

    var body: some View {
        let showClose = isActive || hovering
        HStack(spacing: 6) {
            tabIcon
            Text(tab.fileName)
                .font(.ui(size: 12, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? Color.difText : Color.difText2)
                .lineLimit(1)
            if isDirty && !showClose {
                Circle()
                    .fill(Color.difAccent)
                    .frame(width: UI.s(6), height: UI.s(6))
            } else if showClose {
                Button {
                    store.closeFileTab(tab)
                } label: {
                    Image(systemName: isDirty && !closeHovering ? "circle.fill" : "xmark")
                        .font(.system(size: UI.s(isDirty && !closeHovering ? 6 : 8), weight: .semibold))
                        .foregroundStyle(isDirty && !closeHovering ? Color.difAccent : (closeHovering ? Color.difText : Color.difText3))
                        .frame(width: UI.s(15), height: UI.s(15))
                        .background(Circle().fill(closeHovering ? Color.difText.opacity(0.14) : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { closeHovering = $0 }
                .help(L("Close", "关闭"))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, showClose ? 6 : 9)
        .frame(height: UI.s(25))
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? Color.difSelection : (hovering ? Color.difHover : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isActive ? Color.difAccent.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture {
            if !isActive { store.selectFileTab(tab) }
        }
        .onHover { hovering = $0 }
        .help(tab.request.path)
        .contextMenu {
            Button(L("Close", "关闭")) { store.closeFileTab(tab) }
            Button(L("Close Other Tabs", "关闭其他标签")) { store.closeOtherFileTabs(keeping: tab) }
                .disabled(!hasOthers)
            Button(L("Close Tabs to the Right", "关闭右侧标签")) { store.closeFileTabsToRight(of: tab) }
                .disabled(!hasRight)
            Button(L("Close All Tabs", "关闭全部标签")) { store.closeAllFileTabs(in: tab.workspace) }
            Divider()
            Button(L("Copy Path", "复制路径")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.request.path, forType: .string)
            }
        }
    }

    @ViewBuilder
    private var tabIcon: some View {
        let ext = (tab.request.path as NSString).pathExtension.lowercased()
        if ext == "java" {
            JavaKindBadge(name: tab.fileName, fileURL: tab.request.root.appendingPathComponent(tab.request.path))
        } else {
            FileIcon(path: tab.request.path, size: 12)
        }
    }
}

/// Compact Java kind badge (`I` interface, `T` test, `C` class) matching IDEA's visual cue in DiffCode's palette.
struct JavaKindBadge: View {
    let name: String
    var fileURL: URL? = nil
    var kindOverride: Kind? = nil

    enum Kind {
        case interfaceType, testType, classType

        var letter: String {
            switch self {
            case .interfaceType: "I"
            case .testType: "T"
            case .classType: "C"
            }
        }

        var background: Color {
            switch self {
            case .interfaceType: Color(red: 0.23, green: 0.43, blue: 0.30)
            case .testType: Color(red: 0.18, green: 0.37, blue: 0.29)
            case .classType: Color(red: 0.16, green: 0.32, blue: 0.48)
            }
        }

        var foreground: Color {
            switch self {
            case .interfaceType: Color(red: 0.65, green: 0.89, blue: 0.63)
            case .testType: Color(red: 0.55, green: 0.91, blue: 0.71)
            case .classType: Color(red: 0.49, green: 0.77, blue: 0.98)
            }
        }
    }

    private var resolvedKind: Kind {
        if let kindOverride { return kindOverride }
        let stem = (name as NSString).deletingPathExtension
        if stem.hasSuffix("Test") || stem.hasSuffix("Tests") || stem.hasSuffix("IT") {
            return .testType
        }
        if let fileURL, JavaSymbolScanner.isInterfaceFile(fileURL) {
            return .interfaceType
        }
        return .classType
    }

    var body: some View {
        let k = resolvedKind
        Text(k.letter)
            .font(.system(size: UI.s(9), weight: .bold, design: .rounded))
            .foregroundStyle(k.foreground)
            .frame(width: UI.s(14), height: UI.s(14))
            .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(k.background))
    }
}

/// Multi-row wrapping layout for open file tabs.
private struct TabFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: min(maxWidth, usedWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + verticalSpacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}
