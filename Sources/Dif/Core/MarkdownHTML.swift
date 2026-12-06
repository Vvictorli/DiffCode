import Foundation

/// A Markdown file as a web page (#42): what Export as HTML writes, and what Export as PDF prints. It is made from
/// the same reading of the file as the page shows, so what was seen is what is written: a single line break stays a
/// line break, pictures go in with the page, headings take the anchors their links use.
///
/// The Rust version is `windows/crates/core/src/markdown_html.rs`; both are checked against the same cases.
enum MarkdownHTML {
    /// What the page needs from outside Markdown: the pictures' files, formulas, diagrams, coloured code. Each gives
    /// nil where it has nothing better than the plain form.
    struct Parts {
        /// What a picture's address becomes (a `data:` address for a file, so the page holds its pictures).
        var picture: (String) -> String? = { _ in nil }
        /// MathML for TeX, shown on a line of its own when `display`.
        var math: (String, Bool) -> String? = { _, _ in nil }
        /// SVG for the source of a diagram (a `mermaid` block).
        var diagram: (String) -> String? = { _ in nil }
        /// Code as HTML, coloured, for a block in a language: its text escaped, in spans.
        var code: (String, String) -> String? = { _, _ in nil }
    }

    /// The whole page: `title`, the look, and the document.
    static func page(_ text: [UInt16], _ doc: MarkdownDocument, title: String, language: String, parts: Parts = Parts()) -> String {
        "<!DOCTYPE html>\n<html lang=\"\(escaped(language))\">\n<head>\n<meta charset=\"utf-8\">\n"
            + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<meta name=\"generator\" content=\"DiffCode\">\n"
            + "<title>\(escaped(title))</title>\n<style>\n\(style)\n</style>\n</head>\n<body>\n<article class=\"markdown-body\">\n"
            + body(text, doc, parts: parts) + "</article>\n</body>\n</html>\n"
    }

    /// The title a page of the file takes: its first heading's text, else `fallback` (the file's name).
    static func title(_ text: [UInt16], _ doc: MarkdownDocument, fallback: String) -> String {
        guard let first = doc.headings.first else { return fallback }
        let title = doc.plainText(first.text, in: text)
        return title.isEmpty ? fallback : title
    }

    /// The document, as the inside of `<body>`.
    static func body(_ text: [UInt16], _ doc: MarkdownDocument, parts: Parts = Parts()) -> String {
        let writer = Writer(text: text, doc: doc, parts: parts)
        writer.blocks()
        writer.footnotes()
        return writer.out
    }

    /// Text made safe to put in HTML, between tags or in an attribute.
    static func escaped(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for c in text.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    /// The look of an exported page: like the page DiffCode shows, light, and dark where the reader's system is. The
    /// same as `STYLE` in the Rust version (a test checks).
    static let style = #"""
:root { color-scheme: light dark; --text: #1f2328; --muted: #59636e; --line: #d1d9e0; --code: #f6f8fa; --link: #0969da; --mark: #fff8c5; }
@media screen and (prefers-color-scheme: dark) { :root { --text: #e6edf3; --muted: #9198a1; --line: #3d444d; --code: #151b23; --link: #4493f8; --mark: #bb800926; } body { background: #0d1117; } }
html { -webkit-text-size-adjust: 100%; }
body { margin: 0; color: var(--text); font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", "Noto Sans", Helvetica, Arial, "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC", sans-serif; }
.markdown-body { max-width: 860px; margin: 0 auto; padding: 32px 40px 64px; word-wrap: break-word; }
h1, h2, h3, h4, h5, h6 { margin: 1.4em 0 0.6em; font-weight: 600; line-height: 1.25; }
h1 { font-size: 2em; padding-bottom: 0.3em; border-bottom: 1px solid var(--line); }
h2 { font-size: 1.5em; padding-bottom: 0.3em; border-bottom: 1px solid var(--line); }
h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: 0.875em; } h6 { font-size: 0.85em; color: var(--muted); }
.markdown-body > :first-child { margin-top: 0; }
p, blockquote, ul, ol, table, pre, figure, .math.display { margin: 0 0 1em; }
a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
blockquote { padding: 0 1em; color: var(--muted); border-left: 0.25em solid var(--line); }
ul, ol { padding-left: 2em; } li + li { margin-top: 0.25em; } li > p { margin: 0.5em 0; }
li > ul, li > ol { margin: 0.25em 0 0; }
li.task { list-style: none; } li.task > input { margin: 0 0.4em 0 -1.4em; vertical-align: middle; }
code, pre { font-family: ui-monospace, SFMono-Regular, "SF Mono", Menlo, Consolas, "Liberation Mono", monospace; font-size: 0.875em; }
code { padding: 0.15em 0.35em; border-radius: 6px; background: var(--code); }
pre { padding: 14px 16px; overflow: auto; line-height: 1.45; border-radius: 8px; background: var(--code); }
pre code { padding: 0; background: none; font-size: 1em; white-space: pre; }
hr { height: 2px; margin: 1.6em 0; border: 0; background: var(--line); }
table { border-collapse: collapse; display: block; width: max-content; max-width: 100%; overflow: auto; }
th, td { padding: 6px 13px; border: 1px solid var(--line); }
th { font-weight: 600; background: var(--code); }
img { max-width: 100%; }
del { color: var(--muted); }
figure.diagram { text-align: center; } figure.diagram svg { max-width: 100%; height: auto; } figure.diagram .diagram-dark { display: none; }
@media screen and (prefers-color-scheme: dark) { figure.diagram .diagram-light { display: none; } figure.diagram .diagram-dark { display: inline; } }
.math.display { overflow-x: auto; text-align: center; }
.math-tagged { display: grid; grid-template-columns: 1fr auto 1fr; align-items: baseline; } .math-tagged::before { content: ""; } .math-tag { justify-self: end; padding-left: 1em; }
.footnotes { margin-top: 2em; padding-top: 1em; font-size: 0.875em; color: var(--muted); border-top: 1px solid var(--line); }
.footnote-ref a, .footnote-back { text-decoration: none; }
.tok-keyword { color: #cf222e; } .tok-string { color: #0a3069; } .tok-comment { color: #59636e; font-style: italic; }
.tok-number, .tok-constant { color: #0550ae; } .tok-annotation { color: #953800; } .tok-function { color: #6639ba; }
.tok-tag { color: #116329; } .tok-attribute { color: #0550ae; }
@media screen and (prefers-color-scheme: dark) { .tok-keyword { color: #ff7b72; } .tok-string { color: #a5d6ff; } .tok-comment { color: #9198a1; }
  .tok-number, .tok-constant, .tok-attribute { color: #79c0ff; } .tok-annotation { color: #ffa657; } .tok-function { color: #d2a8ff; } .tok-tag { color: #7ee787; } }
@media print { * { -webkit-print-color-adjust: exact; print-color-adjust: exact; } .markdown-body { max-width: none; padding: 0; }
  pre, blockquote, table, figure, img { page-break-inside: avoid; } h1, h2, h3, h4 { page-break-after: avoid; } a { color: inherit; } }
"""#

    /// `[^label]:` → `label`, normalized as references are.
    fileprivate static func footnoteLabel(_ marker: String) -> String? {
        var inner = marker.trimmingCharacters(in: .whitespaces)
        guard inner.hasPrefix("[^") else { return nil }
        inner.removeFirst(2)
        while inner.hasSuffix(":") { inner.removeLast() }
        guard inner.hasSuffix("]") else { return nil }
        inner.removeLast()
        return MarkdownDocument.normalizedLabel(inner)
    }

    /// What a box of the page is: a quote, or a list with an item open in it.
    private enum Container: Equatable {
        case quote
        case list(ordered: Bool)
    }

    private final class Writer {
        let text: [UInt16]
        let doc: MarkdownDocument
        let parts: Parts
        var out = ""
        var stack: [Container] = []
        /// The paragraph being written: its first line, and its last so far.
        var paragraph: (first: Int, last: Int)?
        var anchors: [Int: String] = [:]
        /// Footnotes by label, in the order they are first referred to.
        var notes: [String] = []
        var noteText: [String: Range<Int>] = [:]

        init(text: [UInt16], doc: MarkdownDocument, parts: Parts) {
            self.text = text
            self.doc = doc
            self.parts = parts
            for (heading, anchor) in zip(doc.headings, doc.headingAnchors(in: text)) { anchors[heading.line] = anchor }
            for line in doc.lines {
                if case .footnote(let marker) = line.kind, let label = MarkdownHTML.footnoteLabel(string(marker)), noteText[label] == nil {
                    noteText[label] = min(marker.upperBound, line.range.upperBound)..<line.range.upperBound
                }
            }
        }

        func string(_ range: Range<Int>) -> String {
            String(decoding: text[range.clamped(to: 0..<text.count)], as: UTF16.self)
        }

        func blocks() {
            var index = 0
            while index < doc.lines.count {
                let line = doc.lines[index]
                switch line.kind {
                case .blank:
                    endParagraph()
                    blank(index)
                    index += 1
                    continue
                case .paragraph where continuesParagraph(index):
                    paragraph?.last = index
                    index += 1
                    continue
                default: break
                }
                endParagraph()
                enter(index)
                switch line.kind {
                case .paragraph: paragraph = (index, index)
                case .heading(let level, _, _): index = heading(index, level: level)
                case .thematicBreak: out += "<hr>\n"
                case .fenceOpen(let block), .code(let block): index = codeBlock(index, block: block)
                case .tableHeader(let table): index = self.table(index, table: table)
                case .html(let block): index = htmlBlock(index, block: block)
                // What a heading underlined has under it, what links refer to, the notes (written at the end).
                case .setextUnderline, .definition, .footnote, .fenceClose, .tableDelimiter, .tableRow, .blank: break
                }
                index += 1
            }
            endParagraph()
            close(to: 0)
        }

        private static func continues(_ prefix: MarkdownDocument.Prefix, _ container: Container) -> Bool {
            switch (prefix, container) {
            case (.quote, .quote), (.indent, .list): return true
            default: return false
            }
        }

        /// Whether a paragraph line goes on with the paragraph before it: nothing new opens on it (a lazy line, which
        /// has fewer markers before it than the paragraph's boxes, goes on with it too).
        func continuesParagraph(_ index: Int) -> Bool {
            guard let paragraph, paragraph.last + 1 == index else { return false }
            let prefixes = doc.lines[index].prefixes
            return prefixes.count <= stack.count && zip(prefixes, stack).allSatisfy { Self.continues($0, $1) }
        }

        /// Opens and closes quotes, lists and items so that the boxes are those line `index` is in.
        func enter(_ index: Int) {
            var depth = 0
            for prefix in doc.lines[index].prefixes {
                switch prefix {
                case .quote:
                    if depth >= stack.count || stack[depth] != .quote {
                        close(to: depth)
                        out += "<blockquote>\n"
                        stack.append(.quote)
                    }
                case .indent:
                    // Indentation with no list to be in: it is only space.
                    guard depth < stack.count, case .list = stack[depth] else { continue }
                case .item(_, _, let ordered, let number, let task):
                    if depth < stack.count, stack[depth] == .list(ordered: ordered) {
                        close(to: depth + 1)
                        out += "</li>\n"
                    } else {
                        close(to: depth)
                        out += ordered ? (number == 1 ? "<ol>\n" : "<ol start=\"\(number)\">\n") : "<ul>\n"
                        stack.append(.list(ordered: ordered))
                    }
                    if let task {
                        out += "<li class=\"task\"><input type=\"checkbox\" disabled\(task.checked ? " checked" : "")> "
                    } else {
                        out += "<li>"
                    }
                }
                depth += 1
            }
            // Blank lines and lazy lines aside, a line outside a box closes it.
            if doc.lines[index].kind != .blank { close(to: depth) }
        }

        /// A blank line ends the quotes it is not inside (`>` alone keeps one going); lists go on past it.
        func blank(_ index: Int) {
            let prefixes = doc.lines[index].prefixes
            var kept = 0
            while kept < min(prefixes.count, stack.count), Self.continues(prefixes[kept], stack[kept]) { kept += 1 }
            if let quote = (kept..<max(kept, stack.count)).first(where: { stack[$0] == .quote }) { close(to: quote) }
        }

        func close(to depth: Int) {
            while stack.count > depth {
                switch stack.removeLast() {
                case .quote: out += "</blockquote>\n"
                case .list(let ordered): out += ordered ? "</li>\n</ol>\n" : "</li>\n</ul>\n"
                }
            }
        }

        func endParagraph() {
            guard let (first, last) = paragraph else { return }
            paragraph = nil
            let lines = doc.lines
            let range = min(lines[first].contentStart, lines[first].range.upperBound)..<lines[last].range.upperBound
            // Inside an item the first paragraph is the item's own text, as the page shows it.
            var inItem = false
            if case .item = lines[first].prefixes.last { inItem = true }
            if !inItem { out += "<p>" }
            inline(range, lines: first..<last + 1)
            out += inItem ? "\n" : "</p>\n"
        }

        func heading(_ index: Int, level: Int) -> Int {
            guard let heading = doc.headings.first(where: { $0.line == index }) else { return index }
            let last = doc.lineIndex(at: max(heading.text.upperBound - 1, heading.text.lowerBound))
            out += "<h\(level) id=\"\(MarkdownHTML.escaped(anchors[index] ?? ""))\">"
            inline(heading.text, lines: index..<last + 1)
            out += "</h\(level)>\n"
            // A heading underlined: its lines, and the line under them.
            if last + 1 < doc.lines.count, case .setextUnderline = doc.lines[last + 1].kind { return last + 1 }
            return last
        }

        func codeBlock(_ index: Int, block: Int) -> Int {
            let info = doc.codeBlocks[block]
            let end = max(min(info.lines.upperBound, doc.lines.count), index + 1)
            // Its lines between the fences, blank ones included (they are lines of the block too).
            let code = doc.lines[index..<end].filter { $0.kind == .code(block) }
                .map { string(min($0.contentStart, $0.range.upperBound)..<$0.range.upperBound) }.joined(separator: "\n")
            switch info.flavor {
            // What the file says about itself is not part of the page.
            case .frontMatter: break
            case .math: mathBlock(code)
            case .fenced where info.language == "math": mathBlock(code)
            case .fenced where info.language == "mermaid":
                if let svg = parts.diagram(code) { out += "<figure class=\"diagram\">\(svg)</figure>\n" } else { plainCode(info.language, code) }
            default:
                if let coloured = parts.code(info.language, code) {
                    out += "<pre><code\(languageClass(info.language))>\(coloured)</code></pre>\n"
                } else {
                    plainCode(info.language, code)
                }
            }
            return end - 1
        }

        func languageClass(_ language: String) -> String {
            language.isEmpty ? "" : " class=\"language-\(MarkdownHTML.escaped(language))\""
        }

        func plainCode(_ language: String, _ code: String) {
            out += "<pre><code\(languageClass(language))>\(MarkdownHTML.escaped(code))</code></pre>\n"
        }

        func mathBlock(_ tex: String) {
            let tex = tex.trimmingCharacters(in: .whitespacesAndNewlines)
            if let mathML = parts.math(tex, true) {
                out += "<div class=\"math display\">\(mathML)</div>\n"
            } else {
                out += "<pre class=\"math display\">\(MarkdownHTML.escaped(tex))</pre>\n"
            }
        }

        func table(_ index: Int, table: Int) -> Int {
            let info = doc.tables[table]
            out += "<table>\n"
            for (row, cells) in info.rows.enumerated() {
                let tag = row == 0 ? "th" : "td"
                if row == 0 { out += "<thead>\n" } else if row == 1 { out += "<tbody>\n" }
                out += "<tr>"
                // A row with fewer cells than the header has empty ones; one with more loses them, as GitHub does.
                for column in 0..<max(info.alignments.count, 1) {
                    let align: String
                    switch column < info.alignments.count ? info.alignments[column] : .none {
                    case .left: align = " style=\"text-align: left\""
                    case .center: align = " style=\"text-align: center\""
                    case .right: align = " style=\"text-align: right\""
                    case .none: align = ""
                    }
                    out += "<\(tag)\(align)>"
                    if column < cells.count { inline(cells[column], lines: nil) }
                    out += "</\(tag)>"
                }
                out += "</tr>\n"
                if row == 0 { out += "</thead>\n" }
            }
            if info.rows.count > 1 { out += "</tbody>\n" }
            out += "</table>\n"
            return max(info.lines.upperBound, index + 1) - 1
        }

        func htmlBlock(_ index: Int, block: Int) -> Int {
            var last = index
            for i in index..<doc.lines.count {
                let line = doc.lines[i]
                guard line.kind == .html(block) else { break }
                out += string(min(line.contentStart, line.range.upperBound)..<line.range.upperBound) + "\n"
                last = i
            }
            return last
        }

        /// The text of `range` with its spans as HTML. `lines` are the lines it runs over, whose breaks are kept and
        /// whose markers (a quote's `>`, an item's indentation) are left out.
        func inline(_ range: Range<Int>, lines: Range<Int>?) {
            var breaks: [Range<Int>] = []
            if let lines, lines.count > 1 {
                for i in lines.lowerBound + 1..<lines.upperBound {
                    let previous = doc.lines[i - 1], line = doc.lines[i]
                    breaks.append(previous.range.upperBound..<max(min(line.contentStart, line.range.upperBound), previous.range.upperBound))
                }
            }
            var first = 0, high = doc.spans.count
            while first < high {
                let mid = (first + high) / 2
                if doc.spans[mid].range.lowerBound < range.lowerBound { first = mid + 1 } else { high = mid }
            }
            spans(range, from: first, breaks: breaks)
        }

        /// The text of `range`, spans from index `from` on that lie inside it written as their HTML.
        func spans(_ range: Range<Int>, from: Int, breaks: [Range<Int>]) {
            var at = range.lowerBound
            var i = from
            while i < doc.spans.count {
                let span = doc.spans[i]
                if span.range.lowerBound >= range.upperBound { break }
                if span.range.lowerBound < at || span.range.upperBound > range.upperBound {
                    i += 1
                    continue
                }
                plain(at..<span.range.lowerBound, breaks: breaks)
                // The spans inside this one follow it.
                let inner = i + 1
                var next = inner
                while next < doc.spans.count, doc.spans[next].range.lowerBound < span.range.upperBound { next += 1 }
                self.span(i, inner: inner, breaks: breaks)
                at = span.range.upperBound
                i = next
            }
            plain(at..<range.upperBound, breaks: breaks)
        }

        func span(_ index: Int, inner: Int, breaks: [Range<Int>]) {
            let span = doc.spans[index]
            let content = span.content
            switch span.kind {
            case .emphasis: wrapped("em", content, inner: inner, breaks: breaks)
            case .strong: wrapped("strong", content, inner: inner, breaks: breaks)
            case .strike: wrapped("del", content, inner: inner, breaks: breaks)
            case .code:
                out += "<code>\(MarkdownHTML.escaped(string(content).replacingOccurrences(of: "\n", with: " ")))</code>"
            case .link:
                out += "<a href=\"\(MarkdownHTML.escaped(span.url))\""
                if !span.title.isEmpty { out += " title=\"\(MarkdownHTML.escaped(span.title))\"" }
                out += ">"
                spans(content, from: inner, breaks: breaks)
                out += "</a>"
            case .image:
                let src = parts.picture(span.url) ?? span.url
                out += "<img src=\"\(MarkdownHTML.escaped(src))\" alt=\"\(MarkdownHTML.escaped(doc.plainText(content, in: text)))\""
                if !span.title.isEmpty { out += " title=\"\(MarkdownHTML.escaped(span.title))\"" }
                out += ">"
            case .autolink:
                out += "<a href=\"\(MarkdownHTML.escaped(span.url))\">\(MarkdownHTML.escaped(string(content)))</a>"
            // The file's own HTML, as it is.
            case .html: out += string(span.range)
            case .escape: out += MarkdownHTML.escaped(string(content))
            case .footnote:
                // The span is all of `[^label]`.
                var whole = string(span.range)
                if whole.hasPrefix("[^"), whole.hasSuffix("]") { whole = String(whole.dropFirst(2).dropLast()) }
                let label = MarkdownDocument.normalizedLabel(whole)
                let id = MarkdownHTML.escaped(MarkdownDocument.anchor(label))
                // The first reference is the one the note links back to.
                let number: Int, back: String
                if let at = notes.firstIndex(of: label) {
                    (number, back) = (at + 1, "")
                } else {
                    notes.append(label)
                    (number, back) = (notes.count, " id=\"fnref-\(id)\"")
                }
                out += "<sup class=\"footnote-ref\"><a href=\"#fn-\(id)\"\(back)>\(number)</a></sup>"
            case .math:
                let tex = string(content)
                if let mathML = parts.math(tex.trimmingCharacters(in: .whitespaces), false) {
                    out += "<span class=\"math\">\(mathML)</span>"
                } else {
                    out += "<code class=\"math\">\(MarkdownHTML.escaped(tex))</code>"
                }
            }
        }

        func wrapped(_ tag: String, _ content: Range<Int>, inner: Int, breaks: [Range<Int>]) {
            out += "<\(tag)>"
            spans(content, from: inner, breaks: breaks)
            out += "</\(tag)>"
        }

        /// Text with no span in it: escaped, its line breaks kept as breaks and the markers after them left out.
        func plain(_ range: Range<Int>, breaks: [Range<Int>]) {
            var at = range.lowerBound
            for gap in breaks where gap.upperBound > range.lowerBound {
                if gap.lowerBound >= range.upperBound { break }
                textOut(at..<max(gap.lowerBound, at), beforeBreak: true)
                out += "<br>\n"
                at = max(min(gap.upperBound, range.upperBound), at)
            }
            textOut(at..<range.upperBound, beforeBreak: false)
        }

        /// Escaped text; a line's end loses the spaces or the backslash that mark a break there.
        func textOut(_ range: Range<Int>, beforeBreak: Bool) {
            guard !range.isEmpty else { return }
            var piece = string(range)
            if beforeBreak {
                while piece.hasSuffix(" ") { piece.removeLast() }
                if piece.hasSuffix("\\") { piece.removeLast() }
            }
            out += MarkdownHTML.escaped(piece)
        }

        func footnotes() {
            guard !notes.isEmpty else { return }
            out += "<section class=\"footnotes\">\n<ol>\n"
            for label in notes {
                let id = MarkdownHTML.escaped(MarkdownDocument.anchor(label))
                out += "<li id=\"fn-\(id)\">"
                if let range = noteText[label] { inline(range, lines: nil) }
                out += " <a href=\"#fnref-\(id)\" class=\"footnote-back\">↩</a></li>\n"
            }
            out += "</ol>\n</section>\n"
        }
    }
}
