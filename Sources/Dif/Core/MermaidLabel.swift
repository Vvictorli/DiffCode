import CoreGraphics
import Foundation

// Labels: the text a diagram shows, read from the source (entities, line breaks, Markdown strings, the few HTML tags
// labels use), measured and wrapped, and turned into text shapes. The Rust port is `mermaid/text.rs`.

extension Mermaid {
    /// A piece of a line drawn in one face.
    struct Span: Equatable {
        var text: String
        var bold: Bool
        var italic: Bool
    }

    /// Text as it reads: lines of spans.
    struct Label: Equatable {
        var lines: [[Span]] = []

        var isEmpty: Bool { lines.isEmpty }

        /// Lines of plain text, as they are.
        static func plain(_ text: String) -> Label {
            let lines = text[...].pieces("\n").map { [Span(text: String($0), bold: false, italic: false)] }
            return Label(lines: lines).trimmed()
        }

        /// A label as a diagram writes it (quotes already taken off): a Markdown string between backticks, or text
        /// with `<br>` line breaks, `<b>` and `<i>`, and entities (`#quot;`, `&amp;`, `#9829;`).
        static func parse(_ raw: Substring) -> Label {
            let t = raw.trim()
            if t.scalarCount >= 2, t.startsWith("`"), t.endsWith("`") {
                let s = t.unicodeScalars
                return markdown(Substring(s[s.index(after: s.startIndex)..<s.index(before: s.endIndex)]))
            }
            var lines: [[Span]] = []
            var bold = 0, italic = 0
            for piece in splitBreaks(t) {
                var spans: [Span] = []
                var rest = piece[...]
                while !rest.isEmpty {
                    guard let open = rest.find("<") else {
                        push(&spans, decodeEntities(rest), bold > 0, italic > 0)
                        break
                    }
                    push(&spans, decodeEntities(rest.head(open)), bold > 0, italic > 0)
                    let fromOpen = rest.tail(open)
                    guard let close = fromOpen.find(">") else {
                        push(&spans, decodeEntities(fromOpen), bold > 0, italic > 0)
                        break
                    }
                    let tag = fromOpen.slice(fromOpen.unicodeScalars.index(after: open), close).trim().asciiLowercased()
                    let closing: Bool
                    let name: String
                    if let stripped = tag[...].stripPrefix("/") {
                        closing = true
                        name = stripped.words().first.map(String.init) ?? ""
                    } else {
                        closing = false
                        name = tag[...].pieces(where: { $0.isWhitespace || $0 == "/" }).first.map(String.init) ?? ""
                    }
                    let delta = closing ? -1 : 1
                    switch name {
                    case "b", "strong": bold = max(bold + delta, 0)
                    case "i", "em": italic = max(italic + delta, 0)
                    default: break
                    }
                    rest = fromOpen.after(close)
                }
                for k in spans.indices {
                    spans[k].text = withoutIcons(spans[k].text)
                }
                lines.append(spans)
            }
            return Label(lines: lines).trimmed()
        }

        static func parse(_ raw: String) -> Label { parse(raw[...]) }

        /// A Markdown string: its own line breaks, `**bold**`, `*italic*` (and the underscore forms).
        private static func markdown(_ text: Substring) -> Label {
            var lines: [[Span]] = []
            for line in text.pieces("\n").flatMap({ splitBreaks($0) }) {
                var spans: [Span] = []
                let chars = Array(line[...].trim().unicodeScalars)
                var bold = false, italic = false
                var current = String.UnicodeScalarView()
                var i = 0
                while i < chars.count {
                    let c = chars[i]
                    if c == "*" || c == "_", i + 1 < chars.count, chars[i + 1] == c {
                        push(&spans, decodeEntities(String(current)[...]), bold, italic)
                        current = String.UnicodeScalarView()
                        bold.toggle()
                        i += 2
                        continue
                    }
                    if c == "*" || (c == "_" && (i == 0 || !chars[i - 1].isAlphanumeric || italic)) {
                        push(&spans, decodeEntities(String(current)[...]), bold, italic)
                        current = String.UnicodeScalarView()
                        italic.toggle()
                        i += 1
                        continue
                    }
                    current.append(c)
                    i += 1
                }
                push(&spans, decodeEntities(String(current)[...]), bold, italic)
                lines.append(spans)
            }
            return Label(lines: lines).trimmed()
        }

        /// Without empty spans, and without empty lines at the start and the end.
        func trimmed() -> Label {
            var out = self
            for k in out.lines.indices {
                out.lines[k].removeAll { $0.text.isEmpty }
                if !out.lines[k].isEmpty {
                    out.lines[k][0].text = String(out.lines[k][0].text[...].trimStart())
                    let last = out.lines[k].count - 1
                    out.lines[k][last].text = String(out.lines[k][last].text[...].trimEnd())
                }
                out.lines[k].removeAll { $0.text.isEmpty }
            }
            while out.lines.last?.isEmpty == true { out.lines.removeLast() }
            while out.lines.first?.isEmpty == true { out.lines.removeFirst() }
            return out
        }
    }

    static func push(_ spans: inout [Span], _ text: String, _ bold: Bool, _ italic: Bool) {
        if text.isEmpty { return }
        if let last = spans.last, last.bold == bold, last.italic == italic {
            spans[spans.count - 1].text += text
        } else {
            spans.append(Span(text: text, bold: bold, italic: italic))
        }
    }

    /// Text cut at its `<br>` tags (any case, `<br/>`, `<br />`) and line breaks.
    static func splitBreaks(_ text: Substring) -> [String] {
        var out: [String] = []
        var current = ""
        var rest = text
        while let i = rest.find(where: { $0 == "<" || $0 == "\n" }) {
            current += rest.head(i)
            if rest.unicodeScalars[i] == "\n" {
                out.append(current)
                current = ""
                rest = rest.after(i)
                continue
            }
            let fromOpen = rest.tail(i)
            let tagEnd = fromOpen.find(">")
            let isBreak = tagEnd.map { e in
                fromOpen.slice(fromOpen.unicodeScalars.index(after: i), e).trim().trimEnd("/").trim().asciiLowercased() == "br"
            } ?? false
            if isBreak, let e = tagEnd {
                out.append(current)
                current = ""
                rest = fromOpen.after(e)
            } else {
                current += "<"
                rest = rest.after(i)
            }
        }
        current += rest
        out.append(current)
        return out
    }

    /// Text with Font Awesome references (`fa:fa-car`) taken out.
    static func withoutIcons(_ text: String) -> String {
        if !text.contains("fa:") && !text.contains("fab:") { return text }
        let words = text[...].pieces(" ").filter { !($0.startsWith("fa:fa-") || $0.startsWith("fab:fa-")) }
        return words.joined(separator: " ")
    }

    /// Entities replaced by the characters they stand for: Mermaid's `#quot;` and `#9829;`, HTML's `&amp;` and
    /// `&#39;`.
    static func decodeEntities(_ text: Substring) -> String {
        if text.find(";") == nil { return String(text) }
        let scalars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            guard c == "#" || c == "&" else {
                out.append(c)
                i += 1
                continue
            }
            // `&#…;` is a number in HTML; `#…;` and `&…;` are names or numbers.
            let after = i + 1
            let body = c == "&" && after < scalars.count && scalars[after] == "#" ? after + 1 : after
            let numericHTML = body != after
            var decoded: (Unicode.Scalar, Int)?
            var e = body
            while e < scalars.count, e - body <= 10, scalars[e] != ";" { e += 1 }
            if e < scalars.count, scalars[e] == ";", e > body, e - body <= 10,
               scalars[body..<e].allSatisfy({ $0.isASCIIAlphanumeric }) {
                let name = String(scalars: scalars[body..<e])
                let numeric = numericHTML || name.unicodeScalars.allSatisfy { $0.isASCIIDigit }
                if numeric {
                    var value: UInt32?
                    if let hex = name[...].stripPrefix("x") ?? name[...].stripPrefix("X") {
                        value = UInt32(String(hex), radix: 16)
                    } else {
                        value = UInt32(name)
                    }
                    if let value, let scalar = Unicode.Scalar(value) { decoded = (scalar, e) }
                } else if let scalar = namedEntity(name) {
                    decoded = (scalar, e)
                }
            }
            if let (value, end) = decoded {
                out.append(value)
                i = end + 1
            } else {
                out.append(c)
                i = after
            }
        }
        return String(out)
    }

    private static func namedEntity(_ name: String) -> Unicode.Scalar? {
        switch name {
        case "quot": return "\""
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "apos": return "'"
        case "nbsp": return "\u{A0}"
        case "copy": return "©"
        case "reg": return "®"
        case "trade": return "™"
        case "hellip": return "…"
        case "mdash": return "—"
        case "ndash": return "–"
        case "laquo": return "«"
        case "raquo": return "»"
        case "larr": return "←"
        case "rarr": return "→"
        case "uarr": return "↑"
        case "darr": return "↓"
        case "harr": return "↔"
        case "deg": return "°"
        case "plusmn": return "±"
        case "times": return "×"
        case "divide": return "÷"
        case "middot": return "·"
        case "bull": return "•"
        case "hearts": return "♥"
        case "sect": return "§"
        case "para": return "¶"
        case "euro": return "€"
        case "pound": return "£"
        case "yen": return "¥"
        case "cent": return "¢"
        case "check": return "✓"
        case "infin": return "∞"
        case "ne": return "≠"
        case "le": return "≤"
        case "ge": return "≥"
        default: return nil
        }
    }

    /// Measures text through the page's measure, at the sizes of one diagram, keeping what it measured.
    final class Fonts {
        private struct Key: Hashable {
            let text: String
            let size: CGFloat
            let bold: Bool
        }

        /// The size of ordinary text in the diagram.
        let size: CGFloat
        private let measure: MermaidTextMeasure
        private var widths: [Key: CGFloat] = [:]
        private var heights: [CGFloat: CGFloat] = [:]

        init(size: CGFloat, measure: MermaidTextMeasure) {
            self.size = size
            self.measure = measure
        }

        func width(_ text: String, _ size: CGFloat, _ bold: Bool) -> CGFloat {
            if text.isEmpty { return 0 }
            let key = Key(text: text, size: size, bold: bold)
            if let w = widths[key] { return w }
            let measured = measure.measure(text, size: size, bold: bold)
            let w = measured.width.isFinite ? max(measured.width, 0) : 0
            widths[key] = w
            if measured.height.isFinite {
                heights[size] = max(heights[size] ?? 0, measured.height)
            }
            return w
        }

        /// The height of a line of text at `size`: what the face needs, and never tighter than 1.3 times the size.
        func lineHeight(_ size: CGFloat) -> CGFloat {
            if heights[size] == nil { _ = width("Ag", size, false) }
            return max(heights[size] ?? 0, size * 1.3).rounded(.up)
        }

        /// A label laid out at `size` (all of it bold when `bold`), its lines wrapped at spaces (or between characters
        /// of scripts written without them) where they are wider than `maxWidth`.
        func lay(_ label: Label, _ size: CGFloat, _ bold: Bool, _ maxWidth: CGFloat?) -> Block {
            let lineHeight = self.lineHeight(size)
            var lines: [BlockLine] = []
            for spans in label.lines {
                let styled = spans.map { Span(text: $0.text, bold: $0.bold || bold, italic: $0.italic) }
                let line = measured(styled, size)
                if let max = maxWidth, line.w > max + 0.5 {
                    var best = wrapped(line.spans, size, max)
                    // The narrowest width that needs no more lines, so that the lines come out even.
                    let count = best.count
                    var (lo, hi) = (line.w / CGFloat(count), max)
                    for _ in 0..<8 {
                        let mid = (lo + hi) / 2
                        let attempt = wrapped(line.spans, size, mid)
                        if attempt.count <= count {
                            hi = mid
                            best = attempt
                        } else {
                            lo = mid
                        }
                    }
                    for piece in best {
                        lines.append(measured(piece, size))
                    }
                } else {
                    lines.append(line)
                }
            }
            let w = lines.reduce(0) { max($0, $1.w) }
            let h = lineHeight * CGFloat(lines.count)
            return Block(lines: lines, w: w, h: h, size: size, lineHeight: lineHeight)
        }

        private func measured(_ spans: [Span], _ size: CGFloat) -> BlockLine {
            let widths = spans.map { width($0.text, size, $0.bold) }
            return BlockLine(spans: spans, widths: widths, w: widths.reduce(0, +))
        }

        private func wrapped(_ spans: [Span], _ size: CGFloat, _ max: CGFloat) -> [[Span]] {
            // Words, each with the style of its span and whether a space stands before it.
            var words: [(text: String, bold: Bool, italic: Bool, space: Bool)] = []
            for span in spans {
                var word = String.UnicodeScalarView()
                var space = words.isEmpty || span.text.unicodeScalars.first == " "
                for c in span.text.unicodeScalars {
                    if c.isWhitespace {
                        if !word.isEmpty {
                            words.append((String(word), span.bold, span.italic, space))
                            word = String.UnicodeScalarView()
                        }
                        space = true
                    } else if Mermaid.isWide(c) {
                        if !word.isEmpty {
                            words.append((String(word), span.bold, span.italic, space))
                            word = String.UnicodeScalarView()
                            space = false
                        }
                        words.append((String(c), span.bold, span.italic, space))
                        space = false
                    } else {
                        word.append(c)
                    }
                }
                if !word.isEmpty {
                    words.append((String(word), span.bold, span.italic, space))
                }
            }
            var lines: [[Span]] = []
            var line: [Span] = []
            var width: CGFloat = 0
            for (word, bold, italic, space) in words {
                let gap = space && !line.isEmpty ? self.width(" ", size, bold) : 0
                let w = self.width(word, size, bold)
                if !line.isEmpty, width + gap + w > max {
                    lines.append(line)
                    line = []
                    width = 0
                }
                if line.isEmpty, w > max {
                    // A word wider than the line is cut between its characters.
                    var piece = String.UnicodeScalarView()
                    for c in word.unicodeScalars {
                        piece.append(c)
                        if self.width(String(piece), size, bold) > max, piece.count > 1 {
                            piece.removeLast()
                            lines.append([Span(text: String(piece), bold: bold, italic: italic)])
                            piece = String.UnicodeScalarView()
                            piece.append(c)
                        }
                    }
                    width = self.width(String(piece), size, bold)
                    Mermaid.push(&line, String(piece), bold, italic)
                    continue
                }
                let text = space && !line.isEmpty ? " " + word : word
                Mermaid.push(&line, text, bold, italic)
                width += gap + w
            }
            if !line.isEmpty { lines.append(line) }
            return lines
        }
    }

    /// Characters of scripts written without spaces, where a line may break anywhere.
    static func isWide(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x2FFFF: return true
        default: return false
        }
    }

    /// A label laid out: the lines it is shown in, and its size.
    struct Block: Equatable {
        var lines: [BlockLine]
        var w: CGFloat
        var h: CGFloat
        var size: CGFloat
        var lineHeight: CGFloat

        var isEmpty: Bool { lines.isEmpty }

        /// Text shapes for the block, its lines aligned on `x` as `align` says, the first line's top at `y`; the text
        /// underlined when `underline` (a static member of a class).
        func draw(_ x: CGFloat, _ y: CGFloat, _ align: MermaidAlign, _ paint: MermaidPaint, underline: Bool = false,
                  into out: inout [MermaidShape]) {
            guard let first = lines.first?.spans.first else { return }
            let uniform = lines.allSatisfy { $0.spans.count == 1 && $0.spans[0].bold == first.bold && $0.spans[0].italic == first.italic }
            func text(_ lines: [String], _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ align: MermaidAlign, _ span: Span) -> MermaidShape {
                MermaidShape(geometry: .text(MermaidText(lines: lines, x: x, y: y, width: width, align: align, size: size,
                                                         lineHeight: lineHeight, bold: span.bold, italic: span.italic,
                                                         underline: underline)),
                             fill: paint, stroke: .none, strokeWidth: 0)
            }
            if uniform {
                out.append(text(lines.map { $0.spans[0].text }, x, y, w, align, first))
                return
            }
            for (i, line) in lines.enumerated() {
                let top = y + CGFloat(i) * lineHeight
                var left: CGFloat
                switch align {
                case .start: left = x
                case .middle: left = x - line.w / 2
                case .end: left = x - line.w
                }
                for (span, w) in zip(line.spans, line.widths) {
                    out.append(text([span.text], left, top, w, .start, span))
                    left += w
                }
            }
        }
    }

    struct BlockLine: Equatable {
        var spans: [Span]
        var widths: [CGFloat]
        var w: CGFloat
    }
}
