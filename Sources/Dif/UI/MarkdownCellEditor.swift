import AppKit

/// The field a table cell is typed in, over the cell in the rendered page (#42): the table stays drawn while its
/// cells are edited where they stand. The field holds exactly the cell's text as written; every change of it goes
/// into the page's source at once, so that undo, saving and the diff are those of the file. The keys that leave a
/// cell (Tab, Return, the arrows at its ends) are the page's to handle.
final class MarkdownCellEditor: NSTextView {
    weak var owner: MarkdownTextView?
    /// Its text is being set from the page's: nothing of it is a change to copy back.
    private(set) var isLoading = false
    /// A change of the text is being made: the selection moves with it, and the change carries it to the page.
    private var isChanging = false

    init(owner: MarkdownTextView) {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 20), textContainer: container)
        self.owner = owner
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = false
        usesFontPanel = false
        usesFindBar = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        isAutomaticTextCompletionEnabled = false
        inlinePredictionType = .no
        if #available(macOS 15.0, *) {
            writingToolsBehavior = .none
            mathExpressionCompletionType = .no
        }
        textContainerInset = .zero
        isVerticallyResizable = true
        isHorizontallyResizable = false
        focusRingType = .none
        linkTextAttributes = [:]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setLook(text: NSColor, selection: NSColor) {
        insertionPointColor = text
        selectedTextAttributes = [.backgroundColor: selection]
    }

    /// Shows `text` (the cell as written, styled), keeping the selection unless one is given. Text that is the same
    /// keeps its characters and takes the new looks.
    func show(_ text: NSAttributedString, typing: [NSAttributedString.Key: Any], selection: NSRange?) {
        guard let storage = textStorage, !hasMarkedText() else { return }
        isLoading = true
        defer { isLoading = false }
        if storage.string != text.string {
            storage.setAttributedString(text)
        } else {
            storage.beginEditing()
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
                storage.setAttributes(attributes, range: range)
            }
            storage.endEditing()
        }
        typingAttributes = typing
        let length = storage.length
        let wanted = selection ?? selectedRange()
        let location = min(wanted.location, length)
        setSelectedRange(NSRange(location: location, length: min(wanted.length, length - location)))
    }

    /// Ends an input method's composition, keeping what it shows as text that was typed.
    func commitComposition() {
        guard hasMarkedText() else { return }
        inputContext?.discardMarkedText()
        unmarkText()
        owner?.cellEdited()
    }

    // MARK: Changes

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        isChanging = true
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        isChanging = false
        if !hasMarkedText() { owner?.cellEdited() }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting, !isLoading, !isChanging, !hasMarkedText() { owner?.cellSelectionChanged() }
    }

    /// What is typed: a pipe stays in the cell (escaped), a line break is a space; a marker typed over a selection
    /// goes around it, as on the page.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if replacementRange.location == NSNotFound, selectedRange().length > 0, owner?.wrapInCell(typing: typed) == true { return }
        let text = MarkdownTables.cellText(typed, escaped: escapesNext())
        if text != typed {
            super.insertText(text, replacementRange: replacementRange)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    private func escapesNext() -> Bool {
        MarkdownTables.escapesNext(string as NSString, at: selectedRange().location)
    }

    override func paste(_ sender: Any?) { pastePlainText() }
    override func pasteAsPlainText(_ sender: Any?) { pastePlainText() }
    override func pasteAsRichText(_ sender: Any?) { pastePlainText() }

    private func pastePlainText() {
        guard let pasted = NSPasteboard.general.string(forType: .string), !pasted.isEmpty else { return }
        let text = MarkdownTables.cellText(pasted.trimmingCharacters(in: .newlines), escaped: escapesNext())
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: typingAttributes))
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
        didChangeText()
    }

    /// Nothing is dropped in: a cell takes text typed or pasted.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    // MARK: Keys

    override func insertTab(_ sender: Any?) { owner?.stepCell(.next) }
    override func insertTabIgnoringFieldEditor(_ sender: Any?) { owner?.stepCell(.next) }
    override func insertBacktab(_ sender: Any?) { owner?.stepCell(.back) }
    override func insertNewline(_ sender: Any?) { owner?.stepCell(.down) }
    override func insertLineBreak(_ sender: Any?) { owner?.stepCell(.down) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { owner?.stepCell(.down) }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) } else { owner?.escapeCell() }
    }

    override func moveUp(_ sender: Any?) {
        if !hasMarkedText(), isOnEdgeLine(top: true) { owner?.leaveCell(down: false, x: caretX()) } else { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if !hasMarkedText(), isOnEdgeLine(top: false) { owner?.leaveCell(down: true, x: caretX()) } else { super.moveDown(sender) }
    }

    override func moveLeft(_ sender: Any?) {
        let selection = selectedRange()
        if !hasMarkedText(), selection.length == 0, selection.location == 0 { owner?.stepCell(.left) } else { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        let selection = selectedRange()
        if !hasMarkedText(), selection.length == 0, selection.location == (string as NSString).length {
            owner?.stepCell(.right)
        } else {
            super.moveRight(sender)
        }
    }

    /// Backspace at the start of a cell and Delete at its end take nothing: cells are not joined.
    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, selection.location == 0, !hasMarkedText() { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        let selection = selectedRange()
        if selection.length == 0, selection.location == (string as NSString).length, !hasMarkedText() { return }
        super.deleteForward(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.type == .keyDown, !hasMarkedText() {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if flags == .command, key == "b" { owner?.formatCell(.strong, marker: "**"); return true }
            if flags == .command, key == "i" { owner?.formatCell(.emphasis, marker: "*"); return true }
            // ⌘↩ puts a row in under this one.
            if flags == .command, event.keyCode == 36 || event.keyCode == 76 { owner?.changeTable(.rowBelow); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { owner?.cellEditorResigned(self) }
        return result
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.cellMenu(base: super.menu(for: event)) ?? super.menu(for: event)
    }

    // MARK: Where the caret is

    /// Whether the caret is on the first line of the text (or the last): the arrow that goes on leaves the cell.
    private func isOnEdgeLine(top: Bool) -> Bool {
        guard let manager = layoutManager, let container = textContainer else { return true }
        let length = (string as NSString).length
        guard length > 0 else { return true }
        manager.ensureLayout(for: container)
        let selection = selectedRange()
        let caret = top ? selection.location : NSMaxRange(selection)
        let glyph = manager.glyphIndexForCharacter(at: min(caret, length - 1))
        var line = NSRange()
        manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        return top ? line.location == 0 : NSMaxRange(line) >= manager.numberOfGlyphs
    }

    /// Where the caret stands across, in this view.
    func caretX() -> CGFloat {
        guard let manager = layoutManager, let container = textContainer, (string as NSString).length > 0 else {
            switch (typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.alignment {
            case .center: return bounds.midX
            case .right: return bounds.maxX
            default: return 0
            }
        }
        manager.ensureLayout(for: container)
        let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: selectedRange().location, length: 0), actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyphs, in: container).minX + textContainerOrigin.x
    }

    /// Puts the caret on the first line of the text (or the last) at `x`, in this view.
    func placeCaret(atX x: CGFloat, top: Bool) {
        guard let manager = layoutManager, let container = textContainer else { return }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        let y = top ? used.minY + 1 : max(used.minY + 1, used.maxY - 1)
        let index = characterIndexForInsertion(at: NSPoint(x: x, y: y + textContainerOrigin.y))
        setSelectedRange(NSRange(location: min(index, (string as NSString).length), length: 0))
    }
}
