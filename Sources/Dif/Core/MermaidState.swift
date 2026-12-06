import CoreGraphics
import Foundation

// State diagrams: states with their descriptions, start and end points, labelled transitions, composite states with
// concurrent regions, forks, joins and choices, notes, laid out in layers. The Rust port is `mermaid/state.rs`.

extension Mermaid {
    enum StateDiagram {
        enum Kind: Equatable {
            case state
            /// `[*]` that transitions leave.
            case start
            /// `[*]` that transitions reach.
            case end
            case fork
            case join
            case choice
            case note
        }

        struct State: Equatable {
            var id: String
            /// What the state is called (`state "…" as id`), its id otherwise.
            var label: String
            /// Lines given with `id : …`.
            var descriptions: [String] = []
            var kind: Kind
            /// The innermost composite state or region it is in.
            var scope: Int?
            /// The composite state it is, drawn around what it holds.
            var composite: Int?
            var classes: [String] = []
            var style = Style()
        }

        /// A composite state, or one of its concurrent regions.
        struct Composite: Equatable {
            var id: String
            var parent: Int?
            var dir: Layered.Dir?
            var region: Bool
        }

        struct Transition: Equatable {
            var from: String
            var to: String
            var label: String
        }

        enum Side: Equatable {
            case left
            case right
        }

        /// A note's tie: the note (a state of its own kind), the state it is tied to, and the side it stands on.
        struct Note: Equatable {
            var note: String
            var state: String
            var side: Side
        }

        /// A state diagram as written.
        struct Diagram: Equatable {
            var dir: Layered.Dir = .down
            var states: [State] = []
            var composites: [Composite] = []
            var transitions: [Transition] = []
            /// Notes are states of their own kind; each is tied to a state on one side.
            var notes: [Note] = []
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

        /// A scope on the stack: a composite state, or a region of one (closed with it).
        private struct Open {
            var composite: Int
            var region: Bool
        }

        private struct Reader {
            var d = Diagram()
            var index: [[Unicode.Scalar]: Int] = [:]
            var open: [Open] = []
            /// A note being written over several lines: the state, the side, the text so far, its first line.
            var note: (state: String, side: Side, lines: [String], first: Int)?
            var notes = 0

            var scope: Int? { open.last?.composite }

            /// The scope's name, for the ids of its start and end.
            var scopeName: String { scope.map { d.composites[$0].id } ?? "root" }

            @discardableResult
            mutating func state(_ id: Substring, _ kind: Kind) -> Int {
                let k = StateDiagram.key(id)
                if let i = index[k] { return i }
                let i = d.states.count
                d.states.append(State(id: String(id), label: String(id), kind: kind, scope: scope))
                index[k] = i
                return i
            }

            /// The state a transition names: `[*]` is the scope's start when left and its end when reached.
            mutating func endOf(_ id: Substring, _ className: Substring?, leaving: Bool) -> String {
                if id == "[*]" {
                    let name = "\(scopeName)_\(leaving ? "start" : "end")"
                    state(name[...], leaving ? .start : .end)
                    return name
                }
                let i = state(id, .state)
                if let className { d.states[i].classes.append(String(className)) }
                return String(id)
            }

            mutating func line(_ text: Substring, _ number: Int) throws {
                let t = text.trim()
                if let pending = note {
                    note = nil
                    if t == "end note" {
                        addNote(pending.state[...], pending.side, pending.lines.joined(separator: "\n"))
                    } else {
                        note = (pending.state, pending.side, pending.lines + [String(t)], pending.first)
                    }
                    return
                }
                if t.isEmpty { return }
                if t == "}" {
                    // A region closes with its composite state.
                    while let top = open.popLast() {
                        if !top.region { break }
                    }
                    return
                }
                if t == "--" { return try region(number) }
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
                    if let c = scope {
                        d.composites[c].dir = dir
                    } else {
                        d.dir = dir
                    }
                case "state":
                    try declaration(rest, number)
                case "note":
                    try noteStatement(rest, number)
                case "classDef":
                    let (names, declarations) = rest.splitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    let style = Style.parse(declarations)
                    for name in names.pieces(",").map({ $0.trim() }) where !name.isEmpty {
                        d.classDefs.append(Flowchart.ClassDef(name: String(name), style: style))
                    }
                case "class":
                    let (ids, name) = rest.rsplitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    for id in ids.pieces(",").map({ $0.trim() }) where !id.isEmpty {
                        let i = state(id, .state)
                        d.states[i].classes.append(String(name.trim()))
                    }
                case "style":
                    let (id, declarations) = rest.splitOnce(where: { $0.isWhitespace }) ?? (rest, "")
                    let i = state(id, .state)
                    d.states[i].style.merge(Style.parse(declarations))
                case "hide", "scale":
                    break
                default:
                    try transitionOrDescription(t, number)
                }
            }

            /// `--` in a composite state: what came before is its first region, what follows its next.
            mutating func region(_ number: Int) throws {
                guard let top = open.last else { throw Mermaid.error("`--` outside a composite state", number) }
                let owner = top.region ? d.composites[top.composite].parent ?? top.composite : top.composite
                if !top.region {
                    // The states so far move into a first region.
                    let first = newRegion(owner)
                    for s in d.states.indices where d.states[s].scope == owner {
                        d.states[s].scope = first
                    }
                    for c in d.composites.indices where c != first && d.composites[c].parent == owner {
                        d.composites[c].parent = first
                    }
                } else {
                    open.removeLast()
                }
                let next = newRegion(owner)
                open.append(Open(composite: next, region: true))
            }

            mutating func newRegion(_ owner: Int) -> Int {
                let count = d.composites.filter { $0.region && $0.parent == owner }.count
                d.composites.append(Composite(id: "\(d.composites[owner].id)/\(count + 1)", parent: owner, dir: nil, region: true))
                return d.composites.count - 1
            }

            /// `state id`, `state "label" as id`, with `<<fork>>`, `<<join>>`, `<<choice>>`, `:::class` or `{`.
            mutating func declaration(_ text: Substring, _ number: Int) throws {
                var label: String?
                var named = text
                if let quoted = text.stripPrefix("\"") {
                    guard let close = quoted.find("\"" as Unicode.Scalar) else { throw Mermaid.error("unclosed quote", number) }
                    guard let after = quoted.after(close).trimStart().stripPrefix("as"),
                          after.startsWith(where: { $0.isWhitespace }) else {
                        throw Mermaid.error("expected `as` and an id after the label", number)
                    }
                    label = String(quoted.head(close))
                    named = after
                }
                let (id, className, afterId) = StateDiagram.stateRef(named)
                var rest = afterId
                if id.isEmpty { throw Mermaid.error("expected a state after `state`", number) }
                // `state id as "label"` is read too.
                if let after = rest.trimStart().stripPrefix("as "), let quoted = after.trimStart().stripPrefix("\"") {
                    guard let close = quoted.find("\"" as Unicode.Scalar) else { throw Mermaid.error("unclosed quote", number) }
                    label = String(quoted.head(close))
                    rest = quoted.after(close)
                }
                let i = state(id, .state)
                if let label { d.states[i].label = label }
                if let className { d.states[i].classes.append(String(className)) }
                rest = rest.trim()
                if let after = rest.stripPrefix("<<") {
                    guard let close = after.find(">>") else { throw Mermaid.error("expected `>>`", number) }
                    switch String(after.head(close).trim()) {
                    case "fork": d.states[i].kind = .fork
                    case "join": d.states[i].kind = .join
                    case "choice": d.states[i].kind = .choice
                    case let other: throw Mermaid.error("unknown kind of state `<<\(other)>>`", number)
                    }
                    rest = after.tail(close, plus: 2).trim()
                }
                if let after = rest.stripPrefix(":::") {
                    d.states[i].classes.append(String(after.trimEnd("{" as Unicode.Scalar).trim()))
                    rest = after.trimEnd().endsWith("{") ? "{" : ""
                }
                if rest == "{" {
                    let c: Int
                    if let composite = d.states[i].composite {
                        c = composite
                    } else {
                        d.composites.append(Composite(id: String(id), parent: scope, dir: nil, region: false))
                        c = d.composites.count - 1
                        d.states[i].composite = c
                    }
                    open.append(Open(composite: c, region: false))
                } else if !rest.isEmpty {
                    throw Mermaid.error("unexpected `\(rest)` after the state", number)
                }
            }

            /// `note left of id : text`, or the same without `: text` up to `end note`.
            mutating func noteStatement(_ text: Substring, _ number: Int) throws {
                let side: Side
                let named: Substring
                if let rest = text.stripPrefix("left of ") {
                    (side, named) = (.left, rest)
                } else if let rest = text.stripPrefix("right of ") {
                    (side, named) = (.right, rest)
                } else {
                    throw Mermaid.error("expected `left of` or `right of` after `note`", number)
                }
                let (id, _, after) = StateDiagram.stateRef(named)
                let rest = after.trim()
                if let body = rest.stripPrefix(":") {
                    addNote(id, side, String(body.trim()))
                } else if rest.isEmpty {
                    note = (String(id), side, [], number)
                } else {
                    throw Mermaid.error("unexpected `\(rest)` in the note", number)
                }
            }

            mutating func addNote(_ id: Substring, _ side: Side, _ text: String) {
                let owner = state(id, .state)
                notes += 1
                let note = "note\(notes)"
                let i = state(note[...], .note)
                d.states[i].label = text
                // A note stands with its state.
                d.states[i].scope = d.states[owner].scope
                d.notes.append(Note(note: note, state: String(id), side: side))
            }

            mutating func transitionOrDescription(_ t: Substring, _ number: Int) throws {
                // A description may hold an arrow of its own.
                let colon = t.unicodeScalars.indices.first { i in
                    t.unicodeScalars[i] == ":" && !t.tail(i).startsWith(":::") && !t.head(i).endsWith(":")
                }
                var arrow = t.find("-->")
                if let a = arrow, let c = colon, a >= c { arrow = nil }
                guard let arrow else {
                    let (id, className, rest) = StateDiagram.stateRef(t)
                    if id.isEmpty { throw Mermaid.error("unknown statement `\(t)`", number) }
                    let i = state(id, .state)
                    if let className { d.states[i].classes.append(String(className)) }
                    let tail = rest.trim()
                    if let description = tail.stripPrefix(":") {
                        d.states[i].descriptions.append(String(description.trim()))
                    } else if !tail.isEmpty {
                        throw Mermaid.error("unknown statement `\(t)`", number)
                    }
                    return
                }
                let (from, fromClass, leftRest) = StateDiagram.stateRef(t.head(arrow))
                let (to, toClass, rightRest) = StateDiagram.stateRef(t.tail(arrow, plus: 3))
                if from.isEmpty || to.isEmpty || !leftRest.trim().isEmpty {
                    throw Mermaid.error("expected a state on each side of `-->` in `\(t)`", number)
                }
                let right = rightRest.trim()
                let label: String
                if let text = right.stripPrefix(":") {
                    label = String(Mermaid.unquote(text.trim()))
                } else if right.isEmpty {
                    label = ""
                } else {
                    throw Mermaid.error("unexpected `\(right)` after the transition", number)
                }
                let fromId = endOf(from, fromClass, leaving: true)
                let toId = endOf(to, toClass, leaving: false)
                d.transitions.append(Transition(from: fromId, to: toId, label: label))
            }
        }

        static func parse(_ source: Source) throws -> Diagram {
            let (rest, lines) = source.body()
            var r = Reader()
            if !rest.isEmpty {
                try r.line(rest[...], source.keyword()?.line ?? 1)
            }
            for (number, line) in lines {
                try r.line(line[...], number)
            }
            if let note = r.note {
                throw Mermaid.error("this note has no `end note`", note.first)
            }
            return r.d
        }

        /// A state's id at the start of `text` (`[*]` included), the class after `:::`, and what follows.
        private static func stateRef(_ text: Substring) -> (id: Substring, className: Substring?, rest: Substring) {
            let text = text.trimStart()
            func stop(_ c: Unicode.Scalar) -> Bool { c.isWhitespace || c == ":" || c == "{" }
            let end = text.startsWith("[*]")
                ? text.unicodeScalars.index(text.startIndex, offsetBy: 3)
                : text.find(where: stop) ?? text.endIndex
            var rest = text.tail(end)
            var className: Substring?
            if let after = rest.stripPrefix(":::") {
                let classEnd = after.find(where: stop) ?? after.endIndex
                className = after.head(classEnd)
                rest = after.tail(classEnd)
            }
            return (text.head(end), className, rest)
        }

        // MARK: - Drawing

        /// The size a state is drawn at, and its text.
        private struct Laid {
            var title: Block
            var body: [Block]
            var w: CGFloat
            var h: CGFloat
        }

        private static func draw(_ d: Diagram, _ title: String?, _ fonts: Fonts) -> MermaidDiagram {
            let f = fonts.size
            let m = Flowchart.Measures(f)
            let radius = f * 0.45
            let styles = d.states.map { Flowchart.resolved($0.classes, $0.style, d.classDefs) }
            func dirOf(_ s: State) -> Layered.Dir {
                var scope = s.scope
                while let c = scope {
                    if let dir = d.composites[c].dir { return dir }
                    scope = d.composites[c].parent
                }
                return d.dir
            }
            var laid: [Laid] = []
            for (s, style) in zip(d.states, styles) {
                let empty = fonts.lay(Label(), f, false, nil)
                let across = dirOf(s).across
                switch s.kind {
                case .start:
                    laid.append(Laid(title: empty, body: [], w: f * 1.05, h: f * 1.05))
                case .end:
                    laid.append(Laid(title: empty, body: [], w: f * 1.2, h: f * 1.2))
                case .fork, .join:
                    laid.append(across ? Laid(title: empty, body: [], w: f * 0.5, h: f * 4)
                                       : Laid(title: empty, body: [], w: f * 4, h: f * 0.5))
                case .choice:
                    laid.append(Laid(title: empty, body: [], w: f * 1.9, h: f * 1.9))
                case .note:
                    let block = fonts.lay(Label.parse(s.label.replacingScalars("\n", with: "<br>")), f * 0.92, false, m.wrap * 1.2)
                    laid.append(Laid(title: block, body: [], w: block.w + f * 1.4, h: block.h + f * 1.0))
                case .state:
                    // One description stands for the name; with more, the first is the name and the rest go below a line.
                    let name: String
                    let rest: ArraySlice<String>
                    if let first = s.descriptions.first, s.label[...].sameScalars(s.id[...]) {
                        (name, rest) = (first, s.descriptions.dropFirst())
                    } else {
                        (name, rest) = (s.label, s.descriptions[...])
                    }
                    let title = fonts.lay(Label.parse(name), f, style.bold ?? false, m.wrap)
                    let body = rest.map { fonts.lay(Label.parse($0), f * 0.92, false, m.wrap) }
                    let bodyH = body.reduce(0) { $0 + $1.h }
                    let widest = body.reduce(title.w) { max($0, $1.w) }
                    let h = title.h + f * 1.2 + (body.isEmpty ? 0 : bodyH + f * 0.7)
                    laid.append(Laid(title: title, body: body, w: max(widest + f * 2, f * 4), h: h))
                }
            }

            // Composite states and regions are clusters; their states are nodes.
            let titles: [Block] = d.composites.indices.map { c in
                if d.composites[c].region { return fonts.lay(Label(), f, true, nil) }
                let label = d.states.first(where: { $0.composite == c })?.label ?? d.composites[c].id
                return fonts.lay(Label.parse(label), f, true, m.wrap * 1.5)
            }
            var nodeOf = [Int?](repeating: nil, count: d.states.count)
            var stateOf: [Int] = []
            var graph = Layered.Graph(
                dir: d.dir, nodeSep: f * 2.5, rankSep: f * 2.6, edgeSep: f * 1.2, loopSize: f * 1.2, nodes: [], edges: [],
                clusters: d.composites.indices.map { i in
                    let c = d.composites[i]
                    return Layered.Cluster(parent: c.parent, dir: c.dir, title: CGSize(width: titles[i].w, height: titles[i].h),
                                           pad: c.region ? f * 0.7 : f * 0.9)
                })
            for (i, s) in d.states.enumerated() where s.composite == nil {
                nodeOf[i] = graph.nodes.count
                stateOf.append(i)
                graph.nodes.append(Layered.Node(w: laid[i].w, h: laid[i].h, cluster: s.scope))
            }
            var index: [[Unicode.Scalar]: Int] = [:]
            for (i, s) in d.states.enumerated() {
                index[key(s.id[...])] = i
            }
            func end(_ id: String) -> Layered.End {
                let s = index[key(id[...])] ?? 0
                if let c = d.states[s].composite { return .cluster(c) }
                return .node(nodeOf[s] ?? 0)
            }
            let labels = d.transitions.map { fonts.lay(Label.parse($0.label), f * 0.92, false, m.wrap) }
            let labelPad = (x: f * 0.3, y: f * 0.12)
            for (k, t) in d.transitions.enumerated() {
                let label = labels[k].isEmpty ? nil : CGSize(width: labels[k].w + 2 * labelPad.x, height: labels[k].h + 2 * labelPad.y)
                graph.edges.append(Layered.Edge(from: end(t.from), to: end(t.to), minlen: 1, weight: 1, label: label))
            }
            // A note on the left comes before its state, one on the right after it.
            let firstNote = graph.edges.count
            for n in d.notes {
                let (from, to) = n.side == .left ? (end(n.note), end(n.state)) : (end(n.state), end(n.note))
                graph.edges.append(Layered.Edge(from: from, to: to, minlen: 1, weight: 2, label: nil))
            }
            let placed = Layered.layout(graph)
            var out: [MermaidShape] = []

            // Clusters, outermost first.
            func depth(_ start: Int) -> Int {
                var (c, n) = (start, 0)
                while let p = d.composites[c].parent {
                    n += 1
                    c = p
                }
                return n
            }
            for c in Layered.stableOrder(Array(d.composites.indices), by: depth) {
                let r = placed.clusters[c]
                if d.composites[c].region {
                    out.append(MermaidShape.rect(r, radius, .none, .role(.clusterStroke), m.stroke).dashed([4, 3]))
                    continue
                }
                let owner = d.states.firstIndex { $0.composite == c }
                let style = owner.map { styles[$0] } ?? Style()
                let fill = style.fill ?? .role(.clusterFill)
                let stroke = style.stroke ?? .role(.clusterStroke)
                out.append(.rect(r, radius, fill, stroke, style.strokeWidth ?? m.stroke))
                let top = r.y + Layered.titleTop(f * 0.9)
                titles[c].draw(r.center.x, top, .middle, style.color ?? .role(.text), into: &out)
                let lineY = top + titles[c].h + f * 0.35
                out.append(.line(CGPoint(x: r.x, y: lineY), CGPoint(x: r.right, y: lineY), stroke, m.stroke))
            }

            func outlineOf(_ e: Layered.End) -> Outline {
                switch e {
                case .cluster(let c):
                    return Shapes.roundedOutline(placed.clusters[c], radius)
                case .node(let n):
                    let r = placed.nodes[n]
                    switch d.states[stateOf[n]].kind {
                    case .start, .end: return Shapes.ellipseOutline(r.center, r.w / 2, r.h / 2)
                    case .choice: return diamond(r)
                    case .fork, .join, .note: return Shapes.rectOutline(r)
                    case .state: return Shapes.roundedOutline(r, radius)
                    }
                }
            }
            var texts: [(at: CGPoint, block: Block)] = []
            for (k, route) in placed.edges.enumerated() {
                if route.points.count < 2 { continue }
                let e = graph.edges[k]
                var points = route.points
                Shapes.clipStart(&points, outlineOf(e.from))
                Shapes.clipEnd(&points, outlineOf(e.to))
                if k >= firstNote {
                    Flowchart.edgeShapes(points, .none, .none, .role(.edge), m.edge, [4, 3], m.arrow, &out)
                    continue
                }
                Flowchart.edgeShapes(points, .none, .arrow, .role(.edge), m.edge, [], m.arrow, &out)
                if let at = route.label, !labels[k].isEmpty {
                    texts.append((at, labels[k]))
                }
            }

            for (i, s) in d.states.enumerated() {
                guard let n = nodeOf[i] else { continue }
                let r = placed.nodes[n]
                let style = styles[i]
                let ink = MermaidPaint.role(.text)
                switch s.kind {
                case .start:
                    out.append(.ellipse(r.center, r.w / 2, r.h / 2, ink, .none, 0))
                case .end:
                    out.append(.ellipse(r.center, r.w / 2 - 0.6, r.h / 2 - 0.6, .role(.background), ink, 1.2))
                    out.append(.ellipse(r.center, r.w * 0.3, r.h * 0.3, ink, .none, 0))
                case .fork, .join:
                    out.append(.rect(r, f * 0.12, style.fill ?? ink, .none, 0))
                case .choice:
                    let fill = style.fill ?? .role(.nodeFill)
                    out.append(.polygon(diamond(r), fill, style.stroke ?? .role(.nodeStroke), m.stroke))
                case .note:
                    out.append(.rect(r, 2, .role(.noteFill), .role(.noteStroke), m.stroke))
                    let block = laid[i].title
                    block.draw(r.center.x, r.center.y - block.h / 2, .middle, .role(.noteText), into: &out)
                case .state:
                    let fill = style.fill ?? .role(.nodeFill)
                    let stroke = style.stroke ?? .role(.nodeStroke)
                    out.append(MermaidShape.rect(r, radius, fill, stroke, style.strokeWidth ?? m.stroke).dashed(style.dash ?? []))
                    let color = style.color ?? Shapes.textOn(fill) ?? .role(.text)
                    let l = laid[i]
                    if l.body.isEmpty {
                        l.title.draw(r.center.x, r.center.y - l.title.h / 2, .middle, color, into: &out)
                    } else {
                        var y = r.y + f * 0.6
                        l.title.draw(r.center.x, y, .middle, color, into: &out)
                        y += l.title.h + f * 0.6
                        out.append(.line(CGPoint(x: r.x, y: y), CGPoint(x: r.right, y: y), stroke, m.stroke))
                        y += f * 0.35
                        for block in l.body {
                            block.draw(r.x + f * 0.8, y, .start, color, into: &out)
                            y += block.h
                        }
                    }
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

        private static func diamond(_ r: MermaidRect) -> [CGPoint] {
            let c = r.center
            return [CGPoint(x: c.x, y: r.y), CGPoint(x: r.right, y: c.y), CGPoint(x: c.x, y: r.bottom), CGPoint(x: r.x, y: c.y)]
        }
    }
}
