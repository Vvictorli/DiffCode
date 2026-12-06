import Foundation

/// Markdown read for showing it in place: what every line is, and every inline span with the markers that make
/// it, so an editor can draw the text as it will look and hide the markers the caret is not in.
///
/// Offsets are UTF-16 units of the text, as the text system counts. A line is a line of the source: like the
/// editors this follows, a single line break shows as one, so nothing is ever moved between lines.
///
/// The Rust port (`windows/crates/core/src/markdown.rs`) follows this file function by function, on UTF-8 bytes.
struct MarkdownDocument {
    enum Alignment: Equatable { case none, left, center, right }

    /// A task item's box: `[ ]` or `[x]`.
    struct Task: Equatable {
        var box: Range<Int>
        var checked: Bool
    }

    /// What stands before a line's own text, outermost first.
    enum Prefix: Equatable {
        /// `>` and the space after it.
        case quote(Range<Int>)
        /// A list item's marker with the spaces around it (`range`), the marker itself (`marker`: `-` or `12.`).
        case item(range: Range<Int>, marker: Range<Int>, ordered: Bool, number: Int, task: Task?)
        /// The indentation that keeps a line inside a list item.
        case indent(Range<Int>)

        var range: Range<Int> {
            switch self {
            case .quote(let r), .indent(let r): return r
            case .item(let r, _, _, _, _): return r
            }
        }
    }

    enum Kind: Equatable {
        case blank
        case paragraph
        /// `marker`: the `#`s and the space after them; `closing`: a closing run of `#`s with the space before it.
        /// Both are empty for the text lines of a heading underlined with `===` or `---`.
        case heading(level: Int, marker: Range<Int>, closing: Range<Int>)
        case setextUnderline(level: Int)
        case thematicBreak
        /// The lines of a code block (an index into `codeBlocks`): its fences and what is between them.
        case fenceOpen(Int), fenceClose(Int), code(Int)
        /// The lines of a table (an index into `tables`); `row` counts the header as 0.
        case tableHeader(Int), tableDelimiter(Int), tableRow(Int, row: Int)
        /// A line of an HTML block (numbered, so that two blocks next to each other can be told apart).
        case html(Int)
        /// `[label]: destination`.
        case definition
        /// `[^label]: text`; `marker` is everything before the text.
        case footnote(marker: Range<Int>)
    }

    struct Line: Equatable {
        /// The line without its line break.
        var range: Range<Int>
        var kind: Kind
        var prefixes: [Prefix]
        /// Where the line's own text starts, after the prefixes and its indentation.
        var contentStart: Int
        var quoteDepth: Int
        var listDepth: Int
    }

    struct CodeBlock: Equatable {
        enum Flavor: Equatable { case fenced, indented, frontMatter, math }
        var flavor: Flavor
        /// All of its lines, fences included.
        var lines: Range<Int>
        /// The language named after the opening fence, lowercased.
        var language: String
        /// The info string's place in the text (empty when there is none).
        var info: Range<Int>
        var closed: Bool
    }

    struct Table: Equatable {
        var lines: Range<Int>
        var alignments: [Alignment]
        /// The cells of the header (first) and of each row: what is between the pipes, without the spaces around it.
        var rows: [[Range<Int>]]
    }

    struct HTMLTag: Equatable {
        /// Lowercased; `!--` for a comment.
        var name: String
        var closing: Bool
        var selfClosing: Bool
        var attributes: [String: String]
    }

    struct Span: Equatable {
        enum Kind: Hashable { case emphasis, strong, strike, code, link, image, autolink, html, escape, footnote, math }
        var kind: Kind
        /// The whole of it, markers included.
        var range: Range<Int>
        /// The markers before and after what it holds (empty where it has none).
        var open: Range<Int>
        var close: Range<Int>
        /// Where a link or an image leads.
        var url = ""
        var title = ""
        var tag: HTMLTag?

        var content: Range<Int> { open.upperBound..<max(open.upperBound, close.lowerBound) }
    }

    struct Heading: Equatable {
        var line: Int
        var level: Int
        var text: Range<Int>
    }

    var lines: [Line] = []
    /// In the order they start; one that holds another comes first.
    var spans: [Span] = []
    var codeBlocks: [CodeBlock] = []
    var tables: [Table] = []
    var headings: [Heading] = []
    /// Link reference definitions, by normalized label.
    var references: [String: (url: String, title: String)] = [:]

    static func parse(_ string: String) -> MarkdownDocument { parse(Array(string.utf16)) }

    static func parse(_ text: [UInt16]) -> MarkdownDocument {
        var blocks = BlockParser(text)
        blocks.run()
        var doc = blocks.doc
        var inlines = InlineParser(text: text, references: doc.references)
        for run in blocks.runs { inlines.parse(run) }
        doc.spans = inlines.spans
        doc.spans.sort { a, b in
            a.range.lowerBound != b.range.lowerBound ? a.range.lowerBound < b.range.lowerBound : a.range.upperBound > b.range.upperBound
        }
        return doc
    }

    /// The index of the line that holds `offset` (the last line for anything past the end).
    func lineIndex(at offset: Int) -> Int {
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].range.lowerBound <= offset { low = mid } else { high = mid - 1 }
        }
        return max(0, low)
    }

    /// A label as link references are matched by: case and runs of white space do not count.
    static func normalizedLabel(_ label: String) -> String {
        label.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
    }

    /// The text of `range` as it reads: without the markers of the spans in it, without HTML tags and footnote
    /// references, and with each run of white space made one space.
    func plainText(_ range: Range<Int>, in text: [UInt16]) -> String {
        var low = 0, high = spans.count
        while low < high {
            let mid = (low + high) / 2
            if spans[mid].range.lowerBound < range.lowerBound { low = mid + 1 } else { high = mid }
        }
        var hidden: [Range<Int>] = []
        while low < spans.count, spans[low].range.lowerBound < range.upperBound {
            let span = spans[low]
            low += 1
            switch span.kind {
            case .html, .footnote: hidden.append(span.range)
            default: hidden.append(span.open); hidden.append(span.close)
            }
        }
        hidden.sort { $0.lowerBound < $1.lowerBound }
        var kept: [UInt16] = []
        var i = range.lowerBound, next = 0
        let end = min(range.upperBound, text.count)
        while i < end {
            while next < hidden.count, hidden[next].upperBound <= i { next += 1 }
            if next < hidden.count, hidden[next].contains(i) {
                i = hidden[next].upperBound
                continue
            }
            let c = text[i]
            if c == Ch.space || c == Ch.tab || c == Ch.newline || c == Ch.cr {
                if let last = kept.last, last != Ch.space { kept.append(Ch.space) }
            } else {
                kept.append(c)
            }
            i += 1
        }
        if kept.last == Ch.space { kept.removeLast() }
        return String(decoding: kept, as: UTF16.self)
    }

    /// The anchor each heading is linked to by, as GitHub names them: the text in lower case with only letters,
    /// digits, `_`, `-` and spaces kept, spaces made dashes, and `-1`, `-2`… after a name already taken.
    func headingAnchors(in text: [UInt16]) -> [String] {
        var taken: [String: Int] = [:]
        return headings.map { heading in
            let base = Self.anchor(plainText(heading.text, in: text))
            var name = base
            if let count = taken[base] {
                var n = count
                repeat {
                    n += 1
                    name = "\(base)-\(n)"
                } while taken[name] != nil
                taken[base] = n
            }
            taken[name] = 0
            return name
        }
    }

    static func anchor(_ title: String) -> String {
        var name = String.UnicodeScalarView()
        for scalar in title.lowercased().unicodeScalars {
            if scalar == " " {
                name.append("-")
            } else if scalar == "-" || scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                name.append(scalar)
            }
        }
        return String(name)
    }
}

// MARK: - Characters

private enum Ch {
    static let tab: UInt16 = 9, newline: UInt16 = 10, cr: UInt16 = 13, space: UInt16 = 32
    static let bang: UInt16 = 33, quote: UInt16 = 34, hash: UInt16 = 35, dollar: UInt16 = 36, amp: UInt16 = 38, apostrophe: UInt16 = 39
    static let lparen: UInt16 = 40, rparen: UInt16 = 41, star: UInt16 = 42, plus: UInt16 = 43, minus: UInt16 = 45, dot: UInt16 = 46
    static let slash: UInt16 = 47, colon: UInt16 = 58, lt: UInt16 = 60, equals: UInt16 = 61, gt: UInt16 = 62, question: UInt16 = 63
    static let at: UInt16 = 64, lbracket: UInt16 = 91, backslash: UInt16 = 92, rbracket: UInt16 = 93, caret: UInt16 = 94
    static let underscore: UInt16 = 95, backtick: UInt16 = 96, pipe: UInt16 = 124, tilde: UInt16 = 126

    @inline(__always) static func isSpace(_ c: UInt16) -> Bool { c == space || c == tab }
    @inline(__always) static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    @inline(__always) static func isLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    @inline(__always) static func isAlphanumeric(_ c: UInt16) -> Bool { isLetter(c) || isDigit(c) }
    /// What a backslash can take the meaning from.
    @inline(__always) static func isASCIIPunctuation(_ c: UInt16) -> Bool {
        (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
    }
    @inline(__always) static func lower(_ c: UInt16) -> UInt16 { c >= 65 && c <= 90 ? c + 32 : c }
}

/// What a character next to a run of `*` or `_` counts as.
private enum Neighbour { case space, punctuation, cjk, other }

private func isCJK(_ v: UInt32) -> Bool {
    switch v {
    case 0x2E80...0x2FFF, 0x3040...0x312F, 0x3130...0x318F, 0x31A0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
         0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x3FFFF:
        return true
    default:
        return false
    }
}

private func neighbour(_ v: UInt32) -> Neighbour {
    if v < 128 {
        let c = UInt16(v)
        if c == Ch.space || c == Ch.tab || c == Ch.newline || c == Ch.cr || c == 12 { return .space }
        return Ch.isASCIIPunctuation(c) ? .punctuation : .other
    }
    if v == 0xA0 || v == 0x3000 || v == 0x1680 || (v >= 0x2000 && v <= 0x200A) || v == 0x202F || v == 0x205F { return .space }
    if isCJK(v) { return .cjk }
    guard let scalar = Unicode.Scalar(v) else { return .other }
    switch scalar.properties.generalCategory {
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation,
         .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
        return .punctuation
    case .spaceSeparator, .lineSeparator, .paragraphSeparator:
        return .space
    default:
        return .other
    }
}

// MARK: - Blocks

/// A stretch of text read for inline spans together: a paragraph's lines, a heading, a table cell.
private struct InlineRun {
    var segments: [Range<Int>]
    /// An HTML block: only its tags are read.
    var htmlOnly = false
}

private struct BlockParser {
    private struct Open {
        var isQuote: Bool
        /// Columns a line must be indented by to stay inside a list item.
        var contentIndent = 0
    }

    private enum HTMLEnd: Equatable { case blankLine, text([UInt16]) }

    private enum Leaf {
        case none
        case paragraph(first: Int, run: Int)
        case fenced(block: Int, char: UInt16, length: Int, indent: Int)
        case indented(block: Int)
        case verbatim(block: Int)
        case table(Int)
        case html(Int, HTMLEnd)
    }

    let t: [UInt16]
    var doc = MarkdownDocument()
    var runs: [InlineRun] = []
    private var bounds: [Range<Int>] = []
    private var open: [Open] = []
    private var leaf = Leaf.none
    private var leafDepth = 0
    private var htmlBlocks = 0
    /// Blank lines after an indented code block, which belong to it if more of it follows.
    private var codeBlanks: [Int] = []

    init(_ text: [UInt16]) { t = text }

    // MARK: Scanning

    private func isBlank(_ from: Int, _ end: Int) -> Bool {
        var p = from
        while p < end { if !Ch.isSpace(t[p]) { return false }; p += 1 }
        return true
    }

    /// The columns of white space from `pos` (a tab runs to the next multiple of four), and where it ends.
    private func indent(_ pos: Int, _ col: Int, _ end: Int) -> (columns: Int, pos: Int) {
        var p = pos, c = col
        while p < end {
            if t[p] == Ch.space { c += 1 } else if t[p] == Ch.tab { c += 4 - c % 4 } else { break }
            p += 1
        }
        return (c - col, p)
    }

    /// Steps over `columns` of white space (a tab that crosses the mark is taken whole).
    private func advance(_ pos: Int, _ col: Int, columns: Int, _ end: Int) -> (pos: Int, col: Int) {
        var p = pos, c = col
        while p < end, c - col < columns {
            if t[p] == Ch.space { c += 1 } else if t[p] == Ch.tab { c += 4 - c % 4 } else { break }
            p += 1
        }
        return (p, c)
    }

    private func run(of c: UInt16, at pos: Int, _ end: Int) -> Int {
        var p = pos
        while p < end, t[p] == c { p += 1 }
        return p - pos
    }

    private func trimmedEnd(_ from: Int, _ end: Int) -> Int {
        var e = end
        while e > from, Ch.isSpace(t[e - 1]) { e -= 1 }
        return e
    }

    private func isThematicBreak(_ p: Int, _ end: Int) -> Bool {
        guard p < end else { return false }
        let c = t[p]
        guard c == Ch.star || c == Ch.minus || c == Ch.underscore else { return false }
        var count = 0, q = p
        while q < end {
            if t[q] == c { count += 1 } else if !Ch.isSpace(t[q]) { return false }
            q += 1
        }
        return count >= 3
    }

    private func setextLevel(_ p: Int, _ end: Int) -> Int? {
        guard p < end, t[p] == Ch.equals || t[p] == Ch.minus else { return nil }
        let n = run(of: t[p], at: p, end)
        return isBlank(p + n, end) ? (t[p] == Ch.equals ? 1 : 2) : nil
    }

    private func listMarker(_ p: Int, _ end: Int) -> (end: Int, ordered: Bool, number: Int)? {
        guard p < end else { return nil }
        let c = t[p]
        if c == Ch.minus || c == Ch.plus || c == Ch.star {
            return p + 1 == end || Ch.isSpace(t[p + 1]) ? (p + 1, false, 0) : nil
        }
        var q = p, number = 0
        while q < end, q - p < 9, Ch.isDigit(t[q]) { number = number * 10 + Int(t[q] - 48); q += 1 }
        guard q > p, q < end, t[q] == Ch.dot || t[q] == Ch.rparen else { return nil }
        q += 1
        return q == end || Ch.isSpace(t[q]) ? (q, true, number) : nil
    }

    private func fenceOpen(_ p: Int, _ end: Int) -> (char: UInt16, length: Int, info: Range<Int>)? {
        guard p < end, t[p] == Ch.backtick || t[p] == Ch.tilde else { return nil }
        let c = t[p]
        let n = run(of: c, at: p, end)
        guard n >= 3 else { return nil }
        var a = p + n
        while a < end, Ch.isSpace(t[a]) { a += 1 }
        let b = trimmedEnd(a, end)
        if c == Ch.backtick, a < b, t[a..<b].contains(Ch.backtick) { return nil }
        return (c, n, a..<b)
    }

    private func atxHeading(_ p: Int, _ end: Int) -> (level: Int, content: Range<Int>)? {
        let n = run(of: Ch.hash, at: p, end)
        guard n >= 1, n <= 6, p + n == end || Ch.isSpace(t[p + n]) else { return nil }
        var a = p + n
        while a < end, Ch.isSpace(t[a]) { a += 1 }
        var b = trimmedEnd(a, end)
        // A closing run of #s, when a space stands before it (or it is all there is).
        var c = b
        while c > a, t[c - 1] == Ch.hash { c -= 1 }
        if c < b, c == a || Ch.isSpace(t[c - 1]) { b = trimmedEnd(a, c) }
        return (n, a..<b)
    }

    /// The cells of a table row: what is between its pipes, trimmed. A pipe after a backslash is not one.
    private func cells(_ from: Int, _ end: Int) -> [Range<Int>] {
        var a = from
        while a < end, Ch.isSpace(t[a]) { a += 1 }
        let b = trimmedEnd(a, end)
        guard a < b else { return [] }
        if t[a] == Ch.pipe { a += 1 }
        var out: [Range<Int>] = []
        var start = a, p = a
        func add(_ s: Int, _ e: Int) {
            var s = s
            while s < e, Ch.isSpace(t[s]) { s += 1 }
            out.append(s..<trimmedEnd(s, e))
        }
        while p < b {
            if t[p] == Ch.backslash, p + 1 < b { p += 2; continue }
            if t[p] == Ch.pipe { add(start, p); start = p + 1 }
            p += 1
        }
        if start < b { add(start, b) }
        return out
    }

    private func hasPipe(_ from: Int, _ end: Int) -> Bool {
        var p = from
        while p < end {
            if t[p] == Ch.backslash { p += 2; continue }
            if t[p] == Ch.pipe { return true }
            p += 1
        }
        return false
    }

    private func delimiterRow(_ from: Int, _ end: Int) -> [MarkdownDocument.Alignment]? {
        let all = cells(from, end)
        guard !all.isEmpty else { return nil }
        var out: [MarkdownDocument.Alignment] = []
        for cell in all {
            var a = cell.lowerBound, b = cell.upperBound
            let left = a < b && t[a] == Ch.colon
            if left { a += 1 }
            let right = a < b && t[b - 1] == Ch.colon
            if right { b -= 1 }
            guard a < b, run(of: Ch.minus, at: a, b) == b - a else { return nil }
            out.append(left && right ? .center : right ? .right : left ? .left : .none)
        }
        return out
    }

    private func matches(_ word: String, at p: Int, _ end: Int) -> Bool {
        var q = p
        for u in word.utf16 {
            guard q < end, Ch.lower(t[q]) == u else { return false }
            q += 1
        }
        return true
    }

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd",
        "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset",
        "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu",
        "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody",
        "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
    ]

    /// Whether an HTML block starts at `p`, and what ends it.
    private func htmlBlockStart(_ p: Int, _ end: Int, inParagraph: Bool) -> HTMLEnd? {
        guard p + 1 < end, t[p] == Ch.lt else { return nil }
        for (start, close) in [("<pre", "</pre>"), ("<script", "</script>"), ("<style", "</style>"), ("<textarea", "</textarea>")]
        where matches(start, at: p, end) {
            let after = p + start.utf16.count
            if after == end || Ch.isSpace(t[after]) || t[after] == Ch.gt { return .text(Array(close.utf16)) }
        }
        if matches("<!--", at: p, end) { return .text(Array("-->".utf16)) }
        if matches("<?", at: p, end) { return .text(Array("?>".utf16)) }
        if matches("<![cdata[", at: p, end) { return .text(Array("]]>".utf16)) }
        if t[p + 1] == Ch.bang, p + 2 < end, Ch.isLetter(t[p + 2]) { return .text([Ch.gt]) }
        var q = p + 1
        if q < end, t[q] == Ch.slash { q += 1 }
        let nameStart = q
        while q < end, Ch.isAlphanumeric(t[q]) { q += 1 }
        if q > nameStart {
            let name = String(utf16CodeUnits: Array(t[nameStart..<q]), count: q - nameStart).lowercased()
            if Self.blockTags.contains(name),
               q == end || Ch.isSpace(t[q]) || t[q] == Ch.gt || (t[q] == Ch.slash && q + 1 < end && t[q + 1] == Ch.gt) {
                return .blankLine
            }
        }
        // Any one tag with the line to itself; not in the middle of a paragraph.
        if !inParagraph, let tag = InlineParser.htmlTag(t, at: p, end: end), tag.name != "!--", isBlank(tag.end, end) { return .blankLine }
        return nil
    }

    private func contains(_ needle: [UInt16], _ from: Int, _ end: Int) -> Bool {
        guard !needle.isEmpty, end - from >= needle.count else { return false }
        var p = from
        while p + needle.count <= end {
            var k = 0
            while k < needle.count, Ch.lower(t[p + k]) == needle[k] { k += 1 }
            if k == needle.count { return true }
            p += 1
        }
        return false
    }

    /// Whether a block starts at `pos`: a quote, a fence, a heading, a rule, a list item, HTML. Right under a
    /// paragraph (`inParagraph`) fewer things do: not an empty list item, nor a numbered one that does not start at 1.
    private func startsBlock(_ pos: Int, _ col: Int, _ end: Int, inParagraph: Bool) -> Bool {
        let (columns, p) = indent(pos, col, end)
        guard columns < 4, p < end else { return false }
        if t[p] == Ch.gt || fenceOpen(p, end) != nil || atxHeading(p, end) != nil || isThematicBreak(p, end) { return true }
        if let marker = listMarker(p, end) {
            if !inParagraph { return true }
            if !isBlank(marker.end, end), !marker.ordered || marker.number == 1 { return true }
        }
        return htmlBlockStart(p, end, inParagraph: inParagraph) != nil
    }

    // MARK: Lines

    mutating func run() {
        var start = 0
        var p = 0
        let n = t.count
        while p < n {
            if t[p] == Ch.newline {
                bounds.append(start..<(p > start && t[p - 1] == Ch.cr ? p - 1 : p))
                start = p + 1
            }
            p += 1
        }
        bounds.append(start..<n)
        doc.lines.reserveCapacity(bounds.count)

        var index = 0
        if let close = frontMatterEnd() {
            let block = doc.codeBlocks.count
            doc.codeBlocks.append(.init(flavor: .frontMatter, lines: 0..<(close + 1), language: "yaml", info: 0..<0, closed: true))
            for i in 0...close {
                let kind: MarkdownDocument.Kind = i == 0 ? .fenceOpen(block) : i == close ? .fenceClose(block) : .code(block)
                add(i, kind, [], bounds[i].lowerBound, 0, 0)
            }
            index = close + 1
        }
        while index < bounds.count {
            parseLine(index)
            index += 1
        }
        closeLeaf()
    }

    /// The line that closes front matter, when the text starts with it.
    private func frontMatterEnd() -> Int? {
        guard bounds.count > 2 else { return nil }
        func isMark(_ i: Int, _ c: UInt16) -> Bool {
            let r = bounds[i]
            return run(of: c, at: r.lowerBound, r.upperBound) == 3 && isBlank(r.lowerBound + 3, r.upperBound)
        }
        guard isMark(0, Ch.minus) else { return nil }
        for i in 1..<min(bounds.count, 400) where isMark(i, Ch.minus) || isMark(i, Ch.dot) { return i }
        return nil
    }

    private mutating func add(_ index: Int, _ kind: MarkdownDocument.Kind, _ prefixes: [MarkdownDocument.Prefix], _ contentStart: Int,
                              _ quoteDepth: Int, _ listDepth: Int) {
        doc.lines.append(.init(range: bounds[index], kind: kind, prefixes: prefixes, contentStart: contentStart,
                               quoteDepth: quoteDepth, listDepth: listDepth))
    }

    private mutating func closeLeaf() {
        switch leaf {
        case .fenced(let block, _, _, _), .verbatim(let block):
            doc.codeBlocks[block].lines = doc.codeBlocks[block].lines.lowerBound..<doc.lines.count
        case .indented(let block):
            // Blank lines after the last line of code are not part of it.
            doc.codeBlocks[block].lines = doc.codeBlocks[block].lines.lowerBound..<(doc.lines.count - codeBlanks.count)
            codeBlanks = []
        case .table(let table):
            doc.tables[table].lines = doc.tables[table].lines.lowerBound..<doc.lines.count
        case .none, .paragraph, .html:
            break
        }
        leaf = .none
    }

    private var inParagraph: Bool {
        if case .paragraph = leaf, leafDepth == open.count { return true }
        return false
    }

    private mutating func parseLine(_ index: Int) {
        let a = bounds[index].lowerBound, b = bounds[index].upperBound
        var pos = a, col = 0
        var prefixes: [MarkdownDocument.Prefix] = []
        var matched = 0
        var quoteDepth = 0, listDepth = 0

        // The containers still open: a quote goes on with its mark, a list item with its indentation.
        for container in open {
            if container.isQuote {
                let (columns, p) = indent(pos, col, b)
                guard columns <= 3, p < b, t[p] == Ch.gt else { break }
                var q = p + 1, c = col + columns + 1
                if q < b, t[q] == Ch.space { q += 1; c += 1 } else if q < b, t[q] == Ch.tab { q += 1; c += 4 - c % 4 }
                prefixes.append(.quote(pos..<q))
                pos = q; col = c
                quoteDepth += 1
            } else {
                if !isBlank(pos, b) {
                    guard indent(pos, col, b).columns >= container.contentIndent else { break }
                    let next = advance(pos, col, columns: container.contentIndent, b)
                    if next.pos > pos { prefixes.append(.indent(pos..<next.pos)) }
                    pos = next.pos; col = next.col
                }
                listDepth += 1
            }
            matched += 1
        }

        var lazy = false
        if matched < open.count {
            // A paragraph goes on in a line that leaves its quote mark or indentation out, unless the line starts
            // something else. (The containers the line did not keep are closed either way, so a list item may start.)
            if case .paragraph = leaf, !isBlank(pos, b), !startsBlock(pos, col, b, inParagraph: false) {
                lazy = true
                quoteDepth = open.filter(\.isQuote).count
                listDepth = open.count - quoteDepth
            } else {
                closeLeaf()
                open.removeLast(open.count - matched)
            }
        }

        // Inside a code block nothing is read as Markdown.
        if !lazy {
            switch leaf {
            case .fenced(let block, let char, let length, let fenceIndent):
                let (columns, p) = indent(pos, col, b)
                if columns <= 3, p < b, t[p] == char {
                    let n = run(of: char, at: p, b)
                    if n >= length, isBlank(p + n, b) {
                        add(index, .fenceClose(block), prefixes, p, quoteDepth, listDepth)
                        doc.codeBlocks[block].closed = true
                        closeLeaf()
                        return
                    }
                }
                add(index, .code(block), prefixes, advance(pos, col, columns: fenceIndent, b).pos, quoteDepth, listDepth)
                return
            case .verbatim(let block):
                let (_, p) = indent(pos, col, b)
                if run(of: Ch.dollar, at: p, b) == 2, isBlank(p + 2, b) {
                    add(index, .fenceClose(block), prefixes, p, quoteDepth, listDepth)
                    doc.codeBlocks[block].closed = true
                    closeLeaf()
                } else {
                    add(index, .code(block), prefixes, pos, quoteDepth, listDepth)
                }
                return
            case .html(let block, let end):
                if end == .blankLine, isBlank(pos, b) {
                    closeLeaf()
                } else {
                    add(index, .html(block), prefixes, indent(pos, col, b).pos, quoteDepth, listDepth)
                    runs[runs.count - 1].segments.append(pos..<b)
                    if case .text(let needle) = end, contains(needle, pos, b) { closeLeaf() }
                    return
                }
            default:
                break
            }
        }

        // New containers.
        var started = false
        while !lazy {
            let (columns, p) = indent(pos, col, b)
            guard columns < 4, p < b else { break }
            if t[p] == Ch.gt {
                closeLeaf()
                var q = p + 1, c = col + columns + 1
                if q < b, t[q] == Ch.space { q += 1; c += 1 } else if q < b, t[q] == Ch.tab { q += 1; c += 4 - c % 4 }
                prefixes.append(.quote(pos..<q))
                open.append(Open(isQuote: true))
                pos = q; col = c
                quoteDepth += 1
                started = true
                continue
            }
            guard let marker = listMarker(p, b), !isThematicBreak(p, b) else { break }
            let empty = isBlank(marker.end, b)
            if inParagraph, !started, empty || (marker.ordered && marker.number != 1) { break }
            // A line of dashes under a paragraph underlines it; it is not an empty item.
            if inParagraph, !started, setextLevel(p, b) != nil { break }
            let markerColumn = col + columns
            let afterColumn = markerColumn + (marker.end - p)
            let spaces = indent(marker.end, afterColumn, b)
            var content = (pos: marker.end, col: afterColumn)
            if empty {
                content = (b, afterColumn + 1)
            } else if spaces.columns >= 5 {
                content = advance(marker.end, afterColumn, columns: 1, b)
            } else {
                content = (spaces.pos, afterColumn + spaces.columns)
            }
            var task: MarkdownDocument.Task?
            let c = content.pos
            if c + 2 < b, t[c] == Ch.lbracket, t[c + 2] == Ch.rbracket, t[c + 1] == Ch.space || Ch.lower(t[c + 1]) == 120,
               c + 3 == b || Ch.isSpace(t[c + 3]) {
                task = .init(box: c..<(c + 3), checked: t[c + 1] != Ch.space)
                content.pos = min(b, c + 4)
            }
            closeLeaf()
            prefixes.append(.item(range: pos..<content.pos, marker: p..<marker.end, ordered: marker.ordered, number: marker.number, task: task))
            open.append(Open(isQuote: false, contentIndent: max(1, (empty ? afterColumn + 1 : content.col) - col)))
            pos = content.pos; col = content.col
            listDepth += 1
            started = true
        }

        let (columns, p) = indent(pos, col, b)
        if p >= b {
            if case .indented = leaf, leafDepth == open.count {
                codeBlanks.append(index)
            } else {
                closeLeaf()
            }
            add(index, .blank, prefixes, b, quoteDepth, listDepth)
            return
        }
        if lazy {
            continueParagraph(index, prefixes, p, b, quoteDepth, listDepth)
            return
        }
        if case .indented(let block) = leaf, leafDepth == open.count, !started {
            if columns >= 4 {
                // The blank lines since the last line of code were inside the block after all.
                for blank in codeBlanks { doc.lines[blank].kind = .code(block) }
                codeBlanks = []
                add(index, .code(block), prefixes, advance(pos, col, columns: 4, b).pos, quoteDepth, listDepth)
                return
            }
            closeLeaf()
        }
        if inParagraph, !started, columns < 4, case .paragraph(let first, let run) = leaf {
            if let level = setextLevel(p, b) {
                for i in first..<index {
                    doc.lines[i].kind = .heading(level: level, marker: doc.lines[i].contentStart..<doc.lines[i].contentStart,
                                                 closing: doc.lines[i].range.upperBound..<doc.lines[i].range.upperBound)
                }
                if let whole = runs[run].segments.first, let last = runs[run].segments.last {
                    doc.headings.append(.init(line: first, level: level, text: whole.lowerBound..<last.upperBound))
                }
                add(index, .setextUnderline(level: level), prefixes, p, quoteDepth, listDepth)
                leaf = .none
                return
            }
            if let alignments = delimiterRow(p, b), index > 0 {
                let header = doc.lines[index - 1]
                let headerCells = cells(header.contentStart, header.range.upperBound)
                if headerCells.count == alignments.count, hasPipe(p, b) || hasPipe(header.contentStart, header.range.upperBound) {
                    // The line above was the header; any lines before it stay a paragraph.
                    runs[run].segments.removeLast()
                    let table = doc.tables.count
                    doc.tables.append(.init(lines: (index - 1)..<(index + 1), alignments: alignments, rows: [headerCells]))
                    doc.lines[index - 1].kind = .tableHeader(table)
                    for cell in headerCells where !cell.isEmpty { runs.append(InlineRun(segments: [cell])) }
                    add(index, .tableDelimiter(table), prefixes, p, quoteDepth, listDepth)
                    leaf = .table(table)
                    leafDepth = open.count
                    return
                }
            }
        }
        if case .table(let table) = leaf, leafDepth == open.count, !started {
            if !startsBlock(pos, col, b, inParagraph: true) {
                let row = cells(p, b)
                doc.tables[table].rows.append(row)
                for cell in row where !cell.isEmpty { runs.append(InlineRun(segments: [cell])) }
                add(index, .tableRow(table, row: doc.tables[table].rows.count - 1), prefixes, p, quoteDepth, listDepth)
                return
            }
            closeLeaf()
        }
        if columns >= 4 {
            if inParagraph, !started {
                continueParagraph(index, prefixes, p, b, quoteDepth, listDepth)
            } else {
                closeLeaf()
                let block = doc.codeBlocks.count
                doc.codeBlocks.append(.init(flavor: .indented, lines: index..<(index + 1), language: "", info: p..<p, closed: true))
                leaf = .indented(block: block)
                leafDepth = open.count
                add(index, .code(block), prefixes, advance(pos, col, columns: 4, b).pos, quoteDepth, listDepth)
            }
            return
        }
        if let fence = fenceOpen(p, b) {
            closeLeaf()
            let block = doc.codeBlocks.count
            var word = fence.info.lowerBound
            while word < fence.info.upperBound, !Ch.isSpace(t[word]), t[word] != 123, t[word] != 44 { word += 1 }
            let language = String(utf16CodeUnits: Array(t[fence.info.lowerBound..<word]), count: word - fence.info.lowerBound).lowercased()
            doc.codeBlocks.append(.init(flavor: .fenced, lines: index..<(index + 1), language: language, info: fence.info, closed: false))
            leaf = .fenced(block: block, char: fence.char, length: fence.length, indent: columns)
            leafDepth = open.count
            add(index, .fenceOpen(block), prefixes, p, quoteDepth, listDepth)
            return
        }
        if let heading = atxHeading(p, b) {
            closeLeaf()
            add(index, .heading(level: heading.level, marker: pos..<heading.content.lowerBound, closing: heading.content.upperBound..<b),
                prefixes, heading.content.lowerBound, quoteDepth, listDepth)
            if !heading.content.isEmpty { runs.append(InlineRun(segments: [heading.content])) }
            doc.headings.append(.init(line: index, level: heading.level, text: heading.content))
            return
        }
        if isThematicBreak(p, b) {
            closeLeaf()
            add(index, .thematicBreak, prefixes, p, quoteDepth, listDepth)
            return
        }
        if run(of: Ch.dollar, at: p, b) == 2, isBlank(p + 2, b), mathEnd(after: index) != nil {
            closeLeaf()
            let block = doc.codeBlocks.count
            doc.codeBlocks.append(.init(flavor: .math, lines: index..<(index + 1), language: "latex", info: p..<p, closed: false))
            leaf = .verbatim(block: block)
            leafDepth = open.count
            add(index, .fenceOpen(block), prefixes, p, quoteDepth, listDepth)
            return
        }
        if let end = htmlBlockStart(p, b, inParagraph: inParagraph && !started) {
            closeLeaf()
            htmlBlocks += 1
            add(index, .html(htmlBlocks), prefixes, p, quoteDepth, listDepth)
            runs.append(InlineRun(segments: [pos..<b], htmlOnly: true))
            if case .text(let needle) = end, contains(needle, p, b) {
                // Opened and closed on this line.
            } else {
                leaf = .html(htmlBlocks, end)
                leafDepth = open.count
            }
            return
        }
        if !(inParagraph && !started), t[p] == Ch.lbracket {
            if let marker = footnoteDefinition(p, b) {
                closeLeaf()
                add(index, .footnote(marker: p..<marker), prefixes, marker, quoteDepth, listDepth)
                if marker < b { runs.append(InlineRun(segments: [marker..<b])) }
                return
            }
            if let definition = InlineParser.referenceDefinition(t, at: p, end: b) {
                closeLeaf()
                let key = MarkdownDocument.normalizedLabel(definition.label)
                if doc.references[key] == nil { doc.references[key] = (definition.url, definition.title) }
                add(index, .definition, prefixes, p, quoteDepth, listDepth)
                return
            }
        }
        if inParagraph, !started {
            continueParagraph(index, prefixes, p, b, quoteDepth, listDepth)
        } else {
            closeLeaf()
            runs.append(InlineRun(segments: [p..<b]))
            leaf = .paragraph(first: index, run: runs.count - 1)
            leafDepth = open.count
            add(index, .paragraph, prefixes, p, quoteDepth, listDepth)
        }
    }

    private mutating func continueParagraph(_ index: Int, _ prefixes: [MarkdownDocument.Prefix], _ p: Int, _ b: Int, _ quoteDepth: Int, _ listDepth: Int) {
        if case .paragraph(_, let run) = leaf { runs[run].segments.append(p..<b) }
        add(index, .paragraph, prefixes, p, quoteDepth, listDepth)
    }

    /// The line that closes a block of mathematics opened on line `index`, looked for a little way ahead so that a
    /// stray `$$` does not swallow the rest of the text.
    private func mathEnd(after index: Int) -> Int? {
        var i = index + 1
        while i < bounds.count, i - index < 200 {
            let r = bounds[i]
            let (_, p) = indent(r.lowerBound, 0, r.upperBound)
            if run(of: Ch.dollar, at: p, r.upperBound) == 2, isBlank(p + 2, r.upperBound) { return i }
            i += 1
        }
        return nil
    }

    /// `[^label]:` at `p`: where its text starts.
    private func footnoteDefinition(_ p: Int, _ end: Int) -> Int? {
        guard p + 4 < end, t[p] == Ch.lbracket, t[p + 1] == Ch.caret else { return nil }
        var q = p + 2
        while q < end, t[q] != Ch.rbracket, !Ch.isSpace(t[q]) { q += 1 }
        guard q > p + 2, q + 1 < end, t[q] == Ch.rbracket, t[q + 1] == Ch.colon else { return nil }
        q += 2
        while q < end, Ch.isSpace(t[q]) { q += 1 }
        return q
    }
}

// MARK: - Inline spans

private struct InlineParser {
    private struct Delimiter {
        var char: UInt16
        /// Where the run starts now (it shrinks from the right as an opener, from the left as a closer).
        var index: Int
        var count: Int
        var original: Int
        var canOpen: Bool
        var canClose: Bool
        var active = true
    }

    private struct Bracket {
        var index: Int
        var image: Bool
        var active = true
        /// How many delimiters were on the stack when it was pushed.
        var delimiters: Int
    }

    let text: [UInt16]
    let references: [String: (url: String, title: String)]
    var spans: [MarkdownDocument.Span] = []

    /// The run being read, its line breaks as "\n", and where each of its characters is in the text.
    private var s: [UInt16] = []
    private var map: [Int] = []
    private var delimiters: [Delimiter] = []
    private var brackets: [Bracket] = []
    /// Lengths of backtick runs known to have no closing run ahead.
    private var noCloser: Set<Int> = []

    init(text: [UInt16], references: [String: (url: String, title: String)]) {
        self.text = text
        self.references = references
    }

    private func source(_ range: Range<Int>) -> Range<Int> {
        guard !range.isEmpty else {
            let at = range.lowerBound < map.count ? map[range.lowerBound] : (map.last.map { $0 + 1 } ?? 0)
            return at..<at
        }
        return map[range.lowerBound]..<(map[range.upperBound - 1] + 1)
    }

    private func string(_ range: Range<Int>) -> String {
        String(utf16CodeUnits: Array(s[range]), count: range.count)
    }

    private mutating func span(_ kind: MarkdownDocument.Span.Kind, _ range: Range<Int>, open: Range<Int>, close: Range<Int>,
                               url: String = "", title: String = "", tag: MarkdownDocument.HTMLTag? = nil) {
        spans.append(.init(kind: kind, range: source(range), open: source(open), close: source(close), url: url, title: title, tag: tag))
    }

    mutating func parse(_ run: InlineRun) {
        s.removeAll(keepingCapacity: true)
        map.removeAll(keepingCapacity: true)
        for (i, segment) in run.segments.enumerated() {
            if i > 0 {
                s.append(Ch.newline)
                map.append(run.segments[i - 1].upperBound)
            }
            s.append(contentsOf: text[segment])
            map.append(contentsOf: segment)
        }
        delimiters.removeAll(keepingCapacity: true)
        brackets.removeAll(keepingCapacity: true)
        noCloser.removeAll(keepingCapacity: true)
        let n = s.count
        var i = 0
        while i < n {
            let c = s[i]
            if run.htmlOnly {
                if c == Ch.lt, let tag = Self.htmlTag(s, at: i, end: n) {
                    span(.html, i..<tag.end, open: i..<i, close: tag.end..<tag.end, tag: tag.tag)
                    i = tag.end
                } else {
                    i += 1
                }
                continue
            }
            switch c {
            case Ch.backslash:
                if i + 1 < n, Ch.isASCIIPunctuation(s[i + 1]) {
                    span(.escape, i..<(i + 2), open: i..<(i + 1), close: (i + 2)..<(i + 2))
                    i += 2
                } else {
                    i += 1
                }
            case Ch.backtick:
                i = codeSpan(at: i, n)
            case Ch.lt:
                i = angle(at: i, n)
            case Ch.bang:
                if i + 1 < n, s[i + 1] == Ch.lbracket {
                    brackets.append(Bracket(index: i, image: true, delimiters: delimiters.count))
                    i += 2
                } else {
                    i += 1
                }
            case Ch.lbracket:
                if let end = footnoteReference(at: i, n) {
                    span(.footnote, i..<end, open: i..<i, close: end..<end)
                    i = end
                } else {
                    brackets.append(Bracket(index: i, image: false, delimiters: delimiters.count))
                    i += 1
                }
            case Ch.rbracket:
                i = closeBracket(at: i, n)
            case Ch.star, Ch.underscore, Ch.tilde:
                i = delimiterRun(at: i, n)
            case Ch.dollar:
                i = math(at: i, n)
            case 104, 119, 72, 87: // h, w
                i = bareLink(at: i, n)
            default:
                i += 1
            }
        }
        processEmphasis(from: 0)
    }

    // MARK: Code, mathematics

    private mutating func codeSpan(at i: Int, _ n: Int) -> Int {
        var length = 0
        while i + length < n, s[i + length] == Ch.backtick { length += 1 }
        guard !noCloser.contains(length) else { return i + length }
        var p = i + length
        while p < n {
            if s[p] == Ch.backtick {
                var k = 0
                while p + k < n, s[p + k] == Ch.backtick { k += 1 }
                if k == length {
                    span(.code, i..<(p + k), open: i..<(i + length), close: p..<(p + k))
                    return p + k
                }
                p += k
            } else {
                p += 1
            }
        }
        noCloser.insert(length)
        return i + length
    }

    /// `$x$` or `$$x$$`: not when a space follows the opening or comes before the closing, nor when a digit follows
    /// (a price).
    private mutating func math(at i: Int, _ n: Int) -> Int {
        var length = 0
        while i + length < n, s[i + length] == Ch.dollar { length += 1 }
        guard length <= 2, i + length < n, !Ch.isSpace(s[i + length]), s[i + length] != Ch.newline else { return i + length }
        var p = i + length
        while p < n, s[p] != Ch.newline {
            if s[p] == Ch.backslash { p += 2; continue }
            if s[p] == Ch.dollar {
                var k = 0
                while p + k < n, s[p + k] == Ch.dollar { k += 1 }
                if k == length, !Ch.isSpace(s[p - 1]), p > i + length, p + k == n || !Ch.isDigit(s[p + k]) {
                    span(.math, i..<(p + k), open: i..<(i + length), close: p..<(p + k))
                    return p + k
                }
                return i + length
            }
            p += 1
        }
        return i + length
    }

    // MARK: Angle brackets: links and tags

    private mutating func angle(at i: Int, _ n: Int) -> Int {
        // <scheme:…> and <name@host>
        var p = i + 1
        while p < n, s[p] != Ch.gt, s[p] != Ch.lt, s[p] != Ch.space, s[p] != Ch.newline, s[p] != Ch.tab { p += 1 }
        if p < n, s[p] == Ch.gt, p > i + 1 {
            let inner = (i + 1)..<p
            var q = i + 1
            while q < p, Ch.isAlphanumeric(s[q]) || s[q] == Ch.plus || s[q] == Ch.dot || s[q] == Ch.minus { q += 1 }
            if q < p, s[q] == Ch.colon, q - (i + 1) >= 2, q - (i + 1) <= 32, Ch.isLetter(s[i + 1]) {
                span(.autolink, i..<(p + 1), open: i..<(i + 1), close: p..<(p + 1), url: string(inner))
                return p + 1
            }
            if let at = s[inner].firstIndex(of: Ch.at), at > i + 1, at + 1 < p, s[(at + 1)..<p].contains(Ch.dot),
               !s[inner].contains(Ch.backslash) {
                span(.autolink, i..<(p + 1), open: i..<(i + 1), close: p..<(p + 1), url: "mailto:" + string(inner))
                return p + 1
            }
        }
        if let tag = Self.htmlTag(s, at: i, end: n) {
            span(.html, i..<tag.end, open: i..<i, close: tag.end..<tag.end, tag: tag.tag)
            return tag.end
        }
        return i + 1
    }

    /// A tag or a comment at `i` (which holds `<`).
    static func htmlTag(_ s: [UInt16], at i: Int, end n: Int) -> (end: Int, tag: MarkdownDocument.HTMLTag, name: String)? {
        guard i + 1 < n, s[i] == Ch.lt else { return nil }
        var p = i + 1
        if p + 2 < n, s[p] == Ch.bang, s[p + 1] == Ch.minus, s[p + 2] == Ch.minus {
            p += 3
            while p + 2 < n {
                if s[p] == Ch.minus, s[p + 1] == Ch.minus, s[p + 2] == Ch.gt {
                    return (p + 3, .init(name: "!--", closing: false, selfClosing: true, attributes: [:]), "!--")
                }
                p += 1
            }
            return nil
        }
        let closing = s[p] == Ch.slash
        if closing { p += 1 }
        let nameStart = p
        guard p < n, Ch.isLetter(s[p]) else { return nil }
        while p < n, Ch.isAlphanumeric(s[p]) || s[p] == Ch.minus { p += 1 }
        let name = String(utf16CodeUnits: Array(s[nameStart..<p]), count: p - nameStart).lowercased()
        var attributes: [String: String] = [:]
        func skipSpace() { while p < n, Ch.isSpace(s[p]) || s[p] == Ch.newline { p += 1 } }
        while true {
            let before = p
            skipSpace()
            guard p < n else { return nil }
            if s[p] == Ch.gt { return (p + 1, .init(name: name, closing: closing, selfClosing: false, attributes: attributes), name) }
            if s[p] == Ch.slash, p + 1 < n, s[p + 1] == Ch.gt {
                return (p + 2, .init(name: name, closing: closing, selfClosing: true, attributes: attributes), name)
            }
            // An attribute needs white space before it, and a closing tag has none.
            guard !closing, p > before, Ch.isLetter(s[p]) || s[p] == Ch.underscore || s[p] == Ch.colon else { return nil }
            let keyStart = p
            while p < n, Ch.isAlphanumeric(s[p]) || s[p] == Ch.underscore || s[p] == Ch.colon || s[p] == Ch.dot || s[p] == Ch.minus { p += 1 }
            let key = String(utf16CodeUnits: Array(s[keyStart..<p]), count: p - keyStart).lowercased()
            var value = ""
            let afterKey = p
            skipSpace()
            if p < n, s[p] == Ch.equals {
                p += 1
                skipSpace()
                guard p < n else { return nil }
                if s[p] == Ch.quote || s[p] == Ch.apostrophe {
                    let q = s[p]
                    let valueStart = p + 1
                    p += 1
                    while p < n, s[p] != q { p += 1 }
                    guard p < n else { return nil }
                    value = String(utf16CodeUnits: Array(s[valueStart..<p]), count: p - valueStart)
                    p += 1
                } else {
                    let valueStart = p
                    while p < n, !Ch.isSpace(s[p]), s[p] != Ch.newline, s[p] != Ch.gt, s[p] != Ch.quote, s[p] != Ch.apostrophe,
                          s[p] != Ch.equals, s[p] != Ch.lt, s[p] != Ch.backtick { p += 1 }
                    guard p > valueStart else { return nil }
                    value = String(utf16CodeUnits: Array(s[valueStart..<p]), count: p - valueStart)
                }
            } else {
                p = afterKey
            }
            attributes[key] = value
        }
    }

    /// A web address written out in the text: `https://…`, `http://…` or `www.…` at the start of a word.
    private mutating func bareLink(at i: Int, _ n: Int) -> Int {
        if i > 0 {
            let before = s[i - 1]
            guard Ch.isSpace(before) || before == Ch.newline || before == Ch.star || before == Ch.underscore || before == Ch.tilde
                    || before == Ch.lparen || before > 127 else { return i + 1 }
        }
        func has(_ word: String) -> Bool {
            var q = i
            for u in word.utf16 {
                guard q < n, Ch.lower(s[q]) == u else { return false }
                q += 1
            }
            return true
        }
        let www = has("www.")
        guard www || has("https://") || has("http://") else { return i + 1 }
        var p = i
        while p < n {
            let c = s[p]
            if c == Ch.space || c == Ch.tab || c == Ch.newline || c == Ch.lt { break }
            // Full-width punctuation ends an address: it is the sentence's, not the address's.
            if (c >= 0x3000 && c <= 0x303F) || (c >= 0xFF00 && c <= 0xFFEF) { break }
            p += 1
        }
        // Punctuation at the end belongs to the sentence; so does a closing parenthesis that nothing in the address opens.
        while p > i {
            let c = s[p - 1]
            if c == Ch.question || c == Ch.bang || c == Ch.dot || c == 44 || c == Ch.colon || c == Ch.star || c == Ch.underscore
                || c == Ch.tilde || c == Ch.apostrophe || c == Ch.quote || c == 59 {
                p -= 1
            } else if c == Ch.rparen {
                var opens = 0, closes = 0
                for u in s[i..<p] { if u == Ch.lparen { opens += 1 } else if u == Ch.rparen { closes += 1 } }
                if closes > opens { p -= 1 } else { break }
            } else {
                break
            }
        }
        let prefix = www ? 4 : (has("https://") ? 8 : 7)
        guard p > i + prefix, s[(i + prefix)..<p].contains(Ch.dot) || !www else { return i + 1 }
        let link = string(i..<p)
        span(.autolink, i..<p, open: i..<i, close: p..<p, url: www ? "http://" + link : link)
        return p
    }

    // MARK: Brackets: links, images, footnotes

    private func footnoteReference(at i: Int, _ n: Int) -> Int? {
        guard i + 3 < n, s[i + 1] == Ch.caret else { return nil }
        var p = i + 2
        while p < n, s[p] != Ch.rbracket, !Ch.isSpace(s[p]), s[p] != Ch.newline, s[p] != Ch.lbracket { p += 1 }
        guard p > i + 2, p < n, s[p] == Ch.rbracket else { return nil }
        // `[^1]: text` at the start of a line is the definition, read as a line of its own.
        return p + 1
    }

    private mutating func closeBracket(at i: Int, _ n: Int) -> Int {
        guard let opener = brackets.popLast() else { return i + 1 }
        guard opener.active else { return i + 1 }
        let textStart = opener.index + (opener.image ? 2 : 1)
        var found: (end: Int, url: String, title: String)?
        if i + 1 < n, s[i + 1] == Ch.lparen, let inline = Self.inlineDestination(s, at: i + 2, end: n) {
            found = inline
        } else {
            // [text][label], [label][] and [label] on its own.
            var label = string(textStart..<i)
            var end = i + 1
            if i + 1 < n, s[i + 1] == Ch.lbracket {
                var p = i + 2
                while p < n, s[p] != Ch.rbracket, s[p] != Ch.lbracket { p += s[p] == Ch.backslash ? 2 : 1 }
                if p < n, s[p] == Ch.rbracket {
                    if p > i + 2 { label = string((i + 2)..<p) }
                    end = p + 1
                }
            }
            if let reference = references[MarkdownDocument.normalizedLabel(label)] {
                found = (end, reference.url, reference.title)
            }
        }
        guard let found else { return i + 1 }
        processEmphasis(from: opener.delimiters)
        span(opener.image ? .image : .link, opener.index..<found.end, open: opener.index..<textStart, close: i..<found.end,
             url: found.url, title: found.title)
        // A link cannot hold another link.
        if !opener.image {
            for k in brackets.indices where !brackets[k].image { brackets[k].active = false }
        }
        return found.end
    }

    /// `destination "title")` after the `(` of an inline link: where it ends, and what it says.
    static func inlineDestination(_ s: [UInt16], at start: Int, end n: Int) -> (end: Int, url: String, title: String)? {
        var p = start
        func skipSpace() { while p < n, Ch.isSpace(s[p]) || s[p] == Ch.newline { p += 1 } }
        skipSpace()
        guard p < n else { return nil }
        var url: [UInt16] = []
        if s[p] == Ch.lt {
            p += 1
            while p < n, s[p] != Ch.gt, s[p] != Ch.newline, s[p] != Ch.lt {
                if s[p] == Ch.backslash, p + 1 < n, Ch.isASCIIPunctuation(s[p + 1]) { p += 1 }
                url.append(s[p])
                p += 1
            }
            guard p < n, s[p] == Ch.gt else { return nil }
            p += 1
        } else {
            var depth = 0
            while p < n {
                let c = s[p]
                if c == Ch.backslash, p + 1 < n, Ch.isASCIIPunctuation(s[p + 1]) {
                    url.append(s[p + 1])
                    p += 2
                    continue
                }
                if Ch.isSpace(c) || c == Ch.newline || c < 32 { break }
                if c == Ch.lparen { depth += 1 } else if c == Ch.rparen {
                    if depth == 0 { break }
                    depth -= 1
                }
                url.append(c)
                p += 1
            }
            guard depth == 0 else { return nil }
        }
        let afterURL = p
        skipSpace()
        var title: [UInt16] = []
        if p < n, p > afterURL, s[p] == Ch.quote || s[p] == Ch.apostrophe || s[p] == Ch.lparen {
            let close = s[p] == Ch.lparen ? Ch.rparen : s[p]
            p += 1
            while p < n, s[p] != close {
                if s[p] == Ch.backslash, p + 1 < n, Ch.isASCIIPunctuation(s[p + 1]) { p += 1 }
                title.append(s[p])
                p += 1
            }
            guard p < n else { return nil }
            p += 1
            skipSpace()
        }
        guard p < n, s[p] == Ch.rparen else { return nil }
        return (p + 1, String(utf16CodeUnits: url, count: url.count), String(utf16CodeUnits: title, count: title.count))
    }

    /// `[label]: destination "title"` on a line of its own.
    static func referenceDefinition(_ t: [UInt16], at start: Int, end: Int) -> (label: String, url: String, title: String)? {
        guard start < end, t[start] == Ch.lbracket else { return nil }
        var p = start + 1
        while p < end, t[p] != Ch.rbracket, t[p] != Ch.lbracket { p += t[p] == Ch.backslash ? 2 : 1 }
        guard p < end, t[p] == Ch.rbracket, p > start + 1, p + 1 < end, t[p + 1] == Ch.colon else { return nil }
        let label = String(utf16CodeUnits: Array(t[(start + 1)..<p]), count: p - start - 1)
        guard !label.allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }
        // The same shape as an inline link's inside, closed by the end of the line.
        var rest = Array(t[(p + 2)..<end])
        while let last = rest.last, Ch.isSpace(last) { rest.removeLast() }
        rest.append(Ch.rparen)
        guard let destination = inlineDestination(rest, at: 0, end: rest.count), destination.end == rest.count, !destination.url.isEmpty
        else { return nil }
        return (label, destination.url, destination.title)
    }

    // MARK: Emphasis

    private func scalar(before i: Int) -> UInt32 {
        guard i > 0 else { return 32 }
        let c = s[i - 1]
        if c >= 0xDC00, c <= 0xDFFF, i > 1, s[i - 2] >= 0xD800, s[i - 2] <= 0xDBFF {
            return 0x10000 + ((UInt32(s[i - 2]) - 0xD800) << 10) + (UInt32(c) - 0xDC00)
        }
        return UInt32(c)
    }

    private func scalar(at i: Int, _ n: Int) -> UInt32 {
        guard i < n else { return 32 }
        let c = s[i]
        if c >= 0xD800, c <= 0xDBFF, i + 1 < n, s[i + 1] >= 0xDC00, s[i + 1] <= 0xDFFF {
            return 0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(s[i + 1]) - 0xDC00)
        }
        return UInt32(c)
    }

    private mutating func delimiterRun(at i: Int, _ n: Int) -> Int {
        let c = s[i]
        var length = 0
        while i + length < n, s[i + length] == c { length += 1 }
        // Strikethrough is two tildes; one, or three and more, are only tildes.
        if c == Ch.tilde, length != 2 { return i + length }
        let before = neighbour(scalar(before: i)), after = neighbour(scalar(at: i + length, n))
        // As CommonMark has it, and so that emphasis works next to Chinese, Japanese and Korean text, which has no
        // spaces between words: a run between such a character and punctuation is on the character's side.
        let left = after != .space && (after != .punctuation || before == .space || before == .punctuation || before == .cjk)
        let right = before != .space && (before != .punctuation || after == .space || after == .punctuation || after == .cjk)
        var canOpen = left, canClose = right
        if c == Ch.underscore {
            canOpen = left && (!right || before == .punctuation)
            canClose = right && (!left || after == .punctuation)
        }
        delimiters.append(Delimiter(char: c, index: i, count: length, original: length, canOpen: canOpen, canClose: canClose))
        return i + length
    }

    /// Pairs up the runs on the stack from `bottom` upwards, and takes them off it.
    private mutating func processEmphasis(from bottom: Int) {
        var closer = bottom
        // For each kind of closer, below where no opener for it is left.
        var floor: [Int: Int] = [:]
        while closer < delimiters.count {
            guard delimiters[closer].canClose, delimiters[closer].count > 0 else { closer += 1; continue }
            let c = delimiters[closer]
            let key = Int(c.char) * 8 + (c.canOpen ? 4 : 0) + c.original % 3
            let lowest = max(bottom, floor[key] ?? bottom)
            var opener = closer - 1
            var found = false
            while opener >= lowest {
                let o = delimiters[opener]
                if o.char == c.char, o.canOpen, o.count > 0 {
                    // A run that can do both cannot pair with one when their lengths add up to a multiple of three,
                    // unless both are multiples of three.
                    let odd = (o.canClose || c.canOpen) && (o.original + c.original) % 3 == 0 && (o.original % 3 != 0 || c.original % 3 != 0)
                    if c.char == Ch.tilde ? o.count == c.count : !odd { found = true; break }
                }
                opener -= 1
            }
            guard found else {
                floor[key] = closer
                if !c.canOpen { delimiters[closer].count = 0 }
                closer += 1
                continue
            }
            let o = delimiters[opener]
            let use = c.char == Ch.tilde ? 2 : (o.count >= 2 && c.count >= 2 ? 2 : 1)
            let openStart = o.index + o.count - use
            let kind: MarkdownDocument.Span.Kind = c.char == Ch.tilde ? .strike : use == 2 ? .strong : .emphasis
            span(kind, openStart..<(c.index + use), open: openStart..<(openStart + use), close: c.index..<(c.index + use))
            delimiters[opener].count -= use
            delimiters[closer].count -= use
            delimiters[closer].index += use
            // The runs between the two are inside the pair and can no longer match anything outside it.
            if closer - opener > 1 {
                for k in (opener + 1)..<closer { delimiters[k].count = 0 }
            }
            if delimiters[closer].count == 0 { closer += 1 }
        }
        delimiters.removeLast(delimiters.count - bottom)
    }
}
