import SwiftUI

/// The terminals: the list of every tab on the left, the one picked on the right. Under the viewer, beside it in a
/// column (#43), or filling the window when maximized.
struct TerminalPanel: View {
    let project: Project
    /// The panel stands in a tall, narrow column (#43).
    var column = false
    /// The panel's top edge is the window's: it has a header in the title bar's row, as the other parts do.
    var atTop = false
    /// The panel fills the window, over everything else.
    var maximized = false
    /// Drawn as a picture that moves while the panel grows or shrinks: the terminal is this image of it, and nothing
    /// in it is an AppKit view, so all of it moves as one.
    var still: NSImage?
    @Environment(AppStore.self) private var store

    /// Below this width the tab list shows only the projects' icons.
    static let compactBelow: CGFloat = 560

    var body: some View {
        let manager = store.terminals
        let shown = manager.shown(in: project)
        VStack(spacing: 0) {
            if atTop || maximized {
                header
                Rectangle().fill(Color.difHairline).frame(height: 1)
            }
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    // The list of tabs only while it says more than the sidebar does (#76).
                    if manager.listShown(sidebarVisible: store.sidebarVisible) {
                        TerminalTabList(shownID: shown?.id, compact: proxy.size.width < UI.s(Self.compactBelow), scrolls: still == nil)
                        Rectangle().fill(Color.difHairline).frame(width: 1)
                    }
                    VStack(spacing: 0) {
                        if !(atTop || maximized) {
                            TerminalHeader(session: shown, isFocused: shown != nil && manager.focusedID == shown?.id) { buttons }
                        }
                        if let still {
                            stillTerminal(still)
                        } else if let shown {
                            // One container per tab: picking another mounts its terminal, and the shell keeps running.
                            TerminalHost(session: shown).id(shown.id)
                        } else {
                            empty
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Color.difWindow)
    }

    /// The terminal's picture, where the terminal sits in its container, cut off where the panel ends. An overlay, so
    /// a picture bigger than the panel (shrinking back) never pushes the rest of it about.
    private func stillTerminal(_ image: NSImage) -> some View {
        let inset = TerminalContainerView.inset
        return Color(nsColor: NSColor(hex: TerminalTheme.current(for: NSApp.effectiveAppearance).background))
            .overlay(alignment: .topLeading) {
                Image(nsImage: image)
                    .frame(width: image.size.width, height: image.size.height)
                    .offset(x: inset.left, y: inset.top)
            }
            .clipped()
    }

    private var buttons: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "plus", help: store.tip(L("New Terminal Tab", "新建终端标签"), "term.new"), size: 11.5) { newTab() }
            IconButton(symbol: maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       help: maximized ? store.tip(L("Restore Terminal", "还原终端"), "term.maximize") : store.tip(L("Maximize Terminal", "最大化终端"), "term.maximize"),
                       size: 10.5) { store.terminals.toggleMaximized() }
            IconButton(symbol: column && !maximized ? "chevron.right" : "chevron.down", help: store.tip(L("Hide Terminal", "隐藏终端"), "view.terminal"),
                       size: 11) { store.hideTerminals() }
        }
    }

    /// ＋: a tab beside the one that shows. Maximized, a tab in the home folder can be had too.
    private func newTab() {
        guard maximized else { return store.terminals.newTab() }
        let manager = store.terminals
        let owner = manager.shown(in: project)?.projectID.flatMap { store.project($0) } ?? project
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(L("New Tab in \(owner.name)", "在 \(owner.name) 中新建标签")) { manager.open(in: owner) })
        menu.addItem(ClosureMenuItem(L("New Tab in Home Folder", "在主目录新建标签")) { manager.openHome() })
        popUpAtPointer(menu)
    }

    /// In the title bar's row: the panel's name and buttons, and the layout button when this is the top right part.
    private var header: some View {
        // A narrow column drops the name.
        ViewThatFits(in: .horizontal) {
            headerRow(title: true)
            headerRow(title: false)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, underTrafficLights ? 84 : 14)
        .padding(.trailing, 10)
        .frame(height: store.titlebarHeight)
        .clipped()
        .background { if still == nil { WindowDragArea() } }
    }

    private var underTrafficLights: Bool {
        maximized ? !store.isFullScreen && !store.usesTabs : store.isUnderTrafficLights(.terminal)
    }

    private func headerRow(title: Bool) -> some View {
        HStack(spacing: 6) {
            if title {
                Text(L("Terminal", "终端"))
                    .font(.ui(size: 12, weight: .semibold))
                    .foregroundStyle(Color.difText2)
                    .lineLimit(1)
                    .fixedSize()
                if let shown = store.terminals.shown(in: project) {
                    Text(shown.subtitle.isEmpty ? shown.processName : "\(shown.processName) · \(shown.subtitle)")
                        .font(.ui(size: 11.5))
                        .foregroundStyle(Color.difText3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    TerminalCloseButton(session: shown)
                }
            }
            Spacer(minLength: 0)
            buttons
            if !maximized, store.hostsSwitches(.terminal) {
                Divider().frame(height: UI.s(14))
                LayoutSwitches(terminalButton: false)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text(L("No terminal open in \(project.name)", "\(project.name) 里还没有打开终端"))
                .font(.ui(size: 12.5))
                .foregroundStyle(Color.difText3)
            Button {
                store.terminals.open(in: project)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                    Text(L("New Terminal Tab", "新建终端标签"))
                    KeyCaps(shortcut: store.shortcutLabel("term.new"))
                }
                .font(.ui(size: 12.5, weight: .medium))
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.difSelection))
                .foregroundStyle(Color.difText)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Over the terminal that shows, when the panel has no header of its own in the title bar: what it is running, and
/// the panel's buttons.
private struct TerminalHeader<Buttons: View>: View {
    let session: TerminalSession?
    var isFocused: Bool
    @ViewBuilder var buttons: Buttons

    static var height: CGFloat { UI.s(26) }

    var body: some View {
        HStack(spacing: 6) {
            if let session {
                Circle()
                    .fill(TerminalTabRow.dotColor(session))
                    .frame(width: 6, height: 6)
                Text(session.processName)
                    .font(.ui(size: 11.5, weight: isFocused ? .semibold : .medium))
                    .foregroundStyle(isFocused ? Color.difText : Color.difText2)
                    .lineLimit(1)
                    .fixedSize()
                if !session.subtitle.isEmpty {
                    Text(session.subtitle)
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difText3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if let session {
                // Always there, so a tab can be closed without knowing the shortcut.
                TerminalCloseButton(session: session)
            }
            buttons
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: Self.height)
        .background(Color.difPanel)
        .overlay(alignment: .top) {
            Rectangle().fill(isFocused ? Color.difAccent : Color.clear).frame(height: 1.5)
        }
    }
}

/// ✕: closes the tab, asking first when a program is running in it.
private struct TerminalCloseButton: View {
    let session: TerminalSession
    @Environment(AppStore.self) private var store
    @State private var hovering = false

    var body: some View {
        Button {
            store.terminals.close(session)
        } label: {
            Image(systemName: "xmark")
                .font(.ui(size: 8.5, weight: .bold))
                .foregroundStyle(hovering ? Color.difText : Color.difText3)
                .frame(width: UI.s(18), height: UI.s(18))
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering ? Color.difHover : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L("Close Terminal Tab (⌘W)", "关闭终端标签 (⌘W)"))
    }
}

/// Every tab, of every project, in the sidebar's order: the project's icon and name, what the tab is running.
private struct TerminalTabList: View {
    let shownID: UUID?
    /// Only the icons, in a narrow panel.
    var compact: Bool
    /// A scroll view is an AppKit view, which does not move in step with the rest: the moving picture goes without.
    var scrolls = true
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if scrolls {
                ScrollView(.vertical) { rows }
                    .scrollIndicators(.never)
            } else {
                rows.frame(maxHeight: .infinity, alignment: .top).clipped()
            }
        }
        .frame(width: compact ? UI.s(44) : UI.s(184))
        .frame(maxHeight: .infinity)
        .background(Color.difPanel)
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(store.terminals.tabs) { session in
                TerminalTabRow(session: session, isShown: session.id == shownID, compact: compact)
            }
        }
        .padding(.horizontal, compact ? 4 : 6)
        .padding(.vertical, 6)
    }
}

private struct TerminalTabRow: View {
    let session: TerminalSession
    var isShown: Bool
    var compact: Bool
    @Environment(AppStore.self) private var store
    @State private var hovering = false

    static func dotColor(_ session: TerminalSession) -> Color {
        if session.needsAttention { return .orange }
        if session.isBusy { return Color.difAdded }
        return Color.difText3.opacity(0.6)
    }

    var body: some View {
        let project = session.projectID.flatMap { store.project($0) }
        HStack(spacing: 8) {
            icon(project)
                .overlay(alignment: .bottomTrailing) {
                    if compact || session.needsAttention || session.isBusy {
                        Circle()
                            .fill(Self.dotColor(session))
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(Color.difPanel, lineWidth: 1.5))
                            .offset(x: 2, y: 2)
                    }
                }
            if !compact {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name(project))
                        .font(.ui(size: 12, weight: isShown ? .semibold : .medium))
                        .foregroundStyle(isShown ? Color.difText : Color.difText2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(session.subtitle.isEmpty ? session.processName : "\(session.processName) · \(session.subtitle)")
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difText3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Button {
                    store.terminals.close(session)
                } label: {
                    Image(systemName: "xmark")
                        .font(.ui(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.difText3)
                        .frame(width: UI.s(18), height: UI.s(18))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The picked tab always shows its ✕; the others when the pointer is over them.
                .opacity(hovering || isShown ? 1 : 0)
                .help(L("Close Terminal Tab (⌘W)", "关闭终端标签 (⌘W)"))
            }
        }
        .padding(.horizontal, compact ? 0 : 8)
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        .frame(height: UI.s(compact ? 36 : 40))
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(isShown ? Color.difSelection : hovering ? Color.difHover : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { store.terminals.select(session) }
        .onHover { hovering = $0 }
        .help(compact ? "\(name(project)) · \(session.processName)\n\(session.directory.path)" : session.directory.path)
        .contextMenu {
            Button(L("New Tab Here", "在这里新建标签")) {
                if let project { store.terminals.open(in: project, directory: session.directory) } else { store.terminals.openHome() }
            }
            Button(L("Clear", "清屏")) {
                store.terminals.select(session)
                store.terminals.clearFocused()
            }
            Divider()
            Button(L("Close Terminal Tab", "关闭终端标签")) { store.terminals.close(session) }
        }
    }

    /// The project's name, with the folder the tab was opened in when that is not the project's own.
    private func name(_ project: Project?) -> String {
        guard let project else { return L("Home", "主目录") }
        return session.directory.projectKey == project.key ? project.name : "\(project.name) › \(session.directory.lastPathComponent)"
    }

    @ViewBuilder private func icon(_ project: Project?) -> some View {
        if let project {
            ProjectAvatar(name: project.name, icon: project.icon, size: 20)
        } else {
            Image(systemName: "house.fill")
                .font(.ui(size: 10, weight: .semibold))
                .foregroundStyle(Color.difText2)
                .frame(width: UI.s(20), height: UI.s(20))
                .background(RoundedRectangle(cornerRadius: UI.s(20) * 0.22, style: .continuous).fill(Color.difChip))
        }
    }
}

/// Mounts a session's long-lived terminal view.
private struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> TerminalContainerView { TerminalContainerView(session: session) }
    func updateNSView(_ view: TerminalContainerView, context: Context) {}
}

final class TerminalContainerView: NSView {
    private let session: TerminalSession
    /// The right edge stays clear of a divider's grab strip, so the terminal's own pointer never competes with it.
    static let inset = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: DividerGrip.grabWidth / 2 + 1)

    init(session: TerminalSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        // Taken from the container that showed it before: taking it out of the window takes the keyboard from it.
        if let window = session.view.window, window.firstResponder === session.view { session.wantsFocus = true }
        addSubview(session.view)
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(schemeChanged), name: .difSchemeChanged, object: nil)
    }

    @objc private func schemeChanged() { applyTheme() }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        // The view may have been adopted by a newer container; only the current owner lays it out.
        guard session.view.superview === self else { return }
        let inset = Self.inset
        let frame = NSRect(x: inset.left, y: inset.bottom, width: max(0, bounds.width - inset.left - inset.right),
                           height: max(0, bounds.height - inset.top - inset.bottom))
        if session.view.frame != frame { session.view.frame = frame }
        if frame.width > 80, frame.height > 40, window != nil {
            session.startIfNeeded()
            takeFocusIfWanted()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    private func takeFocusIfWanted() {
        guard session.wantsFocus, let window else { return }
        session.wantsFocus = false
        // After this layout pass, so SwiftUI has finished mounting the panel.
        DispatchQueue.main.async { [session] in
            if session.view.window === window { window.makeFirstResponder(session.view) }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    private func applyTheme() {
        let theme = TerminalTheme.current(for: effectiveAppearance)
        layer?.backgroundColor = NSColor(hex: theme.background).cgColor
        session.applyTheme(theme)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(session.view)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { session.view.setScrollerVisible(true) }
    override func mouseExited(with event: NSEvent) { session.view.setScrollerVisible(false) }

    /// The margin around the terminal scrolls it too.
    override func scrollWheel(with event: NSEvent) {
        if session.view.superview === self { session.view.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }
}
