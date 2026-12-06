import CoreGraphics
import Foundation

// Class diagrams: classes with their attributes and methods, annotations and generics, the relations between them
// with cardinalities and labels, namespaces and notes, laid out in layers. The Rust port is `mermaid/class.rs`.

extension Mermaid {
    enum ClassDiagram {
        /// What stands at one end of a relation.
        enum Head {
            case none
            /// `<|` or `|>`: inheritance, or realization on a dashed line.
            case triangle
            /// `*`: composition.
            case diamond
            /// `o`: aggregation.
            case hollowDiamond
            /// `<` or `>`: association, or dependency on a dashed line.
            case arrow
            /// `()`: a provided interface.
            case lollipop

            var marker: Marker {
                switch self {
                case .none: return .none
                case .triangle: return .triangle
                case .diamond: return .diamond
                case .hollowDiamond: return .hollowDiamond
                case .arrow: return .arrow
                case .lollipop: return .lollipop
                }
            }
        }

        /// An attribute or method as it is shown.
        struct Member: Equatable {
            var text: String
            /// `*`: abstract, shown in italics.
            var isAbstract: Bool
            /// `$`: static, shown underlined.
            var isStatic: Bool
        }

        struct Class {
            var id: String
            /// Shown in place of the id (`class A["…"]`).
            var label: String?
            /// The type parameter (`class Box~T~`).
            var generic: String?
            var annotations: [String] = []
            var attributes: [Member] = []
            var methods: [Member] = []
            var namespace: Int?
            var classes: [String] = []
            var style = Style()

            /// The name as shown: the label or the id, with its type parameter.
            var name: String {
                let name = label ?? id
                guard let generic else { return name }
                return "\(name)<\(ClassDiagram.generics(generic))>"
            }
        }

        struct Relation {
            var from: String
            var to: String
            var start: Head
            var end: Head
            var dashed: Bool
            var label: String
            /// Cardinalities, written beside each end (`"1" --> "*"`).
            var fromCard: String
            var toCard: String
        }

        struct Note {
            var text: String
            /// The class it is attached to (`note for X`).
            var forClass: String?
        }

        /// A class diagram as it reads.
        struct Diagram {
            var dir: Layered.Dir = .down
            var classes: [Class] = []
            var relations: [Relation] = []
            var notes: [Note] = []
            var namespaces: [String] = []
            var classDefs: [Flowchart.ClassDef] = []
        }

        static func layout(_ source: Source, _ fonts: Fonts) throws -> MermaidDiagram {
            draw(try parse(source), source.title, fonts)
        }

        // MARK: - Reading

        static func parse(_ source: Source) throws -> Diagram {
            let (rest, lines) = source.body()
            let reader = Reader()
            if !rest.isEmpty {
                try reader.line(rest[...], source.keyword()?.line ?? 1)
            }
            for (number, line) in lines {
                try reader.line(line[...], number)
            }
            if let body = reader.body {
                throw Mermaid.error("this class's `{` is never closed", body.line)
            }
            return reader.d
        }

        final class Reader {
            var d = Diagram()
            var index: [[Unicode.Scalar]: Int] = [:]
            var namespaces: [Int] = []
            /// The class whose `{ … }` is open, and the line it opened on.
            var body: (class: Int, line: Int)?

            func classIndex(_ id: String) -> Int {
                if let i = index[id.scalarKey] { return i }
                let i = d.classes.count
                d.classes.append(Class(id: id, namespace: namespaces.last))
                index[id.scalarKey] = i
                return i
            }

            /// The class named by a reference, made when it is new, its type kept when it has none yet.
            func named(_ id: String, _ generic: String?) -> Int {
                let i = classIndex(id)
                if d.classes[i].generic == nil {
                    d.classes[i].generic = generic
                }
                return i
            }

            func line(_ text: Substring, _ number: Int) throws {
                let t = text.trim()
                if t.isEmpty { return }
                if let open = body {
                    if let i = t.find("}" as Unicode.Scalar) {
                        member(open.class, t.head(i))
                        body = nil
                    } else {
                        member(open.class, t)
                    }
                    return
                }
                if t == "}" {
                    _ = namespaces.popLast()
                    return
                }
                let (word, rest) = t.find(where: { $0.isWhitespace }).map { (t.head($0), t.tail($0).trim()) } ?? (t, "")
                switch word {
                case "direction":
                    guard let dir = Layered.Dir.parse(rest) else { throw Mermaid.error("unknown direction `\(rest)`", number) }
                    d.dir = dir
                case "namespace":
                    let name = rest.trimEnd("{" as Unicode.Scalar).trim()
                    d.namespaces.append(String(name.stripPrefix("`").flatMap { $0.stripSuffix("`") } ?? name))
                    namespaces.append(d.namespaces.count - 1)
                case "class":
                    try declaration(rest, number)
                case "note":
                    var forClass: String?
                    var note = rest
                    if let after = rest.stripPrefix("for ") {
                        guard let (id, generic, text) = ClassDiagram.readName(after) else {
                            throw Mermaid.error("expected a class after `note for`", number)
                        }
                        _ = named(id, generic)
                        forClass = id
                        note = text.trim()
                    }
                    d.notes.append(Note(text: String(Mermaid.unquote(note)).replacingScalars("\\n", with: "\n"), forClass: forClass))
                case "style":
                    let (id, declarations) = rest.splitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    let i = classIndex(String(id))
                    d.classes[i].style.merge(Style.parse(declarations))
                case "classDef":
                    let (names, declarations) = rest.splitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    let style = Style.parse(declarations)
                    for name in names.pieces(",").map({ $0.trim() }) where !name.isEmpty {
                        d.classDefs.append(Flowchart.ClassDef(name: String(name), style: style))
                    }
                case "cssClass":
                    let (ids, name) = rest.rsplitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    for id in Mermaid.unquote(ids.trim()).pieces(",").map({ $0.trim() }) where !id.isEmpty {
                        let i = classIndex(String(id))
                        d.classes[i].classes.append(String(name.trim()))
                    }
                case "click", "link", "callback":
                    break
                default:
                    if t.startsWith("<<") {
                        guard let close = t.find(">>") else { throw Mermaid.error("expected `>>` after the annotation", number) }
                        guard let (id, generic, _) = ClassDiagram.readName(t.tail(close, plus: 2)) else {
                            throw Mermaid.error("expected a class after the annotation", number)
                        }
                        let i = named(id, generic)
                        d.classes[i].annotations.append(String(t.tail(t.startIndex, plus: 2).head(close).trim()))
                    } else {
                        try relationOrMember(t, number)
                    }
                }
            }

            /// `class Name~T~["label"]:::style { members }`.
            func declaration(_ text: Substring, _ number: Int) throws {
                guard let (id, generic, after) = ClassDiagram.readName(text) else {
                    throw Mermaid.error("expected a class name after `class`", number)
                }
                let i = named(id, generic)
                if let namespace = namespaces.last {
                    d.classes[i].namespace = namespace
                }
                var rest = after.trimStart()
                if let after = rest.stripPrefix("[") {
                    guard let close = after.find("]" as Unicode.Scalar) else { throw Mermaid.error("expected `]` after the label", number) }
                    d.classes[i].label = String(Mermaid.unquote(after.head(close).trim()))
                    rest = after.after(close).trimStart()
                }
                if let after = rest.stripPrefix(":::") {
                    let end = after.find(where: { $0.isWhitespace || $0 == "{" }) ?? after.endIndex
                    d.classes[i].classes.append(String(after.head(end)))
                    rest = after.tail(end).trimStart()
                }
                if let after = rest.stripPrefix("{") {
                    if let close = after.find("}" as Unicode.Scalar) {
                        member(i, after.head(close))
                    } else {
                        member(i, after)
                        body = (i, number)
                    }
                } else if !rest.isEmpty {
                    throw Mermaid.error("unexpected `\(rest)` after the class", number)
                }
            }

            /// A line of a class's body: an annotation, a method or an attribute.
            func member(_ class: Int, _ text: Substring) {
                let t = text.trim()
                if t.isEmpty { return }
                if let inner = t.stripPrefix("<<").flatMap({ $0.stripSuffix(">>") }) {
                    d.classes[`class`].annotations.append(String(inner.trim()))
                } else if let i = t.find(")" as Unicode.Scalar), i > t.startIndex {
                    d.classes[`class`].methods.append(ClassDiagram.method(t))
                } else {
                    d.classes[`class`].attributes.append(ClassDiagram.attribute(t))
                }
            }

            func relationOrMember(_ t: Substring, _ number: Int) throws {
                let (head, label) = ClassDiagram.colon(t).map { (t.head($0), Optional(t.after($0).trim())) } ?? (t, nil)
                guard let (at, dashed) = ClassDiagram.lineToken(head) else {
                    // `Class : member`, or a class on its own.
                    guard let (id, generic, rest) = ClassDiagram.readName(head), rest.trim().isEmpty else {
                        throw Mermaid.error("unknown statement `\(t)`", number)
                    }
                    let i = named(id, generic)
                    if let member = label {
                        if member.startsWith("::") {
                            // `Class:::style`.
                            d.classes[i].classes.append(String(member.tail(member.startIndex, plus: 2).trim()))
                        } else {
                            self.member(i, member)
                        }
                    }
                    return
                }
                let (left, start) = ClassDiagram.leftHead(head.head(at).trimEnd())
                let (right, end) = ClassDiagram.rightHead(head.tail(at, plus: 2).trimStart())
                let (fromText, fromCard) = ClassDiagram.cardAfter(left.trimEnd())
                let (toText, toCard) = ClassDiagram.cardBefore(right.trimStart())
                func side(_ text: Substring) throws -> (id: String, generic: String?) {
                    guard let (id, generic, rest) = ClassDiagram.readName(text), rest.trim().isEmpty else {
                        throw Mermaid.error("expected a class, found `\(text.trim())`", number)
                    }
                    return (id, generic)
                }
                let from = try side(fromText)
                let to = try side(toText)
                _ = named(from.id, from.generic)
                _ = named(to.id, to.generic)
                d.relations.append(Relation(from: from.id, to: to.id, start: start, end: end, dashed: dashed,
                                            label: label.map { String(Mermaid.unquote($0)) } ?? "", fromCard: fromCard, toCard: toCard))
            }
        }

        /// Whether `c` can be part of a class's name.
        static func isNameScalar(_ c: Unicode.Scalar) -> Bool {
            !c.isWhitespace && !"~[]{}:\"'<>*()|,;`".unicodeScalars.contains(c)
        }

        /// A class's name at the start of `text` (in backticks, or plain, with its `~type~`): the id, the type, and
        /// what follows.
        static func readName(_ text: Substring) -> (id: String, generic: String?, rest: Substring)? {
            let text = text.trimStart()
            let id: String
            var rest: Substring
            if let quoted = text.stripPrefix("`") {
                guard let close = quoted.find("`" as Unicode.Scalar) else { return nil }
                id = String(quoted.head(close))
                rest = quoted.after(close)
            } else {
                let end = text.find(where: { !isNameScalar($0) }) ?? text.endIndex
                id = String(text.head(end))
                rest = text.tail(end)
            }
            if id.isEmpty { return nil }
            var generic: String?
            if let after = rest.stripPrefix("~") {
                guard let close = after.find("~" as Unicode.Scalar) else { return nil }
                generic = String(after.head(close))
                rest = after.after(close)
            }
            return (id, generic, rest)
        }

        /// Where the first `:` in `text` outside double quotes stands.
        static func colon(_ text: Substring) -> String.Index? {
            let scalars = text.unicodeScalars
            var quoted = false
            var i = scalars.startIndex
            while i < scalars.endIndex {
                if scalars[i] == "\"" {
                    quoted.toggle()
                } else if scalars[i] == ":" && !quoted {
                    return i
                }
                i = scalars.index(after: i)
            }
            return nil
        }

        /// The line of a relation (`--` or `..`) outside double quotes: where it starts, and whether it is dashed.
        static func lineToken(_ text: Substring) -> (at: String.Index, dashed: Bool)? {
            let scalars = text.unicodeScalars
            var quoted = false
            var i = scalars.startIndex
            while i < scalars.endIndex {
                let c = scalars[i]
                let next = scalars.index(after: i)
                if c == "\"" {
                    quoted.toggle()
                } else if (c == "-" || c == "."), !quoted, next < scalars.endIndex, scalars[next] == c {
                    return (i, c == ".")
                }
                i = next
            }
            return nil
        }

        /// The head written just before the line (`<|`, `*`, `o`, `<`, `()`), and what comes before it.
        static func leftHead(_ text: Substring) -> (Substring, Head) {
            let tokens: [(String, Head)] = [("<|", .triangle), ("()", .lollipop), ("*", .diamond), ("<", .arrow)]
            for (token, head) in tokens {
                if let rest = text.stripSuffix(token) { return (rest, head) }
            }
            // `o` only on its own, so that a name may end in it.
            if let rest = text.stripSuffix("o"), rest.isEmpty || rest.endsWith(where: { $0.isWhitespace || $0 == "\"" }) {
                return (rest, .hollowDiamond)
            }
            return (text, .none)
        }

        /// The head written just after the line (`|>`, `*`, `o`, `>`, `()`), and what comes after it.
        static func rightHead(_ text: Substring) -> (Substring, Head) {
            let tokens: [(String, Head)] = [("|>", .triangle), ("()", .lollipop), ("*", .diamond), (">", .arrow)]
            for (token, head) in tokens {
                if let rest = text.stripPrefix(token) { return (rest, head) }
            }
            if let rest = text.stripPrefix("o"), rest.isEmpty || rest.startsWith(where: { $0.isWhitespace || $0 == "\"" }) {
                return (rest, .hollowDiamond)
            }
            return (text, .none)
        }

        /// A quoted cardinality at the end of `text`, and what comes before it.
        static func cardAfter(_ text: Substring) -> (Substring, String) {
            if let inner = text.stripSuffix("\""), let open = inner.rfind("\"" as Unicode.Scalar) {
                return (inner.head(open), String(inner.after(open)))
            }
            return (text, "")
        }

        /// A quoted cardinality at the start of `text`, and what comes after it.
        static func cardBefore(_ text: Substring) -> (Substring, String) {
            if let inner = text.stripPrefix("\""), let close = inner.find("\"" as Unicode.Scalar) {
                return (inner.after(close), String(inner.head(close)))
            }
            return (text, "")
        }

        /// `~` pairs as angle brackets, outermost first, in each piece between commas; two neighbouring pieces with
        /// one `~` each are one type (`Map~K, V~`).
        static func generics(_ text: String) -> String {
            var sets: [String] = []
            for (i, piece) in text[...].pieces(",").enumerated() {
                if i > 0 { sets.append(",") }
                sets.append(String(piece))
            }
            func tildes(_ s: String) -> Int { s.unicodeScalars.filter { $0 == "~" }.count }
            var out: [String] = []
            var i = 0
            while i < sets.count {
                var set = sets[i]
                if set == ",", i > 0, i + 1 < sets.count, tildes(sets[i - 1]) == 1, tildes(sets[i + 1]) == 1 {
                    set = sets[i - 1] + "," + sets[i + 1]
                    _ = out.popLast()
                    i += 1
                }
                out.append(pairs(set))
                i += 1
            }
            return out.joined()
        }

        private static func pairs(_ set: String) -> String {
            var chars = Array(set.unicodeScalars)
            let count = chars.filter { $0 == "~" }.count
            if count <= 1 { return set }
            // An odd count that starts with `~` keeps that one.
            let skip = count % 2 == 1 && chars.first == "~" ? 1 : 0
            while true {
                guard let a = chars[skip...].firstIndex(of: "~"), let b = chars.lastIndex(of: "~"), a < b else { break }
                chars[a] = "<"
                chars[b] = ">"
            }
            return String(scalars: chars[...])
        }

        /// A member's visibility mark (`+ - # ~`), if it starts with one, and the rest.
        static func visibility(_ text: Substring) -> (Substring, Substring) {
            guard let c = text.firstScalar, "+-#~".unicodeScalars.contains(c) else { return ("", text) }
            let i = text.unicodeScalars.index(after: text.startIndex)
            return (text.head(i), text.tail(i))
        }

        /// `+name(parameters) return` with `*` (abstract) or `$` (static) after the brackets or at the end.
        static func method(_ text: Substring) -> Member {
            let (vis, rest) = visibility(text)
            var member = Member(text: String(text), isAbstract: false, isStatic: false)
            guard let close = rest.rfind(")" as Unicode.Scalar) else { return member }
            guard let open = rest.head(close).rfind("(" as Unicode.Scalar), open > rest.startIndex else { return member }
            let name = rest.head(open)
            let parameters = rest.slice(rest.unicodeScalars.index(after: open), close).trim()
            var after = rest.after(close)
            var classifier: Unicode.Scalar?
            if let c = after.firstScalar, c == "$" || c == "*" {
                classifier = c
                after = after.tail(after.startIndex, plus: 1)
            }
            var returns = after.trim()
            if classifier == nil, let c = returns.lastScalar, c == "$" || c == "*" {
                classifier = c
                returns = returns.head(returns.unicodeScalars.index(before: returns.endIndex)).trimEnd()
            }
            member.text = "\(vis)\(generics(String(name)))(\(generics(String(parameters))))"
            if !returns.isEmpty {
                member.text += " : \(generics(String(returns)))"
            }
            member.isAbstract = classifier == "*"
            member.isStatic = classifier == "$"
            return member
        }

        /// `+Type name`, with `*` or `$` at the end.
        static func attribute(_ text: Substring) -> Member {
            let (vis, rest) = visibility(text)
            var body = rest
            var classifier: Unicode.Scalar?
            if let c = rest.lastScalar, c == "$" || c == "*" {
                body = rest.head(rest.unicodeScalars.index(before: rest.endIndex))
                classifier = c
            }
            return Member(text: "\(vis)\(generics(String(body)))", isAbstract: classifier == "*", isStatic: classifier == "$")
        }

        // MARK: - Drawing

        /// A class's text, laid out, and the heights of its parts.
        struct Boxed {
            var header: [Block]
            var attributes: [(block: Block, underline: Bool)]
            var methods: [(block: Block, underline: Bool)]
            var headerH: CGFloat
            var attributesH: CGFloat
            var methodsH: CGFloat
            var w: CGFloat
        }

        static func boxed(_ c: Class, _ fonts: Fonts, _ style: Style) -> Boxed {
            let f = fonts.size
            var header = c.annotations.map { fonts.lay(Label.plain("«\($0)»"), f * 0.85, false, nil) }
            var name = Label.plain(c.name)
            if style.italic == true {
                for l in name.lines.indices {
                    for s in name.lines[l].indices { name.lines[l][s].italic = true }
                }
            }
            header.append(fonts.lay(name, f, style.bold ?? true, nil))
            func lay(_ members: [Member]) -> [(block: Block, underline: Bool)] {
                members.map { m in
                    let label = Label(lines: [[Span(text: m.text, bold: false, italic: m.isAbstract)]])
                    return (fonts.lay(label, f, false, nil), m.isStatic)
                }
            }
            let attributes = lay(c.attributes)
            let methods = lay(c.methods)
            let padY = f * 0.45
            let headerH = header.reduce(0) { $0 + $1.h } + padY * 2
            func compartment(_ blocks: [(block: Block, underline: Bool)]) -> CGFloat {
                max(blocks.reduce(0) { $0 + $1.block.h } + f * 0.7, f * 0.8)
            }
            let shown = !attributes.isEmpty || !methods.isEmpty
            let attributesH = shown ? compartment(attributes) : 0
            let methodsH = shown ? compartment(methods) : 0
            let widest = (header.map(\.w) + (attributes + methods).map(\.block.w)).reduce(0, max)
            return Boxed(header: header, attributes: attributes, methods: methods, headerH: headerH, attributesH: attributesH,
                         methodsH: methodsH, w: max(widest + f * 1.6, f * 5))
        }

        static func draw(_ d: Diagram, _ title: String?, _ fonts: Fonts) -> MermaidDiagram {
            let f = fonts.size
            let m = Flowchart.Measures(f)
            let styles = d.classes.map { Flowchart.resolved($0.classes, $0.style, d.classDefs) }
            let boxes = zip(d.classes, styles).map { boxed($0, fonts, $1) }
            let notes = d.notes.map { fonts.lay(Label.parse($0.text.replacingScalars("\n", with: "<br>")), f * 0.92, false, m.wrap * 1.2) }
            let titles = d.namespaces.map { fonts.lay(Label.plain($0), f, false, m.wrap * 1.5) }
            let labels = d.relations.map { fonts.lay(Label.parse($0.label), f * 0.92, false, m.wrap) }
            let labelPad = (x: f * 0.3, y: f * 0.12)
            let notePad = (x: f * 0.7, y: f * 0.5)
            let n = d.classes.count

            var graph = Layered.Graph(
                dir: d.dir, nodeSep: f * 2.5, rankSep: f * 2.6, edgeSep: f * 1.2, loopSize: f * 1.2, nodes: [], edges: [],
                clusters: titles.map { Layered.Cluster(parent: nil, dir: nil, title: CGSize(width: $0.w, height: $0.h), pad: f * 0.9) })
            for (c, b) in zip(d.classes, boxes) {
                graph.nodes.append(Layered.Node(w: b.w, h: b.headerH + b.attributesH + b.methodsH, cluster: c.namespace))
            }
            for block in notes {
                graph.nodes.append(Layered.Node(w: block.w + notePad.x * 2, h: block.h + notePad.y * 2, cluster: nil))
            }
            var index: [[Unicode.Scalar]: Int] = [:]
            for (i, c) in d.classes.enumerated() { index[c.id.scalarKey] = i }
            // The relation each edge draws; none for the links of notes to their classes.
            var relationOf: [Int?] = []
            for (k, r) in d.relations.enumerated() {
                guard let a = index[r.from.scalarKey], let b = index[r.to.scalarKey] else { continue }
                let label = labels[k].isEmpty ? nil : CGSize(width: labels[k].w + 2 * labelPad.x, height: labels[k].h + 2 * labelPad.y)
                graph.edges.append(Layered.Edge(from: .node(a), to: .node(b), minlen: 1, weight: 1, label: label))
                relationOf.append(k)
            }
            for (k, note) in d.notes.enumerated() {
                guard let id = note.forClass, let c = index[id.scalarKey] else { continue }
                graph.edges.append(Layered.Edge(from: .node(n + k), to: .node(c), minlen: 1, weight: 1, label: nil))
                relationOf.append(nil)
            }
            let placed = Layered.layout(graph)
            var out: [MermaidShape] = []

            let routes = placed.edges.map(\.points)
            for (s, r) in placed.clusters.enumerated() {
                out.append(.rect(r, m.radius, .role(.clusterFill), .role(.clusterStroke), m.stroke))
                let top = r.y + Layered.titleTop(f * 0.9)
                let x = Shapes.titleX(r, titles[s].w, titles[s].h, top, f * 0.9, routes)
                titles[s].draw(x, top, .middle, .role(.text), into: &out)
            }

            func outline(_ i: Int) -> Outline { Shapes.roundedOutline(placed.nodes[i], m.radius) }
            var texts: [(at: CGPoint, block: Block)] = []
            var cards: [(tip: CGPoint, dir: CGPoint, block: Block)] = []
            for (k, route) in placed.edges.enumerated() {
                if route.points.count < 2 { continue }
                let e = graph.edges[k]
                guard case .node(let a) = e.from, case .node(let b) = e.to else { continue }
                var points = route.points
                Shapes.clipStart(&points, outline(a))
                Shapes.clipEnd(&points, outline(b))
                guard let index = relationOf[k] else {
                    Flowchart.edgeShapes(points, .none, .none, .role(.edge), m.edge, [4, 3], m.arrow, &out)
                    continue
                }
                let r = d.relations[index]
                Flowchart.edgeShapes(points, r.start.marker, r.end.marker, .role(.edge), m.edge, r.dashed ? [5, 3.5] : [], m.arrow, &out)
                if let at = route.label, !labels[index].isEmpty {
                    texts.append((at, labels[index]))
                }
                let last = points.count - 1
                for (card, tip, next) in [(r.fromCard, points[0], points[1]), (r.toCard, points[last], points[last - 1])] where !card.isEmpty {
                    cards.append((tip, Shapes.direction(tip, next), fonts.lay(Label.plain(card), f * 0.85, false, nil)))
                }
            }

            for (i, b) in boxes.enumerated() {
                let r = placed.nodes[i]
                let style = styles[i]
                let fill = style.fill ?? .role(.nodeFill)
                let stroke = style.stroke ?? .role(.nodeStroke)
                let width = style.strokeWidth ?? m.stroke
                out.append(MermaidShape.rect(r, m.radius, fill, stroke, width).dashed(style.dash ?? []))
                let color = style.color ?? Shapes.textOn(fill) ?? .role(.text)
                var y = r.y + f * 0.45
                for block in b.header {
                    block.draw(r.center.x, y, .middle, color, into: &out)
                    y += block.h
                }
                if b.attributesH > 0 {
                    var y = r.y + b.headerH
                    for (members, h) in [(b.attributes, b.attributesH), (b.methods, b.methodsH)] {
                        out.append(.line(CGPoint(x: r.x, y: y), CGPoint(x: r.right, y: y), stroke, width))
                        var lineY = y + f * 0.35
                        for (block, underline) in members {
                            block.draw(r.x + f * 0.8, lineY, .start, color, underline: underline, into: &out)
                            lineY += block.h
                        }
                        y += h
                    }
                }
            }

            for (k, block) in notes.enumerated() {
                let r = placed.nodes[n + k]
                out.append(.rect(r, 2, .role(.noteFill), .role(.noteStroke), m.stroke))
                block.draw(r.center.x, r.center.y - block.h / 2, .middle, .role(.noteText), into: &out)
            }

            var taken = placed.nodes
            for (at, block) in texts {
                let r = MermaidRect.centered(at, block.w + 2 * labelPad.x, block.h + 2 * labelPad.y)
                out.append(.rect(r, 2, .role(.edgeLabelBackground), .none, 0))
                block.draw(at.x, at.y - block.h / 2, .middle, .role(.text), into: &out)
                taken.append(r)
            }
            // Cardinalities beside the line near each end, clear of the marker there: on the first side, or the other,
            // or a little further along, wherever they run into nothing drawn before.
            for (tip, dir, block) in cards {
                let normal = CGPoint(x: -dir.y, y: dir.x)
                func spot(_ side: CGFloat, _ further: CGFloat) -> MermaidRect {
                    let along = m.arrow * 2 + f * 0.3 + further + abs(dir.x) * block.w / 2 + abs(dir.y) * block.h / 2
                    let across = (f * 0.35 + abs(normal.x) * block.w / 2 + abs(normal.y) * block.h / 2) * side
                    let center = CGPoint(x: tip.x + dir.x * along + normal.x * across, y: tip.y + dir.y * along + normal.y * across)
                    return MermaidRect.centered(center, block.w, block.h)
                }
                func apart(_ a: MermaidRect, _ b: MermaidRect) -> Bool {
                    a.right <= b.x || b.right <= a.x || a.bottom <= b.y || b.bottom <= a.y
                }
                let spots = [spot(1, 0), spot(-1, 0), spot(1, f), spot(-1, f)]
                let r = spots.first { spot in taken.allSatisfy { apart($0, spot) } } ?? spots[0]
                block.draw(r.center.x, r.y, .middle, .role(.secondaryText), into: &out)
                taken.append(r)
            }
            Flowchart.titled(&out, title, fonts)
            return MermaidDiagram(width: placed.width, height: placed.height, shapes: out)
        }
    }
}
