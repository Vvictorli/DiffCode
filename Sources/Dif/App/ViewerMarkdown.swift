import AppKit

/// How a Markdown file is shown (#42).
enum MarkdownMode: String, CaseIterable {
    /// As text, like any other file.
    case source
    /// The text and, beside it, the same text as it reads.
    case split
    /// As it reads, edited in place.
    case rendered
}

/// Markdown shown as it reads: the rendered view is a second view of the text the code view holds. What is typed
/// in it goes through the same editing session, so undo, saving and the diff are the ones every file has.
extension ViewerModel {
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]

    static func isMarkdown(path: String) -> Bool {
        markdownExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Whether the text on screen has the keyboard: in the code view or, for Markdown, in the rendered one.
    var hasKeyboard: Bool {
        guard let responder = container?.window?.firstResponder else { return false }
        return responder === container?.canvas || responder === markdownView?.textView
    }

    /// Decides how the document now on screen is shown, and shows it.
    func refreshMarkdown() {
        var mode: MarkdownMode?
        if let request, let doc = document, case .text = doc.content, Self.isMarkdown(path: request.path) {
            let stored = doc.isPlainFile ? settings.markdownFileView : settings.markdownDiffView
            mode = MarkdownMode(rawValue: stored) ?? (doc.isPlainFile ? .rendered : .source)
        }
        if mode != markdownMode { markdownMode = mode }
        if mode == nil {
            markdownDocument = nil
            markdownFile = nil
        }
        syncMarkdown()
    }

    /// The user picks how Markdown is shown; the choice is kept for files on their own and for diffs apart.
    func setMarkdownMode(_ mode: MarkdownMode) {
        guard markdownMode != nil, mode != markdownMode, let doc = document else { return }
        if doc.isPlainFile { settings.markdownFileView = mode.rawValue } else { settings.markdownDiffView = mode.rawValue }
        settings.save()
        let hadKeyboard = hasKeyboard
        // Where the reader was stays in view.
        let top = markdownMode == .rendered ? markdownView?.textView.topLinePosition() : container?.canvas.topLinePosition()
        markdownMode = mode
        syncMarkdown()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.markdownMode == mode else { return }
            if let top {
                self.isFollowingScroll = true
                self.markdownView?.layoutSubtreeIfNeeded()
                self.markdownView?.textView.scroll(toLine: top.line, fraction: top.fraction)
                self.scrollCanvas(toLine: top.line, fraction: top.fraction)
                self.isFollowingScroll = false
            }
            if hadKeyboard { self.focusCanvas() }
        }
    }

    /// Rendered, then both, then the text, and round again.
    func cycleMarkdownMode() {
        guard let mode = markdownMode else { return }
        switch mode {
        case .rendered: setMarkdownMode(.split)
        case .split: setMarkdownMode(.source)
        case .source: setMarkdownMode(.rendered)
        }
    }

    func attachMarkdown(_ view: MarkdownView) {
        markdownView = view
        markdownDocument = nil
        markdownFile = nil
        let text = view.textView
        text.onEdit = { [weak self] edit in self?.applyMarkdownEdit(edit) ?? false }
        text.onOpenLink = { [weak self] link in self?.openMarkdownLink(link) }
        text.onSelectionChange = { [weak self] in self?.markdownSelectionChanged() }
        text.onExit = { [weak self] in
            guard let self else { return }
            if self.findVisible { self.hideFind() } else { self.onExit?() }
        }
        view.onScrolled = { [weak self] in self?.markdownDidScroll() }
        container?.onScrolled = { [weak self] in self?.canvasDidScroll() }
        applyMarkdownLook()
        syncMarkdown()
    }

    func applyMarkdownLook() {
        guard let text = markdownView?.textView else { return }
        let dark = text.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        text.setLook(theme: MarkdownTheme(dark: dark), metrics: MarkdownMetrics(codeSize: settings.fontSize, codeFamily: settings.codeFontFamily))
    }

    /// Puts the text on screen into the rendered view, with what changed in it and whether it can be typed in.
    /// - Parameter takingCaret: the text was changed through the code view (an undo, say), which left its caret
    ///   where the change is: the rendered view's caret goes there too.
    func syncMarkdown(takingCaret: Bool = false) {
        guard let view = markdownView, let mode = markdownMode, mode != .source, let doc = document, let request else { return }
        let text = view.textView
        let source = doc.right.lines.joined(separator: "\n")
        if markdownDocument !== doc {
            markdownDocument = doc
            if let shown = markdownFile, shown.root == request.root, shown.path == request.path {
                // The same file read again (a commit moved what it is compared with, say): the caret stays in its
                // text and the page where it was.
                isSyncingMarkdown = true
                text.syncSource(source)
                isSyncingMarkdown = false
            } else {
                markdownFile = (request.root, request.path)
                let file = request.root.appendingPathComponent(request.path)
                // Pictures are read from this computer; a repository on another one has none here.
                let local = request.root.isFileURL && !request.root.isSSH
                text.setSource(source, base: local ? file.deletingLastPathComponent() : nil, root: local ? request.root : nil)
                text.scroll(toLine: 0, fraction: 0)
            }
        } else if text.source != source {
            let wanted = takingCaret && !isApplyingMarkdownEdit ? container?.canvas.editSelection : nil
            isSyncingMarkdown = true
            text.syncSource(source)
            if let wanted, text.window?.firstResponder === text, !text.hasMarkedText() {
                let anchor = text.offset(of: wanted.anchor), head = text.offset(of: wanted.head)
                let range = NSRange(location: min(anchor, head), length: abs(head - anchor))
                if range != text.selectedRange() { text.setSelectedRange(range) }
                text.scrollRangeToVisible(range)
            }
            isSyncingMarkdown = false
        }
        let editable = editor != nil
        if text.isEditable != editable { text.isEditable = editable }
        var changes: [MarkdownChange] = []
        if !doc.isPlainFile {
            for hunk in doc.hunks {
                let lines = hunk.rightStart..<(hunk.rightStart + hunk.rightCount)
                changes.append(MarkdownChange(lines: lines, kind: hunk.kind == .added ? .added : hunk.kind == .deleted ? .deleted : .modified))
            }
        }
        text.changes = changes
    }

    // MARK: Typing

    /// The code view's caret follows the rendered view's, so that what works from the caret (opening the file in an
    /// editor at its line, the line number copied with the path) works from either, and a run of typing ends where
    /// the caret is moved away.
    private func markdownSelectionChanged() {
        guard !isSyncingMarkdown, !isApplyingMarkdownEdit, let text = markdownView?.textView, !text.hasMarkedText(),
              let canvas = container?.canvas, let editor, canvas.editor === editor, editor.marked == nil else { return }
        let selection = text.selectedRange()
        editor.closeGroup()
        canvas.setSelection((text.position(of: selection.location), text.position(of: NSMaxRange(selection))))
    }

    /// A change typed in the rendered view becomes a change of the text being edited.
    private func applyMarkdownEdit(_ edit: MarkdownEdit) -> Bool {
        guard let editor, let canvas = container?.canvas, canvas.editor === editor, editor.marked == nil else { return false }
        let lines = editor.buffer.lines
        func position(_ offset: Int) -> TextPosition {
            var left = offset
            for (row, line) in lines.enumerated() {
                let length = (line as NSString).length
                if left <= length { return TextPosition(row: row, column: left) }
                left -= length + 1
            }
            return TextPosition(row: max(0, lines.count - 1), column: (lines.last.map { ($0 as NSString).length }) ?? 0)
        }
        let replacement = edit.replacement
        let kind: EditorSession.Kind
        if edit.range.length == 0, !replacement.contains("\n"), (replacement as NSString).length <= 8 {
            kind = .typing
        } else if replacement.isEmpty, edit.range.length <= 2 {
            kind = .deleting
        } else {
            kind = .other
        }
        let before: EditorSession.Selection = (position(edit.before.location), position(NSMaxRange(edit.before)))
        isApplyingMarkdownEdit = true
        canvas.applyRenderedEdit(from: position(edit.range.location), to: position(NSMaxRange(edit.range)), text: replacement, kind: kind, before: before)
        isApplyingMarkdownEdit = false
        // The code view's caret is where this one's is, so that undo comes back to the right place.
        if let text = markdownView?.textView {
            let selection = edit.after
            canvas.setSelection((text.position(of: selection.location), text.position(of: NSMaxRange(selection))))
        }
        return true
    }

    // MARK: Links

    private func openMarkdownLink(_ link: String) {
        let trimmed = link.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let request else { return }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
            return
        }
        guard !trimmed.hasPrefix("#"), !trimmed.contains("://") else { return }
        // A file of the repository opens here.
        var path = trimmed
        if let cut = path.firstIndex(where: { $0 == "#" || $0 == "?" }) { path = String(path[..<cut]) }
        path = path.removingPercentEncoding ?? path
        let folder = (request.path as NSString).deletingLastPathComponent
        let joined = path.hasPrefix("/") ? String(path.dropFirst()) : (folder as NSString).appendingPathComponent(path)
        let standard = (joined as NSString).standardizingPath
        guard !standard.isEmpty, !standard.hasPrefix("..") else { return }
        onOpenRepositoryFile?(standard)
    }

    // MARK: Finding

    /// Marks in the rendered view what Find found in the text it shows.
    func showMarkdownMatches(_ matches: [SearchMatch], current: Int, reveal: Bool) {
        guard let text = markdownView?.textView, let mode = markdownMode, mode != .source else { return }
        func range(_ match: SearchMatch) -> NSRange? {
            guard match.side == .right else { return nil }
            let start = text.offset(of: TextPosition(row: match.line, column: match.range.lowerBound))
            return NSRange(location: start, length: match.range.count)
        }
        let currentRange = current >= 0 && current < matches.count ? range(matches[current]) : nil
        text.showMatches(matches.compactMap(range), current: currentRange, reveal: reveal)
    }

    // MARK: Scrolling together

    /// Brings a line of the text into view in the rendered view, with the caret on it when that view is all that shows.
    func revealInMarkdown(line: Int) {
        guard let text = markdownView?.textView, let mode = markdownMode, mode != .source, text.document.lines.indices.contains(line) else { return }
        let start = text.document.lines[line].textStart
        if mode == .rendered {
            isSyncingMarkdown = true
            text.setSelectedRange(NSRange(location: start, length: 0))
            isSyncingMarkdown = false
        }
        guard let rect = text.lineRect(line) else { return }
        let origin = text.textContainerOrigin
        let visible = text.visibleRect
        let lineRect = rect.offsetBy(dx: origin.x, dy: origin.y)
        if lineRect.minY < visible.minY + 20 || lineRect.maxY > visible.maxY - 40 {
            isFollowingScroll = mode == .rendered
            text.scroll(NSPoint(x: 0, y: max(0, lineRect.minY - visible.height * 0.3)))
            isFollowingScroll = false
        }
    }

    private func scrollCanvas(toLine line: Int, fraction: CGFloat) {
        guard let container else { return }
        let canvas = container.canvas
        let row = canvas.row(forLine: line, side: .right)
        let top = canvas.scrollY(forRow: row), next = canvas.scrollY(forRow: row + 1)
        container.scroll(toY: top + max(0, next - top) * fraction, animated: false)
    }

    private func canvasDidScroll() {
        guard markdownMode == .split, !isFollowingScroll, let text = markdownView?.textView, let canvas = container?.canvas else { return }
        let top = canvas.topLinePosition()
        isFollowingScroll = true
        text.scroll(toLine: top.line, fraction: top.fraction)
        isFollowingScroll = false
    }

    private func markdownDidScroll() {
        guard markdownMode == .split, !isFollowingScroll, let text = markdownView?.textView else { return }
        let top = text.topLinePosition()
        isFollowingScroll = true
        scrollCanvas(toLine: top.line, fraction: top.fraction)
        isFollowingScroll = false
    }
}
