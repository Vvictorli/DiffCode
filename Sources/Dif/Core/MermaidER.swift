import CoreGraphics
import Foundation

// Entity relationship diagrams: entities as tables of their attributes (type, name, keys and comment), and the
// relationships between them as lines with crow's feet for how many of each take part, laid out in layers. The Rust
// port is `mermaid/er.rs`.

extension Mermaid {
    enum ErDiagram {
        /// How many of an entity take part in a relationship with one of the other.
        enum Card: Equatable {
            case one
            case zeroOrOne
            case oneOrMore
            case zeroOrMore

            var marker: Marker {
                switch self {
                case .one: return .one
                case .zeroOrOne: return .zeroOrOne
                case .oneOrMore: return .oneOrMore
                case .zeroOrMore: return .zeroOrMore
                }
            }
        }

        /// The ways a cardinality may be written, on either side, a longer one before any it starts with.
        private static let cards: [(String, Card)] = [
            ("one or zero", .zeroOrOne),
            ("one or more", .oneOrMore),
            ("one or many", .oneOrMore),
            ("zero or one", .zeroOrOne),
            ("zero or more", .zeroOrMore),
            ("zero or many", .zeroOrMore),
            ("only one", .one),
            ("many(0)", .zeroOrMore),
            ("many(1)", .oneOrMore),
            ("many", .zeroOrMore),
            ("one", .one),
            ("1+", .oneOrMore),
            ("0+", .zeroOrMore),
            ("1", .one),
            ("||", .one),
            ("|o", .zeroOrOne),
            ("o|", .zeroOrOne),
            ("}|", .oneOrMore),
            ("|{", .oneOrMore),
            ("}o", .zeroOrMore),
            ("o{", .zeroOrMore),
        ]

        /// The ways the line between the cardinalities may be written, and whether each identifies.
        private static let lines: [(String, Bool)] = [
            ("optionally to", false), ("to", true), ("--", true), ("..", false), (".-", false), ("-.", false),
        ]

        struct Attribute: Equatable {
            /// Its type, with `~T~` generics written out.
            var kind: String
            var name: String
            /// `PK`, `FK` and `UK`, in the order given.
            var keys: [String]
            var comment: String
        }

        struct Entity: Equatable {
            var id: String
            /// What it is shown as (`id[alias]`).
            var alias: String?
            var attributes: [Attribute] = []
            var classes: [String] = []
            var style = Style()
        }

        struct Relationship: Equatable {
            var from: String
            var to: String
            /// How many of `from` one of `to` has, drawn at `from`'s end; and the other way round.
            var fromCard: Card
            var toCard: Card
            /// Drawn as a solid line; one that does not identify is dashed.
            var identifying: Bool
            var label: String
        }

        /// An entity relationship diagram as written.
        struct Diagram: Equatable {
            var dir: Layered.Dir = .down
            var entities: [Entity] = []
            var relationships: [Relationship] = []
            var classDefs: [Flowchart.ClassDef] = []
        }

        static func layout(_ source: Source, _ fonts: Fonts) throws -> MermaidDiagram {
            let diagram = try parse(source)
            return draw(diagram, source.title, fonts)
        }

        // MARK: - Reading

        /// A name as a key: its scalars, so that names are told apart as Rust tells strings apart (by their bytes, not
        /// by canonical equivalence).
        private static func key(_ text: Substring) -> [Unicode.Scalar] { Array(text.unicodeScalars) }

        private struct Reader {
            var d = Diagram()
            var index: [[Unicode.Scalar]: Int] = [:]
            /// The entity whose attributes are being read, and the line its `{` is on.
            var open: (entity: Int, line: Int)?

            @discardableResult
            mutating func entity(_ id: Substring) -> Int {
                let k = ErDiagram.key(id)
                if let i = index[k] { return i }
                let i = d.entities.count
                d.entities.append(Entity(id: String(id)))
                index[k] = i
                return i
            }

            mutating func line(_ text: Substring, _ number: Int) throws {
                let t = text.trim()
                if let block = open {
                    var words: [Word] = []
                    let after = try ErDiagram.blockWords(t, number, &words)
                    try ErDiagram.attributes(words, number, &d.entities[block.entity].attributes)
                    if let after {
                        open = nil
                        return try line(after, number)
                    }
                    return
                }
                if t.isEmpty { return }
                let word: Substring
                let rest: Substring
                if let i = t.find(where: { $0.isWhitespace }) {
                    (word, rest) = (t.head(i), t.tail(i).trim())
                } else {
                    (word, rest) = (t, "")
                }
                switch String(word) {
                case "direction":
                    guard let dir = Layered.Dir.parse(rest) else { throw Mermaid.error("unknown direction `\(rest)`", number) }
                    d.dir = dir
                case "classDef":
                    let (names, declarations) = rest.splitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    let style = Style.parse(declarations)
                    for name in names.pieces(",").map({ $0.trim() }) where !name.isEmpty {
                        d.classDefs.append(Flowchart.ClassDef(name: String(name), style: style))
                    }
                case "class":
                    let (ids, name) = rest.rsplitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    for id in ids.pieces(",").map({ $0.trim() }) where !id.isEmpty {
                        let i = entity(id)
                        d.entities[i].classes.append(String(name.trim()))
                    }
                case "style":
                    let (id, declarations) = rest.splitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    let i = entity(id)
                    d.entities[i].style.merge(Style.parse(declarations))
                default:
                    try statement(t, number)
                }
            }

            /// An entity, with its alias, class and attribute block if given, or a relationship from it.
            mutating func statement(_ t: Substring, _ number: Int) throws {
                guard let (id, named) = ErDiagram.entityName(t) else { throw Mermaid.error("expected an entity, found `\(t)`", number) }
                let entity = self.entity(id)
                var rest = named
                if let after = rest.trimStart().stripPrefix("[") {
                    guard let close = after.find("]" as Unicode.Scalar) else { throw Mermaid.error("expected `]` after the alias", number) }
                    d.entities[entity].alias = String(Mermaid.unquote(after.head(close)))
                    rest = after.after(close)
                }
                if let after = rest.trimStart().stripPrefix(":::") {
                    let end = after.find(where: { $0.isWhitespace || $0 == "{" }) ?? after.endIndex
                    d.entities[entity].classes.append(String(after.head(end)))
                    rest = after.tail(end)
                }
                rest = rest.trim()
                if rest.isEmpty { return }
                if let body = rest.stripPrefix("{") {
                    open = (entity, number)
                    return try line(body, number)
                }
                try relationship(id, rest, number)
            }

            /// `from ||--o{ to : label`, with the cardinalities and the line written in symbols or in words.
            mutating func relationship(_ from: Substring, _ text: Substring, _ number: Int) throws {
                guard let (fromCard, afterFrom) = ErDiagram.card(text) else {
                    throw Mermaid.error("expected a cardinality like `||` or `}o` after `\(from)`", number)
                }
                guard let (identifying, afterLine) = ErDiagram.lineKind(afterFrom) else {
                    throw Mermaid.error("expected `--` or `..` after the first cardinality", number)
                }
                guard let (toCard, afterTo) = ErDiagram.card(afterLine) else {
                    throw Mermaid.error("expected a cardinality like `||` or `o{` after the line", number)
                }
                guard let (to, rest) = ErDiagram.entityName(afterTo) else {
                    throw Mermaid.error("expected an entity after the relationship", number)
                }
                guard let label = rest.trimStart().stripPrefix(":") else {
                    throw Mermaid.error("expected `:` and a label after `\(to)`", number)
                }
                entity(to)
                d.relationships.append(Relationship(from: String(from), to: String(to), fromCard: fromCard, toCard: toCard,
                                                    identifying: identifying, label: String(Mermaid.unquote(label))))
            }
        }

        static func parse(_ source: Source) throws -> Diagram {
            let (rest, lines) = source.body()
            var r = Reader()
            if !rest[...].trim().isEmpty {
                try r.line(rest[...], source.keyword()?.line ?? 1)
            }
            for (number, line) in lines {
                try r.line(line[...], number)
            }
            if let open = r.open {
                throw Mermaid.error("this entity's `{` is never closed", open.line)
            }
            return r.d
        }

        /// Whether `c` may be part of an entity's name written without quotes.
        private static func nameChar(_ c: Unicode.Scalar) -> Bool {
            c.isAlphanumeric || c == "_" || c == "-"
        }

        /// An entity's name at the start of `text`, in quotes or not, and what follows it.
        private static func entityName(_ text: Substring) -> (name: Substring, rest: Substring)? {
            let text = text.trimStart()
            if let quoted = text.stripPrefix("\"") {
                guard let close = quoted.find("\"" as Unicode.Scalar) else { return nil }
                return (quoted.head(close), quoted.after(close))
            }
            let end = text.find(where: { !nameChar($0) }) ?? text.endIndex
            return end > text.startIndex ? (text.head(end), text.tail(end)) : nil
        }

        /// Whether `text` starts with `prefix` (ASCII), whatever the case of its letters.
        private static func startsWithIgnoringCase(_ text: Substring, _ prefix: String) -> Bool {
            func lower(_ c: Unicode.Scalar) -> Unicode.Scalar {
                c.isASCIILetter && c.value < 0x61 ? Unicode.Scalar(c.value + 0x20) ?? c : c
            }
            let scalars = text.unicodeScalars
            var i = scalars.startIndex
            for p in prefix.unicodeScalars {
                guard i < scalars.endIndex, lower(scalars[i]) == lower(p) else { return false }
                i = scalars.index(after: i)
            }
            return true
        }

        /// A cardinality at the start of `text`, and what follows it.
        private static func card(_ text: Substring) -> (card: Card, rest: Substring)? {
            let text = text.trimStart()
            guard let (written, card) = cards.first(where: { startsWithIgnoringCase(text, $0.0) }) else { return nil }
            return (card, text.tail(text.startIndex, plus: written.unicodeScalars.count))
        }

        /// The line between the cardinalities at the start of `text`, whether it identifies, and what follows it.
        private static func lineKind(_ text: Substring) -> (identifying: Bool, rest: Substring)? {
            let text = text.trimStart()
            guard let (written, identifying) = lines.first(where: { startsWithIgnoringCase(text, $0.0) }) else { return nil }
            return (identifying, text.tail(text.startIndex, plus: written.unicodeScalars.count))
        }

        /// A piece of an attribute block.
        private enum Word: Equatable {
            case plain(String)
            case comma
            /// Text in quotes.
            case comment(String)
        }

        /// Reads the words of an attribute block in `text` up to a `}`, and gives what follows the `}`.
        private static func blockWords(_ text: Substring, _ line: Int, _ words: inout [Word]) throws -> Substring? {
            var rest = text
            while true {
                rest = rest.trimStart()
                guard let c = rest.firstScalar else { return nil }
                switch c {
                case "}":
                    return rest.after(rest.startIndex)
                case ",":
                    words.append(.comma)
                    rest = rest.after(rest.startIndex)
                case "\"":
                    let quoted = rest.after(rest.startIndex)
                    guard let close = quoted.find("\"" as Unicode.Scalar) else { throw Mermaid.error("unclosed quote", line) }
                    words.append(.comment(String(quoted.head(close))))
                    rest = quoted.after(close)
                default:
                    // A word runs to a space, comma, quote or brace, except inside a `~…~` that closes.
                    func stop(_ c: Unicode.Scalar) -> Bool { c.isWhitespace || c == "," || c == "\"" || c == "}" }
                    var end = rest.find(where: stop) ?? rest.endIndex
                    var from = rest.startIndex
                    while let open = rest.slice(from, end).find("~" as Unicode.Scalar) {
                        guard let close = rest.after(open).find("~" as Unicode.Scalar) else { break }
                        from = rest.unicodeScalars.index(after: close)
                        end = max(end, rest.tail(from).find(where: stop) ?? rest.endIndex)
                    }
                    words.append(.plain(String(rest.head(end))))
                    rest = rest.tail(end)
                }
            }
        }

        private static func isKey(_ word: String) -> Bool {
            ["PK", "FK", "UK"].contains { word.unicodeScalars.count == $0.unicodeScalars.count && startsWithIgnoringCase(word[...], $0) }
        }

        /// The attributes written on one line of a block: a type and a name, then keys and a comment if any.
        private static func attributes(_ words: [Word], _ line: Int, _ out: inout [Attribute]) throws {
            func plain(_ i: Int) -> String? {
                guard i < words.count, case .plain(let text) = words[i] else { return nil }
                return text
            }
            var i = 0
            while i < words.count {
                guard let kind = plain(i) else { throw Mermaid.error("expected an attribute's type", line) }
                guard let name = plain(i + 1) else { throw Mermaid.error("expected a name after the type `\(kind)`", line) }
                i += 2
                var keys: [String] = []
                while i < words.count {
                    if let key = plain(i), isKey(key) {
                        keys.append(key.uppercased())
                    } else if words[i] == .comma, let key = plain(i + 1), isKey(key) {
                        // A comma between keys.
                    } else {
                        break
                    }
                    i += 1
                }
                var comment = ""
                if i < words.count, case .comment(let text) = words[i] {
                    comment = text
                    i += 1
                }
                out.append(Attribute(kind: ClassDiagram.generics(kind), name: name, keys: keys, comment: comment))
            }
        }

        // MARK: - Drawing

        /// An entity's text, laid out, and where it goes in its box.
        private struct Table {
            var name: Block
            /// Each attribute's type, name, keys and comment.
            var rows: [[Block]]
            /// Where each column starts, from the box's left.
            var columns: [CGFloat]
            var rowH: [CGFloat]
            var headerH: CGFloat
            var w: CGFloat
            var h: CGFloat
        }

        private static func table(_ entity: Entity, _ fonts: Fonts, _ style: Style) -> Table {
            let f = fonts.size
            let name = fonts.lay(Label.plain(entity.alias ?? entity.id), f, style.bold ?? true, nil)
            let rows: [[Block]] = entity.attributes.map { a in
                let comment = Label(lines: [[Span(text: a.comment, bold: false, italic: true)]])
                return [
                    fonts.lay(Label.plain(a.kind), f * 0.92, false, nil),
                    fonts.lay(Label.plain(a.name), f * 0.92, false, nil),
                    fonts.lay(Label.plain(a.keys.joined(separator: ", ")), f * 0.85, false, nil),
                    fonts.lay(comment, f * 0.85, false, f * 16),
                ]
            }
            let pad = f * 0.7
            var columns: [CGFloat] = [0, 0, 0, 0]
            var x = pad
            var right: CGFloat = 0
            for c in columns.indices {
                columns[c] = x
                let widest = rows.reduce(0) { max($0, $1[c].w) }
                if widest > 0 {
                    right = x + widest + pad
                    x += widest + f * 1.1
                }
            }
            let rowH = rows.map { r in r.filter { !$0.isEmpty }.reduce(f * 0.92) { max($0, $1.h) } + f * 0.45 }
            let headerH = name.h + (rows.isEmpty ? f * 1.3 : f * 0.9)
            let w = max(name.w + f * 2, right, f * 5)
            let h = headerH + rowH.reduce(0, +)
            return Table(name: name, rows: rows, columns: columns, rowH: rowH, headerH: headerH, w: w, h: h)
        }

        /// Where the ends of relationships meet an entity's side: how far they stay from its corners, and from each
        /// other.
        private struct Ends {
            var margin: CGFloat
            var gap: CGFloat
            /// How far an end runs straight out of its side, for its crow's foot.
            var reach: CGFloat

            /// How long a side must be for `count` ends.
            func room(_ count: Int) -> CGFloat {
                count == 0 ? 0 : CGFloat(count - 1) * gap + 2 * margin
            }
        }

        private static func draw(_ d: Diagram, _ title: String?, _ fonts: Fonts) -> MermaidDiagram {
            let f = fonts.size
            let m = Flowchart.Measures(f)
            let styles = d.entities.map { Flowchart.resolved($0.classes, $0.style, d.classDefs) }
            var tables = zip(d.entities, styles).map { table($0, fonts, $1) }
            let labels = d.relationships.map { fonts.lay(Label.parse($0.label), f * 0.92, false, m.wrap) }
            let labelPad = (x: f * 0.3, y: f * 0.12)
            let marker = f * 0.75
            let ends = Ends(margin: m.radius + f * 0.6, gap: f * 1.5, reach: marker * 2.5 + f * 0.3)
            let across = d.dir.across
            var index: [[Unicode.Scalar]: Int] = [:]
            for (i, e) in d.entities.enumerated() {
                index[key(e.id[...])] = i
            }
            let pairs = d.relationships.map { r in (index[key(r.from[...])] ?? 0, index[key(r.to[...])] ?? 0) }

            // An entity is long enough across the flow for the ends that meet it on each side: at first those coming
            // in on one side and those going out on the other, then, laid out, those on each side as it turned out.
            var before = [Int](repeating: 0, count: tables.count)
            var after = [Int](repeating: 0, count: tables.count)
            for (a, b) in pairs where a != b {
                after[a] += 1
                before[b] += 1
            }
            // The crow's feet stand between an entity and the labels beside it.
            let rankSep = (ends.reach + f * 0.2) * 2
            var graph = Layered.Graph(dir: d.dir, nodeSep: f * 2.5, rankSep: rankSep, edgeSep: f * 1.2, loopSize: ends.reach + f * 0.8,
                                      nodes: tables.map { Layered.Node(w: $0.w, h: $0.h, cluster: nil) }, edges: [], clusters: [])
            for (k, (a, b)) in pairs.enumerated() {
                let label = labels[k].isEmpty ? nil : CGSize(width: labels[k].w + 2 * labelPad.x, height: labels[k].h + 2 * labelPad.y)
                graph.edges.append(Layered.Edge(from: .node(a), to: .node(b), minlen: 1, weight: 1, label: label))
            }
            var placed = Layered.Layout()
            for pass in 0..<3 {
                var grown = false
                for i in graph.nodes.indices {
                    let room = ends.room(max(before[i], after[i]))
                    if across, room > graph.nodes[i].h + 0.5 {
                        graph.nodes[i].h = room
                        grown = true
                    } else if !across, room > graph.nodes[i].w + 0.5 {
                        graph.nodes[i].w = room
                        grown = true
                    }
                }
                if pass > 0 && !grown { break }
                placed = Layered.layout(graph)
                before = [Int](repeating: 0, count: tables.count)
                after = [Int](repeating: 0, count: tables.count)
                for (a, b) in pairs where a != b {
                    let (p, q) = (placed.nodes[a].center, placed.nodes[b].center)
                    if across ? q.x > p.x : q.y > p.y {
                        after[a] += 1
                        before[b] += 1
                    } else {
                        before[a] += 1
                        after[b] += 1
                    }
                }
            }
            for i in tables.indices {
                let node = graph.nodes[i]
                if tables[i].rows.isEmpty {
                    tables[i].headerH += node.h - tables[i].h
                }
                tables[i].w = node.w
                tables[i].h = node.h
            }
            var out: [MermaidShape] = []

            var routes: [[CGPoint]] = []
            var loops = [Int](repeating: 0, count: tables.count)
            for (k, route) in placed.edges.enumerated() {
                let (a, b) = pairs[k]
                if a == b {
                    let r = placed.nodes[a]
                    let spread = f * 0.8 + CGFloat(loops[a]) * f * 0.7
                    loops[a] += 1
                    routes.append(selfLoop(r, across, ends.reach, graph.loopSize * CGFloat(loops[a]), spread, m.radius))
                    continue
                }
                var points = route.points
                if points.count >= 2 {
                    Shapes.clipStart(&points, Shapes.roundedOutline(placed.nodes[a], m.radius))
                    Shapes.clipEnd(&points, Shapes.roundedOutline(placed.nodes[b], m.radius))
                }
                routes.append(points)
            }
            let labelPoints = placed.edges.map(\.label)
            attach(&routes, pairs, placed.nodes, labelPoints, across, ends)

            var texts: [(at: CGPoint, block: Block)] = []
            for (k, points) in routes.enumerated() {
                if points.count < 2 { continue }
                let r = d.relationships[k]
                let dash: [CGFloat] = r.identifying ? [] : [5, 3.5]
                Flowchart.edgeShapes(points, r.fromCard.marker, r.toCard.marker, .role(.edge), m.edge, dash, marker, &out)
                if let at = labelPoints[k], !labels[k].isEmpty {
                    texts.append((at, labels[k]))
                }
            }

            for (i, t) in tables.enumerated() {
                let r = placed.nodes[i]
                let style = styles[i]
                let fill = style.fill ?? .role(.nodeFill)
                let stroke = style.stroke ?? .role(.nodeStroke)
                let width = style.strokeWidth ?? m.stroke
                out.append(MermaidShape.rect(r, m.radius, fill, stroke, width).dashed(style.dash ?? []))
                let ink = style.color ?? Shapes.textOn(fill)
                let color = ink ?? .role(.text)
                let secondary = ink ?? .role(.secondaryText)
                t.name.draw(r.center.x, r.y + (t.headerH - t.name.h) / 2, .middle, color, into: &out)
                if t.rows.isEmpty { continue }
                var y = r.y + t.headerH
                out.append(.line(CGPoint(x: r.x, y: y), CGPoint(x: r.right, y: y), stroke, width))
                for (k, row) in t.rows.enumerated() {
                    let h = t.rowH[k]
                    // Every other row is shaded, to read across.
                    if k % 2 == 1 {
                        out.append(.rect(MermaidRect(r.x + width / 2, y, r.w - width, h), 0, .role(.stripe), .none, 0))
                    }
                    for (c, block) in row.enumerated() {
                        let paint = c == 1 ? color : secondary
                        block.draw(r.x + t.columns[c], y + (h - block.h) / 2, .start, paint, into: &out)
                    }
                    y += h
                }
            }

            for (at, block) in texts {
                let r = MermaidRect.centered(at, block.w + 2 * labelPad.x, block.h + 2 * labelPad.y)
                out.append(.rect(r, 2, .role(.edgeLabelBackground), .none, 0))
                block.draw(at.x, at.y - block.h / 2, .middle, .role(.text), into: &out)
            }
            Flowchart.titled(&out, title, fonts)
            return MermaidDiagram(width: placed.width, height: placed.height, shapes: out)
        }

        /// A relationship from an entity to itself: out of its right side, or out of its bottom when the layout runs
        /// across, and back in, `far` out and its ends `spread` either side of the middle. Its ends run straight for
        /// `reach`, so that their crow's feet lie along them.
        private static func selfLoop(_ r: MermaidRect, _ across: Bool, _ reach: CGFloat, _ far: CGFloat, _ spread: CGFloat,
                                     _ radius: CGFloat) -> [CGPoint] {
            let c = r.center
            let start: CGPoint
            let end: CGPoint
            let n: CGPoint
            if across {
                let half = max(min(spread, r.w / 2 - radius - 1), 0)
                (start, end, n) = (CGPoint(x: c.x - half, y: r.bottom), CGPoint(x: c.x + half, y: r.bottom), CGPoint(x: 0, y: 1))
            } else {
                let half = max(min(spread, r.h / 2 - radius - 1), 0)
                (start, end, n) = (CGPoint(x: r.right, y: c.y - half), CGPoint(x: r.right, y: c.y + half), CGPoint(x: 1, y: 0))
            }
            func out(_ p: CGPoint, _ by: CGFloat) -> CGPoint { CGPoint(x: p.x + n.x * by, y: p.y + n.y * by) }
            let outmost = max(far, reach + 1)
            return [start, out(start, reach * 0.75), out(start, reach), out(start, outmost), out(end, outmost), out(end, reach),
                    out(end, reach * 0.75), end]
        }

        /// Moves the ends of the relationships onto the sides of their entities that face along the flow, spread so
        /// that their crow's feet stand apart, each in line with where its route goes next; and lets each end run
        /// straight out of its side for the reach, so that its crow's foot lies along the line. Loops are left as they
        /// are.
        private static func attach(_ routes: inout [[CGPoint]], _ pairs: [(Int, Int)], _ boxes: [MermaidRect], _ labels: [CGPoint?],
                                   _ across: Bool, _ ends: Ends) {
            // Every end on each side of each entity (the side's outward direction, 0 to 3), with the route it ends and
            // whether the route starts there; at `entity * 4 + side`, so that they are taken entity by entity, side by
            // side.
            let normals = [CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: 0, y: 1)]
            var sides = [[(k: Int, start: Bool)]](repeating: [], count: boxes.count * 4)
            for (k, route) in routes.enumerated() {
                let (a, b) = pairs[k]
                if a == b || route.count < 2 { continue }
                for (start, this, other) in [(true, a, b), (false, b, a)] {
                    let (p, q) = (boxes[this].center, boxes[other].center)
                    let side = across ? (q.x > p.x ? 1 : 0) : 2 + (q.y > p.y ? 1 : 0)
                    sides[this * 4 + side].append((k, start))
                }
            }
            var starts = [(p: CGPoint, n: CGPoint)?](repeating: nil, count: routes.count)
            var finishes = [(p: CGPoint, n: CGPoint)?](repeating: nil, count: routes.count)
            for (slot, group) in sides.enumerated() where !group.isEmpty {
                let (entity, side) = (slot / 4, slot % 4)
                let r = boxes[entity]
                let down = side < 2
                let (lo, hi) = down ? (r.y + ends.margin, r.bottom - ends.margin) : (r.x + ends.margin, r.right - ends.margin)
                // In the order of where the routes go next.
                let items = sortedInTotalOrder(group.map { g -> (along: CGFloat, k: Int, start: Bool) in
                    let route = routes[g.k]
                    let next = g.start ? route[1] : route[route.count - 2]
                    return (down ? next.y : next.x, g.k, g.start)
                }, by: { $0.along })
                let n = items.count
                var at = items.map { min(max($0.along, min(lo, hi)), max(hi, lo)) }
                let mean = at.reduce(0, +) / CGFloat(n)
                for i in 1..<n {
                    at[i] = max(at[i], at[i - 1] + ends.gap)
                }
                let shift = mean - at.reduce(0, +) / CGFloat(n)
                for i in at.indices { at[i] += shift }
                if hi <= lo {
                    for i in at.indices { at[i] = (lo + hi) / 2 }
                } else if at[n - 1] - at[0] > hi - lo {
                    for i in at.indices { at[i] = lo + (hi - lo) * CGFloat(i) / CGFloat(n - 1) }
                } else {
                    let fit = max(lo - at[0], 0) + min(hi - at[n - 1], 0)
                    for i in at.indices { at[i] += fit }
                }
                let edge = [r.x, r.right, r.y, r.bottom][side]
                for (i, item) in items.enumerated() {
                    let p = down ? CGPoint(x: edge, y: at[i]) : CGPoint(x: at[i], y: edge)
                    if item.start {
                        starts[item.k] = (p, normals[side])
                    } else {
                        finishes[item.k] = (p, normals[side])
                    }
                }
            }
            func out(_ p: CGPoint, _ n: CGPoint, _ by: CGFloat) -> CGPoint { CGPoint(x: p.x + n.x * by, y: p.y + n.y * by) }
            for k in routes.indices {
                guard let s = starts[k], let t = finishes[k] else { continue }
                // Bends within the straight ends are left out, but never the label's.
                func covered(_ p: CGPoint, _ e: CGPoint, _ n: CGPoint) -> Bool {
                    let label = labels[k].map { Shapes.distance($0, p) < 0.5 } ?? false
                    return !label && (p.x - e.x) * n.x + (p.y - e.y) * n.y <= ends.reach + 1
                }
                let route = routes[k]
                var inner = Array(route[1..<(route.count - 1)])
                while let first = inner.first, covered(first, s.p, s.n) {
                    inner.removeFirst()
                }
                while let last = inner.last, covered(last, t.p, t.n) {
                    inner.removeLast()
                }
                var points = [s.p, out(s.p, s.n, ends.reach * 0.75), out(s.p, s.n, ends.reach)]
                points += inner
                points += [out(t.p, t.n, ends.reach), out(t.p, t.n, ends.reach * 0.75), t.p]
                routes[k] = points
            }
        }

        /// `items` in the order of `key`, compared as Rust's `total_cmp` does (-0 before +0), items with the same key
        /// kept in their order, as Rust's `sort_by` keeps them.
        private static func sortedInTotalOrder<T>(_ items: [T], by key: (T) -> CGFloat) -> [T] {
            let keys = items.map(key)
            return items.indices.sorted { i, j in
                let (a, b) = (keys[i], keys[j])
                let below = a.isTotallyOrdered(belowOrEqualTo: b)
                let above = b.isTotallyOrdered(belowOrEqualTo: a)
                return below && above ? i < j : below
            }.map { items[$0] }
        }
    }
}
