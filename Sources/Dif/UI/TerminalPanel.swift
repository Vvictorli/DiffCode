import SwiftUI

/// The current project's terminals: side by side under the viewer, or one above another in a column (#43).
struct TerminalPanel: View {
    let project: Project
    /// The terminals stand in a tall, narrow column: they stack rather than sit side by side.
    var column = false
    /// The panel's top edge is the window's: it has a header in the title bar's row, as the other parts do.
    var atTop = false
    @Environment(AppStore.self) private var store

    static let minimumPaneWidth: CGFloat = 180
    static let minimumPaneHeight: CGFloat = 120

    var body: some View {
        let manager = store.terminals
        let sessions = manager.sessions(for: project)
        VStack(spacing: 0) {
            if atTop {
                header
                Rectangle().fill(Color.difHairline).frame(height: 1)
            }
            Group {
                if sessions.isEmpty {
                    empty
                } else {
                    GeometryReader { proxy in
                        let dividers = CGFloat(sessions.count - 1)
                        let length = column ? proxy.size.height : proxy.size.width
                        let available = max(0, length - dividers)
                        let total = sessions.reduce(0) { $0 + $1.weight }
                        let stack = column ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                        stack {
                            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                                let share = (available * session.weight / total).rounded(.down)
                                // Without a header of its own, the panel's buttons sit in the first pane's header
                                // when the panes stack, and in the last one's when they stand side by side.
                                TerminalPane(session: session, isFocused: manager.focusedID == session.id,
                                             holdsButtons: !atTop && index == (column ? 0 : sessions.count - 1))
                                    .frame(width: column ? nil : share, height: column ? share : nil)
                                if index < sessions.count - 1 {
                                    PaneDivider(first: session, second: sessions[index + 1], pointsPerWeight: available / total,
                                                column: column)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.difWindow)
        .overlay(alignment: .topTrailing) {
            if !atTop {
                buttons
                    .padding(.trailing, 6)
                    .frame(height: TerminalPane.headerHeight)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "plus", help: L("New Terminal (⌘T)", "新建终端 (⌘T)"), size: 11.5) { store.terminals.open(in: project) }
            IconButton(symbol: column ? "chevron.right" : "chevron.down", help: L("Hide Terminal (⌥F12)", "隐藏终端 (⌥F12)"), size: 11) {
                store.hideTerminals()
            }
        }
    }

    /// In the title bar's row: the panel's name and buttons, and the layout button when this is the top right part.
    private var header: some View {
        // A narrow column drops the name.
        ViewThatFits(in: .horizontal) {
            headerRow(title: true)
            headerRow(title: false)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, store.isUnderTrafficLights(.terminal) ? 84 : 14)
        .padding(.trailing, 10)
        .frame(height: store.titlebarHeight)
        .clipped()
        .background(WindowDragArea())
    }

    private func headerRow(title: Bool) -> some View {
        HStack(spacing: 6) {
            if title {
                Text(L("Terminal", "终端"))
                    .font(.ui(size: 12, weight: .semibold))
                    .foregroundStyle(Color.difText2)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 0)
            buttons
            if store.hostsSwitches(.terminal) {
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
                    Text(L("New Terminal", "新建终端"))
                    KeyCaps(shortcut: "⌘T")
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

private struct TerminalPane: View {
    let session: TerminalSession
    var isFocused: Bool
    /// The panel's own buttons sit at this pane header's right end.
    var holdsButtons: Bool
    @Environment(AppStore.self) private var store
    @State private var hovering = false

    static var headerHeight: CGFloat { UI.s(26) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(session.processName)
                    .font(.ui(size: 11.5, weight: isFocused ? .semibold : .medium))
                    .foregroundStyle(isFocused ? Color.difText : Color.difText2)
                    .lineLimit(1)
                    .fixedSize()
                if session.directory.projectKey != store.project(session.projectID)?.key {
                    Text(session.directory.lastPathComponent)
                        .font(.ui(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.difText2)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.difChip))
                }
                if !session.subtitle.isEmpty {
                    Text(session.subtitle)
                        .font(.ui(size: 11))
                        .foregroundStyle(Color.difText3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Button {
                    store.terminals.close(session)
                } label: {
                    Image(systemName: "xmark")
                        .font(.ui(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.difText3)
                        .frame(width: UI.s(18), height: UI.s(18))
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering ? Color.difHover : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering || isFocused ? 1 : 0)
                .help(L("Close Terminal (⌘W)", "关闭终端 (⌘W)"))
            }
            .padding(.leading, 12)
            // A pane's header may share its right end with the panel's own buttons.
            .padding(.trailing, holdsButtons ? UI.s(26) * 2 + 12 : 6)
            .frame(height: Self.headerHeight)
            .background(Color.difPanel)
            .overlay(alignment: .top) {
                Rectangle().fill(isFocused ? Color.difAccent : Color.clear).frame(height: 1.5)
            }
            .contentShape(Rectangle())
            .onTapGesture { store.terminals.focus(session) }
            .onHover { hovering = $0 }

            TerminalHost(session: session)
        }
        .contextMenu {
            Button(L("New Terminal", "新建终端")) {
                if let project = store.project(session.projectID) { store.terminals.open(in: project) }
            }
            Button(L("Clear", "清屏")) {
                store.terminals.focus(session)
                store.terminals.clearFocused()
            }
            Divider()
            Button(L("Close Terminal", "关闭终端")) { store.terminals.close(session) }
        }
    }

    private var dotColor: Color {
        if session.needsAttention { return .orange }
        if session.isBusy { return Color.difAdded }
        return Color.difText3.opacity(0.6)
    }
}

/// Dragging the line between two terminals moves room from one to the other: width side by side, height stacked.
private struct PaneDivider: View {
    let first: TerminalSession
    let second: TerminalSession
    var pointsPerWeight: CGFloat
    var column = false
    @State private var start: (first: Double, second: Double)?

    var body: some View {
        DividerGrip(axis: column ? .rows : .columns, color: column ? .difHairline : .difBorder) { translation in
            guard let translation else {
                start = nil
                return
            }
            let base = start ?? (first.weight, second.weight)
            if start == nil { start = base }
            guard pointsPerWeight > 0 else { return }
            let sum = base.first + base.second
            let least = column ? TerminalPanel.minimumPaneHeight : TerminalPanel.minimumPaneWidth
            let floor = Double(least / pointsPerWeight)
            guard sum > floor * 2 else { return }
            let moved = base.first + Double(translation / pointsPerWeight)
            let clamped = min(sum - floor, max(floor, moved))
            first.weight = clamped
            second.weight = sum - clamped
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
    /// The right edge stays clear of the divider's grab strip, so the terminal's own pointer never competes with it.
    private static let inset = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: DividerGrip.grabWidth / 2 + 1)

    init(session: TerminalSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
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
