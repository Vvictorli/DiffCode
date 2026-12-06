import AppKit

/// Turns a parsed document into what the text system draws: for every source line, the attributes of its
/// characters and the look of the line. Made anew whenever the text is read again.
@MainActor
final class MarkdownStyler {
    let doc: MarkdownDocument
    let text: NSString
    let theme: MarkdownTheme
    let metrics: MarkdownMetrics
    let images: MarkdownImages
    /// The width text is laid out in.
    private(set) var width: CGFloat

    /// For every line, the spans that reach into it, in the order they start.
    private(set) var spansByLine: [[Int]]
    private var geometry: [Geometry] = []
    private var highlights: [Int: [[SyntaxSpan]]] = [:]
    private var htmlHighlights: [Int: [[SyntaxSpan]]] = [:]
    private var tables: [Int: MarkdownTableLayout] = [:]
    private var htmlBlocks: [Int: HTMLBlock] = [:]
    /// The lines whose look depends on the width: those with pictures and tables.
    private(set) var widthDependent: Set<Int> = []

    /// Where a line's text starts, and what stands before it.
    private struct Geometry {
        var indent: CGFloat = 0
        var quoteBars: [CGFloat] = []
        var marker: MarkdownLineLook.Marker?
        var markerX: CGFloat = 0
    }

    init(doc: MarkdownDocument, text: NSString, theme: MarkdownTheme, metrics: MarkdownMetrics, images: MarkdownImages, width: CGFloat) {
        self.doc = doc
        self.text = text
        self.theme = theme
        self.metrics = metrics
        self.images = images
        self.width = width
        var spansByLine = [[Int]](repeating: [], count: doc.lines.count)
        for (index, span) in doc.spans.enumerated() where !doc.lines.isEmpty {
            let first = doc.lineIndex(at: span.range.lowerBound)
            let last = span.range.isEmpty ? first : doc.lineIndex(at: span.range.upperBound - 1)
            for line in first...max(first, last) { spansByLine[line].append(index) }
        }
        self.spansByLine = spansByLine
        measurePrefixes()
        readHTMLBlocks()
    }

    /// Returns whether anything is laid out differently at the new width.
    func setWidth(_ value: CGFloat) -> Bool {
        guard abs(value - width) > 0.5 else { return false }
        width = value
        return !widthDependent.isEmpty
    }

    // MARK: What stands before each line

    private func measurePrefixes() {
        geometry.reserveCapacity(doc.lines.count)
        // The number the next item of each open list takes, outermost first.
        var counters: [(ordered: Bool, next: Int)] = []
        for (index, line) in doc.lines.enumerated() {
            let isBlank = line.kind == .blank
            if line.prefixes.isEmpty, line.quoteDepth + line.listDepth > 0, index > 0, !isBlank {
                // A line that carries on the paragraph above without repeating its markers.
                var above = geometry[index - 1]
                above.marker = nil
                geometry.append(above)
                continue
            }
            var result = Geometry()
            var x: CGFloat = 0
            var level = 0
            var hasItem = false
            for prefix in line.prefixes {
                switch prefix {
                case .quote:
                    result.quoteBars.append(x)
                    x += metrics.quoteIndent
                case .indent:
                    x += metrics.listIndent
                    level += 1
                case .item(_, _, let ordered, let number, let task):
                    hasItem = true
                    var shown = number
                    if level < counters.count, counters[level].ordered == ordered, ordered { shown = counters[level].next }
                    counters.removeSubrange(min(level, counters.count)...)
                    while counters.count < level { counters.append((false, 0)) }
                    counters.append((ordered, shown + 1))
                    result.markerX = x
                    if let task {
                        result.marker = .task(checked: task.checked)
                    } else {
                        result.marker = ordered ? .number("\(shown).") : .bullet(level)
                    }
                    x += metrics.listIndent
                    level += 1
                }
            }
            if !isBlank, !hasItem, counters.count > level { counters.removeSubrange(level...) }
            result.indent = x
            geometry.append(result)
        }
    }

    // MARK: Ranges of blocks

    private func range(ofLines lines: Range<Int>) -> Range<Int> {
        guard !lines.isEmpty else { return 0..<0 }
        return doc.lines[lines.lowerBound].range.lowerBound..<doc.lines[lines.upperBound - 1].range.upperBound
    }

    func codeRange(_ block: Int) -> Range<Int> { range(ofLines: doc.codeBlocks[block].lines) }
    func tableRange(_ table: Int) -> Range<Int> { range(ofLines: doc.tables[table].lines) }
    private func htmlRange(_ number: Int) -> Range<Int> { htmlBlocks[number].map { range(ofLines: $0.lines) } ?? 0..<0 }

    /// The lines of the block of code, table or HTML that `index` is a line of.
    func blockLines(at index: Int) -> Range<Int>? {
        switch doc.lines[index].kind {
        case .fenceOpen(let block), .fenceClose(let block), .code(let block): return doc.codeBlocks[block].lines
        case .tableHeader(let table), .tableDelimiter(let table), .tableRow(let table, _): return doc.tables[table].lines
        case .html(let number): return htmlBlocks[number]?.lines
        default: return nil
        }
    }

    // MARK: What the selection shows

    /// What of line `index` the selection shows as written. Two selections with the same answer draw the line alike.
    func revealKey(_ index: Int, _ reveal: MarkdownReveal) -> [Int] {
        guard reveal.selection != nil || reveal.cell != nil, index < doc.lines.count else { return [] }
        let line = doc.lines[index]
        var key: [Int] = []
        if reveal.shows(line.range) { key.append(-1) }
        switch line.kind {
        case .fenceOpen(let block), .fenceClose(let block), .code(let block):
            if reveal.shows(codeRange(block)) { key.append(-2) }
        case .tableHeader(let table), .tableDelimiter(let table), .tableRow(let table, _):
            if reveal.shows(tableRange(table)) {
                key.append(-2)
            } else if let open = openCell(table, reveal) {
                key.append(contentsOf: [-4, open.row, open.column])
            }
        case .html(let number):
            if reveal.shows(htmlRange(number)) { key.append(-2) }
        case .setextUnderline:
            if showsUnderline(index, reveal) { key.append(-3) }
        default:
            break
        }
        // By where the span is in its line, not by its number: lines that keep their look through a change of the
        // text keep their key, and the spans are counted anew.
        for span in spansByLine[index] where reveal.shows(doc.spans[span].range) {
            let range = doc.spans[span].range
            var hasher = Hasher()
            hasher.combine(range.lowerBound - line.range.lowerBound)
            hasher.combine(range.count)
            key.append((hasher.finalize() & 0x3FFF_FFFF_FFFF) + 16)
        }
        return key
    }

    /// The lines a selection may show differently from one that is elsewhere.
    func linesShown(by reveal: MarkdownReveal) -> ClosedRange<Int>? {
        guard let selection = reveal.selection, !doc.lines.isEmpty else { return nil }
        var first = doc.lineIndex(at: selection.lowerBound)
        var last = doc.lineIndex(at: selection.upperBound)
        for index in [first, last] {
            if let block = blockLines(at: index) {
                first = min(first, block.lowerBound)
                last = max(last, block.upperBound - 1)
            }
            for span in spansByLine[index] where reveal.shows(doc.spans[span].range) {
                let range = doc.spans[span].range
                first = min(first, doc.lineIndex(at: range.lowerBound))
                last = max(last, doc.lineIndex(at: max(range.lowerBound, range.upperBound - 1)))
            }
        }
        // A heading's underline is shown from the heading's own line.
        return max(0, first)...min(doc.lines.count - 1, last + 1)
    }

    private func showsUnderline(_ index: Int, _ reveal: MarkdownReveal) -> Bool {
        let line = doc.lines[index]
        let start = index > 0 ? doc.lines[index - 1].range.lowerBound : line.range.lowerBound
        return reveal.shows(start..<line.range.upperBound)
    }

    // MARK: A line

    private enum BlockClass: Equatable { case text, heading, code(Int), table(Int), html, rule, blank }

    private func blockClass(_ line: MarkdownDocument.Line) -> BlockClass {
        switch line.kind {
        case .blank: return .blank
        case .paragraph, .definition, .footnote: return .text
        case .heading, .setextUnderline: return .heading
        case .thematicBreak: return .rule
        case .fenceOpen(let block), .fenceClose(let block), .code(let block): return .code(block)
        case .tableHeader(let table), .tableDelimiter(let table), .tableRow(let table, _): return .table(table)
        case .html: return .html
        }
    }

    /// The room above a line that starts something new right under something else, the source having no
    /// empty line between the two.
    private func gap(above index: Int) -> CGFloat {
        guard index > 0 else { return 0 }
        let line = doc.lines[index], above = doc.lines[index - 1]
        let here = blockClass(line), there = blockClass(above)
        guard here != .blank, there != .blank, here != .heading, here != .html, there != .html else { return 0 }
        let size = (metrics.base * 0.5).rounded()
        if here != there { return size }
        guard here == .text else { return 0 }
        // A line that carries on a paragraph without its markers belongs to what is above it.
        let lazy = line.prefixes.isEmpty && line.quoteDepth + line.listDepth > 0
        if !lazy, line.quoteDepth != above.quoteDepth { return size }
        if above.listDepth == 0, line.listDepth > 0 { return size }
        return 0
    }

    private func baseline(_ font: NSFont, in height: CGFloat) -> CGFloat {
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        return ((height - (ascent + descent)) / 2 + ascent).rounded()
    }

    /// Sets the attributes of line `index` in `storage` (which holds the document's text) and returns its look.
    func style(_ index: Int, in storage: NSMutableAttributedString, reveal: MarkdownReveal) -> MarkdownLineLook {
        let line = doc.lines[index]
        let place = geometry[index]
        let end = line.range.upperBound
        let hasBreak = end < text.length
        let full = NSRange(location: line.range.lowerBound, length: line.range.count + (hasBreak ? 1 : 0))
        let content = line.textStart..<end

        var look = MarkdownLineLook(height: metrics.lineHeight, baseline: 0, indent: place.indent, quoteBars: place.quoteBars,
                                    marker: place.marker, markerX: place.markerX)
        look.gapBefore = gap(above: index)
        look.quoteBarsAbove = index > 0 ? min(geometry[index - 1].quoteBars.count, place.quoteBars.count) : 0
        var font = metrics.body
        var color = theme.text
        var alignment = NSTextAlignment.natural
        var padding: CGFloat = 0
        /// Run once the line has its plain attributes.
        var extras: [() -> Void] = []
        widthDependent.remove(index)

        func add(_ key: NSAttributedString.Key, _ value: Any, _ range: Range<Int>) {
            let clipped = max(range.lowerBound, line.range.lowerBound)..<min(range.upperBound, end)
            guard clipped.lowerBound < clipped.upperBound else { return }
            storage.addAttribute(key, value: value, range: NSRange(clipped))
        }
        func hide(_ range: Range<Int>) { add(.markdownHidden, true, range) }
        func source(_ block: MarkdownLineLook.Panel) {
            font = metrics.mono
            look.height = metrics.codeLineHeight
            look.panel = block
            look.panelX = place.indent
            padding = metrics.codePadding
        }
        func collapse() {
            look.height = 0.01
            look.collapsed = true
            look.marker = nil
            extras.append { hide(content) }
        }
        /// A formula or a diagram drawn on the first line of its block, whose other lines take no room (#42).
        func drawBlock(_ block: Int) {
            let lines = doc.codeBlocks[block].lines
            guard case .fenceOpen = line.kind else {
                collapse()
                if index == lines.upperBound - 1 { look.spaceAfter = metrics.fenceHeight }
                return
            }
            look.spaceBefore = metrics.fenceHeight
            widthDependent.insert(index)
            let box = drawnBox(block, width: max(120, width - place.indent))
            extras.append {
                add(.markdownBox, box, content.lowerBound..<(content.lowerBound + 1))
                hide((content.lowerBound + 1)..<end)
            }
        }

        switch line.kind {
        case .blank:
            look.height = place.marker == nil ? metrics.blankHeight : metrics.lineHeight

        case .paragraph:
            extras.append { [self] in
                styleSpans(index, clip: content, in: storage, shift: 0, font: font, reveal: reveal, pictures: true, line: index)
                styleInlineHTML(index, in: storage, reveal: reveal)
            }

        case .heading(let level, let marker, let closing):
            font = metrics.headingFont(level)
            look.height = metrics.headingLineHeight(level)
            look.underline = level <= 2
            if index > 0 {
                look.spaceBefore = doc.lines[index - 1].kind == .blank ? (metrics.base * 0.35).rounded() : (metrics.base * 0.9).rounded()
            }
            look.spaceAfter = (metrics.base * (level <= 2 ? 0.45 : 0.15)).rounded()
            if level == 6 { color = theme.secondary }
            let shown = reveal.shows(line.range)
            extras.append { [self] in
                for range in [marker, closing] where !range.isEmpty {
                    if shown { add(.foregroundColor, theme.tertiary, range) } else { hide(range) }
                }
                styleSpans(index, clip: content, in: storage, shift: 0, font: font, reveal: reveal, pictures: true, line: index)
                styleInlineHTML(index, in: storage, reveal: reveal)
            }

        case .setextUnderline:
            if showsUnderline(index, reveal) {
                font = metrics.mono
                color = theme.tertiary
            } else {
                collapse()
            }

        case .thematicBreak:
            if reveal.shows(line.range) {
                font = metrics.mono
                color = theme.tertiary
            } else {
                look.rule = true
                look.marker = nil
                extras.append { hide(content) }
            }

        case .fenceOpen(let block), .fenceClose(let block):
            if isDrawn(block, reveal) {
                drawBlock(block)
                break
            }
            source(.code(block))
            color = theme.tertiary
            if !reveal.shows(codeRange(block)) {
                look.height = metrics.fenceHeight
                look.collapsed = true
                extras.append { hide(content) }
            } else if case .fenceOpen = line.kind {
                let info = doc.codeBlocks[block].info
                extras.append { [self] in add(.foregroundColor, theme.secondary, info) }
            } else if drawnKind(block) != nil {
                // A formula or a diagram being typed shows under its source as it goes (#42).
                widthDependent.insert(index)
                look.preview = drawnBox(block, width: max(120, width - place.indent))
                look.spaceAfter += look.previewRoom
            }

        case .code(let block):
            if isDrawn(block, reveal) {
                drawBlock(block)
                break
            }
            source(.code(block))
            let lines = doc.codeBlocks[block].lines
            let flavor = doc.codeBlocks[block].flavor
            // A block without fences has its padding on its first and last line.
            if index == lines.lowerBound { look.spaceBefore = metrics.fenceHeight }
            if index == lines.upperBound - 1 { look.spaceAfter = metrics.fenceHeight }
            if flavor == .frontMatter || flavor == .math { color = theme.secondary }
            extras.append { [self] in
                let spans = highlight(block)
                let row = index - lines.lowerBound
                guard row < spans.count else { return }
                for span in spans[row] where span.kind != .plain {
                    let start = content.lowerBound + Int(span.start)
                    add(.foregroundColor, theme.syntax[Int(span.kind.rawValue)], start..<(start + Int(span.length)))
                }
            }

        case .tableHeader(let table), .tableDelimiter(let table), .tableRow(let table, _):
            if reveal.shows(tableRange(table)) {
                source(.table(table))
                let lines = doc.tables[table].lines
                if index == lines.lowerBound { look.spaceBefore = metrics.fenceHeight }
                if index == lines.upperBound - 1 { look.spaceAfter = metrics.fenceHeight }
                extras.append { [self] in styleTableSource(index, table: table, content: content, in: storage) }
            } else if case .tableHeader = line.kind, !content.isEmpty {
                widthDependent.insert(index)
                let layout = tableLayout(table, width: max(120, width - place.indent), reveal: reveal)
                extras.append {
                    add(.markdownBox, MarkdownBox(.table(table), size: layout.size), content.lowerBound..<(content.lowerBound + 1))
                    hide((content.lowerBound + 1)..<end)
                }
            } else {
                collapse()
            }

        case .html(let number):
            guard let block = htmlBlocks[number] else { break }
            let row = index - block.lines.lowerBound
            if !block.simple || reveal.shows(range(ofLines: block.lines)) {
                source(.html(number))
                if index == block.lines.lowerBound { look.spaceBefore = metrics.fenceHeight }
                if index == block.lines.upperBound - 1 { look.spaceAfter = metrics.fenceHeight }
                extras.append { [self] in
                    let spans = highlightHTML(number)
                    guard row < spans.count else { return }
                    for span in spans[row] where span.kind != .plain {
                        let start = content.lowerBound + Int(span.start)
                        add(.foregroundColor, theme.syntax[Int(span.kind.rawValue)], start..<(start + Int(span.length)))
                    }
                }
            } else {
                let plan = block.plans[row]
                alignment = plan.alignment
                if plan.heading > 0 {
                    font = metrics.headingFont(plan.heading)
                    look.height = metrics.headingLineHeight(plan.heading)
                    look.spaceAfter = (metrics.base * 0.2).rounded()
                }
                if plan.rule {
                    look.rule = true
                    extras.append { hide(content) }
                } else if !plan.visible {
                    collapse()
                } else {
                    extras.append { [self] in
                        applyHTML(plan, line: index, content: content, in: storage, font: font, hideTags: true)
                        if plan.joins, hasBreak { storage.addAttribute(.markdownJoin, value: true, range: NSRange(location: end, length: 1)) }
                    }
                }
            }

        case .definition:
            color = theme.tertiary
            font = MarkdownFonts.resized(metrics.body, to: (metrics.base * 0.92).rounded())

        case .footnote(let marker):
            extras.append { [self] in
                add(.foregroundColor, theme.accent, marker)
                add(.font, MarkdownFonts.resized(metrics.body, to: (metrics.base * 0.88).rounded()), marker)
                styleSpans(index, clip: content, in: storage, shift: 0, font: font, reveal: reveal, pictures: true, line: index)
            }
        }

        look.baseline = look.collapsed && look.height < 1 ? 0 : baseline(font, in: look.height)
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = place.indent + padding
        paragraph.headIndent = place.indent + padding
        paragraph.tailIndent = -padding
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        storage.setAttributes([.font: font, .foregroundColor: color, .paragraphStyle: paragraph], range: full)

        // What stands before the text never shows as written: the caret does not go there.
        if content.lowerBound > line.range.lowerBound {
            hide(line.range.lowerBound..<content.lowerBound)
        }
        for extra in extras { extra() }
        // A line whose first character is hidden still needs a place of its own in the layout.
        if !line.range.isEmpty, storage.attribute(.markdownHidden, at: line.range.lowerBound, effectiveRange: nil) != nil {
            let first = NSRange(location: line.range.lowerBound, length: 1)
            storage.removeAttribute(.markdownHidden, range: first)
            storage.addAttribute(.markdownBox, value: MarkdownBox(.anchor), range: first)
        }
        return look
    }

    // MARK: Code

    /// Whether a block of code is drawn as what it describes instead of its source (#42): a formula (`$$`, a `math`
    /// fence) or a Mermaid diagram, once it is closed. `true` for a diagram.
    func drawnKind(_ block: Int) -> Bool? {
        let info = doc.codeBlocks[block]
        guard info.closed else { return nil }
        switch info.flavor {
        case .math: return false
        case .fenced where info.language == "math": return false
        case .fenced where info.language == "mermaid": return MarkdownDiagram.isAvailable ? true : nil
        default: return nil
        }
    }

    /// Whether a block is drawn now: it is one that is, and the selection is not in it.
    func isDrawn(_ block: Int, _ reveal: MarkdownReveal) -> Bool {
        drawnKind(block) != nil && !reveal.shows(codeRange(block))
    }

    /// The text of a block of code between its fences, as the HTML export takes it.
    func codeText(_ block: Int) -> String {
        let info = doc.codeBlocks[block]
        return info.lines.filter { $0 < doc.lines.count && doc.lines[$0].kind == .code(block) }.map { index -> String in
            let line = doc.lines[index]
            let start = min(line.contentStart, line.range.upperBound)
            return text.substring(with: NSRange(start..<line.range.upperBound))
        }.joined(separator: "\n")
    }

    /// The box a drawn block stands for, set to `width`.
    private func drawnBox(_ block: Int, width: CGFloat) -> MarkdownBox {
        let source = codeText(block)
        if drawnKind(block) == true {
            let figure = MarkdownFigure.diagram(source, font: metrics.body, mono: metrics.mono, width: width)
            return MarkdownBox(.diagram(source), size: figure.size, figure: figure)
        }
        let tex = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let figure = MarkdownFigure.formula(tex, display: true, block: true, font: metrics.body, mono: metrics.mono, width: width)
        return MarkdownBox(.formula(tex, display: true, block: true), size: figure.size, figure: figure)
    }

    private func highlight(_ block: Int) -> [[SyntaxSpan]] {
        if let cached = highlights[block] { return cached }
        let info = doc.codeBlocks[block]
        let language: LanguageSpec
        switch info.flavor {
        case .fenced: language = LanguageSpec.named(info.language)
        case .frontMatter: language = LanguageSpec.named("yaml")
        case .indented, .math: language = .plain
        }
        var lines: [String] = []
        for index in info.lines {
            let line = doc.lines[index]
            // A fence takes a row too, so that rows and lines keep step.
            if case .code = line.kind {
                lines.append(text.substring(with: NSRange(line.textStart..<line.range.upperBound)))
            } else {
                lines.append("")
            }
        }
        let result = Highlighter.highlight(lines, language: language)
        highlights[block] = result
        return result
    }

    private func highlightHTML(_ number: Int) -> [[SyntaxSpan]] {
        if let cached = htmlHighlights[number] { return cached }
        guard let block = htmlBlocks[number] else { return [] }
        let lines = block.lines.map { index -> String in
            let line = doc.lines[index]
            return text.substring(with: NSRange(line.textStart..<line.range.upperBound))
        }
        let result = Highlighter.highlight(lines, language: LanguageSpec.named("html"))
        htmlHighlights[number] = result
        return result
    }

    /// Lines styled by the styler before this one that still read the same, whose look depends on the width: the
    /// view keeps their looks across an edit, so it is this styler that lays them out again when the width changes.
    func carryWidthDependent(_ lines: some Sequence<Int>) {
        for line in lines where line < doc.lines.count { widthDependent.insert(line) }
    }

    // MARK: Tables

    /// The layout a table is drawn and hit with. A table whose lines kept their look across an edit was styled by
    /// the styler before this one: its layout is made here again, at the width it was styled for.
    /// - Parameter reveal: what the view shows; the cell being edited in it is drawn from its source.
    func layout(ofTable table: Int, reveal: MarkdownReveal = MarkdownReveal()) -> MarkdownTableLayout? {
        if let cached = tables[table], cached.open == openCell(table, reveal) { return cached }
        guard doc.tables.indices.contains(table) else { return nil }
        let header = doc.tables[table].lines.lowerBound
        guard geometry.indices.contains(header) else { return nil }
        return tableLayout(table, width: max(120, width - geometry[header].indent), reveal: reveal)
    }

    /// The cell of a table that is being edited in the field over it (#42).
    func openCell(_ table: Int, _ reveal: MarkdownReveal) -> MarkdownTableLayout.CellIndex? {
        guard let cell = reveal.cell, cell.table == table, doc.tables.indices.contains(table) else { return nil }
        let rows = doc.tables[table].rows
        guard rows.indices.contains(cell.row), rows[cell.row].indices.contains(cell.column) else { return nil }
        return MarkdownTableLayout.CellIndex(row: cell.row, column: cell.column)
    }

    /// The font a row of a table is drawn in: the header's is bold.
    func cellFont(row: Int) -> NSFont {
        row == 0 ? MarkdownFonts.variant(metrics.body, bold: true, italic: false) : metrics.body
    }

    private func tableLayout(_ table: Int, width: CGFloat, reveal: MarkdownReveal) -> MarkdownTableLayout {
        let open = openCell(table, reveal)
        let layout: MarkdownTableLayout
        if let cached = tables[table], cached.open == open {
            layout = cached
        } else {
            let info = doc.tables[table]
            var rows: [[MarkdownTableLayout.Cell]] = []
            for (row, cells) in info.rows.enumerated() {
                let font = cellFont(row: row)
                rows.append(cells.enumerated().map { column, range in
                    // The cell being edited: what the field over it holds (the cell's text, with any spaces typed at
                    // its ends that the cell itself leaves out).
                    if open == MarkdownTableLayout.CellIndex(row: row, column: column), let edited = reveal.cell?.text {
                        let text = max(0, min(edited.lowerBound, self.text.length))..<max(0, min(edited.upperBound, self.text.length))
                        return MarkdownTableLayout.Cell(text: cellText(text, font: font, open: true), picture: nil)
                    }
                    return MarkdownTableLayout.Cell(text: cellText(range, font: font), picture: cellPicture(range))
                })
            }
            layout = MarkdownTableLayout(cells: rows, alignments: info.alignments, images: images, open: open)
            tables[table] = layout
        }
        layout.layout(width: width)
        return layout
    }

    /// The text of a cell as it reads: styled, without the markers. The cell being edited (`open`) reads as written,
    /// markers and all, and keeps every character of its source: the field over it shows the same text.
    private func cellText(_ range: Range<Int>, font: NSFont, open: Bool = false) -> NSAttributedString {
        guard !range.isEmpty else { return NSAttributedString() }
        let result = NSMutableAttributedString(string: text.substring(with: NSRange(range)),
                                               attributes: [.font: font, .foregroundColor: theme.text])
        let line = doc.lineIndex(at: range.lowerBound)
        styleSpans(line, clip: range, in: result, shift: range.lowerBound, font: font,
                   reveal: open ? MarkdownReveal(whole: range) : MarkdownReveal(), pictures: false, line: line)
        let whole = NSRange(location: 0, length: result.length)
        result.enumerateAttribute(.markdownChip, in: whole) { value, range, _ in
            if value != nil { result.addAttribute(.backgroundColor, value: theme.chipBackground, range: range) }
        }
        if open {
            result.removeAttribute(.markdownHidden, range: whole)
            result.removeAttribute(.markdownBox, range: whole)
            return result
        }
        // What is not drawn in the text is not part of the cell: the hidden markers, and the room they leave.
        for range in hiddenRanges(result).reversed() { result.deleteCharacters(in: range) }
        return result
    }

    private func hiddenRanges(_ styled: NSAttributedString) -> [NSRange] {
        var hidden: [NSRange] = []
        styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, range, _ in
            if attributes[.markdownHidden] != nil || attributes[.markdownBox] != nil { hidden.append(range) }
        }
        return hidden
    }

    /// Where in the source a place in a cell's text as it is drawn stands: the drawn text leaves the markers out.
    func sourceOffset(inCell range: Range<Int>, row: Int, drawn index: Int) -> Int {
        guard !range.isEmpty else { return range.lowerBound }
        let styled = NSMutableAttributedString(string: text.substring(with: NSRange(range)), attributes: [.font: cellFont(row: row)])
        let line = doc.lineIndex(at: range.lowerBound)
        styleSpans(line, clip: range, in: styled, shift: range.lowerBound, font: cellFont(row: row), reveal: MarkdownReveal(), pictures: false, line: line)
        let hidden = hiddenRanges(styled)
        var kept = 0, offset = 0
        while offset < range.count {
            if let run = hidden.first(where: { NSLocationInRange(offset, $0) }) {
                offset = NSMaxRange(run)
                continue
            }
            if kept == index { return range.lowerBound + offset }
            kept += 1
            offset += 1
        }
        return range.upperBound
    }

    /// The picture a cell holds, when it holds nothing else.
    private func cellPicture(_ range: Range<Int>) -> MarkdownTableLayout.Picture? {
        guard !range.isEmpty else { return nil }
        let line = doc.lineIndex(at: range.lowerBound)
        for index in spansByLine[line] {
            let span = doc.spans[index]
            guard span.kind == .image, span.range == range, let url = images.resolve(span.url), let size = images.size(of: url) else { continue }
            return MarkdownTableLayout.Picture(url: url, size: size)
        }
        return nil
    }

    private func styleTableSource(_ index: Int, table: Int, content: Range<Int>, in storage: NSMutableAttributedString) {
        // The pipes step back, so that the cells stand out.
        var offset = content.lowerBound
        var escaped = false
        while offset < content.upperBound {
            let unit = text.character(at: offset)
            if escaped {
                escaped = false
            } else if unit == 0x5C {
                escaped = true
            } else if unit == 0x7C {
                storage.addAttribute(.foregroundColor, value: theme.tertiary, range: NSRange(location: offset, length: 1))
            }
            offset += 1
        }
        switch doc.lines[index].kind {
        case .tableDelimiter:
            storage.addAttribute(.foregroundColor, value: theme.tertiary, range: NSRange(content))
        case .tableHeader:
            for cell in doc.tables[table].rows.first ?? [] where !cell.isEmpty {
                storage.addAttribute(.font, value: MarkdownFonts.variant(metrics.mono, bold: true, italic: false), range: NSRange(cell))
            }
        default:
            break
        }
    }

    // MARK: Spans

    private static func isCJK(_ unit: unichar) -> Bool {
        (0x2E80...0x9FFF).contains(unit) || (0xAC00...0xD7AF).contains(unit) || (0xF900...0xFAFF).contains(unit)
            || (0xFF00...0xFFEF).contains(unit)
    }

    /// Styles the spans of line `index` that lie in `clip`. `target` holds the text from `shift` on.
    private func styleSpans(_ index: Int, clip: Range<Int>, in target: NSMutableAttributedString, shift: Int, font: NSFont,
                            reveal: MarkdownReveal, pictures: Bool, line: Int) {
        func clipped(_ range: Range<Int>) -> NSRange? {
            let lower = max(range.lowerBound, clip.lowerBound), upper = min(range.upperBound, clip.upperBound)
            guard lower < upper else { return nil }
            return NSRange(location: lower - shift, length: upper - lower)
        }
        func add(_ key: NSAttributedString.Key, _ value: Any, _ range: Range<Int>) {
            if let range = clipped(range) { target.addAttribute(key, value: value, range: range) }
        }
        func mark(_ range: Range<Int>, shown: Bool) {
            if shown { add(.foregroundColor, theme.tertiary, range) } else { add(.markdownHidden, true, range) }
        }
        func refont(_ range: Range<Int>, _ change: (NSFont) -> NSFont) {
            guard let range = clipped(range) else { return }
            var runs: [(NSRange, NSFont)] = []
            target.enumerateAttribute(.font, in: range) { value, run, _ in
                if let font = value as? NSFont { runs.append((run, change(font))) }
            }
            for (run, font) in runs { target.addAttribute(.font, value: font, range: run) }
        }
        func slant(_ range: Range<Int>) {
            refont(range) { MarkdownFonts.variant($0, bold: false, italic: true) }
            // The faces Chinese, Japanese and Korean are drawn in have no italic: lean them instead.
            guard let range = clipped(range) else { return }
            var start = -1
            for offset in range.location...NSMaxRange(range) {
                let inside = offset < NSMaxRange(range) && Self.isCJK(target.mutableString.character(at: offset))
                if inside, start < 0 { start = offset }
                if !inside, start >= 0 {
                    target.addAttribute(.obliqueness, value: 0.18, range: NSRange(location: start, length: offset - start))
                    start = -1
                }
            }
        }

        for spanIndex in spansByLine[index] {
            let span = doc.spans[spanIndex]
            guard span.range.lowerBound < clip.upperBound, span.range.upperBound > clip.lowerBound else { continue }
            let shown = reveal.shows(span.range)
            switch span.kind {
            case .strong:
                mark(span.open, shown: shown)
                mark(span.close, shown: shown)
                refont(span.content) { MarkdownFonts.variant($0, bold: true, italic: false) }
            case .emphasis:
                mark(span.open, shown: shown)
                mark(span.close, shown: shown)
                slant(span.content)
            case .strike:
                mark(span.open, shown: shown)
                mark(span.close, shown: shown)
                add(.strikethroughStyle, NSUnderlineStyle.single.rawValue, span.content)
                add(.strikethroughColor, theme.secondary, span.content)
                add(.foregroundColor, theme.secondary, span.content)
            case .code:
                refont(span.content) { old in
                    let size = (old.pointSize * 0.88).rounded()
                    return MarkdownFonts.variant(MarkdownFonts.resized(metrics.mono, to: size),
                                                 bold: old.fontDescriptor.symbolicTraits.contains(.bold), italic: false)
                }
                if shown {
                    mark(span.open, shown: true)
                    mark(span.close, shown: true)
                    add(.markdownChip, true, span.range)
                } else {
                    // The hidden markers leave a little room, so that the background does not touch its neighbours.
                    for marker in [span.open, span.close] where !marker.isEmpty {
                        add(.markdownBox, Self.spacer, marker.lowerBound..<(marker.lowerBound + 1))
                        add(.markdownHidden, true, (marker.lowerBound + 1)..<marker.upperBound)
                    }
                    add(.markdownChip, true, span.content)
                }
            case .link:
                mark(span.open, shown: shown)
                mark(span.close, shown: shown)
                add(.foregroundColor, theme.accent, span.content)
                add(.markdownLink, span.url, span.content)
            case .autolink:
                mark(span.open, shown: shown)
                mark(span.close, shown: shown)
                add(.foregroundColor, theme.accent, span.content)
                add(.markdownLink, span.url.isEmpty ? text.substring(with: NSRange(span.content)) : span.url, span.content)
            case .image:
                guard pictures, clip.contains(span.range.lowerBound) else {
                    // In a table cell the picture is its name (and its whole reference in the cell being edited).
                    mark(span.open, shown: shown)
                    mark(span.close, shown: shown)
                    add(.foregroundColor, theme.secondary, span.content)
                    continue
                }
                let alt = text.substring(with: NSRange(span.content))
                let first = span.range.lowerBound
                add(.markdownBox, pictureBox(span.url, alt: alt, width: nil, height: nil, line: line), first..<(first + 1))
                let rest = (first + 1)..<span.range.upperBound
                if shown {
                    add(.foregroundColor, theme.tertiary, rest)
                    refont(rest) { MarkdownFonts.resized(metrics.mono, to: ($0.pointSize * 0.85).rounded()) }
                } else {
                    add(.markdownHidden, true, rest)
                }
            case .escape:
                mark(span.open, shown: shown)
            case .footnote:
                // `[^name]`: the name, raised.
                guard span.range.count > 3 else { continue }
                mark(span.range.lowerBound..<(span.range.lowerBound + 2), shown: shown)
                mark((span.range.upperBound - 1)..<span.range.upperBound, shown: shown)
                add(.foregroundColor, theme.accent, span.range)
                refont(span.range) { MarkdownFonts.resized($0, to: ($0.pointSize * 0.78).rounded()) }
                add(.baselineOffset, font.pointSize * 0.32, span.range)
            case .math:
                // A formula is set (#42), but where the caret is and in a table's cell.
                let first = span.range.lowerBound
                if !shown, pictures, clip.contains(first), span.range.upperBound <= clip.upperBound {
                    let tex = text.substring(with: NSRange(span.content)).trimmingCharacters(in: .whitespaces)
                    let display = span.open.count == 2
                    let figure = MarkdownFigure.formula(tex, display: display, block: false, font: font, mono: metrics.mono, width: width)
                    add(.markdownBox, MarkdownBox(.formula(tex, display: display, block: false), size: figure.size, figure: figure), first..<(first + 1))
                    add(.markdownHidden, true, (first + 1)..<span.range.upperBound)
                    continue
                }
                add(.foregroundColor, theme.secondary, span.range)
                refont(span.range) { MarkdownFonts.resized(metrics.mono, to: ($0.pointSize * 0.88).rounded()) }
            case .html:
                break
            }
        }
    }

    /// The box a picture is shown in: the picture itself when it is a file here, a badge when its address says
    /// what it shows, and otherwise its name.
    private func pictureBox(_ address: String, alt: String, width wantedWidth: String?, height wantedHeight: String?, line: Int) -> MarkdownBox {
        func length(_ value: String?, of whole: CGFloat) -> CGFloat? {
            guard var value = value?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty else { return nil }
            if value.hasSuffix("%") {
                value.removeLast()
                return Double(value).map { CGFloat($0) / 100 * whole }
            }
            if value.hasSuffix("px") { value.removeLast(2) }
            return Double(value).map { CGFloat($0) }
        }
        let available = max(80, width - geometry[line].indent)
        if let url = images.resolve(address), let natural = images.size(of: url) {
            widthDependent.insert(line)
            var size = natural
            if let wanted = length(wantedWidth, of: available) {
                size = NSSize(width: wanted, height: length(wantedHeight, of: natural.height) ?? (natural.height * wanted / natural.width))
            } else if let wanted = length(wantedHeight, of: natural.height) {
                size = NSSize(width: natural.width * wanted / natural.height, height: wanted)
            }
            if size.width > available {
                size = NSSize(width: available, height: size.height * available / size.width)
            }
            return MarkdownBox(.image(url), size: NSSize(width: max(1, size.width.rounded()), height: max(1, size.height.rounded())))
        }
        if let badge = MarkdownBadge.parse(address) {
            return MarkdownBox(.badge(label: badge.label, message: badge.message, color: badge.color),
                               size: MarkdownBadge.size(label: badge.label, message: badge.message))
        }
        var name = alt.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = (address as NSString).lastPathComponent }
        if name.count > 60 { name = String(name.prefix(59)) + "…" }
        let textWidth = ceil((name as NSString).size(withAttributes: [.font: Self.placeholderFont]).width)
        return MarkdownBox(.placeholder(name), size: NSSize(width: min(available, textWidth + 34), height: 22))
    }

    static let placeholderFont = NSFont.systemFont(ofSize: 11.5)
    /// A little room where the markers of code in a line are hidden.
    static let spacer = MarkdownBox(.anchor, size: NSSize(width: 4, height: 0))

    // MARK: HTML

    private struct HTMLStyle: Equatable {
        var bold = false, italic = false, code = false, underline = false, strike = false, mark = false
        var sub = false, sup = false, small = false
        var link: String?
        var heading = 0
        var alignment: NSTextAlignment?
    }

    private enum HTMLPiece {
        case text(Range<Int>, HTMLStyle)
        /// A picture: the tag's place, and the link it is inside.
        case image(Range<Int>, MarkdownDocument.HTMLTag, String?)
        /// A tag that shows nothing itself; `spacer`: it edges code, and leaves a little room.
        case tag(Range<Int>, spacer: Bool)
    }

    private struct HTMLPlan {
        var pieces: [HTMLPiece] = []
        var alignment = NSTextAlignment.natural
        var heading = 0
        /// Whether the line shows anything once its tags are hidden.
        var visible = false
        var rule = false
        /// Whether the line ends where what it shows ends: after `<br>` or a tag that makes a block.
        var endsBlock = true
        var startsBlock = false
        /// Whether the next line flows on from this one.
        var joins = false
    }

    private struct HTMLBlock {
        var lines: Range<Int>
        /// Only tags that are drawn here; anything else is shown as written.
        var simple = true
        var plans: [HTMLPlan] = []
    }

    private static let blockTags: Set<String> = ["p", "div", "center", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "details", "summary", "br"]
    private static let knownTags: Set<String> = blockTags.union([
        "b", "strong", "i", "em", "cite", "var", "code", "kbd", "samp", "tt", "u", "ins", "s", "del", "strike", "mark", "sub", "sup",
        "small", "a", "img", "span", "picture", "source", "font", "wbr", "!--",
    ])
    private static let voidTags: Set<String> = ["br", "hr", "img", "source", "wbr", "!--"]

    private func readHTMLBlocks() {
        var index = 0
        while index < doc.lines.count {
            guard case .html(let number) = doc.lines[index].kind else { index += 1; continue }
            var end = index + 1
            while end < doc.lines.count, doc.lines[end].kind == .html(number) { end += 1 }
            var block = HTMLBlock(lines: index..<end)
            var stack: [(name: String, style: HTMLStyle)] = []
            var inComment = false
            for line in index..<end {
                block.plans.append(plan(line, stack: &stack, inComment: &inComment, simple: &block.simple))
            }
            for row in 0..<(block.plans.count - 1) {
                let here = block.plans[row], next = block.plans[row + 1]
                block.plans[row].joins = here.visible && next.visible && !here.endsBlock && !next.startsBlock
                    && here.heading == next.heading && !here.rule && !next.rule
            }
            htmlBlocks[number] = block
            index = end
        }
    }

    /// What a line of HTML shows, given the tags open at its start.
    private func plan(_ index: Int, stack: inout [(name: String, style: HTMLStyle)], inComment: inout Bool, simple: inout Bool) -> HTMLPlan {
        let line = doc.lines[index]
        let end = line.range.upperBound
        var plan = HTMLPlan()
        var cursor = line.textStart
        var settled = false
        var first = true

        func settle() {
            // The line is laid out as its first visible thing asks.
            guard !settled else { return }
            settled = true
            let style = stack.last?.style ?? HTMLStyle()
            plan.alignment = style.alignment ?? .natural
            plan.heading = style.heading
        }
        func textPiece(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            let string = text.substring(with: NSRange(range))
            let blank = string.allSatisfy { $0 == " " || $0 == "\t" }
            if inComment {
                // Inside a comment that started on an earlier line: nothing of it shows.
                if let close = string.range(of: "-->") {
                    inComment = false
                    let after = range.lowerBound + string.utf16.distance(from: string.utf16.startIndex, to: close.upperBound.samePosition(in: string.utf16) ?? string.utf16.endIndex)
                    plan.pieces.append(.tag(range.lowerBound..<after, spacer: false))
                    textPiece(after..<range.upperBound)
                } else {
                    plan.pieces.append(.tag(range, spacer: false))
                }
                return
            }
            if let open = string.range(of: "<!--") {
                // A comment that goes on past this line.
                let before = range.lowerBound + string.utf16.distance(from: string.utf16.startIndex, to: open.lowerBound.samePosition(in: string.utf16) ?? string.utf16.startIndex)
                textPiece(range.lowerBound..<before)
                inComment = true
                textPiece(before..<range.upperBound)
                return
            }
            if !blank {
                settle()
                plan.visible = true
                plan.endsBlock = false
                first = false
            }
            plan.pieces.append(.text(range, stack.last?.style ?? HTMLStyle()))
        }

        for spanIndex in spansByLine[index] {
            let span = doc.spans[spanIndex]
            guard span.kind == .html, let tag = span.tag, span.range.lowerBound >= cursor, span.range.upperBound <= end else { continue }
            textPiece(cursor..<span.range.lowerBound)
            cursor = span.range.upperBound
            if inComment {
                plan.pieces.append(.tag(span.range, spacer: false))
                continue
            }
            if !Self.knownTags.contains(tag.name) { simple = false }
            let isBlock = Self.blockTags.contains(tag.name)
            if first, isBlock, tag.name != "br" { plan.startsBlock = true }
            first = false
            let edgesCode = ["code", "kbd", "samp", "tt"].contains(tag.name)
            if tag.closing {
                if let open = stack.lastIndex(where: { $0.name == tag.name }) { stack.removeSubrange(open...) }
                plan.pieces.append(.tag(span.range, spacer: edgesCode))
            } else if tag.name == "img" {
                settle()
                plan.visible = true
                plan.pieces.append(.image(span.range, tag, stack.last?.style.link))
            } else if tag.name == "hr" {
                plan.rule = true
                plan.pieces.append(.tag(span.range, spacer: false))
            } else {
                plan.pieces.append(.tag(span.range, spacer: edgesCode))
                if !Self.voidTags.contains(tag.name), !tag.selfClosing {
                    var style = stack.last?.style ?? HTMLStyle()
                    switch tag.name {
                    case "b", "strong", "summary": style.bold = true
                    case "i", "em", "cite", "var": style.italic = true
                    case "code", "kbd", "samp", "tt": style.code = true
                    case "u", "ins": style.underline = true
                    case "s", "del", "strike": style.strike = true
                    case "mark": style.mark = true
                    case "sub": style.sub = true
                    case "sup": style.sup = true
                    case "small": style.small = true
                    case "a": style.link = tag.attributes["href"]
                    case "h1", "h2", "h3", "h4", "h5", "h6": style.heading = Int(tag.name.dropFirst()) ?? 1
                    case "center": style.alignment = .center
                    default: break
                    }
                    switch tag.attributes["align"]?.lowercased() {
                    case "center": style.alignment = .center
                    case "right": style.alignment = .right
                    case "left": style.alignment = .left
                    default: break
                    }
                    stack.append((tag.name, style))
                }
            }
            plan.endsBlock = isBlock
            if tag.name == "img" { plan.endsBlock = false }
        }
        textPiece(cursor..<end)
        settle()
        return plan
    }

    /// Draws a line as its HTML asks: the tags hidden or stepped back, the text between them styled.
    private func applyHTML(_ plan: HTMLPlan, line: Int, content: Range<Int>, in storage: NSMutableAttributedString, font: NSFont, hideTags: Bool) {
        func add(_ key: NSAttributedString.Key, _ value: Any, _ range: Range<Int>) {
            guard !range.isEmpty else { return }
            storage.addAttribute(key, value: value, range: NSRange(range))
        }
        for piece in plan.pieces {
            switch piece {
            case .tag(let range, let spacer):
                if !hideTags {
                    add(.foregroundColor, theme.tertiary, range)
                } else if spacer, range.count > 1 {
                    add(.markdownBox, Self.spacer, range.lowerBound..<(range.lowerBound + 1))
                    add(.markdownHidden, true, (range.lowerBound + 1)..<range.upperBound)
                } else {
                    add(.markdownHidden, true, range)
                }
            case .image(let range, let tag, let link):
                guard hideTags else {
                    add(.foregroundColor, theme.tertiary, range)
                    continue
                }
                let box = pictureBox(tag.attributes["src"] ?? "", alt: tag.attributes["alt"] ?? "", width: tag.attributes["width"],
                                     height: tag.attributes["height"], line: line)
                add(.markdownBox, box, range.lowerBound..<(range.lowerBound + 1))
                add(.markdownHidden, true, (range.lowerBound + 1)..<range.upperBound)
                if let link { add(.markdownLink, link, range.lowerBound..<(range.lowerBound + 1)) }
            case .text(let range, let style):
                guard style != HTMLStyle() else { continue }
                var face = font
                if style.heading > 0 { face = metrics.headingFont(style.heading) }
                if style.code { face = MarkdownFonts.resized(metrics.mono, to: (face.pointSize * 0.88).rounded()) }
                if style.small || style.sub || style.sup { face = MarkdownFonts.resized(face, to: (face.pointSize * 0.8).rounded()) }
                face = MarkdownFonts.variant(face, bold: style.bold, italic: style.italic)
                add(.font, face, range)
                if style.code { add(.markdownChip, true, range) }
                if style.underline { add(.underlineStyle, NSUnderlineStyle.single.rawValue, range) }
                if style.strike {
                    add(.strikethroughStyle, NSUnderlineStyle.single.rawValue, range)
                    add(.foregroundColor, theme.secondary, range)
                }
                if style.mark { add(.backgroundColor, NSColor.systemYellow.withAlphaComponent(theme.isDark ? 0.3 : 0.4), range) }
                if style.sub { add(.baselineOffset, -font.pointSize * 0.15, range) }
                if style.sup { add(.baselineOffset, font.pointSize * 0.32, range) }
                if let link = style.link {
                    add(.foregroundColor, theme.accent, range)
                    add(.markdownLink, link, range)
                }
            }
        }
    }

    /// The HTML inside a line of text: `<b>`, `<kbd>`, `<br>`, a picture.
    private func styleInlineHTML(_ index: Int, in storage: NSMutableAttributedString, reveal: MarkdownReveal) {
        guard spansByLine[index].contains(where: { doc.spans[$0].kind == .html }) else { return }
        let line = doc.lines[index]
        var stack: [(name: String, style: HTMLStyle)] = []
        var inComment = false, simple = true
        var plan = plan(index, stack: &stack, inComment: &inComment, simple: &simple)
        // The text between the tags keeps what Markdown made of it: only what the tags add is put on top.
        plan.pieces = plan.pieces.filter { piece in
            if case .text(_, let style) = piece { return style != HTMLStyle() }
            return true
        }
        let content = line.textStart..<line.range.upperBound
        let font = storage.attribute(.font, at: line.range.lowerBound, effectiveRange: nil) as? NSFont ?? metrics.body
        applyHTML(plan, line: index, content: content, in: storage, font: font, hideTags: !reveal.shows(line.range))
    }
}

extension MarkdownDocument.Line {
    /// Where the text the caret can be in starts: after the markers of what the line is inside, which are never
    /// shown as written. A footnote's own marker is text.
    var textStart: Int {
        switch kind {
        case .footnote(let marker):
            return min(marker.lowerBound, range.upperBound)
        case .heading(_, let marker, _) where !marker.isEmpty:
            // The `#`s show while the caret is on the line, and are typed over like any text.
            return min(marker.lowerBound, range.upperBound)
        default:
            return min(contentStart, range.upperBound)
        }
    }
}
