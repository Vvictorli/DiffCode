import CoreGraphics
import Foundation

// Sequence diagrams: participants and actors (in boxes where the source groups them), messages of every kind between
// them or to themselves, activations, notes, the blocks Mermaid has (loop, alt, opt, par, critical, break and coloured
// rects), numbered messages and a title. The Rust port is `mermaid/sequence.rs`.

extension Mermaid {
    enum Sequence {
        enum Figure: Equatable {
            case participant
            case actor
        }

        struct Participant: Equatable {
            var id: String
            var label: Label
            var figure: Figure
        }

        /// What a message's line ends in.
        enum Head: Equatable {
            case none
            case arrow
            case open
            case cross
        }

        struct Message: Equatable {
            var from: Int
            var to: Int
            var text: Label
            var dotted: Bool
            var head: Head
            /// An arrowhead at the start as well (`<<->>`).
            var both: Bool
        }

        enum Side: Equatable {
            case left
            case right
            case over
        }

        enum BlockKind: Equatable {
            case loop
            case alt
            case opt
            case par
            case critical
            case `break`
            /// A coloured area behind what it holds.
            case rect(MermaidPaint)

            /// A coloured area, which has no frame or tab.
            var isRect: Bool {
                if case .rect = self { return true }
                return false
            }

            var name: String {
                switch self {
                case .loop: return "loop"
                case .alt: return "alt"
                case .opt: return "opt"
                case .par: return "par"
                case .critical: return "critical"
                case .break: return "break"
                case .rect: return "rect"
                }
            }
        }

        /// Where `autonumber` counts from, and by how much.
        struct Numbering: Equatable {
            var start: UInt32
            var step: UInt32
        }

        enum Event: Equatable {
            case message(Message)
            case note(side: Side, first: Int, last: Int, text: Label)
            case activate(Int)
            case deactivate(Int)
            case start(kind: BlockKind, label: Label)
            /// `else`, `and` or `option`: the next part of the block that is open.
            case section(Label)
            case end
            /// `autonumber` from a number by a step, or `autonumber off` (nil).
            case numbering(Numbering?)
        }

        /// A box around participants (`box Aqua Team … end`).
        struct Group: Equatable {
            var label: Label
            var fill: MermaidPaint?
            var members: [Int]
        }

        /// A sequence diagram as written.
        struct Chart: Equatable {
            var title: String?
            var participants: [Participant] = []
            var groups: [Group] = []
            var events: [Event] = []
        }

        static func layout(_ source: Source, _ fonts: Fonts) throws -> MermaidDiagram {
            let seq = try parse(source)
            return draw(seq, seq.title ?? source.title, fonts)
        }

        // MARK: - Reading

        /// The arrows, longest first so that `-->>` is not read as `-->`.
        private static let arrows: [(token: String, dotted: Bool, head: Head, both: Bool)] = [
            ("<<-->>", true, .arrow, true),
            ("<<->>", false, .arrow, true),
            ("-->>", true, .arrow, false),
            ("->>", false, .arrow, false),
            ("-->", true, .none, false),
            ("->", false, .none, false),
            ("--x", true, .cross, false),
            ("-x", false, .cross, false),
            ("--)", true, .open, false),
            ("-)", false, .open, false),
        ]

        static func parse(_ source: Source) throws -> Chart {
            let (rest, lines) = source.body()
            let first = source.keyword()?.line ?? 1
            var r = Reader()
            let all = [(number: first, text: rest)] + lines
            for (number, line) in all {
                for statement in statements(line[...]) {
                    let statement = statement.trim()
                    if !statement.isEmpty {
                        try r.statement(statement, number)
                    }
                }
            }
            if let last = r.open.last {
                throw Mermaid.error("block without `end`", last.line)
            }
            return r.seq
        }

        /// A line cut at its semicolons, except those that end an entity (`#59;`).
        private static func statements(_ line: Substring) -> [Substring] {
            var out: [Substring] = []
            let s = line.unicodeScalars
            var start = s.startIndex
            var i = s.startIndex
            while i < s.endIndex {
                if s[i] == ";" {
                    let piece = line.slice(start, i)
                    let nameStart = piece.rfind { !$0.isASCIIAlphanumeric }
                    let entity = nameStart.map { k in (s[k] == "#" || s[k] == "&") && s.index(after: k) < i } ?? false
                    if !entity {
                        out.append(piece)
                        start = s.index(after: i)
                    }
                }
                i = s.index(after: i)
            }
            out.append(line.tail(start))
            return out
        }

        /// The first word and what follows it.
        private static func splitWord(_ text: Substring) -> (Substring, Substring) {
            guard let i = text.find(where: { $0.isWhitespace }) else { return (text, "") }
            return (text.head(i), text.tail(i).trim())
        }

        /// The diagram being read, and what is open, innermost last: a box (with its group) or a block, and the line
        /// it opened on.
        private struct Reader {
            var seq = Chart()
            var open: [(group: Int?, line: Int)] = []

            mutating func participant(_ id: Substring) -> Int {
                if let i = seq.participants.firstIndex(where: { $0.id[...].sameScalars(id) }) {
                    return i
                }
                seq.participants.append(Participant(id: String(id), label: Label.parse(id), figure: .participant))
                return seq.participants.count - 1
            }

            mutating func statement(_ s: Substring, _ line: Int) throws {
                let (word, rest) = splitWord(s)
                let keyword = word.asciiLowercased()
                if keyword[...].startsWith("title"), keyword == "title" || keyword[...].startsWith("title:") {
                    let text = s.tail(s.startIndex, plus: 5).trimStart().trimStart(":").trim()
                    seq.title = String(text)
                    return
                }
                switch keyword {
                case "participant", "actor":
                    try declare(keyword == "actor", rest, line)
                case "create":
                    let (kind, after) = splitWord(rest)
                    switch kind.asciiLowercased() {
                    case "participant", "actor": try declare(kind.equalsIgnoringASCIICase("actor"), after, line)
                    default: throw Mermaid.error("expected `participant` or `actor` after `create`", line)
                    }
                case "destroy", "links", "link", "properties", "details":
                    break
                case "box":
                    let (fill, label) = boxHeader(rest)
                    seq.groups.append(Group(label: Label.parse(label), fill: fill, members: []))
                    open.append((seq.groups.count - 1, line))
                case "end":
                    guard let closed = open.popLast() else { throw Mermaid.error("`end` without a block", line) }
                    if closed.group == nil {
                        seq.events.append(.end)
                    }
                case "loop", "alt", "opt", "par", "par_over", "critical", "break", "rect":
                    let kind: BlockKind
                    switch keyword {
                    case "loop": kind = .loop
                    case "alt": kind = .alt
                    case "opt": kind = .opt
                    case "par", "par_over": kind = .par
                    case "critical": kind = .critical
                    case "break": kind = .break
                    default: kind = .rect(parsePaint(rest) ?? .role(.stripe))
                    }
                    seq.events.append(.start(kind: kind, label: kind.isRect ? Label() : Label.parse(rest)))
                    open.append((nil, line))
                case "else", "and", "option":
                    guard let last = open.last, last.group == nil else {
                        throw Mermaid.error("`\(keyword)` outside a block", line)
                    }
                    seq.events.append(.section(Label.parse(rest)))
                case "note":
                    try note(rest, line)
                case "activate", "deactivate":
                    let id = Mermaid.unquote(rest)
                    if id.isEmpty {
                        throw Mermaid.error("`\(keyword)` needs a participant", line)
                    }
                    let p = participant(id)
                    seq.events.append(keyword == "activate" ? .activate(p) : .deactivate(p))
                case "autonumber":
                    var numbering: Numbering?
                    if !rest.equalsIgnoringASCIICase("off") {
                        let numbers = rest.words().map { Mermaid.unsigned($0).flatMap { UInt32(exactly: $0) } }
                        let start = numbers.first.flatMap { $0 } ?? 1
                        let step = numbers.dropFirst().first.flatMap { $0 } ?? 1
                        numbering = Numbering(start: start, step: step)
                    }
                    seq.events.append(.numbering(numbering))
                default:
                    try message(s, line)
                }
            }

            /// `participant A`, `participant A as Alice`, `actor B as Bob`.
            mutating func declare(_ actor: Bool, _ rest: Substring, _ line: Int) throws {
                // Attributes (`A@{ "type": "database" }`) are not drawn.
                let rest = rest.find("@{").map { rest.head($0).trim() } ?? rest
                let id: Substring
                var label: Substring?
                if case let (name, alias)? = findAs(rest) {
                    (id, label) = (Mermaid.unquote(name), alias)
                } else {
                    id = Mermaid.unquote(rest)
                }
                if id.isEmpty {
                    throw Mermaid.error("a participant needs a name", line)
                }
                let p = participant(id)
                seq.participants[p].figure = actor ? .actor : .participant
                if let label {
                    seq.participants[p].label = Label.parse(Mermaid.unquote(label))
                }
                if let group = open.reversed().lazy.compactMap(\.group).first, !seq.groups[group].members.contains(p) {
                    seq.groups[group].members.append(p)
                }
            }

            /// `Note left of A: text`, `note right of A: text`, `Note over A: text`, `Note over A,B: text`.
            mutating func note(_ rest: Substring, _ line: Int) throws {
                let (place, text) = rest.splitOnce(":") ?? (rest, "")
                let trimmed = place.trim()
                let lower = trimmed.asciiLowercased()
                let side: Side
                let names: Substring
                if lower[...].startsWith("left of") {
                    (side, names) = (.left, trimmed.tail(trimmed.startIndex, plus: 7))
                } else if lower[...].startsWith("right of") {
                    (side, names) = (.right, trimmed.tail(trimmed.startIndex, plus: 8))
                } else if lower[...].startsWith("over") {
                    (side, names) = (.over, trimmed.tail(trimmed.startIndex, plus: 4))
                } else {
                    throw Mermaid.error("expected `left of`, `right of` or `over` after `note`", line)
                }
                let ids = names.pieces(",").map { Mermaid.unquote($0) }.filter { !$0.isEmpty }
                if ids.isEmpty || ids.count > 2 || (side != .over && ids.count > 1) {
                    throw Mermaid.error("a note stands by one participant, or over one or two", line)
                }
                let first = participant(ids[0])
                let last = ids.count > 1 ? participant(ids[1]) : first
                seq.events.append(.note(side: side, first: first, last: last, text: Label.parse(text)))
            }

            /// `A->>B: text`, with `+` or `-` before the second participant to activate it or deactivate the first.
            mutating func message(_ s: Substring, _ line: Int) throws {
                let head = s.find(":").map { s.head($0) } ?? s
                var found: (at: String.Index, arrow: (token: String, dotted: Bool, head: Head, both: Bool))?
                var i = head.startIndex
                while i < head.endIndex, found == nil {
                    if i > head.startIndex, let arrow = Sequence.arrows.first(where: { head.tail(i).startsWith($0.token) }) {
                        found = (i, arrow)
                    }
                    i = head.unicodeScalars.index(after: i)
                }
                guard let (at, arrow) = found else { throw Mermaid.error("unknown statement `\(s)`", line) }
                let from = Mermaid.unquote(s.head(at))
                var rest = s.tail(at, plus: arrow.token.unicodeScalars.count).trimStart()
                var activate = false
                var deactivate = false
                if let r = rest.stripPrefix("+") {
                    activate = true
                    rest = r
                } else if let r = rest.stripPrefix("-") {
                    deactivate = true
                    rest = r
                }
                let (toText, text) = rest.splitOnce(":") ?? (rest, "")
                let to = Mermaid.unquote(toText)
                if from.isEmpty || to.isEmpty {
                    throw Mermaid.error("a message goes from one participant to another", line)
                }
                let (a, b) = (participant(from), participant(to))
                seq.events.append(.message(Message(from: a, to: b, text: Label.parse(text), dotted: arrow.dotted,
                                                   head: arrow.head, both: arrow.both)))
                if activate {
                    seq.events.append(.activate(b))
                }
                if deactivate {
                    seq.events.append(.deactivate(a))
                }
            }
        }

        /// `A as Alice` cut at its `as`.
        private static func findAs(_ text: Substring) -> (Substring, Substring)? {
            let s = text.unicodeScalars
            func lowered(_ c: Unicode.Scalar) -> Unicode.Scalar {
                c.isASCIILetter && c.value < 0x61 ? Unicode.Scalar(c.value + 0x20) ?? c : c
            }
            var at = s.startIndex
            while at < s.endIndex {
                let second = s.index(after: at)
                guard second < s.endIndex else { break }
                guard lowered(s[at]) == "a", lowered(s[second]) == "s" else {
                    at = second
                    continue
                }
                let past = s.index(after: second)
                let before = text.head(at).lastScalar?.isWhitespace ?? false
                let after = past < s.endIndex && s[past].isWhitespace
                if before, after, !text.head(at).trim().isEmpty {
                    return (text.head(at).trim(), text.tail(past).trim())
                }
                at = past
            }
            return nil
        }

        /// A box's colour (when its first word is one) and its label.
        private static func boxHeader(_ text: Substring) -> (MermaidPaint?, Substring) {
            let lower = text.asciiLowercased()
            let end: String.Index
            if lower[...].startsWith("rgb") || lower[...].startsWith("hsl") {
                end = text.find(")").map { text.unicodeScalars.index(after: $0) } ?? text.endIndex
            } else {
                end = text.find(where: { $0.isWhitespace }) ?? text.endIndex
            }
            switch parsePaint(text.head(end)) {
            case .some(MermaidPaint.none): return (nil, text.tail(end).trim())
            case let paint?: return (paint, text.tail(end).trim())
            case nil: return (nil, text)
            }
        }

        // MARK: - Drawing

        /// The measures of a sequence diagram, from the size of its text.
        private struct Measures {
            let padX: CGFloat
            let padY: CGFloat
            let minWidth: CGFloat
            let gap: CGFloat
            let groupPad: CGFloat
            let before: CGFloat
            let textGap: CGFloat
            let loopW: CGFloat
            let loopH: CGFloat
            let notePadX: CGFloat
            let notePadY: CGFloat
            let noteGap: CGFloat
            let activation: CGFloat
            let margin: CGFloat
            let arrow: CGFloat

            init(_ f: CGFloat) {
                padX = f * 1.1
                padY = f * 0.7
                minWidth = f * 5.5
                gap = f * 2.6
                groupPad = f * 0.7
                before = f * 0.8
                textGap = f * 0.3
                loopW = f * 2.2
                loopH = f * 1.4
                notePadX = f * 0.6
                notePadY = f * 0.45
                noteGap = f * 0.5
                activation = f * 0.75
                margin = f * 0.75
                arrow = f * 0.6
            }
        }

        /// A block being placed: where it starts, what it holds so far across, and the parts it is cut into.
        private struct Frame {
            var event: Int
            var top: CGFloat
            var lo: CGFloat
            var hi: CGFloat
            var sections: [(y: CGFloat, event: Int)]
        }

        /// A block placed.
        private struct Placed {
            var event: Int
            var rect: MermaidRect
            var sections: [(y: CGFloat, event: Int)]
        }

        private static func draw(_ seq: Chart, _ title: String?, _ fonts: Fonts) -> MermaidDiagram {
            let f = fonts.size
            let m = Measures(f)
            let n = seq.participants.count
            var out: [MermaidShape] = []
            if n == 0 {
                titled(&out, title, fonts)
                return MermaidDiagram(width: 0, height: 0, shapes: out)
            }

            let names = seq.participants.map { fonts.lay($0.label, f, false, f * 14) }
            let texts: [Block?] = seq.events.map { e in
                switch e {
                case .message(let msg):
                    return fonts.lay(msg.text, f, false, f * 22)
                case .note(_, _, _, let text):
                    return fonts.lay(text, f, false, f * 16)
                case .start(_, let label) where !label.lines.isEmpty, .section(let label) where !label.lines.isEmpty:
                    var bracketed = label
                    if !bracketed.lines[0].isEmpty {
                        bracketed.lines[0][0].text.insert("[", at: bracketed.lines[0][0].text.startIndex)
                    }
                    let last = bracketed.lines.count - 1
                    if let end = bracketed.lines[last].indices.last {
                        bracketed.lines[last][end].text.append("]")
                    }
                    return fonts.lay(bracketed, f, false, f * 24)
                default:
                    return nil
                }
            }
            let tabs: [Block?] = seq.events.map { e in
                if case .start(let kind, _) = e, !kind.isRect {
                    return fonts.lay(Label.plain(kind.name), f * 0.9, true, nil)
                }
                return nil
            }
            let widths = names.map { max($0.w + 2 * m.padX, m.minWidth) }
            let figureH = f * 2.3
            let anyActor = seq.participants.contains { $0.figure == .actor }
            let tallestName = names.reduce(0) { max($0, $1.h) }
            let boxH = tallestName + 2 * m.padY
            let headH = anyActor ? max(boxH, figureH + f * 0.3 + tallestName) : boxH
            let groupOf: [Int?] = (0..<n).map { p in seq.groups.firstIndex { $0.members.contains(p) } }

            // Across: each participant as far from the one before as its box, its messages and its notes need.
            var need: [(i: Int, j: Int, d: CGFloat)] = []
            for i in 0..<max(n - 1, 0) {
                var d = widths[i] / 2 + widths[i + 1] / 2 + m.gap
                if groupOf[i] != groupOf[i + 1] {
                    d += m.groupPad * CGFloat((groupOf[i] != nil ? 1 : 0) + (groupOf[i + 1] != nil ? 1 : 0))
                }
                need.append((i, i + 1, d))
            }
            for (k, e) in seq.events.enumerated() {
                let w = texts[k]?.w ?? 0
                switch e {
                case .message(let msg) where msg.from != msg.to:
                    need.append((min(msg.from, msg.to), max(msg.from, msg.to), w + 2 * f * 0.8 + m.activation))
                case .message(let msg) where msg.from + 1 < n:
                    need.append((msg.from, msg.from + 1, max(w, m.loopW) + f * 1.6 + m.activation))
                case .note(let side, let first, let last, _):
                    let nw = w + 2 * m.notePadX
                    switch side {
                    case .right where first + 1 < n:
                        need.append((first, first + 1, nw + 2 * m.noteGap + m.activation))
                    case .left where first > 0:
                        need.append((first - 1, first, nw + 2 * m.noteGap + m.activation))
                    case .over where first == last:
                        if first > 0 {
                            need.append((first - 1, first, nw / 2 + m.noteGap))
                        }
                        if first + 1 < n {
                            need.append((first, first + 1, nw / 2 + m.noteGap))
                        }
                    case .over:
                        need.append((min(first, last), max(first, last), nw - 2 * f))
                    default:
                        break
                    }
                default:
                    break
                }
            }
            // By the later participant, in the order found among equals.
            need = need.enumerated().sorted { a, b in
                a.element.j != b.element.j ? a.element.j < b.element.j : a.offset < b.offset
            }.map(\.element)
            var xs = [CGFloat](repeating: widths[0] / 2, count: n)
            for (i, j, d) in need {
                let short = d - (xs[j] - xs[i])
                if short > 0 {
                    for p in j..<n {
                        xs[p] += short
                    }
                }
            }

            // Down: everything in the order written, each taking the room it needs.
            let titledGroups = seq.groups.contains { !$0.label.lines.isEmpty }
            let groupTitles = seq.groups.map { fonts.lay($0.label, f, true, f * 20) }
            let headTop: CGFloat
            if seq.groups.isEmpty {
                headTop = 0
            } else if titledGroups {
                headTop = groupTitles.reduce(0) { max($0, $1.h) } + m.groupPad * 1.4
            } else {
                headTop = m.groupPad
            }
            let headBottom = headTop + headH
            var y = headBottom + f * 0.4
            var anchor = y
            var lines = [CGFloat](repeating: 0, count: seq.events.count)
            var openActs = [[(start: CGFloat, level: Int)]](repeating: [], count: n)
            var acts: [(p: Int, start: CGFloat, end: CGFloat, level: Int)] = []
            var frames: [Frame] = []
            var placed: [Placed] = []
            var notes: [(event: Int, rect: MermaidRect)] = []
            func reach(_ lo: CGFloat, _ hi: CGFloat) {
                for i in frames.indices {
                    frames[i].lo = min(frames[i].lo, lo)
                    frames[i].hi = max(frames[i].hi, hi)
                }
            }
            for (k, e) in seq.events.enumerated() {
                let textH = texts[k]?.h ?? 0
                switch e {
                case .message(let msg):
                    y += m.before + textH + (textH > 0 ? m.textGap : 0)
                    lines[k] = y
                    anchor = y
                    let (a, b) = (xs[msg.from], xs[msg.to])
                    if msg.from == msg.to {
                        y += m.loopH
                        let w = texts[k]?.w ?? 0
                        reach(a - m.activation, a + m.activation + max(w, m.loopW) + f * 0.6)
                    } else {
                        reach(min(a, b) - m.activation, max(a, b) + m.activation)
                    }
                case .note(let side, let first, let last, _):
                    y += m.before
                    let w = (texts[k]?.w ?? 0) + 2 * m.notePadX
                    let h = textH + 2 * m.notePadY
                    let (a, b) = (min(xs[first], xs[last]), max(xs[first], xs[last]))
                    let r: MermaidRect
                    switch side {
                    case .left:
                        r = MermaidRect(a - m.noteGap - m.activation / 2 - w, y, w, h)
                    case .right:
                        r = MermaidRect(a + m.noteGap + m.activation / 2, y, w, h)
                    case .over where first == last:
                        r = MermaidRect(a - max(w, f * 4) / 2, y, max(w, f * 4), h)
                    case .over:
                        let span = (b - a) + 2 * f
                        let w = max(w, span)
                        r = MermaidRect((a + b) / 2 - w / 2, y, w, h)
                    }
                    notes.append((k, r))
                    reach(r.x, r.right)
                    y += h
                    anchor = y
                case .activate(let p):
                    let level = openActs[p].count
                    openActs[p].append((anchor, level))
                case .deactivate(let p):
                    if let open = openActs[p].popLast() {
                        acts.append((p, open.start, max(anchor, open.start + f * 0.8), open.level))
                    }
                case .start(let kind, _):
                    y += m.before
                    frames.append(Frame(event: k, top: y, lo: .infinity, hi: -.infinity, sections: []))
                    if !kind.isRect {
                        let tabH = (tabs[k]?.h ?? 0) + f * 0.5
                        y += max(tabH, textH + f * 0.4)
                    }
                    anchor = y
                case .section:
                    y += m.before
                    if !frames.isEmpty {
                        frames[frames.count - 1].sections.append((y, k))
                    }
                    y += textH + f * 0.3
                    anchor = y
                case .end:
                    y += m.before * 0.75
                    if let frame = frames.popLast() {
                        var (lo, hi) = (frame.lo - m.margin, frame.hi + m.margin)
                        if lo > hi {
                            lo = xs[0] - widths[0] / 2
                            hi = xs[n - 1] + widths[n - 1] / 2
                        }
                        let start = frame.event
                        let labelW = (tabs[start].map { $0.w + f } ?? 0) + (texts[start].map { $0.w + f * 1.5 } ?? 0)
                        let sectionW = frame.sections.reduce(0) { max($0, texts[$1.event].map { $0.w + f } ?? 0) }
                        hi = max(hi, lo + max(labelW, sectionW))
                        let rect = MermaidRect(lo, frame.top, hi - lo, y - frame.top)
                        reach(rect.x, rect.right)
                        placed.append(Placed(event: start, rect: rect, sections: frame.sections))
                    }
                    anchor = y
                case .numbering:
                    break
                }
            }
            y += f * 1.2
            let footTop = y
            for (p, open) in openActs.enumerated() {
                for (start, level) in open {
                    acts.append((p, start, max(footTop - f * 0.6, start + f * 0.8), level))
                }
            }

            // Groups, then coloured blocks, behind everything else.
            for (g, group) in seq.groups.enumerated() where !group.members.isEmpty {
                let lo = group.members.reduce(CGFloat.infinity) { min($0, xs[$1] - widths[$1] / 2) } - m.groupPad
                let hi = group.members.reduce(-CGFloat.infinity) { max($0, xs[$1] + widths[$1] / 2) } + m.groupPad
                let r = MermaidRect(lo, 0, hi - lo, footTop + headH + m.groupPad)
                let fill = group.fill ?? .role(.clusterFill)
                out.append(.rect(r, 4, fill, .role(.clusterStroke), 1))
                let color = Shapes.textOn(fill) ?? .role(.text)
                groupTitles[g].draw(r.center.x, m.groupPad * 0.6, .middle, color, into: &out)
            }
            for frame in placed {
                if case .start(.rect(let paint), _) = seq.events[frame.event] {
                    out.append(.rect(frame.rect, 0, paint, .none, 0))
                }
            }

            // Lifelines and activations.
            for x in xs {
                out.append(.line(CGPoint(x: x, y: headBottom), CGPoint(x: x, y: footTop), .role(.actorStroke), 0.8))
            }
            // By their depth, in the order placed among equals.
            acts = acts.enumerated().sorted { a, b in
                a.element.level != b.element.level ? a.element.level < b.element.level : a.offset < b.offset
            }.map(\.element)
            for (p, start, end, level) in acts {
                let r = MermaidRect(xs[p] - m.activation / 2 + CGFloat(level) * m.activation / 2, start, m.activation, end - start)
                out.append(.rect(r, 0, .role(.activationFill), .role(.activationStroke), 1))
            }

            // Blocks: their frames, labels and parts.
            for frame in placed {
                guard case .start(let kind, _) = seq.events[frame.event], !kind.isRect else { continue }
                let r = frame.rect
                let stroke = MermaidPaint.role(.nodeStroke)
                out.append(.rect(r, 0, .none, stroke, 1))
                if let tab = tabs[frame.event] {
                    let (w, h) = (tab.w + f * 1.0, tab.h + f * 0.5)
                    let cut = h * 0.35
                    let points = [
                        CGPoint(x: r.x, y: r.y),
                        CGPoint(x: r.x + w, y: r.y),
                        CGPoint(x: r.x + w, y: r.y + h - cut),
                        CGPoint(x: r.x + w - cut, y: r.y + h),
                        CGPoint(x: r.x, y: r.y + h),
                    ]
                    out.append(.polygon(points, .role(.nodeFill), stroke, 1))
                    tab.draw(r.x + w / 2 - cut * 0.3, r.y + f * 0.25, .middle, .role(.text), into: &out)
                    if let text = texts[frame.event] {
                        let x = max(r.center.x, r.x + w + f * 0.5 + text.w / 2)
                        text.draw(x, r.y + max(h - text.h, f * 0.2) / 2, .middle, .role(.text), into: &out)
                    }
                }
                for (at, s) in frame.sections {
                    out.append(MermaidShape.line(CGPoint(x: r.x, y: at), CGPoint(x: r.right, y: at), stroke, 1).dashed([4, 3]))
                    if let text = texts[s] {
                        text.draw(r.center.x, at + f * 0.15, .middle, .role(.text), into: &out)
                    }
                }
            }

            // Messages, cut at the activations they meet.
            func edge(_ p: Int, _ at: CGFloat, _ right: Bool) -> CGFloat {
                let depth = acts.filter { $0.p == p && $0.start <= at + 0.01 && $0.end >= at - 0.01 }.map { $0.level + 1 }.max() ?? 0
                if depth == 0 {
                    return xs[p]
                }
                let left = xs[p] - m.activation / 2 + CGFloat(depth - 1) * m.activation / 2
                return right ? left + m.activation : left
            }
            var number: Numbering?
            var numbers: [(at: CGPoint, value: UInt32)] = []
            for (k, e) in seq.events.enumerated() {
                let msg: Message
                switch e {
                case .numbering(let n):
                    number = n
                    continue
                case .message(let message):
                    msg = message
                default:
                    continue
                }
                let at = lines[k]
                let paint = MermaidPaint.role(.edge)
                let width: CGFloat = 1.3
                let dash: [CGFloat] = msg.dotted ? [3, 3] : []
                let end: Marker
                switch msg.head {
                case .none: end = .none
                case .arrow: end = .arrow
                case .open: end = .openArrow
                case .cross: end = .cross
                }
                let startMarker = msg.both ? end : .none
                let size = m.arrow
                let start: CGPoint
                if msg.from == msg.to {
                    let a = CGPoint(x: edge(msg.from, at, true), y: at)
                    let b = CGPoint(x: edge(msg.from, at + m.loopH, true), y: at + m.loopH)
                    let reachX = max(a.x, b.x) + m.loopW
                    let ops: [MermaidPathOp] = [
                        .move(a),
                        .cubic(CGPoint(x: reachX, y: a.y - m.loopH * 0.1), CGPoint(x: reachX, y: b.y + m.loopH * 0.1),
                               CGPoint(x: b.x + end.inset(size) * 0.9, y: b.y)),
                    ]
                    out.append(MermaidShape.path(ops, .none, paint, width).dashed(dash))
                    Shapes.marker(end, b, CGPoint(x: -1, y: 0), size, paint, width, &out)
                    if let text = texts[k] {
                        text.draw(a.x + f * 0.5, at - m.textGap - text.h, .start, .role(.text), into: &out)
                    }
                    start = a
                } else {
                    let right = msg.to > msg.from || xs[msg.to] > xs[msg.from]
                    let a = CGPoint(x: edge(msg.from, at, right), y: at)
                    let b = CGPoint(x: edge(msg.to, at, !right), y: at)
                    var points = [a, b]
                    Shapes.shortenEnd(&points, end.inset(size))
                    Shapes.shortenStart(&points, startMarker.inset(size))
                    out.append(MermaidShape.line(points[0], points[1], paint, width).dashed(dash))
                    let dir = Shapes.direction(a, b)
                    Shapes.marker(end, b, dir, size, paint, width, &out)
                    Shapes.marker(startMarker, a, CGPoint(x: -dir.x, y: -dir.y), size, paint, width, &out)
                    if let text = texts[k] {
                        text.draw((a.x + b.x) / 2, at - m.textGap - text.h, .middle, .role(.text), into: &out)
                    }
                    start = a
                }
                if let current = number {
                    numbers.append((start, current.start))
                    let (next, overflow) = current.start.addingReportingOverflow(current.step)
                    number = Numbering(start: overflow ? .max : next, step: current.step)
                }
            }

            for (k, r) in notes {
                out.append(.rect(r, 0, .role(.noteFill), .role(.noteStroke), 1))
                if let text = texts[k] {
                    text.draw(r.center.x, r.y + m.notePadY, .middle, .role(.noteText), into: &out)
                }
            }

            // Participants, at the top and again at the foot.
            for (p, participant) in seq.participants.enumerated() {
                for top in [headTop, footTop] {
                    figure(participant.figure, xs[p], top, widths[p], headH, names[p], f, &out)
                }
            }

            for (at, value) in numbers {
                let label = fonts.lay(Label.plain(String(value)), f * 0.75, true, nil)
                let r = max(label.w / 2 + f * 0.25, f * 0.6)
                out.append(.ellipse(at, r, r, .role(.secondaryText), .none, 0))
                label.draw(at.x, at.y - label.h / 2, .middle, .role(.background), into: &out)
            }

            titled(&out, title, fonts)
            return MermaidDiagram(width: 0, height: 0, shapes: out)
        }

        /// A participant's box, or an actor's figure with its name under it, `h` high from `top`.
        private static func figure(_ kind: Figure, _ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat, _ name: Block,
                                   _ f: CGFloat, _ out: inout [MermaidShape]) {
            let fill = MermaidPaint.role(.actorFill)
            let stroke = MermaidPaint.role(.actorStroke)
            switch kind {
            case .participant:
                out.append(.rect(MermaidRect(x - w / 2, top, w, h), 3, fill, stroke, 1))
                name.draw(x, top + (h - name.h) / 2, .middle, .role(.text), into: &out)
            case .actor:
                let r = f * 0.42
                let head = CGPoint(x: x, y: top + r + 1)
                out.append(.ellipse(head, r, r, fill, stroke, 1.2))
                let neck = head.y + r
                let hip = neck + f * 0.95
                let foot = top + f * 2.3
                out.append(.line(CGPoint(x: x, y: neck), CGPoint(x: x, y: hip), stroke, 1.2))
                out.append(.line(CGPoint(x: x - f * 0.65, y: neck + f * 0.35), CGPoint(x: x + f * 0.65, y: neck + f * 0.35), stroke, 1.2))
                out.append(.line(CGPoint(x: x, y: hip), CGPoint(x: x - f * 0.55, y: foot), stroke, 1.2))
                out.append(.line(CGPoint(x: x, y: hip), CGPoint(x: x + f * 0.55, y: foot), stroke, 1.2))
                name.draw(x, top + h - name.h, .middle, .role(.text), into: &out)
            }
        }

        /// The title over everything drawn so far, bold and a little larger. (The flowchart's `titled` in the Rust
        /// engine.)
        private static func titled(_ out: inout [MermaidShape], _ title: String?, _ fonts: Fonts) {
            guard let title, !title[...].trim().isEmpty else { return }
            let size = CGFloat((Float(fonts.size) * 1.2).rounded())
            let block = fonts.lay(Label.parse(title), size, true, nil)
            let bounds = Shapes.bounds(out) ?? .zero
            block.draw(bounds.center.x, bounds.y - block.h - fonts.size * 0.8, .middle, .role(.text), into: &out)
        }
    }
}
