import Foundation

/// Changes of a table's source (#42): rows and columns put in and taken out, a column aligned, text put into a cell.
/// Each one answers with a single replacement of the text and the selection after it, and changes nothing else of
/// the table: a table lined up in the source stays lined up, one written without pipes at its sides keeps them off
/// where it can. This follows `windows/crates/ui/src/markdown/editing.rs`, in UTF-16 units where Rust counts UTF-8
/// bytes.
enum MarkdownTables {
    struct Edit: Equatable {
        var range: NSRange
        var replacement: String
        var selection: NSRange
    }

    /// A line of a table split at its pipes (those no backslash escapes), as the reader splits it: the line's text
    /// without its container markers and the spaces around it, whether it starts and ends with a pipe, and what is
    /// between the pipes, spaces included, cell by cell. A pipe follows every cell but a last one with none after it.
    struct Line {
        var content: Range<Int>
        var leading: Bool
        var trailing: Bool
        var slots: [Range<Int>]
    }

    private static func isBlank(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }

    /// `text[from..<end]` split as a table line (offsets in `text`).
    static func split(_ text: NSString, from: Int, to end: Int) -> Line {
        var a = from, b = end
        while a < b, isBlank(text.character(at: a)) { a += 1 }
        while b > a, isBlank(text.character(at: b - 1)) { b -= 1 }
        let leading = a < b && text.character(at: a) == 0x7C
        var start = leading ? a + 1 : a
        var p = start, slots: [Range<Int>] = [], trailing = false
        while p < b {
            let unit = text.character(at: p)
            if unit == 0x5C, p + 1 < b {
                p += 2
                continue
            }
            if unit == 0x7C {
                slots.append(start..<p)
                start = p + 1
                trailing = p + 1 == b
            }
            p += 1
        }
        if start < b {
            slots.append(start..<b)
            trailing = false
        }
        return Line(content: a..<b, leading: leading, trailing: trailing, slots: slots)
    }

    static func line(_ text: NSString, _ line: MarkdownDocument.Line) -> Line {
        split(text, from: min(line.contentStart, line.range.upperBound), to: line.range.upperBound)
    }

    /// The line a row of a table is on: the header's, or a row's (the delimiter line comes between).
    static func rowLine(_ table: MarkdownDocument.Table, _ row: Int) -> Int {
        table.lines.lowerBound + (row == 0 ? 0 : row + 1)
    }

    /// The cell of a table a place in the source is in: (table, row, column, the cell's text). A place between two
    /// pipes is in the cell between them, spaces included (one on a pipe, in the cell it closes); a place on the
    /// delimiter line is in the header's cell above it, and one on a row short of cells in its last.
    static func cell(at offset: Int, in doc: MarkdownDocument, text: NSString) -> (table: Int, row: Int, column: Int, range: Range<Int>)? {
        guard !doc.lines.isEmpty, offset >= 0, offset <= text.length else { return nil }
        let index = doc.lineIndex(at: offset)
        let line = doc.lines[index]
        let table: Int
        switch line.kind {
        case .tableHeader(let t), .tableDelimiter(let t), .tableRow(let t, _): table = t
        default: return nil
        }
        guard doc.tables.indices.contains(table) else { return nil }
        let info = doc.tables[table]
        let row = index <= info.lines.lowerBound + 1 ? 0 : index - info.lines.lowerBound - 1
        guard info.rows.indices.contains(row), !info.rows[row].isEmpty else { return nil }
        let cells = info.rows[row]
        let slots = Self.line(text, line).slots
        let column = min(slots.firstIndex { offset <= $0.upperBound } ?? cells.count - 1, cells.count - 1)
        return (table, row, column, cells[column])
    }

    /// Text for a table cell: pipes escaped (but one a backslash already escapes), so that they stay in the cell,
    /// and line breaks spaces. `escaped`: what comes before it ends with a backslash that escapes the next character.
    static func cellText(_ string: String, escaped: Bool) -> String {
        var out = String.UnicodeScalarView()
        var escaped = escaped
        for scalar in string.unicodeScalars {
            switch scalar {
            case "|" where !escaped: out.append(contentsOf: "\\|".unicodeScalars)
            case "\r": break
            case "\n": out.append(" ")
            default: out.append(scalar)
            }
            escaped = scalar == "\\" && !escaped
        }
        return String(out)
    }

    /// Whether the text before `offset` ends with a backslash that escapes what comes next.
    static func escapesNext(_ text: NSString, at offset: Int) -> Bool {
        var count = 0, at = offset
        while at > 0, text.character(at: at - 1) == 0x5C {
            count += 1
            at -= 1
        }
        return count % 2 == 1
    }

    /// What is typed into an empty cell (the caret before the pipe that closes it) goes in with a space either side
    /// of it, `| x |`, not against the pipe.
    static func intoEmptyCell(_ text: NSString, at offset: Int, typed: String) -> Edit? {
        var spaces = 0
        while offset - spaces - 1 >= 0, isBlank(text.character(at: offset - spaces - 1)) { spaces += 1 }
        let pipe = offset - spaces - 1
        guard pipe >= 0, text.character(at: pipe) == 0x7C, offset < text.length, text.character(at: offset) == 0x7C else { return nil }
        let put = min(pipe + 2, offset)
        let before = spaces == 0 ? " " : "", after = spaces <= 1 ? " " : ""
        let caret = put + (before as NSString).length + (typed as NSString).length
        return Edit(range: NSRange(location: put, length: 0), replacement: before + typed + after, selection: NSRange(location: caret, length: 0))
    }

    /// Pieces of the text replaced by others, in order, made one replacement.
    private static func spliced(_ text: NSString, _ pieces: [(range: Range<Int>, new: String)], caret: Int) -> Edit? {
        guard let first = pieces.first, let last = pieces.last else { return nil }
        var out = "", at = first.range.lowerBound
        for piece in pieces {
            out += text.substring(with: NSRange(at..<piece.range.lowerBound))
            out += piece.new
            at = piece.range.upperBound
        }
        out += text.substring(with: NSRange(at..<last.range.upperBound))
        return Edit(range: NSRange(first.range.lowerBound..<last.range.upperBound), replacement: out, selection: NSRange(location: caret, length: 0))
    }

    private static func length(_ string: String) -> Int { (string as NSString).length }

    /// A row of empty cells after row `after` (after the delimiter line, for the header), the caret in its cell
    /// `column`. Its cells are as wide as the header's, so that a table lined up in the source stays lined up.
    static func insertRow(_ text: NSString, _ doc: MarkdownDocument, table: Int, after: Int, column: Int) -> Edit? {
        guard doc.tables.indices.contains(table) else { return nil }
        let info = doc.tables[table]
        let index = after == 0 ? info.lines.lowerBound + 1 : rowLine(info, after)
        guard doc.lines.indices.contains(index) else { return nil }
        let line = doc.lines[index]
        let header = Self.line(text, doc.lines[info.lines.lowerBound])
        let count = max(1, info.alignments.count)
        // The container markers the line above has (a quote's, a list item's indent).
        var row = text.substring(with: NSRange(line.range.lowerBound..<min(line.contentStart, line.range.upperBound))) + "|"
        var caret = 0
        for cell in 0..<count {
            let width = cell < header.slots.count ? max(2, text.substring(with: NSRange(header.slots[cell])).unicodeScalars.count) : 2
            row += String(repeating: " ", count: width)
            // An empty cell's text is before the pipe that closes it.
            if cell == min(column, count - 1) { caret = length(row) }
            row += "|"
        }
        let at = line.range.upperBound
        return Edit(range: NSRange(location: at, length: 0), replacement: "\n" + row, selection: NSRange(location: at + 1 + caret, length: 0))
    }

    /// Row `row` taken out (never the header), the caret going to the row above, in the same column.
    static func deleteRow(_ text: NSString, _ doc: MarkdownDocument, table: Int, row: Int, column: Int) -> Edit? {
        guard doc.tables.indices.contains(table) else { return nil }
        let info = doc.tables[table]
        guard row > 0, row < info.rows.count else { return nil }
        let line = doc.lines[rowLine(info, row)]
        let above = info.rows[row - 1]
        let caret = (column < above.count ? above[column] : above.last)?.upperBound ?? doc.lines[info.lines.lowerBound].range.lowerBound
        return Edit(range: NSRange((line.range.lowerBound - 1)..<line.range.upperBound), replacement: "", selection: NSRange(location: caret, length: 0))
    }

    /// A column of empty cells put in before column `column`, or after it with `after`, on every line long enough;
    /// the caret goes into its cell in row `row`.
    static func insertColumn(_ text: NSString, _ doc: MarkdownDocument, table: Int, row: Int, column: Int, after: Bool) -> Edit? {
        guard doc.tables.indices.contains(table) else { return nil }
        let info = doc.tables[table]
        let caretLine = rowLine(info, row), headerLine = info.lines.lowerBound
        var pieces: [(range: Range<Int>, new: String)] = []
        var shift = 0, caret: Int?, headerCaret = 0
        for index in info.lines {
            let parts = line(text, doc.lines[index])
            let cell = index == info.lines.lowerBound + 1 ? " --- " : "  "
            let at: Int, insert: String, closing: Int
            if after || column > 0 {
                let left = after ? column : column - 1
                guard left < parts.slots.count else { continue }
                let slot = parts.slots[left]
                if left + 1 < parts.slots.count || parts.trailing {
                    // After the pipe that closes the cell on its left.
                    (at, insert, closing) = (slot.upperBound + 1, cell + "|", length(cell))
                } else {
                    // After a last cell with no pipe after it: a pipe before the new cell, and one after it.
                    (at, insert, closing) = (slot.upperBound, " |" + cell + "|", 2 + length(cell))
                }
            } else if parts.leading {
                (at, insert, closing) = (parts.content.lowerBound + 1, cell + "|", length(cell))
            } else {
                // Before a first cell with no pipe before it: the line starts with one now.
                (at, insert, closing) = (parts.content.lowerBound, "|" + cell + "| ", 1 + length(cell))
            }
            let place = at + shift + closing
            if index == caretLine { caret = place }
            if index == headerLine { headerCaret = place }
            shift += length(insert)
            pieces.append((at..<at, insert))
        }
        return spliced(text, pieces, caret: caret ?? headerCaret)
    }

    /// Column `column` taken out of every line that has it (a table keeps one column at least); the caret goes into
    /// the cell before it in row `row`, or after it for the first column.
    static func deleteColumn(_ text: NSString, _ doc: MarkdownDocument, table: Int, row: Int, column: Int) -> Edit? {
        guard doc.tables.indices.contains(table) else { return nil }
        let info = doc.tables[table]
        guard info.alignments.count >= 2, column < info.alignments.count else { return nil }
        let caretLine = rowLine(info, row), headerLine = info.lines.lowerBound
        var pieces: [(range: Range<Int>, new: String)] = []
        var shift = 0, caret: Int?, headerCaret = 0
        for index in info.lines {
            let parts = line(text, doc.lines[index])
            guard column < parts.slots.count else { continue }
            let slot = parts.slots[column], content = parts.content
            let cut = parts.leading || column > 0 ? (slot.lowerBound - 1)..<slot.upperBound : slot.lowerBound..<min(slot.upperBound + 1, content.upperBound)
            var new = text.substring(with: NSRange(content.lowerBound..<cut.lowerBound)) + text.substring(with: NSRange(cut.upperBound..<content.upperBound))
            var split = Self.split(new as NSString, from: 0, to: length(new))
            if !split.leading, !split.trailing, split.slots.count < 2 {
                // No pipe left (a table of two columns without pipes at its sides): one each side keeps it a table.
                new = "| " + new.trimmingCharacters(in: .whitespaces) + " |"
                split = Self.split(new as NSString, from: 0, to: length(new))
            }
            let target = column == 0 ? 0 : column - 1
            let start = content.lowerBound + shift
            var place: Int?
            if target < split.slots.count {
                let slot = split.slots[target]
                var end = slot.upperBound
                let ns = new as NSString
                while end > slot.lowerBound, isBlank(ns.character(at: end - 1)) { end -= 1 }
                place = start + end
            }
            if index == caretLine { caret = place }
            if index == headerLine { headerCaret = place ?? start }
            shift += length(new) - content.count
            pieces.append((content, new))
        }
        return spliced(text, pieces, caret: caret ?? headerCaret)
    }

    /// Column `column` aligned: its delimiter cell gets the colons for it, as long as it was where it can be.
    static func align(_ text: NSString, _ doc: MarkdownDocument, table: Int, column: Int, _ alignment: MarkdownDocument.Alignment,
                      selection: NSRange) -> Edit? {
        guard doc.tables.indices.contains(table) else { return nil }
        let info = doc.tables[table]
        guard doc.lines.indices.contains(info.lines.lowerBound + 1) else { return nil }
        let parts = line(text, doc.lines[info.lines.lowerBound + 1])
        guard column < parts.slots.count else { return nil }
        let slot = parts.slots[column]
        var start = slot.lowerBound, end = slot.upperBound
        while start < end, isBlank(text.character(at: start)) { start += 1 }
        while end > start, isBlank(text.character(at: end - 1)) { end -= 1 }
        let (left, right): (Bool, Bool)
        switch alignment {
        case .none: (left, right) = (false, false)
        case .left: (left, right) = (true, false)
        case .center: (left, right) = (true, true)
        case .right: (left, right) = (false, true)
        }
        let dashes = max(1, (end - start) - (left ? 1 : 0) - (right ? 1 : 0))
        let new = (left ? ":" : "") + String(repeating: "-", count: dashes) + (right ? ":" : "")
        func moved(_ at: Int) -> Int { at >= end ? at + length(new) - (end - start) : at }
        let lower = moved(selection.location), upper = moved(NSMaxRange(selection))
        return Edit(range: NSRange(start..<end), replacement: new, selection: NSRange(location: lower, length: upper - lower))
    }
}
