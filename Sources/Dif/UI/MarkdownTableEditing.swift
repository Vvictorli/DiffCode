import AppKit

/// How the caret is moving with the keys, for one that moves into a table: up or down at an x (in the view), or
/// sideways.
enum MarkdownTableEntry {
    case vertical(down: Bool, x: CGFloat)
    case sideways(forward: Bool)
}

/// Where the caret goes in a cell that is opened.
enum MarkdownCellPlace {
    case start, end
    /// So many characters into the cell's text.
    case offset(Int)
    /// On its first line (or last) at this x, in the view.
    case x(CGFloat, top: Bool)
    /// Under this point of the view, over the cell as it was drawn before it opened.
    case drawn(NSPoint)
}

enum MarkdownCellStep { case next, back, down, left, right }

enum MarkdownTableChange: Equatable {
    case rowAbove, rowBelow, columnLeft, columnRight, deleteRow, deleteColumn
    case align(MarkdownDocument.Alignment)
}

/// Tables edited where they are drawn (#42). A cell being edited gets a field of its own over it; the table stays a
/// table. The page's caret stays in the cell's text, where the field's is, so that whatever moves the text (an
/// undo) takes it along, and the field goes where it went.
extension MarkdownTextView {
    // MARK: Which cell

    /// The table a place in the source is in.
    func tableIndex(at offset: Int) -> Int? {
        guard !document.lines.isEmpty, offset <= (string as NSString).length else { return nil }
        switch document.lines[document.lineIndex(at: offset)].kind {
        case .tableHeader(let table), .tableDelimiter(let table), .tableRow(let table, _): return table
        default: return nil
        }
    }

    /// The cell being edited, for what the page shows.
    func editedRevealCell() -> MarkdownReveal.Cell? {
        guard cellEditor != nil, let cell = editedCell else { return nil }
        return MarkdownReveal.Cell(table: cell.table, row: cell.row, column: cell.column, text: cellStart..<(cellStart + cellLength))
    }

    /// The table's rectangle in the view and its layout as drawn.
    func tableFrame(_ table: Int) -> (rect: NSRect, layout: MarkdownTableLayout)? {
        guard document.tables.indices.contains(table), let styler else { return nil }
        let header = document.tables[table].lines.lowerBound
        guard document.lines.indices.contains(header), let layout = styler.layout(ofTable: table, reveal: reveal),
              let storage = textStorage else { return nil }
        let line = document.lines[header]
        var found: (MarkdownBox, Int)?
        let range = NSRange(location: line.range.lowerBound, length: min(storage.length, line.range.upperBound) - line.range.lowerBound)
        guard range.length > 0 else { return nil }
        storage.enumerateAttribute(.markdownBox, in: range) { value, at, stop in
            if let box = value as? MarkdownBox, case .table = box.content {
                found = (box, at.location)
                stop.pointee = true
            }
        }
        guard let (box, at) = found else { return nil }
        let origin = textContainerOrigin
        return (boxRect(box, at: at).offsetBy(dx: origin.x, dy: origin.y), layout)
    }

    /// The rows of a table that take room (a header of empty cells takes none).
    private func shownRows(_ table: Int, _ layout: MarkdownTableLayout?) -> [Int] {
        guard document.tables.indices.contains(table) else { return [] }
        return document.tables[table].rows.indices.filter { row in
            guard let layout else { return true }
            return layout.rows.indices.contains(row) && layout.rows[row] > 0
        }
    }

    /// The column under `x` (in the view).
    private func column(atX x: CGFloat, table: Int) -> Int {
        guard let (rect, layout) = tableFrame(table) else { return 0 }
        var left = rect.minX
        for (column, width) in layout.columns.enumerated() {
            if x < left + width { return column }
            left += width
        }
        return max(0, layout.columns.count - 1)
    }

    /// The cell under a point of the view, as the table is drawn.
    func tableCell(at point: NSPoint) -> (table: Int, row: Int, column: Int)? {
        guard isEditable else { return nil }
        for table in document.tables.indices {
            guard let (rect, layout) = tableFrame(table), rect.contains(point),
                  let cell = layout.cell(at: NSPoint(x: point.x - rect.minX, y: point.y - rect.minY)) else { continue }
            return (table, cell.row, cell.column)
        }
        return nil
    }

    // MARK: Opening and closing

    /// Opens the cell of `table` in `row` and `column` (a row short of cells: its last) for typing, with the caret
    /// at `place`.
    func editCell(table: Int, row: Int, column: Int, at place: MarkdownCellPlace) {
        guard isEditable else { return }
        cellEditor?.commitComposition()
        guard document.tables.indices.contains(table), document.tables[table].rows.indices.contains(row),
              !document.tables[table].rows[row].isEmpty else { return }
        let cells = document.tables[table].rows[row]
        let column = min(column, cells.count - 1)
        let range = cells[column]
        var caret: Int?
        switch place {
        case .start: caret = 0
        case .end: caret = range.count
        case .offset(let offset): caret = min(max(0, offset), range.count)
        case .drawn(let point):
            if let (rect, layout) = tableFrame(table), layout.open != MarkdownTableLayout.CellIndex(row: row, column: column) {
                let drawn = layout.characterIndex(.init(row: row, column: column), at: NSPoint(x: point.x - rect.minX, y: point.y - rect.minY))
                caret = (styler?.sourceOffset(inCell: range, row: row, drawn: drawn) ?? range.lowerBound) - range.lowerBound
            }
        case .x: caret = nil
        }
        let editor = cellEditor ?? makeCellEditor()
        editedCell = (table, row, column)
        cellStart = range.lowerBound
        cellLength = range.count
        isMirroringCell = true
        setSelectedRange(NSRange(location: cellStart + (caret ?? 0), length: 0))
        isMirroringCell = false
        updateReveal()
        loadCellEditor(selection: caret.map { NSRange(location: $0, length: 0) })
        switch place {
        case .x(let x, let top):
            editor.placeCaret(atX: editor.convert(NSPoint(x: x, y: 0), from: self).x, top: top)
        case .drawn(let point) where caret == nil:
            // The cell was open already: the field's own text is under the point.
            let index = editor.characterIndexForInsertion(at: editor.convert(point, from: self))
            editor.setSelectedRange(NSRange(location: min(index, (editor.string as NSString).length), length: 0))
        default:
            break
        }
        if window?.firstResponder !== editor { window?.makeFirstResponder(editor) }
        cellSelectionChanged()
        scrollToVisible(editor.frame.insetBy(dx: -MarkdownTableLayout.paddingX, dy: -MarkdownTableLayout.paddingY))
    }

    private func makeCellEditor() -> MarkdownCellEditor {
        let editor = MarkdownCellEditor(owner: self)
        editor.setLook(text: theme.text, selection: theme.selection)
        addSubview(editor)
        cellEditor = editor
        return editor
    }

    /// Closes the field over the cell being edited. `focusPage`: the page takes the keyboard (else whatever has it
    /// keeps it).
    func closeCellEditor(focusPage: Bool) {
        guard let editor = cellEditor else { return }
        editor.commitComposition()
        cellEditor = nil
        editedCell = nil
        editor.owner = nil
        editor.removeFromSuperview()
        if focusPage { window?.makeFirstResponder(self) }
        updateReveal()
    }

    /// The field gave up the keyboard (to another view, a click elsewhere on the page): it closes, unless it took the
    /// keyboard back meanwhile (it moved to another cell).
    func cellEditorResigned(_ editor: MarkdownCellEditor) {
        DispatchQueue.main.async { [weak self, weak editor] in
            guard let self, let editor, self.cellEditor === editor, self.window?.firstResponder !== editor else { return }
            self.closeCellEditor(focusPage: false)
        }
    }

    /// Escape: the field closes, and the page does what Escape does there.
    func escapeCell() {
        closeCellEditor(focusPage: false)
        onExit?()
    }

    /// The text of the field, set from the source with its looks from the table, and its place over the cell.
    func loadCellEditor(selection: NSRange?) {
        guard let editor = cellEditor, let cell = editedCell, let styler else { return }
        let text = string as NSString
        guard cellStart >= 0, cellStart + cellLength <= text.length else {
            closeCellEditor(focusPage: window?.firstResponder === editor)
            return
        }
        let source = text.substring(with: NSRange(location: cellStart, length: cellLength))
        let layout = styler.layout(ofTable: cell.table, reveal: reveal)
        let index = MarkdownTableLayout.CellIndex(row: cell.row, column: cell.column)
        var typing: [NSAttributedString.Key: Any] = [.font: styler.cellFont(row: cell.row), .foregroundColor: theme.text]
        if let layout { typing[.paragraphStyle] = layout.paragraphStyle(column: cell.column) }
        var shown = NSAttributedString(string: source, attributes: typing)
        if let layout, layout.open == index, layout.cells.indices.contains(cell.row), layout.cells[cell.row].indices.contains(cell.column),
           layout.cells[cell.row][cell.column].text.string == source {
            shown = layout.cells[cell.row][cell.column].text
        }
        editor.show(shown, typing: typing, selection: selection)
        positionCellEditor()
    }

    /// Puts the field over the text of the cell it edits, as the table is laid out now.
    func positionCellEditor() {
        guard let editor = cellEditor, let cell = editedCell, let (rect, layout) = tableFrame(cell.table) else {
            cellEditor?.isHidden = true
            return
        }
        let text = layout.textRect(.init(row: cell.row, column: cell.column)).offsetBy(dx: rect.minX, dy: rect.minY)
        editor.isHidden = false
        editor.minSize = NSSize(width: text.width, height: text.height)
        editor.maxSize = NSSize(width: text.width, height: .greatestFiniteMagnitude)
        if editor.frame != text { editor.frame = text }
        editor.sizeToFit()
    }

    /// The page's caret was moved from elsewhere (an undo, the outline, a click) while a cell was open: the field
    /// follows it into the cell it is now in, or closes.
    func followPageCaret() {
        guard let editor = cellEditor else { return }
        guard window?.firstResponder === editor else {
            closeCellEditor(focusPage: false)
            return
        }
        let selection = selectedRange()
        guard let found = MarkdownTables.cell(at: selection.location, in: document, text: string as NSString) else {
            closeCellEditor(focusPage: true)
            return
        }
        editedCell = (found.table, found.row, found.column)
        cellStart = found.range.lowerBound
        cellLength = found.range.count
        updateReveal()
        let caret = min(max(0, selection.location - cellStart), cellLength)
        let end = min(max(caret, NSMaxRange(selection) - cellStart), cellLength)
        loadCellEditor(selection: NSRange(location: caret, length: end - caret))
        cellSelectionChanged()
    }

    /// The caret was put somewhere in a table by the page itself (an arrow key, the outline): the cell there opens.
    func enterTable(_ table: Int, at caret: Int, entry: MarkdownTableEntry?) {
        guard cellEditor == nil, document.tables.indices.contains(table) else { return }
        let layout = tableFrame(table)?.layout
        let rows = shownRows(table, layout)
        guard let first = rows.first, let last = rows.last else { return }
        switch entry {
        case .vertical(let down, let x):
            editCell(table: table, row: down ? first : last, column: column(atX: x, table: table), at: .x(x, top: down))
        case .sideways(let forward):
            if forward {
                editCell(table: table, row: first, column: 0, at: .start)
            } else {
                editCell(table: table, row: last, column: document.tables[table].rows[last].count - 1, at: .end)
            }
        case nil:
            if let found = MarkdownTables.cell(at: caret, in: document, text: string as NSString) {
                editCell(table: found.table, row: found.row, column: found.column, at: .offset(caret - found.range.lowerBound))
            }
        }
    }

    // MARK: The field's changes

    /// The field's text changed: the change goes into the source, where the field's text is.
    func cellEdited() {
        guard let editor = cellEditor, !editor.hasMarkedText(), let cell = editedCell else { return }
        let text = string as NSString
        guard cellStart + cellLength <= text.length else { return }
        let old = text.substring(with: NSRange(location: cellStart, length: cellLength)) as NSString
        let new = editor.string as NSString
        guard !old.isEqual(to: new as String) else { return }
        var start = 0, oldEnd = old.length, newEnd = new.length
        while start < oldEnd, start < newEnd, old.character(at: start) == new.character(at: start) { start += 1 }
        while oldEnd > start, newEnd > start, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        while start > 0, start < new.length, UTF16.isTrailSurrogate(new.character(at: start)) { start -= 1 }
        let replacement = new.substring(with: NSRange(location: start, length: newEnd - start))
        var range = NSRange(location: cellStart + start, length: oldEnd - start)
        var put = replacement
        var newStart = cellStart
        // Typed into an empty cell: with a space either side, `| x |`, not against a pipe.
        if old.length == 0, let rows = document.tables[safe: cell.table]?.rows, let cells = rows[safe: cell.row], let empty = cells[safe: cell.column],
           empty.isEmpty, let edit = MarkdownTables.intoEmptyCell(text, at: empty.lowerBound, typed: replacement) {
            range = edit.range
            put = edit.replacement
            newStart = edit.selection.location - (replacement as NSString).length
        }
        let caret = newStart + min(editor.selectedRange().location, new.length)
        let was = (start: cellStart, length: cellLength)
        cellStart = newStart
        cellLength = new.length
        isMirroringCell = true
        replace(range, with: put, select: NSRange(location: caret, length: 0))
        isMirroringCell = false
        let now = string as NSString
        if cellStart + cellLength > now.length || now.substring(with: NSRange(location: cellStart, length: cellLength)) != editor.string {
            // Refused (the file cannot be changed): the field shows the cell as it is.
            (cellStart, cellLength) = was
        }
        updateReveal()
        loadCellEditor(selection: nil)
    }

    /// The field's selection moved: the page's caret goes with it.
    func cellSelectionChanged() {
        guard let editor = cellEditor, !editor.isLoading else { return }
        let caret = cellStart + min(editor.selectedRange().location, cellLength)
        guard selectedRange() != NSRange(location: caret, length: 0) else { return }
        isMirroringCell = true
        setSelectedRange(NSRange(location: caret, length: 0))
        isMirroringCell = false
    }

    /// Runs `body` with the page's selection where the field's is, then shows in the field what it did.
    private func inCell(_ body: () -> Void) {
        guard let editor = cellEditor, !editor.hasMarkedText(), editedCell != nil else { return }
        let selection = editor.selectedRange()
        isMirroringCell = true
        setSelectedRange(NSRange(location: cellStart + selection.location, length: selection.length))
        body()
        isMirroringCell = false
        followPageCaret()
    }

    /// Bold, italic and the rest, in the cell being edited.
    func formatCell(_ kind: MarkdownDocument.Span.Kind, marker: String) {
        inCell { toggle(kind, marker: marker) }
    }

    /// A marker typed over the field's selection goes around it.
    func wrapInCell(typing string: String) -> Bool {
        guard ["*", "_", "`", "~"].contains(string) else { return false }
        var wrapped = false
        inCell { wrapped = wrapSelection(typing: string) }
        return wrapped
    }

    // MARK: Moving between cells

    /// Tab, Shift-Tab, Return, and the arrows across at the ends of the text: the next cell, the one before, the
    /// one below; Tab and Return past the last row put a row in.
    func stepCell(_ step: MarkdownCellStep) {
        guard let editor = cellEditor, let cell = editedCell, document.tables.indices.contains(cell.table) else { return }
        editor.commitComposition()
        let info = document.tables[cell.table]
        let rows = shownRows(cell.table, tableFrame(cell.table)?.layout)
        guard info.rows.indices.contains(cell.row) else { return }
        let lastOf = { (row: Int) in max(0, info.rows[row].count - 1) }
        let after = rows.first { $0 > cell.row }, before = rows.last { $0 < cell.row }
        switch step {
        case .next, .right:
            if cell.column + 1 < info.rows[cell.row].count {
                editCell(table: cell.table, row: cell.row, column: cell.column + 1, at: step == .next ? .end : .start)
            } else if let after {
                editCell(table: cell.table, row: after, column: 0, at: step == .next ? .end : .start)
            } else if step == .next {
                insertRow(after: info.rows.count - 1, column: 0)
            } else {
                leaveTable(down: true, x: nil)
            }
        case .back, .left:
            if cell.column > 0 {
                editCell(table: cell.table, row: cell.row, column: cell.column - 1, at: .end)
            } else if let before {
                editCell(table: cell.table, row: before, column: lastOf(before), at: .end)
            } else if step == .left {
                leaveTable(down: false, x: nil)
            }
        case .down:
            if let after {
                editCell(table: cell.table, row: after, column: min(cell.column, lastOf(after)), at: .end)
            } else {
                insertRow(after: info.rows.count - 1, column: cell.column)
            }
        }
    }

    /// The arrows up and down on the first or last line of a cell: the cell above or below at the same x, or out of
    /// the table.
    func leaveCell(down: Bool, x: CGFloat) {
        guard let editor = cellEditor, let cell = editedCell else { return }
        let x = editor.convert(NSPoint(x: x, y: 0), to: self).x
        let rows = shownRows(cell.table, tableFrame(cell.table)?.layout)
        if let row = down ? rows.first(where: { $0 > cell.row }) : rows.last(where: { $0 < cell.row }) {
            editCell(table: cell.table, row: row, column: column(atX: x, table: cell.table), at: .x(x, top: down))
        } else {
            leaveTable(down: down, x: x)
        }
    }

    /// Out of the table, onto the nearest line with text above it or below it (a line right after a table would be
    /// one of its rows). With none, room is made: an empty line, and a blank one between it and the table.
    private func leaveTable(down: Bool, x: CGFloat?) {
        guard let cell = editedCell, document.tables.indices.contains(cell.table) else { return }
        let lines = document.tables[cell.table].lines
        closeCellEditor(focusPage: true)
        let blank = { (index: Int) in self.document.lines[index].kind == .blank }
        let target = down ? (lines.upperBound..<document.lines.count).first { !blank($0) } : (0..<lines.lowerBound).last { !blank($0) }
        if let target {
            let line = document.lines[target]
            var offset = down ? line.textStart : line.range.upperBound
            if let x, let rect = lineRect(target), rect.height > 1 {
                // The line's rectangle is the text container's; the point, the view's.
                let y = (down ? rect.minY + 1 : rect.maxY - 1) + textContainerOrigin.y
                offset = characterIndexForInsertion(at: NSPoint(x: x, y: y))
                offset = min(max(offset, line.range.lowerBound), line.range.upperBound)
            }
            tableEntry = x.map { .vertical(down: down, x: $0) } ?? .sideways(forward: down)
            setSelectedRange(NSRange(location: offset, length: 0))
            tableEntry = nil
            return
        }
        // Nothing but blank lines that way: room for a paragraph, a blank line away from the table.
        let text = string as NSString
        if down {
            let blanks = document.lines.count - lines.upperBound
            if blanks >= 2 {
                setSelectedRange(NSRange(location: text.length, length: 0))
            } else {
                let room = String(repeating: "\n", count: 2 - blanks)
                replace(NSRange(location: text.length, length: 0), with: room, select: NSRange(location: text.length + (room as NSString).length, length: 0))
            }
        } else {
            let blanks = lines.lowerBound
            if blanks >= 2 {
                setSelectedRange(NSRange(location: 0, length: 0))
            } else {
                replace(NSRange(location: 0, length: 0), with: String(repeating: "\n", count: 2 - blanks), select: NSRange(location: 0, length: 0))
            }
        }
    }

    // MARK: Rows and columns

    private func apply(_ edit: MarkdownTables.Edit?) {
        guard let edit else { return }
        isMirroringCell = true
        replace(edit.range, with: edit.replacement, select: edit.selection)
        isMirroringCell = false
        followPageCaret()
    }

    private func insertRow(after row: Int, column: Int) {
        guard let cell = editedCell else { return }
        apply(MarkdownTables.insertRow(string as NSString, document, table: cell.table, after: row, column: column))
    }

    /// Changes the table of the cell being edited: rows and columns put in and taken out, a column aligned.
    func changeTable(_ change: MarkdownTableChange) {
        guard let editor = cellEditor, let cell = editedCell else { return }
        editor.commitComposition()
        let text = string as NSString
        switch change {
        case .rowAbove:
            guard cell.row > 0 else { return }
            insertRow(after: cell.row - 1, column: cell.column)
        case .rowBelow:
            insertRow(after: cell.row, column: cell.column)
        case .columnLeft, .columnRight:
            apply(MarkdownTables.insertColumn(text, document, table: cell.table, row: cell.row, column: cell.column, after: change == .columnRight))
        case .deleteRow:
            apply(MarkdownTables.deleteRow(text, document, table: cell.table, row: cell.row, column: cell.column))
        case .deleteColumn:
            apply(MarkdownTables.deleteColumn(text, document, table: cell.table, row: cell.row, column: cell.column))
        case .align(let alignment):
            apply(MarkdownTables.align(text, document, table: cell.table, column: cell.column, alignment, selection: selectedRange()))
        }
    }

    // MARK: Menu

    /// The menu of a cell being edited: the text's own items after Markdown's, and the table's.
    func cellMenu(base: NSMenu?) -> NSMenu {
        let menu = base ?? NSMenu()
        guard let cell = editedCell, document.tables.indices.contains(cell.table) else { return menu }
        let info = document.tables[cell.table]
        let alignment = cell.column < info.alignments.count ? info.alignments[cell.column] : .none
        func item(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [], enabled: Bool = true,
                  checked: Bool = false, _ action: @escaping (MarkdownTextView) -> Void) -> NSMenuItem {
            let item = ClosureMenuItem(title, key: key, modifiers: modifiers) { [weak self] in
                if let self { action(self) }
            }
            if !enabled { item.enabledWhen = { false } }
            item.state = checked ? .on : .off
            return item
        }
        var items: [NSMenuItem] = [
            item(L("Bold", "加粗"), key: "b", modifiers: .command) { $0.formatCell(.strong, marker: "**") },
            item(L("Italic", "斜体"), key: "i", modifiers: .command) { $0.formatCell(.emphasis, marker: "*") },
            item(L("Strikethrough", "删除线")) { $0.formatCell(.strike, marker: "~~") },
            item(L("Inline Code", "行内代码")) { $0.formatCell(.code, marker: "`") },
            .separator(),
            item(L("Insert Row Above", "在上方插入行"), enabled: cell.row > 0) { $0.changeTable(.rowAbove) },
            item(L("Insert Row Below", "在下方插入行"), key: "\r", modifiers: .command) { $0.changeTable(.rowBelow) },
            item(L("Insert Column Left", "在左侧插入列")) { $0.changeTable(.columnLeft) },
            item(L("Insert Column Right", "在右侧插入列")) { $0.changeTable(.columnRight) },
            item(L("Delete Row", "删除行"), enabled: cell.row > 0) { $0.changeTable(.deleteRow) },
            item(L("Delete Column", "删除列"), enabled: info.alignments.count > 1) { $0.changeTable(.deleteColumn) },
            .separator(),
            item(L("Align Left", "左对齐"), checked: alignment == .left || alignment == .none) { $0.changeTable(.align(.left)) },
            item(L("Align Center", "居中对齐"), checked: alignment == .center) { $0.changeTable(.align(.center)) },
            item(L("Align Right", "右对齐"), checked: alignment == .right) { $0.changeTable(.align(.right)) },
            .separator(),
        ]
        if onOutline != nil {
            items.append(item(L("Outline…", "大纲…"), key: KeyLabel.function(12), modifiers: .command) { $0.onOutline?() })
        }
        if onExport != nil {
            items.append(item(L("Export as HTML…", "导出为 HTML…")) { $0.onExport?(.html) })
            items.append(item(L("Export as PDF…", "导出为 PDF…")) { $0.onExport?(.pdf) })
        }
        if onOutline != nil || onExport != nil { items.append(.separator()) }
        for (index, item) in items.enumerated() { menu.insertItem(item, at: index) }
        return menu
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
