import Foundation

/// What an atom is to the space around it: TeX's classes, in the order of its spacing table.
enum MathClass: Int {
    case ord, op, bin, rel, open, close, punct, inner
}

/// An alphabet letters and digits are drawn from.
enum MathVariant {
    case normal, italic, bold
    /// `\boldsymbol`: bold, italic where the letter is italic anyway.
    case boldItalic
    case script, fraktur, doubleStruck, sansSerif, monospace
}

/// Where the limits of an operator go: above and below it in display style only (`\sum`), always (`\limits`), or
/// never (`\int`, `\nolimits`), where they are scripts.
enum MathLimits {
    case display, always, never
}

/// TeX's styles, each with a cramped twin the layout keeps apart.
enum MathLevel: Int, Comparable {
    case display, text, script, scriptScript

    static func < (a: MathLevel, b: MathLevel) -> Bool { a.rawValue < b.rawValue }
}

enum MathFracKind {
    case frac, dfrac, tfrac, cfrac, binom, dbinom, tbinom
}

enum MathAccent {
    case hat, check, tilde, acute, grave, dot, ddot, breve, bar, vec, ring, wideHat, wideTilde
    case overline, underline, overRightArrow, overLeftArrow, overBrace, underBrace
}

/// A column of `array{…}`'s preamble; `rule` is a `|`.
enum MathColumn {
    case left, center, right, rule
}

struct MathArray {
    /// The environment's name; `lines` for a formula broken with `\\` outside any environment.
    var env: String
    /// `array`'s preamble; empty for the others.
    var columns: [MathColumn]
    /// Rows of cells.
    var rows: [[[MathNode]]]
    /// How many `\hline`s stand above each row, and below the last: one more than there are rows.
    var lines: [Int]
}

indirect enum MathNode {
    /// A symbol, or a run of digits.
    case atom(MathClass, String)
    /// `{…}`: a sub-formula that is one ordinary atom to what is around it.
    case group([MathNode])
    /// `\mathbf{…}` and the like.
    case font(MathVariant, [MathNode])
    /// `\mathbin{…}` and the like: a sub-formula with the class it is given.
    case classed(MathClass, [MathNode])
    /// Text with its spaces, as `\text{…}` holds it.
    case text(MathVariant, String)
    case scripts(base: MathNode, sub: [MathNode]?, sup: [MathNode]?)
    /// A big operator (`symbol`) or a function name.
    case op(text: String, symbol: Bool, limits: MathLimits)
    case frac(MathFracKind, num: [MathNode], den: [MathNode])
    case sqrt(index: [MathNode]?, body: [MathNode])
    /// `\left … \right`, with any `\middle` among what they enclose. `.` is no delimiter.
    case leftRight(left: String, right: String, body: [MathNode])
    case middle(String)
    /// `\big(` and the like: a delimiter of size 1 to 4, with the class `\bigl`, `\bigr`, `\bigm` give it.
    case big(size: Int, kind: MathClass, delim: String)
    case accent(MathAccent, [MathNode])
    /// `\overset`, `\underset`, `\stackrel` (`rel`: a relation whatever its base).
    case stack(over: [MathNode]?, under: [MathNode]?, base: [MathNode], rel: Bool)
    /// A space, in mu (eighteenths of an em).
    case space(Double)
    /// `\displaystyle` and the like, over what follows in the group.
    case style(MathLevel, [MathNode])
    /// `\color` over what follows in the group, or `\textcolor` over its argument. Nil: a colour not known.
    case color(UInt32?, [MathNode])
    case array(MathArray)
    case phantom([MathNode])
    case boxed([MathNode])
    /// `\tag{…}` (`\tag*` without parentheses), always the last node of a formula.
    case tag([MathNode], parens: Bool)
    /// A command this engine does not know, as written: drawn in red.
    case unknown(String)
}

/// Why TeX could not be read: its structure is broken (an unbalanced brace, `\left` without `\right`, a missing
/// argument). An unknown command is no error: it is drawn in red as its own name.
struct MathError: Error, Equatable {
    let message: String
    /// UTF-16 units of the TeX.
    let range: Range<Int>
}

/// TeX's mathematics read into a tree: atoms with the class TeX gives them, and what is built of them (scripts,
/// fractions, radicals, delimiters, accents, arrays). Spaces count only inside text; `%` starts a comment.
///
/// The Rust port (`windows/crates/core/src/math/parse.rs`) is the same parser on UTF-8 bytes; both are held to
/// `Tests/Math/cases.txt`. Offsets here are UTF-16 units of the TeX.
struct MathParser {
    /// How deeply groups may nest: past this a formula is refused rather than read at the risk of the stack.
    static let maxDepth = 100

    /// Reads `tex`; `display` says whether it is a displayed formula, the only kind that may have a `\tag`.
    static func parse(_ tex: String, display: Bool) throws -> [MathNode] {
        var parser = MathParser(units: Array(tex.utf16))
        var lines = [try parser.row()]
        loop: while true {
            let (token, range) = parser.next()
            switch token {
            case .end: break loop
            case .cmd("\\"), .cmd("newline"), .cmd("cr"):
                parser.skipDimension()
                lines.append(try parser.row())
            case .char("}"): throw MathError(message: "Unmatched }", range: range)
            case .char("&"): throw MathError(message: "& outside an array", range: range)
            case .char("$"): throw MathError(message: "$ inside mathematics", range: range)
            case .char: throw MathError(message: "Unexpected ]", range: range)
            case .cmd("right"): throw MathError(message: "\\right without \\left", range: range)
            case .cmd("middle"): throw MathError(message: "\\middle outside \\left…\\right", range: range)
            case .cmd("end"): throw MathError(message: "\\end without \\begin", range: range)
            case .cmd: throw MathError(message: "\\hline outside an array", range: range)
            }
        }
        var nodes: [MathNode]
        if lines.count == 1 {
            nodes = lines[0]
        } else {
            let rows = lines.map { [$0] }
            nodes = [.array(MathArray(env: "lines", columns: [], rows: rows, lines: Array(repeating: 0, count: lines.count + 1)))]
        }
        if let (body, parens, range) = parser.tag {
            if !display { throw MathError(message: "\\tag works only in displayed formulas", range: range) }
            nodes.append(.tag(body, parens: parens))
        }
        return nodes
    }

    enum Token: Equatable {
        case end
        case char(Unicode.Scalar)
        /// A command's name without its backslash: letters, or the one character after it.
        case cmd(String)
    }

    let units: [UInt16]
    var at = 0
    var depth = 0
    /// Inside `\sqrt[…]`: a `]` ends the row.
    var bracket = false
    var tag: ([MathNode], Bool, Range<Int>)?

    init(units: [UInt16]) {
        self.units = units
    }

    // MARK: Tokens

    func text(_ range: Range<Int>) -> String {
        String(decoding: units[range], as: UTF16.self)
    }

    /// The character at `i` and how many units it takes.
    func scalar(at i: Int) -> (Unicode.Scalar, Int) {
        let unit = units[i]
        if UTF16.isLeadSurrogate(unit), i + 1 < units.count, UTF16.isTrailSurrogate(units[i + 1]) {
            let value = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(units[i + 1]) - 0xDC00)
            return (Unicode.Scalar(value) ?? "\u{FFFD}", 2)
        }
        return (Unicode.Scalar(unit) ?? "\u{FFFD}", 1)
    }

    static func isLetter<Unit: BinaryInteger>(_ unit: Unit) -> Bool {
        (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
    }

    static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }

    /// Skips spaces and comments.
    mutating func skip() {
        while at < units.count {
            let unit = units[at]
            if Self.isSpace(unit) {
                at += 1
            } else if unit == 0x25 {
                while at < units.count && units[at] != 0x0A { at += 1 }
            } else {
                break
            }
        }
    }

    func token(at i: Int) -> (Token, Range<Int>) {
        guard i < units.count else { return (.end, i..<i) }
        let (c, width) = scalar(at: i)
        if c != "\\" { return (.char(c), i..<(i + width)) }
        var j = i + 1
        while j < units.count && Self.isLetter(units[j]) { j += 1 }
        if j > i + 1 { return (.cmd(text((i + 1)..<j)), i..<j) }
        guard i + 1 < units.count else { return (.cmd(""), i..<(i + 1)) }
        let (next, nextWidth) = scalar(at: i + 1)
        return (.cmd(String(Character(next))), i..<(i + 1 + nextWidth))
    }

    /// The next token past spaces and comments, without taking it.
    mutating func peek() -> (Token, Range<Int>) {
        skip()
        return token(at: at)
    }

    mutating func next() -> (Token, Range<Int>) {
        let (token, range) = peek()
        at = range.upperBound
        return (token, range)
    }

    /// One level deeper; refused past `maxDepth`.
    mutating func enter() throws {
        depth += 1
        if depth > Self.maxDepth { throw MathError(message: "Formula nested too deeply", range: at..<at) }
    }

    static func ends(_ token: Token) -> Bool {
        switch token {
        case .cmd("\\"), .cmd("newline"), .cmd("cr"), .cmd("end"), .cmd("right"), .cmd("middle"), .cmd("hline"): return true
        default: return false
        }
    }

    // MARK: Rows

    /// Atoms up to the end of the group they are in: a closing brace, `&`, `\\`, `\end`, `\right`, `\middle`,
    /// `\hline`, a `$`, the end, or the `]` that closes `\sqrt[…]`. What ends them is left for the caller.
    mutating func row() throws -> [MathNode] {
        try enter()
        var nodes: [MathNode] = []
        loop: while true {
            let (token, range) = peek()
            switch token {
            case .end, .char("}"), .char("&"), .char("$"): break loop
            case .char("]") where bracket: break loop
            case let t where Self.ends(t): break loop
            case .char("^"), .char("_"):
                at = range.upperBound
                try script(&nodes, sup: token == .char("^"), at: range)
            case .char("'"):
                try primes(&nodes, at: range)
            default:
                if let node = try atom(&nodes) { nodes.append(node) }
            }
        }
        depth -= 1
        return nodes
    }

    /// The rest of a group whose `{` stood at `open`, with its `}`.
    mutating func groupRest(_ open: Range<Int>) throws -> [MathNode] {
        let saved = bracket
        bracket = false
        let body = try row()
        bracket = saved
        guard case (.char("}"), _) = next() else { throw MathError(message: "Missing } for this {", range: open) }
        return body
    }

    /// A command's argument: a group, or the one token that follows (which may be a command with arguments of
    /// its own, so this counts as a level of nesting).
    mutating func argument(_ of: Range<Int>) throws -> [MathNode] {
        try enter()
        let argument = try argumentInside(of)
        depth -= 1
        return argument
    }

    mutating func argumentInside(_ of: Range<Int>) throws -> [MathNode] {
        let (token, range) = peek()
        switch token {
        case .char("{"):
            at = range.upperBound
            return try groupRest(range)
        case .end, .char("}"), .char("&"), .char("$"), .char("^"), .char("_"):
            throw missing(of)
        case let t where Self.ends(t):
            throw missing(of)
        case .char("]") where bracket:
            throw missing(of)
        case .char(let c) where ("0"..."9").contains(c):
            at = range.upperBound
            return [.atom(.ord, String(Character(c)))]
        default:
            var nodes: [MathNode] = []
            if let node = try atom(&nodes) { nodes.append(node) }
            return nodes
        }
    }

    func missing(_ of: Range<Int>) -> MathError {
        MathError(message: "Missing argument for \(text(of))", range: of)
    }

    /// A `^` or `_` and its argument, put on the last atom.
    mutating func script(_ nodes: inout [MathNode], sup: Bool, at range: Range<Int>) throws {
        let argument = try self.argument(range)
        var base: MathNode = .group([])
        var subNodes: [MathNode]?
        var supNodes: [MathNode]?
        if let last = nodes.popLast() {
            if case .scripts(let b, let s, let p) = last {
                base = b; subNodes = s; supNodes = p
            } else {
                base = last
            }
        }
        if sup {
            if supNodes != nil { throw MathError(message: "Double superscript", range: range) }
            supNodes = argument
        } else {
            if subNodes != nil { throw MathError(message: "Double subscript", range: range) }
            subNodes = argument
        }
        nodes.append(.scripts(base: base, sub: subNodes, sup: supNodes))
    }

    /// `'`s: primes in the superscript of the last atom, with what a `^` right after them adds.
    mutating func primes(_ nodes: inout [MathNode], at range: Range<Int>) throws {
        var primes: [MathNode] = []
        while case (.char("'"), let r) = peek() {
            at = r.upperBound
            primes.append(.atom(.ord, "′"))
        }
        if case (.char("^"), let r) = peek() {
            at = r.upperBound
            primes += try argument(r)
        }
        var base: MathNode = .group([])
        var sub: [MathNode]?
        if let last = nodes.popLast() {
            if case .scripts(let b, let s, let p) = last {
                if p != nil { throw MathError(message: "Double superscript", range: range) }
                base = b; sub = s
            } else {
                base = last
            }
        }
        nodes.append(.scripts(base: base, sub: sub, sup: primes))
    }

    /// The next atom, or nil for what only changes the atoms before it (`\limits`, `\tag`).
    mutating func atom(_ nodes: inout [MathNode]) throws -> MathNode? {
        let (token, range) = next()
        switch token {
        case .char("{"):
            return .group(try groupRest(range))
        case .char("~"):
            return .space(MathSymbols.nbspMu)
        case .char(let c) where ("0"..."9").contains(c):
            // A number is one atom: digits, and a point between them.
            let units = self.units
            let digit = { (i: Int) in i < units.count && units[i] >= 0x30 && units[i] <= 0x39 }
            var end = range.upperBound
            while end < units.count {
                if digit(end) || (units[end] == 0x2E && digit(end + 1)) { end += 1 } else { break }
            }
            at = end
            return .atom(.ord, text(range.lowerBound..<end))
        case .char(let c):
            if let (text, limits) = MathSymbols.operatorChar(c) {
                return .op(text: text, symbol: true, limits: limits ? .display : .never)
            }
            let (text, kind) = MathSymbols.character(c)
            return .atom(kind, text)
        case .cmd(let name):
            return try command(name, at: range, nodes: &nodes)
        case .end:
            return nil
        }
    }

    // MARK: Commands

    mutating func command(_ name: String, at range: Range<Int>, nodes: inout [MathNode]) throws -> MathNode? {
        if let (text, kind) = MathSymbols.symbol(name) { return .atom(kind, text) }
        if let (text, limits) = MathSymbols.op(name) { return .op(text: text, symbol: true, limits: limits ? .display : .never) }
        if let (text, limits) = MathSymbols.function(name) { return .op(text: text, symbol: false, limits: limits ? .display : .never) }
        if let mu = MathSymbols.space(name) { return .space(mu) }
        if let accent = MathSymbols.accent(name) { return .accent(accent, try argument(range)) }
        if let variant = MathSymbols.font(name) { return .font(variant, try argument(range)) }
        if let variant = MathSymbols.fontSwitch(name) { return .font(variant, try row()) }
        if let variant = MathSymbols.textFont(name) {
            var pieces: [MathNode] = []
            try textArgument(variant, of: range, into: &pieces)
            return pieces.count == 1 ? pieces[0] : .group(pieces)
        }
        if let kind = MathSymbols.classCommand(name) { return .classed(kind, try argument(range)) }
        if let level = MathSymbols.style(name) { return .style(level, try row()) }
        if let (size, kind) = MathSymbols.big(name) {
            return .big(size: size, kind: kind, delim: try delimiter(after: range))
        }
        if let kind = MathSymbols.fraction(name) {
            let num = try argument(range)
            let den = try argument(range)
            return .frac(kind, num: num, den: den)
        }
        switch name {
        case "sqrt":
            var index: [MathNode]?
            if case (.char("["), let open) = peek() {
                at = open.upperBound
                let saved = bracket
                bracket = true
                let inside = try row()
                bracket = saved
                guard case (.char("]"), _) = next() else { throw MathError(message: "Missing ] for this [", range: open) }
                index = inside
            }
            return .sqrt(index: index, body: try argument(range))
        case "left":
            return try leftRight(range)
        case "begin":
            return try environment(range)
        case "operatorname":
            let limits: MathLimits = star() ? .display : .never
            let body = try argument(range)
            var text = ""
            Self.plainText(body, into: &text)
            return .op(text: text, symbol: false, limits: limits)
        case "limits", "nolimits", "displaylimits":
            if case .op(let text, let symbol, _)? = nodes.last {
                let limits: MathLimits = name == "limits" ? .always : name == "nolimits" ? .never : .display
                nodes[nodes.count - 1] = .op(text: text, symbol: symbol, limits: limits)
            }
            return nil
        case "not":
            return negation()
        case "overset", "underset", "stackrel":
            let first = try argument(range)
            let base = try argument(range)
            return name == "underset"
                ? .stack(over: nil, under: first, base: base, rel: false)
                : .stack(over: first, under: nil, base: base, rel: name == "stackrel")
        case "color":
            let color = try self.color(range)
            return .color(color, try row())
        case "textcolor":
            let color = try self.color(range)
            return .color(color, try argument(range))
        case "boxed":
            return .boxed(try argument(range))
        case "phantom":
            return .phantom(try argument(range))
        case "tag":
            let parens = !star()
            var body: [MathNode] = []
            try textArgument(.normal, of: range, into: &body)
            if tag != nil { throw MathError(message: "Only one \\tag in a formula", range: range) }
            tag = (body, parens, range)
            return nil
        default:
            return .unknown("\\" + name)
        }
    }

    /// Takes a `*` right after a command.
    mutating func star() -> Bool {
        if case (.char("*"), let range) = peek() {
            at = range.upperBound
            return true
        }
        return false
    }

    /// What follows `\left`, `\right`, `\middle` or `\big` (the command at `of`).
    mutating func delimiter(after of: Range<Int>) throws -> String {
        let (token, range) = peek()
        var found: String?
        switch token {
        case .char(let c): found = MathSymbols.delimiterChar(c)
        case .cmd(let name): found = MathSymbols.delimiterCommand(name)
        case .end: found = nil
        }
        guard let found else { throw MathError(message: "Missing delimiter after \(text(of))", range: of) }
        at = range.upperBound
        return found
    }

    /// `\left` (at `range`) to its `\right`, with the `\middle`s between.
    mutating func leftRight(_ range: Range<Int>) throws -> MathNode {
        let left = try delimiter(after: range)
        let saved = bracket
        bracket = false
        var body = try row()
        while true {
            switch next() {
            case (.cmd("middle"), let r):
                body.append(.middle(try delimiter(after: r)))
                body += try row()
            case (.cmd("right"), let r):
                let right = try delimiter(after: r)
                bracket = saved
                return .leftRight(left: left, right: right, body: body)
            default:
                throw MathError(message: "Missing \\right for this \\left", range: range)
            }
        }
    }

    /// `\not` and the relation it negates: the negated symbol where there is one, else the symbol struck through.
    mutating func negation() -> MathNode {
        let (token, range) = peek()
        var found: (String, MathClass)?
        switch token {
        case .char(let c) where !"{}&$^_\\".unicodeScalars.contains(c): found = MathSymbols.character(c)
        case .cmd(let name): found = MathSymbols.symbol(name)
        default: found = nil
        }
        guard let (text, kind) = found else { return .atom(.rel, "\u{338}") }
        at = range.upperBound
        return .atom(kind, MathSymbols.negated(text))
    }

    /// The text of a `{…}` argument as written, for names (`\begin{…}`) and colours.
    mutating func word(_ of: Range<Int>) throws -> String {
        guard case (.char("{"), let open) = peek() else { throw missing(of) }
        var end = open.upperBound
        while end < units.count && units[end] != 0x7D { end += 1 }
        guard end < units.count else { throw MathError(message: "Missing } for this {", range: open) }
        at = end + 1
        return text(open.upperBound..<end).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func color(_ of: Range<Int>) throws -> UInt32? {
        MathSymbols.color(try word(of))
    }

    /// Skips the `[…]` a `\\` may have, a gap this layout leaves out.
    mutating func skipDimension() {
        guard case (.char("["), let open) = peek() else { return }
        var end = open.upperBound
        while end < units.count && units[end] != 0x5D { end += 1 }
        if end < units.count { at = end + 1 }
    }

    // MARK: Environments

    mutating func environment(_ range: Range<Int>) throws -> MathNode {
        let name = try word(range)
        guard let env = MathSymbols.environment(name) else {
            throw MathError(message: "Unknown environment \(name)", range: range.lowerBound..<at)
        }
        var columns: [MathColumn] = []
        if env == "array" {
            for c in try word(range) {
                switch c {
                case "l": columns.append(.left)
                case "c": columns.append(.center)
                case "r": columns.append(.right)
                case "|", ":": columns.append(.rule)
                default: break
                }
            }
        }
        let saved = bracket
        bracket = false
        var rows: [[[MathNode]]] = []
        var lines = [0]
        var row: [[MathNode]] = []
        loop: while true {
            if row.isEmpty {
                while case (.cmd("hline"), let r) = peek() {
                    at = r.upperBound
                    lines[lines.count - 1] += 1
                }
            }
            row.append(try self.row())
            switch next() {
            case (.char("&"), _):
                continue
            case (.cmd("\\"), _), (.cmd("newline"), _), (.cmd("cr"), _):
                skipDimension()
                rows.append(row)
                row = []
                lines.append(0)
            case (.cmd("end"), let r):
                let end = try word(r)
                if end != name {
                    throw MathError(message: "\\begin{\(name)} ended by \\end{\(end)}", range: r.lowerBound..<at)
                }
                // A `\\` before `\end` makes no row of its own.
                let empty = row.count == 1 && row[0].isEmpty
                if !(empty && !rows.isEmpty) {
                    rows.append(row)
                    lines.append(0)
                }
                break loop
            case (.cmd("hline"), let r):
                throw MathError(message: "\\hline must start a row", range: r)
            default:
                throw MathError(message: "Missing \\end{\(name)}", range: range)
            }
        }
        bracket = saved
        return .array(MathArray(env: env, columns: columns, rows: rows, lines: lines))
    }

    // MARK: Text

    /// The argument of `\text` and the like: a group read as text, or one character.
    mutating func textArgument(_ variant: MathVariant, of: Range<Int>, into out: inout [MathNode]) throws {
        switch peek() {
        case (.char("{"), let open):
            at = open.upperBound
            try textGroup(variant, open: open, into: &out)
        case (.char(let c), let range) where !"}&$^_".unicodeScalars.contains(c):
            at = range.upperBound
            out.append(.text(variant, String(Character(c))))
        default:
            throw missing(of)
        }
    }

    /// Text up to the `}` that closes the `{` at `open`: runs of text with their spaces (each run of them one
    /// space), and the mathematics between `$`s.
    mutating func textGroup(_ variant: MathVariant, open: Range<Int>, into out: inout [MathNode]) throws {
        try enter()
        var text = ""
        func flush(_ text: inout String, _ out: inout [MathNode]) {
            if !text.isEmpty {
                out.append(.text(variant, text))
                text = ""
            }
        }
        while true {
            guard at < units.count else { throw MathError(message: "Missing } for this {", range: open) }
            let (c, width) = scalar(at: at)
            switch c {
            case "}":
                at += 1
                flush(&text, &out)
                depth -= 1
                return
            case "{":
                flush(&text, &out)
                let inner = at..<(at + 1)
                at += 1
                try textGroup(variant, open: inner, into: &out)
            case "$":
                flush(&text, &out)
                let dollar = at..<(at + 1)
                at += 1
                let saved = bracket
                bracket = false
                out += try row()
                bracket = saved
                guard case (.char("$"), _) = next() else { throw MathError(message: "Missing $ for this $", range: dollar) }
            case "%":
                while at < units.count && units[at] != 0x0A { at += 1 }
            case "\\":
                let (command, range) = self.token(at: at)
                at = range.upperBound
                guard case .cmd(let name) = command else { continue }
                if let inner = MathSymbols.textFont(name) {
                    flush(&text, &out)
                    try textArgument(inner, of: range, into: &out)
                    continue
                }
                switch name {
                case "$", "%", "&", "#", "_", "{", "}": text += name
                case " ": text += " "
                case "textbackslash": text += "\\"
                case "ldots", "dots", "textellipsis": text += "…"
                case "\\", "newline": break
                default:
                    flush(&text, &out)
                    if let mu = MathSymbols.space(name) {
                        out.append(.space(mu))
                    } else {
                        out.append(.unknown("\\" + name))
                    }
                }
                // Spaces after a command's name are not text.
                if name.utf8.allSatisfy(Self.isLetter) {
                    while at < units.count && (Self.isSpace(units[at]) || units[at] == 0x0C) { at += 1 }
                }
            case "~":
                at += 1
                text += "\u{a0}"
            case "-":
                var dashes = 0
                while dashes < 3 && at + dashes < units.count && units[at + dashes] == 0x2D { dashes += 1 }
                at += dashes
                text += dashes == 3 ? "—" : dashes == 2 ? "–" : "-"
            case let c where c.properties.isWhitespace:
                at += width
                if !text.hasSuffix(" ") { text += " " }
            default:
                at += width
                text.unicodeScalars.append(c)
            }
        }
    }

    /// The text of what `\operatorname{…}` holds.
    static func plainText(_ nodes: [MathNode], into out: inout String) {
        for node in nodes {
            switch node {
            case .atom(_, let text), .text(_, let text):
                out += text == "−" ? "-" : text == "∗" ? "*" : text
            case .group(let body), .font(_, let body), .classed(_, let body):
                plainText(body, into: &out)
            case .space:
                out += " "
            default:
                break
            }
        }
    }
}
