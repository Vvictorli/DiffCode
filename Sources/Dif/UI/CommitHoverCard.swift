import AppKit
import SwiftUI

/// The card a commit's row shows when the pointer rests on it (#55): the whole message, who wrote it and when, and the
/// hash. The rows show only the first line, cut short. One small window that takes neither focus nor clicks, near the
/// pointer; the message's body is read on the first hover and kept.
@MainActor
final class CommitHoverCard {
    static let shared = CommitHoverCard()

    /// How long the pointer rests on a row before its card shows.
    static let delay: Duration = .milliseconds(500)

    private var panel: NSPanel?
    private var pending: Task<Void, Never>?
    /// The commit whose card shows, or will once the pointer has rested long enough.
    private(set) var current: String?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var bodies: [String: String] = [:]

    /// The pointer came onto (`inside`) or left a commit's row; `dir` is the repository, to read the body from.
    /// `avatars` and `onGitHub` say how the author shows (#82).
    func hover(_ commit: Commit, in dir: URL?, inside: Bool, avatars: Settings.AuthorAvatars = .off, onGitHub: Bool = false) {
        guard inside else {
            if current == commit.hash { hide() }
            return
        }
        guard current != commit.hash else { return }
        hide()
        current = commit.hash
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled, let self, self.current == commit.hash else { return }
            var body = self.bodies[commit.hash]
            if body == nil, let dir {
                let message = await Git.commitBody(commit.hash, in: dir)
                body = Self.body(of: message)
                if self.bodies.count > 500 { self.bodies.removeAll() }
                self.bodies[commit.hash] = body
            }
            guard !Task.isCancelled, self.current == commit.hash else { return }
            self.show(commit, body: body ?? "", avatars: avatars, onGitHub: onGitHub)
        }
    }

    func hide() {
        pending?.cancel()
        pending = nil
        current = nil
        panel?.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    /// What follows the message's first paragraph, which the subject already is.
    nonisolated static func body(of message: String) -> String {
        let text = message.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let gap = text.range(of: "\n\n") else { return "" }
        return text[gap.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    #if DEBUG || DIF_HOOKS
    /// Whether the card shows now, for the debug hooks.
    var isShown: Bool { panel?.isVisible == true }
    var shownSize: CGSize { panel?.frame.size ?? .zero }

    /// The card as it shows, as a PNG, for the debug hooks (a window capture leaves it out).
    func snapshotPNG() -> Data? {
        guard let view = panel?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
    #endif

    private func show(_ commit: Commit, body: String, avatars: Settings.AuthorAvatars, onGitHub: Bool) {
        let host = NSHostingView(rootView: CommitCardView(commit: commit, details: body, avatars: avatars, onGitHub: onGitHub))
        let size = host.fittingSize
        let panel = self.panel ?? Self.makePanel()
        self.panel = panel
        host.frame = CGRect(origin: .zero, size: size)
        panel.contentView = host

        // Below and right of the pointer, like a tooltip; above it when there is no room below.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let room = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 10_000, height: 10_000)
        var origin = CGPoint(x: mouse.x + 4, y: mouse.y - 22 - size.height)
        if origin.y < room.minY + 4 { origin.y = mouse.y + 14 }
        origin.x = min(max(room.minX + 4, origin.x), room.maxX - size.width - 4)
        origin.y = min(max(room.minY + 4, origin.y), room.maxY - size.height - 4)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFront(nil)

        // Gone at a click, a key, a scroll, or when the app is left.
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
                self?.hide()
                return event
            }
        }
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            }
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }
}

/// What the card says.
private struct CommitCardView: View {
    var commit: Commit
    /// The message after its first paragraph.
    var details: String
    var avatars = Settings.AuthorAvatars.off
    var onGitHub = false

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(commit.subject.isEmpty ? commit.shortHash : commit.subject)
                .font(.ui(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.difText)
                .fixedSize(horizontal: false, vertical: true)
            if !details.isEmpty {
                Text(details)
                    .font(.ui(size: 12))
                    .foregroundStyle(Color.difText2)
                    .lineLimit(24)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(Color.difHairline).frame(height: 1).padding(.vertical, 1)
            HStack(spacing: 5) {
                if avatars != .off {
                    AuthorAvatar(name: commit.author, email: commit.email, github: avatars == .github && onGitHub, size: 16)
                }
                Text(commit.email.isEmpty ? commit.author : "\(commit.author) <\(commit.email)>")
                    .font(.ui(size: 11))
                    .foregroundStyle(Color.difText2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 6) {
                Text(commit.date.formatted(date: .abbreviated, time: .shortened))
                Text("(" + Self.relative.localizedString(for: commit.date, relativeTo: Date()) + ")")
            }
            .font(.ui(size: 11))
            .foregroundStyle(Color.difText3)
            .lineLimit(1)
            Text(commit.hash)
                .font(.code(10.5))
                .foregroundStyle(Color.difAccent)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: UI.s(420), alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.difElevated))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.difHairline, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
