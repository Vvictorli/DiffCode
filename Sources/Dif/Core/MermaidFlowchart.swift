import CoreGraphics
import Foundation

// Flowcharts (`flowchart`, `graph`): nodes in fourteen shapes, edges of four strokes with arrows, circles or crosses
// at either end, labels, subgraphs (nested, with their own direction), and the styles the source gives (`classDef`,
// `class`, `:::`, `style`, `linkStyle`). The Rust port is `mermaid/flowchart.rs`.

extension Mermaid {
    enum Flowchart {
        enum NodeShape: Equatable {
            case rect
            case round
            case stadium
            case subroutine
            case cylinder
            case circle
            case doubleCircle
            case asymmetric
            case rhombus
            case hexagon
            case leanRight
            case leanLeft
            case trapezoid
            case invTrapezoid

            /// The shapes of the attribute syntax (`A@{ shape: … }`), by their names and aliases.
            static func named(_ name: Substring) -> NodeShape? {
                switch String(name) {
                case "rect", "rectangle", "proc", "process": return .rect
                case "rounded", "event": return .round
                case "stadium", "pill", "terminal": return .stadium
                case "subroutine", "subproc", "fr-rect", "framed-rectangle", "subprocess": return .subroutine
                case "cyl", "cylinder", "db", "database": return .cylinder
                case "circle", "circ", "sm-circ", "small-circle", "start": return .circle
                case "dbl-circ", "double-circle", "fr-circ", "framed-circle", "stop": return .doubleCircle
                case "odd", "asymmetric": return .asymmetric
                case "diam", "diamond", "decision", "question": return .rhombus
                case "hex", "hexagon", "prepare": return .hexagon
                case "lean-r", "lean-right", "in-out": return .leanRight
                case "lean-l", "lean-left", "out-in": return .leanLeft
                case "trap-b", "trapezoid", "priority", "trapezoid-bottom": return .trapezoid
                case "trap-t", "inv-trapezoid", "manual", "trapezoid-top": return .invTrapezoid
                default: return nil
                }
            }
        }

        enum Stroke: Equatable {
            case normal
            case thick
            case dotted
            case invisible
        }

        struct Node: Equatable {
            var id: String
            var label: Label
            var shape: NodeShape
            var classes: [String] = []
            var style = Style()
        }

        struct Edge: Equatable {
            var from: String
            var to: String
            var label: Label
            var stroke: Stroke
            var start: Marker
            var end: Marker
            /// Ranks between its ends, at least: 1, and one more for each extra dash.
            var length: Int
            var style = Style()
        }

        struct Subgraph: Equatable {
            var id: String
            var title: Label
            var parent: Int?
            var dir: Layered.Dir?
            /// The nodes directly in it.
            var nodes: [String] = []
            var classes: [String] = []
            var style = Style()
        }

        /// A class the source defines (`classDef`), by its name.
        struct ClassDef: Equatable {
            var name: String
            var style: Style
        }

        struct Chart: Equatable {
            var dir: Layered.Dir = .down
            var nodes: [Node] = []
            var edges: [Edge] = []
            var subgraphs: [Subgraph] = []
            var classDefs: [ClassDef] = []
        }

        static func layout(_ source: Source, _ fonts: Fonts) throws -> MermaidDiagram {
            let chart = try parse(source)
            return draw(chart, source.title, fonts)
        }

        // MARK: - Reading

        struct Link {
            var stroke: Stroke
            var start: Marker
            var end: Marker
            var length: Int
            var label: String?
        }

        static func parse(_ source: Source) throws -> Chart {
            let (text, lines) = source.stream()
            let r = Reader(text, lines)
            // The direction after the keyword, if any.
            r.skipSpaces()
            let word = r.peekWord()
            if !word.isEmpty, let dir = Layered.Dir.parse(word) {
                r.i += word.unicodeScalars.count
                r.chart.dir = dir
            }
            try r.statements()
            return r.finish()
        }

        /// Reads the statements of a flowchart from its text, scalar by scalar.
        final class Reader {
            let text: [Unicode.Scalar]
            /// Where the reader is, in scalars.
            var i = 0
            /// The line of each scalar of the text (and of its end).
            let lines: [Int]
            var chart = Chart()
            var index: [[Unicode.Scalar]: Int] = [:]
            /// The subgraphs open where the reader is, innermost last, and what each has named so far.
            var open: [(index: Int, named: [String])] = []
            var closed: [(index: Int, named: [String])] = []
            var linkStyles: [(which: Int?, style: Style)] = []
            var classAssignments: [(id: String, classes: [String])] = []
            var styles: [(id: String, style: Style)] = []
            /// The names given to edges (`e1@-->`), whose attributes (`e1@{ animate: true }`) are not nodes.
            var edgeNames: [String] = []

            init(_ text: [Unicode.Scalar], _ lines: [Int]) {
                self.text = text
                self.lines = lines
            }

            func line() -> Int {
                i < lines.count ? lines[i] : lines.last ?? 1
            }

            func peek() -> Unicode.Scalar? {
                i < text.count ? text[i] : nil
            }

            /// The scalar at `k`, or a NUL past the end.
            func at(_ k: Int) -> Unicode.Scalar {
                k >= 0 && k < text.count ? text[k] : "\0"
            }

            func string(_ a: Int, _ b: Int) -> String {
                String(scalars: text[a..<max(a, b)])
            }

            /// Whether the text at `k` starts with `s`.
            func starts(_ s: String, at k: Int) -> Bool {
                var j = k
                for c in s.unicodeScalars {
                    guard j < text.count, text[j] == c else { return false }
                    j += 1
                }
                return true
            }

            func starts(_ s: String) -> Bool { starts(s, at: i) }

            /// Where `c` next stands from `k`.
            func find(_ c: Unicode.Scalar, from k: Int) -> Int? {
                var j = k
                while j < text.count {
                    if text[j] == c { return j }
                    j += 1
                }
                return nil
            }

            /// Where `s` next starts from `k`.
            func find(_ s: String, from k: Int) -> Int? {
                var j = k
                while j < text.count {
                    if starts(s, at: j) { return j }
                    j += 1
                }
                return nil
            }

            func skipSpaces() {
                while let c = peek(), c == " " || c == "\t" { i += 1 }
            }

            /// Letters, digits and the like, as far as they go.
            func peekWord() -> String {
                var j = i
                while j < text.count, text[j].isAlphanumeric || text[j] == "_" || text[j] == "-" { j += 1 }
                return string(i, j)
            }

            /// The rest of the line, without a `;` at its end.
            func takeLine() -> String {
                var end = i
                while end < text.count, text[end] != "\n" { end += 1 }
                let line = String(string(i, end)[...].trim().trimEnd(";" as Unicode.Scalar).trim())
                i = end
                return line
            }

            func statements() throws {
                while true {
                    while let c = peek(), c.isWhitespace || c == ";" { i += 1 }
                    if i >= text.count { break }
                    var j = i
                    while j < text.count, text[j].isASCIILetter { j += 1 }
                    let word = string(i, j)
                    let boundary = j >= text.count || text[j].isWhitespace || text[j] == ";"
                    switch boundary ? word : "" {
                    case "subgraph":
                        i = j
                        openSubgraph(takeLine())
                    case "end":
                        i = j
                        guard let (index, named) = open.popLast() else {
                            throw Mermaid.error("`end` without a subgraph", line())
                        }
                        let id = chart.subgraphs[index].id
                        if !open.isEmpty { open[open.count - 1].named.append(id) }
                        closed.append((index, named))
                    case "direction":
                        i = j
                        let text = takeLine()
                        guard let dir = Layered.Dir.parse(text) else { throw Mermaid.error("unknown direction `\(text)`", line()) }
                        if let (index, _) = open.last {
                            chart.subgraphs[index].dir = dir
                        } else {
                            chart.dir = dir
                        }
                    case "classDef":
                        i = j
                        let text = takeLine()
                        let (names, declarations) = text[...].splitOnce(where: { $0.isWhitespace }) ?? (text[...], "")
                        let style = Style.parse(declarations)
                        for name in names.pieces(",").map({ $0.trim() }) where !name.isEmpty {
                            chart.classDefs.append(ClassDef(name: String(name), style: style))
                        }
                    case "class":
                        i = j
                        let parts = takeLine()[...].words()
                        let ids = (parts.first ?? "").pieces(",").map { String($0.trim()) }.filter { !$0.isEmpty }
                        let classes = parts.dropFirst().flatMap { $0.pieces(",") }.map { String($0.trim()) }.filter { !$0.isEmpty }
                        for id in ids {
                            classAssignments.append((id, classes))
                        }
                    case "style":
                        i = j
                        let text = takeLine()
                        let (id, declarations) = text[...].splitOnce(where: { $0.isWhitespace }) ?? (text[...], "")
                        styles.append((String(id.trim()), Style.parse(declarations)))
                    case "linkStyle":
                        i = j
                        let text = takeLine()
                        var (which, declarations) = text[...].splitOnce(where: { $0.isWhitespace }) ?? (text[...], "")
                        if let rest = declarations.trimStart().stripPrefix("interpolate") {
                            declarations = rest.trimStart().splitOnce(where: { $0.isWhitespace }).map { $0.1 } ?? ""
                        }
                        let style = Style.parse(declarations)
                        if which == "default" {
                            linkStyles.append((nil, style))
                        } else {
                            for index in which.pieces(",").compactMap({ Mermaid.unsigned($0.trim()) }) {
                                linkStyles.append((index, style))
                            }
                        }
                    case "click", "callback", "href":
                        _ = takeLine()
                    default:
                        try statement()
                    }
                }
                if !open.isEmpty {
                    throw Mermaid.error("subgraph without `end`", line())
                }
            }

            func openSubgraph(_ header: String) {
                let n = chart.subgraphs.count
                let h = header[...]
                var id: String
                let title: String
                if let open = h.find("[" as Unicode.Scalar), h.endsWith("]") {
                    let s = h.unicodeScalars
                    id = String(h.head(open).trim())
                    title = String(Mermaid.unquote(h.slice(s.index(after: open), s.index(before: s.endIndex))))
                } else if h.startsWith("\"") {
                    (id, title) = ("subGraph\(n)", String(Mermaid.unquote(h)))
                } else if h.isEmpty {
                    (id, title) = ("subGraph\(n)", "")
                } else if h.find(where: { $0.isWhitespace }) != nil {
                    // A title with spaces in it is no name: the subgraph gets one of its own.
                    (id, title) = ("subGraph\(n)", header)
                } else {
                    (id, title) = (header, header)
                }
                if id.isEmpty { id = "subGraph\(n)" }
                chart.subgraphs.append(Subgraph(id: id, title: Label.parse(title), parent: nil, dir: nil))
                open.append((n, []))
            }

            /// Nodes joined by edges: `A --> B & C -.-> D`.
            func statement() throws {
                let save = i
                let name = identifier()
                if starts("@{"), edgeNames.contains(where: { $0.sameScalars(name) }) {
                    let line = self.line()
                    guard let end = find("}" as Unicode.Scalar, from: i) else { throw Mermaid.error("unclosed `@{`", line) }
                    i = end + 1
                    return
                }
                i = save
                var left = try group()
                while let link = try self.link() {
                    let right = try group()
                    let label = link.label.map { Label.parse(Mermaid.unquote($0)) } ?? Label()
                    for a in left {
                        for b in right {
                            chart.edges.append(Edge(from: a, to: b, label: label, stroke: link.stroke, start: link.start, end: link.end,
                                                    length: link.length))
                        }
                    }
                    left = right
                }
                skipSpaces()
                switch peek() {
                case nil, "\n", ";": return
                case let c?: throw Mermaid.error("unexpected `\(c)`", line())
                }
            }

            func group() throws -> [String] {
                var ids = [try node()]
                while true {
                    skipSpaces()
                    guard peek() == "&" else { return ids }
                    i += 1
                    ids.append(try node())
                }
            }

            func node() throws -> String {
                skipSpaces()
                let id = identifier()
                if id.isEmpty {
                    let found = peek().map { "`\($0)`" } ?? "the end"
                    throw Mermaid.error("expected a node, found \(found)", line())
                }
                let index = mention(id)
                if let (shape, text) = try shape() {
                    chart.nodes[index].shape = shape
                    chart.nodes[index].label = Label.parse(text)
                } else if starts("@{") {
                    try attributes(index)
                }
                while starts(":::") {
                    i += 3
                    let name = identifier()
                    if !name.isEmpty { chart.nodes[index].classes.append(name) }
                }
                return id
            }

            /// A node's name: letters, digits, `_`, `.`, and `-` between them.
            func identifier() -> String {
                var end = i
                var k = i
                while k < text.count {
                    let c = text[k]
                    let next: Unicode.Scalar? = k + 1 < text.count ? text[k + 1] : nil
                    let first = k == i
                    let ok = c.isAlphanumeric || c == "_" || c == "$"
                        || (c == "." && !first && next?.isAlphanumeric == true)
                        || (c == "-" && !first && next.map { $0.isAlphanumeric || $0 == "_" } == true)
                    if !ok { break }
                    k += 1
                    end = k
                }
                let id = string(i, end)
                i = end
                return id
            }

            func mention(_ id: String) -> Int {
                if !open.isEmpty, !open[open.count - 1].named.contains(where: { $0.sameScalars(id) }) {
                    open[open.count - 1].named.append(id)
                }
                if let found = index[id.scalarKey] { return found }
                chart.nodes.append(Node(id: id, label: Label.plain(id), shape: .rect))
                index[id.scalarKey] = chart.nodes.count - 1
                return chart.nodes.count - 1
            }

            /// Openers of node shapes, longest first, with the closers each may end with.
            static let openers: [(opener: String, closers: [(closer: String, shape: NodeShape)])] = [
                ("(((", [(")))", .doubleCircle)]),
                ("((", [("))", .circle)]),
                ("([", [("])", .stadium)]),
                ("(", [(")", .round)]),
                ("[[", [("]]", .subroutine)]),
                ("[(", [(")]", .cylinder)]),
                ("[/", [("/]", .leanRight), ("\\]", .trapezoid)]),
                ("[\\", [("\\]", .leanLeft), ("/]", .invTrapezoid)]),
                ("[", [("]", .rect)]),
                ("{{", [("}}", .hexagon)]),
                ("{", [("}", .rhombus)]),
                (">", [("]", .asymmetric)]),
            ]

            /// A shape and the text in it, right after a node's name: `[text]`, `(text)`, `{{text}}`, `[/text\]`…
            func shape() throws -> (NodeShape, String)? {
                let line = self.line()
                guard let (opener, closers) = Self.openers.first(where: { starts($0.opener) }) else { return nil }
                let start = i + opener.unicodeScalars.count
                var q = start
                while q < text.count, text[q] == " " || text[q] == "\t" { q += 1 }
                if q < text.count, text[q] == "\"" {
                    // A quoted label runs to the next quote; the closer follows it.
                    guard let end = find("\"" as Unicode.Scalar, from: q + 1) else { throw Mermaid.error("unclosed quote", line) }
                    let label = string(q + 1, end)
                    var gap = end + 1
                    while gap < text.count, text[gap] == " " || text[gap] == "\t" { gap += 1 }
                    for (closer, shape) in closers where starts(closer, at: gap) {
                        i = gap + closer.unicodeScalars.count
                        return (shape, label)
                    }
                    throw Mermaid.error("expected `\(closers[0].closer)` after the label", line)
                }
                var found: (at: Int, length: Int, shape: NodeShape)?
                for (closer, shape) in closers {
                    if let at = find(closer, from: start), found.map({ at < $0.at }) ?? true {
                        found = (at, closer.unicodeScalars.count, shape)
                    }
                }
                guard let (at, length, shape) = found else { throw Mermaid.error("expected `\(closers[0].closer)`", line) }
                if text[start..<at].contains("\n") {
                    throw Mermaid.error("expected `\(closers[0].closer)` before the end of the line", line)
                }
                let label = string(start, at)
                i = at + length
                return (shape, label)
            }

            /// `@{ shape: diamond, label: "Text" }`.
            func attributes(_ index: Int) throws {
                let line = self.line()
                let bodyStart = i + 2
                var quoted = false
                var end: Int?
                var k = bodyStart
                while k < text.count {
                    if text[k] == "\"" {
                        quoted.toggle()
                    } else if text[k] == "}" && !quoted {
                        end = k
                        break
                    }
                    k += 1
                }
                guard let end else { throw Mermaid.error("unclosed `@{`", line) }
                let body = string(bodyStart, end)
                i = end + 1
                for pair in Flowchart.splitOutsideQuotes(body) {
                    guard let (key, raw) = pair[...].splitOnce(":") else { continue }
                    let value = Mermaid.unquote(raw.trim())
                    switch String(key.trim()) {
                    case "shape":
                        if let shape = NodeShape.named(value) { chart.nodes[index].shape = shape }
                    case "label":
                        chart.nodes[index].label = Label.parse(value)
                    default:
                        break
                    }
                }
            }

            /// An edge between two groups of nodes, with its label if it has one; nil (and nothing read) when what
            /// follows is not one.
            func link() throws -> Link? {
                let save = i
                skipSpaces()
                // An edge's own name (`e1@-->`) is not shown.
                var j = i
                while j < text.count, text[j].isAlphanumeric || text[j] == "_" { j += 1 }
                if j > i, self.at(j) == "@", "-=~<.".unicodeScalars.contains(self.at(j + 1)) {
                    edgeNames.append(string(i, j))
                    i = j + 1
                }
                let line = self.line()
                let base = i
                func at(_ k: Int) -> Unicode.Scalar { self.at(base + k) }
                func marker(_ c: Unicode.Scalar) -> Marker? {
                    switch c {
                    case ">": return .arrow
                    case "o": return .circle
                    case "x": return .cross
                    default: return nil
                    }
                }
                func bodyChar(_ c: Unicode.Scalar) -> Bool { c == "-" || c == "=" || c == "." }
                var start = Marker.none
                var k = 0
                if at(0) == "<" && bodyChar(at(1)) {
                    (start, k) = (.arrow, 1)
                } else if (at(0) == "o" || at(0) == "x") && bodyChar(at(1)) && (at(2) == at(1) || at(1) == "." || at(2) == ".") {
                    (start, k) = (at(0) == "o" ? .circle : .cross, 1)
                }
                var link = Link(stroke: .normal, start: start, end: .none, length: 1, label: nil)
                if start == .none && starts("~~~", at: base) {
                    k = 0
                    while at(k) == "~" { k += 1 }
                    link.stroke = .invisible
                    link.length = k - 2
                } else if at(k) == "-" && at(k + 1) == "." || at(k) == "." {
                    // Dotted: `-.-`, `-.->`, `-..->`, or `-. text .->`.
                    link.stroke = .dotted
                    var j = at(k) == "-" ? k + 1 : k
                    let dotsFrom = j
                    while at(j) == "." { j += 1 }
                    let dots = j - dotsFrom
                    if at(j) == "-" {
                        j += 1
                        if let m = marker(at(j)) {
                            link.end = m
                            j += 1
                        }
                        link.length = max(dots, 1)
                        k = j
                    } else if dots == 1 && (at(j) == " " || at(j) == "\t") {
                        guard let close = findClose(base, j, .dotted) else { throw Mermaid.error("unclosed dotted edge label", line) }
                        link.label = String(string(base + j, base + close.begin)[...].trim())
                        link.end = close.marker
                        link.length = close.length
                        k = close.end
                    } else {
                        i = save
                        return nil
                    }
                } else if at(k) == "-" || at(k) == "=" {
                    let c = at(k)
                    link.stroke = c == "=" ? .thick : .normal
                    var j = k
                    while at(j) == c { j += 1 }
                    let n = j - k
                    if n >= 2, let m = marker(at(j)) {
                        link.end = m
                        link.length = n - 1
                        k = j + 1
                    } else if n >= 3 {
                        link.length = n - 2
                        k = j
                    } else if n == 2 && (at(j) == " " || at(j) == "\t") {
                        guard let close = findClose(base, j, link.stroke) else { throw Mermaid.error("unclosed edge label", line) }
                        link.label = String(string(base + j, base + close.begin)[...].trim())
                        link.end = close.marker
                        link.length = close.length
                        k = close.end
                    } else {
                        i = save
                        return nil
                    }
                } else {
                    i = save
                    return nil
                }
                i += k
                skipSpaces()
                if peek() == "|" {
                    guard let end = find("|" as Unicode.Scalar, from: i + 1) else { throw Mermaid.error("unclosed `|` label", line) }
                    link.label = String(string(i + 1, end)[...].trim())
                    i = end + 1
                }
                return link
            }

            /// Where the label of an edge written `-- text -->` ends, counted from `base`: the start of the closing
            /// part, its end, the marker at the end and the length.
            func findClose(_ base: Int, _ from: Int, _ stroke: Stroke) -> (begin: Int, end: Int, marker: Marker, length: Int)? {
                func at(_ k: Int) -> Unicode.Scalar { self.at(base + k) }
                func marker(_ c: Unicode.Scalar) -> Marker? {
                    switch c {
                    case ">": return .arrow
                    case "o": return .circle
                    case "x": return .cross
                    default: return nil
                    }
                }
                var p = from
                while base + p < text.count {
                    if at(p) == "\n" { return nil }
                    if stroke == .dotted {
                        if at(p) == "." {
                            var j = p
                            while at(j) == "." { j += 1 }
                            if at(j) == "-" {
                                let begin = p > from && at(p - 1) == "-" ? p - 1 : p
                                let end = marker(at(j + 1))
                                return (begin, j + 1 + (end == nil ? 0 : 1), end ?? .none, j - p)
                            }
                        }
                    } else {
                        let c: Unicode.Scalar = stroke == .thick ? "=" : "-"
                        if at(p) == c && at(p + 1) == c {
                            var j = p
                            while at(j) == c { j += 1 }
                            let n = j - p
                            if let m = marker(at(j)) { return (p, j + 1, m, n - 1) }
                            if n >= 3 { return (p, j, .none, n - 2) }
                            p = j
                            continue
                        }
                    }
                    p += 1
                }
                return nil
            }

            func finish() -> Chart {
                // Subgraphs claim what they name, innermost (first closed) first; a subgraph named in another is in it.
                var ids: [[Unicode.Scalar]: Int] = [:]
                for (i, s) in chart.subgraphs.enumerated() { ids[s.id.scalarKey] = i }
                var owner: [[Unicode.Scalar]: Int] = [:]
                for (index, named) in closed {
                    for name in named {
                        if let child = ids[name.scalarKey] {
                            var k: Int? = index
                            var cycle = false
                            while let x = k {
                                if x == child {
                                    cycle = true
                                    break
                                }
                                k = chart.subgraphs[x].parent
                            }
                            if !cycle && chart.subgraphs[child].parent == nil && child != index {
                                chart.subgraphs[child].parent = index
                            }
                        } else if owner[name.scalarKey] == nil {
                            owner[name.scalarKey] = index
                            chart.subgraphs[index].nodes.append(name)
                        }
                    }
                }
                // A name that is a subgraph's stands for the subgraph, not for a node.
                chart.nodes.removeAll { ids[$0.id.scalarKey] != nil }
                // A style names a node into being.
                for (id, _) in styles where ids[id.scalarKey] == nil && !chart.nodes.contains(where: { $0.id.sameScalars(id) }) {
                    chart.nodes.append(Node(id: id, label: Label.plain(id), shape: .rect))
                }
                for (id, classes) in classAssignments {
                    if let n = chart.nodes.firstIndex(where: { $0.id.sameScalars(id) }) {
                        chart.nodes[n].classes += classes
                    } else if let s = ids[id.scalarKey] {
                        chart.subgraphs[s].classes += classes
                    }
                }
                for (id, style) in styles {
                    if let n = chart.nodes.firstIndex(where: { $0.id.sameScalars(id) }) {
                        chart.nodes[n].style.merge(style)
                    } else if let s = ids[id.scalarKey] {
                        chart.subgraphs[s].style.merge(style)
                    }
                }
                // An edge's own `linkStyle` replaces any before it, and `default` is for the edges without one.
                var own = [Bool](repeating: false, count: chart.edges.count)
                var fallback: Style?
                for (which, style) in linkStyles {
                    if let i = which {
                        if i < chart.edges.count {
                            chart.edges[i].style = style
                            own[i] = true
                        }
                    } else {
                        fallback = style
                    }
                }
                if let fallback {
                    for i in chart.edges.indices where !own[i] {
                        chart.edges[i].style = fallback
                    }
                }
                return chart
            }
        }

        /// Pieces between commas that stand outside quotes.
        static func splitOutsideQuotes(_ text: String) -> [String] {
            var out: [String] = []
            var current = String.UnicodeScalarView()
            var quoted = false
            for c in text.unicodeScalars {
                if c == "\"" {
                    quoted.toggle()
                    current.append(c)
                } else if (c == "," || c == "\n") && !quoted {
                    out.append(String(current))
                    current = String.UnicodeScalarView()
                } else {
                    current.append(c)
                }
            }
            out.append(String(current))
            return out.map { String($0[...].trim()) }.filter { !$0.isEmpty }
        }

        // MARK: - Drawing

        /// The measures of a flowchart, from the size of its text.
        struct Measures {
            var padX: CGFloat
            var padY: CGFloat
            var wrap: CGFloat
            var radius: CGFloat
            var stroke: CGFloat
            var edge: CGFloat
            var arrow: CGFloat

            init(_ f: CGFloat) {
                padX = f * 1.0
                padY = f * 0.6
                wrap = f * 12.5
                radius = f * 0.3
                stroke = 1
                edge = 1.3
                arrow = f * 0.6
            }
        }

        /// A node's size for its label.
        static func nodeSize(_ shape: NodeShape, _ block: Block, _ m: Measures) -> CGSize {
            let (bw, bh) = (block.w, block.h)
            let h = bh + 2 * m.padY
            switch shape {
            case .rect, .round: return CGSize(width: bw + 2 * m.padX, height: h)
            case .stadium: return CGSize(width: bw + 2 * m.padX + h * 0.5, height: h)
            case .subroutine: return CGSize(width: bw + 2 * m.padX + m.padX, height: h)
            case .cylinder:
                let w = bw + 2 * m.padX
                return CGSize(width: w, height: h + 2 * cylinderRY(w))
            case .circle:
                let d = hypot(bw, bh) + m.padY
                return CGSize(width: d, height: d)
            case .doubleCircle:
                let d = hypot(bw, bh) + m.padY + m.padY
                return CGSize(width: d, height: d)
            case .rhombus:
                let (w0, h0) = (bw + m.padX, bh + m.padY)
                let halfH = 1.15 * h0 + 0.12 * w0
                let halfW = max((w0 / 2) / (1 - h0 / (2 * halfH)), halfH)
                return CGSize(width: halfW * 2, height: halfH * 2)
            case .hexagon: return CGSize(width: bw + 2 * m.padX + h / 4, height: h)
            case .leanRight, .leanLeft: return CGSize(width: bw + 2 * m.padX + h * 0.4, height: h)
            case .trapezoid, .invTrapezoid: return CGSize(width: bw + 2 * m.padX + h * 0.5, height: h)
            case .asymmetric: return CGSize(width: bw + 2 * m.padX + h / 4, height: h)
            }
        }

        static func cylinderRY(_ w: CGFloat) -> CGFloat {
            (w / 2) / (2.5 + w / 50)
        }

        /// The corners of a polygonal shape in its rectangle.
        static func polygonPoints(_ shape: NodeShape, _ r: MermaidRect) -> [CGPoint]? {
            let (x0, y0, x1, y1) = (r.x, r.y, r.right, r.bottom)
            let (cx, cy, h) = (r.center.x, r.center.y, r.h)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            switch shape {
            case .rhombus: return [p(cx, y0), p(x1, cy), p(cx, y1), p(x0, cy)]
            case .hexagon:
                let m = h / 4
                return [p(x0 + m, y0), p(x1 - m, y0), p(x1, cy), p(x1 - m, y1), p(x0 + m, y1), p(x0, cy)]
            case .leanRight:
                let s = h * 0.4
                return [p(x0 + s, y0), p(x1, y0), p(x1 - s, y1), p(x0, y1)]
            case .leanLeft:
                let s = h * 0.4
                return [p(x0, y0), p(x1 - s, y0), p(x1, y1), p(x0 + s, y1)]
            case .trapezoid:
                let s = h * 0.4
                return [p(x0 + s, y0), p(x1 - s, y0), p(x1, y1), p(x0, y1)]
            case .invTrapezoid:
                let s = h * 0.4
                return [p(x0, y0), p(x1, y0), p(x1 - s, y1), p(x0 + s, y1)]
            case .asymmetric:
                let s = h / 4
                return [p(x0, y0), p(x1, y0), p(x1, y1), p(x0, y1), p(x0 + s, cy)]
            default:
                return nil
            }
        }

        /// A node's outline, for cutting edges where they meet it.
        static func outline(_ shape: NodeShape, _ r: MermaidRect, _ m: Measures) -> Outline {
            if let points = polygonPoints(shape, r) { return points }
            switch shape {
            case .round: return Shapes.roundedOutline(r, m.radius * 2.6)
            case .stadium: return Shapes.roundedOutline(r, r.h / 2)
            case .circle, .doubleCircle: return Shapes.ellipseOutline(r.center, r.w / 2, r.h / 2)
            default: return Shapes.roundedOutline(r, m.radius)
            }
        }

        /// The shapes of a node in its rectangle.
        static func nodeShapes(_ shape: NodeShape, _ r: MermaidRect, _ fill: MermaidPaint, _ stroke: MermaidPaint, _ width: CGFloat,
                               _ dash: [CGFloat], _ m: Measures, _ out: inout [MermaidShape]) {
            let start = out.count
            if let points = polygonPoints(shape, r) {
                out.append(.polygon(points, fill, stroke, width))
            } else {
                switch shape {
                case .round: out.append(.rect(r, m.radius * 2.6, fill, stroke, width))
                case .stadium: out.append(.rect(r, r.h / 2, fill, stroke, width))
                case .subroutine:
                    out.append(.rect(r, 0, fill, stroke, width))
                    let inset = m.padX * 0.5
                    for x in [r.x + inset, r.right - inset] {
                        out.append(.line(CGPoint(x: x, y: r.y), CGPoint(x: x, y: r.bottom), stroke, width))
                    }
                case .cylinder:
                    let ry = cylinderRY(r.w)
                    let (x0, x1, top, bottom) = (r.x, r.right, r.y + ry, r.bottom - ry)
                    var body: [MermaidPathOp] = [.move(CGPoint(x: x0, y: top))]
                    body += halfEllipse(CGPoint(x: x0, y: top), CGPoint(x: x1, y: top), -ry)
                    body.append(.line(CGPoint(x: x1, y: bottom)))
                    body += halfEllipse(CGPoint(x: x1, y: bottom), CGPoint(x: x0, y: bottom), ry)
                    body.append(.close)
                    out.append(.path(body, fill, stroke, width))
                    var lip: [MermaidPathOp] = [.move(CGPoint(x: x0, y: top))]
                    lip += halfEllipse(CGPoint(x: x0, y: top), CGPoint(x: x1, y: top), ry)
                    out.append(.path(lip, .none, stroke, width))
                case .circle:
                    out.append(.ellipse(r.center, r.w / 2, r.h / 2, fill, stroke, width))
                case .doubleCircle:
                    let gap = m.padY * 0.6
                    out.append(.ellipse(r.center, r.w / 2, r.h / 2, fill, stroke, width))
                    out.append(.ellipse(r.center, r.w / 2 - gap, r.h / 2 - gap, .none, stroke, width))
                default:
                    out.append(.rect(r, m.radius, fill, stroke, width))
                }
            }
            for k in start..<out.count { out[k].dash = dash }
        }

        /// Half an ellipse from `a` to `b` (level with each other), bulging by `bulge` (down when positive), as two
        /// quarter curves.
        static func halfEllipse(_ a: CGPoint, _ b: CGPoint, _ bulge: CGFloat) -> [MermaidPathOp] {
            let k: CGFloat = 0.552_284_8
            let (cx, rx) = ((a.x + b.x) / 2, (b.x - a.x) / 2)
            let mid = CGPoint(x: cx, y: a.y + bulge)
            return [
                .cubic(CGPoint(x: a.x, y: a.y + bulge * k), CGPoint(x: cx - rx * k, y: mid.y), mid),
                .cubic(CGPoint(x: cx + rx * k, y: mid.y), CGPoint(x: b.x, y: b.y + bulge * k), b),
            ]
        }

        /// Where a node's label is centred: lower in a cylinder, under its lid.
        static func labelCenter(_ shape: NodeShape, _ r: MermaidRect) -> CGPoint {
            let c = r.center
            return shape == .cylinder ? CGPoint(x: c.x, y: c.y + cylinderRY(r.w) * 0.5) : c
        }

        /// The style of a node or subgraph: `default` (which subgraphs are not given), then its classes, then its
        /// own.
        static func resolved(_ classes: [String], _ own: Style, _ defs: [ClassDef]) -> Style {
            var style = Style()
            for def in defs where def.name.sameScalars("default") {
                style.merge(def.style)
            }
            for name in classes {
                for def in defs where def.name.sameScalars(name) {
                    style.merge(def.style)
                }
            }
            style.merge(own)
            return style
        }

        static func draw(_ chart: Chart, _ title: String?, _ fonts: Fonts) -> MermaidDiagram {
            let f = fonts.size
            let m = Measures(f)
            var nodeIndex: [[Unicode.Scalar]: Int] = [:]
            for (i, n) in chart.nodes.enumerated() { nodeIndex[n.id.scalarKey] = i }
            var clusterIndex: [[Unicode.Scalar]: Int] = [:]
            for (i, s) in chart.subgraphs.enumerated() { clusterIndex[s.id.scalarKey] = i }
            var membership = [Int?](repeating: nil, count: chart.nodes.count)
            for (s, sub) in chart.subgraphs.enumerated() {
                for id in sub.nodes {
                    if let n = nodeIndex[id.scalarKey] { membership[n] = s }
                }
            }

            let nodeStyles = chart.nodes.map { resolved($0.classes, $0.style, chart.classDefs) }
            let blocks = zip(chart.nodes, nodeStyles).map { n, s in fonts.lay(styled(n.label, s), f, s.bold ?? false, m.wrap) }
            let titles = chart.subgraphs.map { fonts.lay($0.title, f, false, m.wrap * 1.5) }
            let edgeBlocks = chart.edges.map { fonts.lay($0.label, f * 0.92, false, m.wrap) }
            let labelPad = (x: f * 0.3, y: f * 0.12)

            func endOf(_ id: String) -> Layered.End? {
                if let c = clusterIndex[id.scalarKey] { return .cluster(c) }
                return nodeIndex[id.scalarKey].map { .node($0) }
            }
            var graph = Layered.Graph(
                dir: chart.dir, nodeSep: f * 3, rankSep: f * 3, edgeSep: f * 1.2, loopSize: f * 1.35,
                nodes: chart.nodes.indices.map { i in
                    let size = nodeSize(chart.nodes[i].shape, blocks[i], m)
                    return Layered.Node(w: size.width, h: size.height, cluster: membership[i])
                },
                edges: [],
                clusters: chart.subgraphs.indices.map { i in
                    let s = chart.subgraphs[i]
                    return Layered.Cluster(parent: s.parent, dir: s.dir, title: CGSize(width: titles[i].w, height: titles[i].h), pad: f * 0.9)
                })
            var drawnEdges: [Int] = []
            for (i, e) in chart.edges.enumerated() {
                guard let from = endOf(e.from), let to = endOf(e.to) else { continue }
                let block = edgeBlocks[i]
                let label = block.isEmpty ? nil : CGSize(width: block.w + 2 * labelPad.x, height: block.h + 2 * labelPad.y)
                graph.edges.append(Layered.Edge(from: from, to: to, minlen: e.length, weight: 1, label: label))
                drawnEdges.append(i)
            }
            let placed = Layered.layout(graph)

            var out: [MermaidShape] = []
            // Clusters, outermost first.
            func depth(_ start: Int) -> Int {
                var (s, d) = (start, 0)
                while let p = chart.subgraphs[s].parent {
                    d += 1
                    s = p
                    if d > chart.subgraphs.count { break }
                }
                return d
            }
            let defs = chart.classDefs.filter { $0.name != "default" }
            let routes = placed.edges.map(\.points)
            for s in Layered.stableOrder(Array(chart.subgraphs.indices), by: depth) {
                let r = placed.clusters[s]
                let style = resolved(chart.subgraphs[s].classes, chart.subgraphs[s].style, defs)
                let fill = style.fill ?? .role(.clusterFill)
                out.append(MermaidShape.rect(r, m.radius, fill, style.stroke ?? .role(.clusterStroke), style.strokeWidth ?? m.stroke)
                    .dashed(style.dash ?? []))
                let color = style.color ?? Shapes.textOn(fill) ?? .role(.text)
                let top = r.y + Layered.titleTop(f * 0.9)
                let x = Shapes.titleX(r, titles[s].w, titles[s].h, top, f * 0.9, routes)
                titles[s].draw(x, top, .middle, color, into: &out)
            }

            // Edges, cut where they meet what they join.
            func outlineOf(_ end: Layered.End) -> Outline {
                switch end {
                case .node(let n): return outline(chart.nodes[n].shape, placed.nodes[n], m)
                case .cluster(let c): return Shapes.rectOutline(placed.clusters[c])
                }
            }
            var labels: [(edge: Int, at: CGPoint)] = []
            for (k, i) in drawnEdges.enumerated() {
                let e = chart.edges[i]
                let route = placed.edges[k]
                if route.points.count < 2 || e.stroke == .invisible { continue }
                let ge = graph.edges[k]
                var points = route.points
                Shapes.clipStart(&points, outlineOf(ge.from))
                Shapes.clipEnd(&points, outlineOf(ge.to))
                let paint = e.style.stroke ?? .role(.edge)
                let width = e.style.strokeWidth ?? (e.stroke == .thick ? 3 : m.edge)
                let dash = e.style.dash ?? (e.stroke == .dotted ? [3, 3] : [])
                edgeShapes(points, e.start, e.end, paint, width, dash, m.arrow, &out)
                if let at = route.label, !edgeBlocks[i].isEmpty {
                    labels.append((i, at))
                }
            }

            for (i, n) in chart.nodes.enumerated() {
                let r = placed.nodes[i]
                let style = nodeStyles[i]
                let fill = style.fill ?? .role(.nodeFill)
                let stroke = style.stroke ?? .role(.nodeStroke)
                nodeShapes(n.shape, r, fill, stroke, style.strokeWidth ?? m.stroke, style.dash ?? [], m, &out)
                let color = style.color ?? Shapes.textOn(fill) ?? .role(.text)
                let c = labelCenter(n.shape, r)
                let block = blocks[i]
                block.draw(c.x, c.y - block.h / 2, .middle, color, into: &out)
            }

            for (i, at) in labels {
                let block = edgeBlocks[i]
                let r = MermaidRect.centered(at, block.w + 2 * labelPad.x, block.h + 2 * labelPad.y)
                out.append(.rect(r, 2, .role(.edgeLabelBackground), .none, 0))
                let color = chart.edges[i].style.color ?? .role(.text)
                block.draw(at.x, at.y - block.h / 2, .middle, color, into: &out)
            }
            titled(&out, title, fonts)
            return MermaidDiagram(width: placed.width, height: placed.height, shapes: out)
        }

        /// A label in italics where its style says so (`font-style:italic`).
        static func styled(_ label: Label, _ style: Style) -> Label {
            var label = label
            if style.italic == true {
                for l in label.lines.indices {
                    for s in label.lines[l].indices { label.lines[l][s].italic = true }
                }
            }
            return label
        }

        /// An edge through `points` (already cut at its ends), with its markers.
        static func edgeShapes(_ points: [CGPoint], _ start: Marker, _ end: Marker, _ paint: MermaidPaint, _ width: CGFloat,
                               _ dash: [CGFloat], _ arrow: CGFloat, _ out: inout [MermaidShape]) {
            guard points.count >= 2 else { return }
            var line = points
            let n = line.count
            let endDir = Shapes.direction(points[n - 2], points[n - 1])
            let startDir = Shapes.direction(points[1], points[0])
            let size = arrow * min(0.85 + width * 0.12, 1.4)
            Shapes.shortenEnd(&line, end.inset(size))
            Shapes.shortenStart(&line, start.inset(size))
            out.append(MermaidShape.path(Shapes.basis(line), .none, paint, width).dashed(dash))
            Shapes.marker(end, points[n - 1], endDir, size, paint, width, &out)
            Shapes.marker(start, points[0], startDir, size, paint, width, &out)
        }

        /// A title above everything drawn, when the diagram has one.
        static func titled(_ out: inout [MermaidShape], _ title: String?, _ fonts: Fonts) {
            guard let title, !title[...].trim().isEmpty else { return }
            let size = (fonts.size * 1.2).rounded()
            let block = fonts.lay(Label.parse(title), size, true, nil)
            let bounds = Shapes.bounds(out) ?? .zero
            block.draw(bounds.center.x, bounds.y - block.h - fonts.size * 0.8, .middle, .role(.text), into: &out)
        }
    }
}
