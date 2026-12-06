import Foundation

// TeX mathematics set natively, for the Markdown page: read into a tree (`MathParser`), set as TeX sets it into
// glyphs, rules and paths placed about a baseline (`MathLayout.layout`), or written as MathML Core for the HTML
// export (`MathML`). Nothing here reads a font or draws: text is measured through `MathMeasure`, and every other
// dimension is a fraction of the em, close to STIX Two Math's. The Rust port is `windows/crates/core/src/math/`.

/// A face text of a formula is set in.
enum MathFont: Hashable {
    /// The math face, upright: symbols, operators, digits, function names and text, and letters in every
    /// alphabet when the face has the Mathematical Alphanumeric Symbols.
    case math
    /// Italic letters where the math face has no Mathematical Alphanumeric Symbols, and `\textit`.
    case italic
    /// Bold where the math face has no bold letters, and `\textbf`.
    case bold
    case boldItalic
}

/// What `MathMeasure` says of a piece of text: its advance, and the ascent and descent of the face it is set in.
struct MathMetrics: Equatable {
    var width: Double
    var ascent: Double
    var descent: Double
}

/// How the interface measures text for the layout.
protocol MathMeasure {
    /// Width and the font's ascent and descent for `text` set in `font` at `size` points.
    func measure(_ text: String, font: MathFont, size: Double) -> MathMetrics
    /// Whether the math face has the Mathematical Alphanumeric Symbols (U+1D400…), so italic x is 𝑥.
    var hasMathAlphanumerics: Bool { get }
}

/// A step of a path, in points.
enum MathPathCmd: Equatable {
    case move(Double, Double)
    case line(Double, Double)
    /// A control point, then the end.
    case quad(Double, Double, Double, Double)
    /// Two control points, then the end.
    case cubic(Double, Double, Double, Double, Double, Double)
    case close

    func shifted(_ dx: Double, _ dy: Double) -> MathPathCmd {
        switch self {
        case .move(let x, let y): return .move(x + dx, y + dy)
        case .line(let x, let y): return .line(x + dx, y + dy)
        case .quad(let x1, let y1, let x, let y): return .quad(x1 + dx, y1 + dy, x + dx, y + dy)
        case .cubic(let x1, let y1, let x2, let y2, let x, let y): return .cubic(x1 + dx, y1 + dy, x2 + dx, y2 + dy, x + dx, y + dy)
        case .close: return .close
        }
    }
}

/// Something a formula draws, placed from the left end of its baseline with y growing downwards. A colour
/// (0xRRGGBB) is given only where `\color` gave one; nil is the caller's text colour.
enum MathItem: Equatable {
    /// Text whose baseline starts at `x`, `y`.
    case glyphs(text: String, font: MathFont, size: Double, x: Double, y: Double, color: UInt32?)
    /// A filled rectangle; `x`, `y` is its top left corner.
    case rule(x: Double, y: Double, w: Double, h: Double, color: UInt32?)
    /// A shape, filled, or else stroked `stroke` points wide.
    case path([MathPathCmd], fill: Bool, stroke: Double, color: UInt32?)

    func shifted(_ dx: Double, _ dy: Double) -> MathItem {
        switch self {
        case .glyphs(let text, let font, let size, let x, let y, let color):
            return .glyphs(text: text, font: font, size: size, x: x + dx, y: y + dy, color: color)
        case .rule(let x, let y, let w, let h, let color):
            return .rule(x: x + dx, y: y + dy, w: w, h: h, color: color)
        case .path(let cmds, let fill, let stroke, let color):
            return .path(cmds.map { $0.shifted(dx, dy) }, fill: fill, stroke: stroke, color: color)
        }
    }
}

/// A formula laid out: how far it reaches right of, above and below the left end of its baseline, and what it
/// draws.
struct MathLayout: Equatable {
    var width: Double
    var ascent: Double
    var descent: Double
    var items: [MathItem]
    /// What `\tag{…}` gave a displayed formula, laid out on its own baseline for the caller to set at the right
    /// margin.
    var tag: MathLayout? {
        get { tags.first }
        set { tags = newValue.map { [$0] } ?? [] }
    }
    private var tags: [MathLayout] = []

    init(width: Double, ascent: Double, descent: Double, items: [MathItem]) {
        self.width = width
        self.ascent = ascent
        self.descent = descent
        self.items = items
    }

    /// Lays out `tex`, displayed (`$$…$$`, a math block) or in a line (`$…$`), with its text at `size` points.
    static func layout(_ tex: String, display: Bool, size: Double, measure: MathMeasure) throws -> MathLayout {
        let nodes = try MathParser.parse(tex, display: display)
        return MathTypesetter(measure: measure, size: size).layout(nodes, display: display)
    }
}

/// The tree set as TeX sets it: atoms in four styles with TeX's spaces between their classes, scripts shifted by
/// TeX's rules, fractions on the math axis, radicals and delimiters drawn to the size of what they hold, big
/// operators with limits, accents, and arrays with aligned columns. Dimensions are points, y grows downwards
/// from the baseline, and a box reaches from `-height` to `depth`.
final class MathTypesetter {
    // MARK: Dimensions
    // In ems of the style they are used in; STIX Two Math's MATH table where it has the value, TeX's otherwise.

    /// Scripts, and scripts of scripts, as a fraction of the size of the text they are on.
    static let scriptScale = 0.7
    static let scriptScriptScale = 0.5
    /// The math axis: the middle of `+` and `−`, where fraction bars and delimiters are centred.
    static let axisHeight = 0.258
    /// The height accents are made to sit over: an accent over anything taller moves up by the difference.
    static let accentBaseHeight = 0.48
    /// Between an accent and what it stands over.
    static let accentGap = 0.05

    static let supShiftUp = 0.36
    static let supShiftUpCramped = 0.252
    static let supBottomMin = 0.12
    static let supDropMax = 0.23
    static let subShiftDown = 0.21
    static let subTopMax = 0.368
    static let subDropMin = 0.16
    static let subSupGapMin = 0.15
    static let supBottomMaxWithSub = 0.38
    static let spaceAfterScript = 0.04
    /// How far a prime sinks in its superscript: the character is drawn high, for use on the baseline.
    static let primeDrop = 0.18

    /// TeX's `\big` to `\Bigg`.
    static let bigSizes = [1.2, 1.8, 2.4, 3.0]
    /// TeX's rule for `\left` and `\right`: they cover 0.901 of what they enclose, and fall short by at most 0.5 em.
    static let delimiterFactor = 0.901
    static let delimiterShortfall = 0.5
    /// The space a fraction keeps on each side where there is no delimiter.
    static let nullDelimiter = 0.12

    /// Fractions in text style follow TeX's proportions (the font's own would set them as high as displayed ones).
    static let fracNumShift = 0.42
    static let fracDenShift = 0.36
    static let fracNumShiftDisplay = 0.64
    static let fracDenShiftDisplay = 0.64
    static let fracGap = 0.068
    static let fracGapDisplay = 0.15
    static let rule = 0.068
    /// `\binom` and the like: a fraction without a bar.
    static let stackTopShift = 0.47
    static let stackBottomShift = 0.385
    static let stackTopShiftDisplay = 0.78
    static let stackBottomShiftDisplay = 0.69
    static let stackGap = 0.15
    static let stackGapDisplay = 0.3
    /// The strut `\cfrac` puts in its numerators.
    static let cfracStrutHeight = 0.85
    static let cfracStrutDepth = 0.35

    static let radicalGap = 0.085
    static let radicalGapDisplay = 0.17
    static let radicalRule = 0.068
    static let radicalExtraAscender = 0.078
    static let radicalKernBeforeDegree = 0.065
    static let radicalKernAfterDegree = -0.335
    static let radicalDegreeRaise = 0.55
    /// The smallest radical sign, foot to bar.
    static let surdMinHeight = 1.08

    static let overbarGap = 0.13
    static let overbarExtra = 0.068
    /// Between a wide brace or arrow and what it stands over, and between a brace and its label.
    static let wideGap = 0.1

    /// Big operators in display style, as a multiple of their size in text.
    static let displayOperatorScale = 1.4
    /// Displayed integrals are drawn this tall, twice the face's own, as TeX's are.
    static let displayIntegralHeight = 2.22
    /// How far an integral in text leans: its superscript sits that much right of its subscript.
    static let integralItalic = 0.23
    static let upperLimitGapMin = 0.135
    static let upperLimitRiseMin = 0.3
    static let lowerLimitGapMin = 0.135
    static let lowerLimitDropMin = 0.67
    /// TeX's space above upper and below lower limits.
    static let limitExtra = 0.1

    /// Rows of an array are this far apart, baseline to baseline at the least, and as tall and deep as 0.7 and
    /// 0.3 of it.
    static let arraySkip = 1.2
    /// Half the space between columns of an array.
    static let columnSep = 0.5
    static let smallColumnSep = 0.2778
    /// The extra depth rows of `aligned` and `gathered` have.
    static let jot = 0.3
    /// Between the column pairs of `aligned`, and the columns of `cases`.
    static let alignSep = 1.0
    static let arrayRule = 0.05
    static let doubleRuleSep = 0.2

    /// `\boxed`: the space inside the frame and the frame's thickness.
    static let boxSep = 0.3
    static let boxRule = 0.05

    /// TeX's thin, medium and thick spaces, in mu.
    static let muSpaces = [0.0, 3.0, 4.0, 5.0]
    /// TeX's spaces between classes (rows: the left atom's, columns: the right's, both in `MathClass` order):
    /// 1 thin, 2 medium, 3 thick; negative where TeX leaves the space out in scripts.
    static let spacing: [[Int]] = [
        [0, 1, -2, -3, 0, 0, 0, -1],
        [1, 1, 0, -3, 0, 0, 0, -1],
        [-2, -2, 0, 0, -2, 0, 0, -2],
        [-3, -3, 0, 0, -3, 0, 0, -3],
        [0, 0, 0, 0, 0, 0, 0, 0],
        [0, 1, -2, -3, 0, 0, 0, -1],
        [-1, -1, 0, -1, -1, -1, -1, -1],
        [-1, 1, -2, -3, -1, 0, -1, -1],
    ]

    /// What an unknown command is drawn in, as KaTeX draws one.
    static let errorColor: UInt32 = 0xCC0000

    // MARK: Boxes

    /// A laid-out piece: its size about its baseline, what it draws (placed from its baseline's left end), and
    /// what the pieces around it need to know of it.
    struct Box {
        var width = 0.0
        var height = 0.0
        var depth = 0.0
        var items: [MathItem] = []
        /// How far the last glyph leans out past its advance: a superscript after it moves right by as much.
        var italic = 0.0
        /// How far right of its middle an accent over it is centred (the top of a slanted letter is right of its
        /// middle).
        var skew = 0.0
        /// One glyph: scripts on it keep TeX's default shifts.
        var glyph = false

        static func sized(_ width: Double, _ height: Double, _ depth: Double) -> Box {
            Box(width: width, height: height, depth: depth)
        }

        /// Adds what `other` draws, moved by `dx`, `dy`.
        mutating func put(_ other: Box, _ dx: Double, _ dy: Double) {
            if dx != 0 || dy != 0 {
                items += other.items.map { $0.shifted(dx, dy) }
            } else {
                items += other.items
            }
        }

        mutating func rule(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: UInt32?) {
            items.append(.rule(x: x, y: y, w: w, h: h, color: color))
        }

        mutating func shift(_ dx: Double, _ dy: Double) {
            items = items.map { $0.shifted(dx, dy) }
        }
    }

    /// Where a piece is set and what of the formula around it carries over.
    struct Env {
        var level: MathLevel
        var cramped = false
        var variant: MathVariant?
        var color: UInt32?
        /// How tall `\middle` delimiters are in the `\left…\right` being set, once that is known.
        var middle = 0.0

        var scale: Double {
            switch level {
            case .display, .text: return 1
            case .script: return MathTypesetter.scriptScale
            case .scriptScript: return MathTypesetter.scriptScriptScale
            }
        }

        func with(level: MathLevel) -> Env {
            var env = self
            env.level = level
            env.cramped = false
            return env
        }

        func sup() -> Env {
            var env = self
            env.level = level <= .text ? .script : .scriptScript
            return env
        }

        func sub() -> Env {
            var env = sup()
            env.cramped = true
            return env
        }

        func num() -> Env {
            var env = self
            switch level {
            case .display: env.level = .text
            case .text: env.level = .script
            default: env.level = .scriptScript
            }
            return env
        }

        func den() -> Env {
            var env = num()
            env.cramped = true
            return env
        }

        func cramp() -> Env {
            var env = self
            env.cramped = true
            return env
        }
    }

    /// A piece of a row before the spaces between atoms are known.
    enum Piece {
        case atom(Box, MathClass, Env)
        case kern(Double)
    }

    struct Key: Hashable {
        var text: String
        var font: MathFont
        var size: Double
    }

    let measure: MathMeasure
    /// Points per em in display and text style.
    let size: Double
    let alphanumerics: Bool
    var measured: [Key: MathMetrics] = [:]

    init(measure: MathMeasure, size: Double) {
        self.measure = measure
        self.size = size.isFinite && size > 0 ? size : 1
        self.alphanumerics = measure.hasMathAlphanumerics
    }

    func layout(_ nodes: [MathNode], display: Bool) -> MathLayout {
        let env = Env(level: display ? .display : .text)
        var body = nodes
        var tag: ([MathNode], Bool)?
        if case .tag(let tagBody, let parens)? = nodes.last {
            body.removeLast()
            tag = (tagBody, parens)
        }
        var out = Self.finish(row(body, env))
        if let (tagBody, parens) = tag {
            out.tag = Self.finish(self.tag(tagBody, parens: parens, env: env.with(level: .text)))
        }
        return out
    }

    static func finish(_ b: Box) -> MathLayout {
        let sane = { (v: Double) in v.isFinite ? max(v, 0) : 0 }
        return MathLayout(width: sane(b.width), ascent: sane(b.height), descent: sane(b.depth), items: b.items)
    }

    func em(_ env: Env) -> Double {
        size * env.scale
    }

    func metrics(_ text: String, _ font: MathFont, _ size: Double) -> MathMetrics {
        let key = Key(text: text, font: font, size: size)
        if let found = measured[key] { return found }
        let m = measure.measure(text, font: font, size: size)
        let sane = { (v: Double) in v.isFinite ? max(v, 0) : 0 }
        let metrics = MathMetrics(width: sane(m.width), ascent: sane(m.ascent), descent: sane(m.descent))
        measured[key] = metrics
        return metrics
    }

    // MARK: Rows

    func row(_ nodes: [MathNode], _ env: Env) -> Box {
        var pieces: [Piece] = []
        collect(nodes, env, into: &pieces)
        return join(pieces)
    }

    /// The pieces of `nodes`, with colour and style changes opened up: they are no atoms of their own.
    func collect(_ nodes: [MathNode], _ env: Env, into out: inout [Piece]) {
        for node in nodes {
            switch node {
            case .color(let color, let body):
                var inner = env
                inner.color = color ?? env.color
                collect(body, inner, into: &out)
            case .style(let level, let body):
                collect(body, env.with(level: level), into: &out)
            case .space(let mu):
                out.append(.kern(mu * em(env) / 18))
            case .tag:
                break
            default:
                let (b, kind) = self.node(node, env)
                out.append(.atom(b, kind, env))
            }
        }
    }

    /// Pieces set side by side, with TeX's spaces between their classes.
    func join(_ input: [Piece]) -> Box {
        var pieces = input
        // A binary operator with nothing to work on is an ordinary atom (TeX's rules 5 and 6).
        let atoms = pieces.indices.filter { if case .atom = pieces[$0] { return true } else { return false } }
        func kind(_ i: Int) -> MathClass {
            if case .atom(_, let kind, _) = pieces[i] { return kind }
            return .ord
        }
        for k in atoms.indices where kind(atoms[k]) == .bin {
            let before: MathClass? = k > 0 ? kind(atoms[k - 1]) : nil
            let after: MathClass? = k + 1 < atoms.count ? kind(atoms[k + 1]) : nil
            var lone = false
            switch before {
            case nil, .bin?, .op?, .rel?, .open?, .punct?: lone = true
            default: break
            }
            switch after {
            case nil, .rel?, .close?, .punct?: lone = true
            default: break
            }
            if lone, case .atom(let b, _, let env) = pieces[atoms[k]] {
                pieces[atoms[k]] = .atom(b, .ord, env)
            }
        }
        let single = atoms.count == 1 && pieces.count == 1
        var out = Box()
        var x = 0.0
        var previous: MathClass?
        var italic = 0.0
        for piece in pieces {
            switch piece {
            case .kern(let w):
                x += w
                italic = 0
            case .atom(let b, let kind, let env):
                if let left = previous { x += space(left, kind, env) }
                out.height = max(out.height, b.height)
                out.depth = max(out.depth, b.depth)
                italic = b.italic
                if single {
                    out.skew = b.skew
                    out.glyph = b.glyph
                }
                out.put(b, x, 0)
                x += b.width
                previous = kind
            }
        }
        out.width = x
        out.italic = italic
        return out
    }

    func space(_ left: MathClass, _ right: MathClass, _ env: Env) -> Double {
        let code = Self.spacing[left.rawValue][right.rawValue]
        if code == 0 || (code < 0 && env.level >= .script) { return 0 }
        return Self.muSpaces[abs(code)] * em(env) / 18
    }

    func node(_ node: MathNode, _ env: Env) -> (Box, MathClass) {
        switch node {
        case .atom(let kind, let text):
            return (atom(text, env), kind)
        case .group(let body):
            return (row(body, env), .ord)
        case .font(let variant, let body):
            var inner = env
            inner.variant = variant
            return (row(body, inner), .ord)
        case .classed(let kind, let body):
            return (row(body, env), kind)
        case .text(let variant, let text):
            return (self.text(text, variant, env), .ord)
        case .scripts(let base, let sub, let sup):
            return scripts(base, sub, sup, env)
        case .op(let text, let symbol, _):
            if symbol { return (bigOperator(text, env), .op) }
            var b = glyphs(text, text, .math, slanted: false, em(env), env.color)
            b.glyph = false
            return (b, .op)
        case .frac(let kind, let num, let den):
            return (fraction(kind, num, den, env), .ord)
        case .sqrt(let index, let body):
            return (radical(index, body, env), .ord)
        case .leftRight(let left, let right, let body):
            return (leftRight(left, right, body, env), .inner)
        case .middle(let delim):
            return (env.middle > 0 ? delimiter(delim, env.middle, env) : Box(), .ord)
        case .big(let size, let kind, let delim):
            let height = Self.bigSizes[min(max(size, 1), 4) - 1] * em(env)
            return (delimiter(delim, height, env), kind)
        case .accent(let accent, let base):
            return (self.accent(accent, base, env), .ord)
        case .stack(let over, let under, let base, let rel):
            return stack(over, under, base, rel, env)
        case .array(let array):
            let fenced = ["pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "cases", "rcases"].contains(array.env)
            return (self.array(array, env), fenced ? .inner : .ord)
        case .phantom(let body):
            let b = row(body, env)
            return (.sized(b.width, b.height, b.depth), .ord)
        case .boxed(let body):
            return (boxed(body, env), .ord)
        case .unknown(let name):
            var b = glyphs(name, name, .math, slanted: false, em(env), Self.errorColor)
            b.glyph = false
            return (b, .ord)
        case .space, .style, .color, .tag:
            return (row([node], env), .ord)
        }
    }

    // MARK: Glyphs

    /// A symbol or a run of digits, in the alphabet the formula is in at that point.
    func atom(_ text: String, _ env: Env) -> Box {
        let (shown, font, slanted) = styled(text, env.variant, inText: false)
        return glyphs(shown, text, font, slanted: slanted, em(env), env.color)
    }

    /// Text in one face: its advance, and its height and depth from what its characters are (`source`, the
    /// characters before they were put in another alphabet).
    func glyphs(_ shown: String, _ source: String, _ font: MathFont, slanted: Bool, _ size: Double, _ color: UInt32?) -> Box {
        let m = metrics(shown, font, size)
        var height = 0.0, depth = 0.0
        var last: Unicode.Scalar = " "
        var count = 0
        for c in source.unicodeScalars {
            let h: Double, d: Double
            if let (eh, ed) = MathSymbols.extent(c, slanted: slanted) {
                (h, d) = (eh * size, ed * size)
            } else {
                (h, d) = (min(m.ascent, size), min(m.descent, size * 0.5))
            }
            height = max(height, h)
            depth = max(depth, d)
            last = c
            count += 1
        }
        let alone = count == 1
        var b = Box(width: m.width, height: height, depth: depth)
        b.italic = slanted ? MathSymbols.italicCorrection(last) * size : 0
        b.skew = slanted && alone ? MathSymbols.skew(last) * size : 0
        b.glyph = alone
        if !shown.isEmpty {
            b.items = [.glyphs(text: shown, font: font, size: size, x: 0, y: 0, color: color)]
        }
        return b
    }

    /// `text` in an alphabet: what to draw, in which face, and whether it came out slanted. Mathematics puts
    /// letters in the Mathematical Alphanumeric Symbols where the face has them; text keeps its letters and takes
    /// the face's bold and italic.
    func styled(_ text: String, _ variant: MathVariant?, inText: Bool) -> (String, MathFont, Bool) {
        var shown = String.UnicodeScalarView()
        var font = MathFont.math
        var slanted = false
        for c in text.unicodeScalars {
            let variant = variant ?? (MathSymbols.isItalicByDefault(c) ? .italic : .normal)
            let alphabetic = c.properties.isAlphabetic
            let letter = alphabetic || [.decimalNumber, .letterNumber, .otherNumber].contains(c.properties.generalCategory)
            let mapped = { (v: MathVariant) in self.alphanumerics ? MathSymbols.alphanumeric(c, v) : nil }
            var out = c
            var face = MathFont.math
            switch variant {
            case .normal:
                break
            case .italic where inText, .bold where inText, .boldItalic where inText:
                face = Self.textFace(variant)
            case .boldItalic:
                let italic = MathSymbols.isItalicByDefault(c)
                if let m = mapped(italic ? .boldItalic : .bold) {
                    out = m
                } else {
                    face = italic ? .boldItalic : .bold
                }
            case .italic, .bold:
                if let m = mapped(variant) {
                    out = m
                } else if letter && (variant == .bold || alphabetic) {
                    face = Self.textFace(variant)
                }
            default:
                if let m = mapped(variant) ?? MathSymbols.letterlike(c, variant) { out = m }
            }
            if (variant == .italic || variant == .boldItalic) && alphabetic && !inText {
                slanted = true
            }
            font = face
            shown.append(out)
        }
        return (String(shown), font, slanted)
    }

    func text(_ text: String, _ variant: MathVariant, _ env: Env) -> Box {
        let (shown, font, _) = styled(text, variant, inText: true)
        var b = glyphs(shown, text, font, slanted: false, em(env), env.color)
        b.glyph = false
        return b
    }

    // MARK: Operators and scripts

    func bigOperator(_ text: String, _ env: Env) -> Box {
        let em = em(env)
        let first = text.unicodeScalars.first ?? " "
        let integral = MathSymbols.isIntegral(first)
        if integral && env.level == .display {
            return displayedIntegral(first, env)
        }
        let size = env.level == .display ? em * Self.displayOperatorScale : em
        var b = glyphs(text, text, .math, slanted: false, size, env.color)
        // Centred on the axis.
        let shift = (b.height - b.depth) / 2 - Self.axisHeight * em
        b.height -= shift
        b.depth += shift
        b.shift(0, shift)
        b.italic = integral ? Self.integralItalic * size : 0
        b.glyph = false
        return b
    }

    /// An integral in display style, drawn: the face's own is too short, and scaled up it is too heavy.
    func displayedIntegral(_ sign: Unicode.Scalar, _ env: Env) -> Box {
        let em = em(env)
        let count = sign == "∬" || sign == "∯" ? 2 : sign == "∭" || sign == "∰" ? 3 : 1
        let height = Self.displayIntegralHeight * em
        let contour = "∮∯∰∲∳".unicodeScalars.contains(sign)
        let shape = MathShapes.integral(count: count, contour: contour, height: height, em: em)
        let top = -(Self.axisHeight * em + height / 2)
        var items: [MathItem] = [MathItem.path(shape.signs, fill: true, stroke: 0, color: env.color).shifted(0, top)]
        if let ring = shape.ring {
            items.append(MathItem.path(ring.cmds, fill: false, stroke: ring.stroke, color: env.color).shifted(0, top))
        }
        var b = Box(width: shape.width, height: -top, depth: height + top, items: items)
        b.italic = shape.lean
        return b
    }

    func scripts(_ base: MathNode, _ sub: [MathNode]?, _ sup: [MathNode]?, _ env: Env) -> (Box, MathClass) {
        var limits = false
        var operatorBase = false
        var symbolBase = false
        switch base {
        case .op(_, let symbol, let l):
            limits = l == .always || (l == .display && env.level == .display)
            operatorBase = true
            symbolBase = symbol
        case .accent(.overBrace, _):
            limits = sub == nil
        case .accent(.underBrace, _):
            limits = sup == nil
        default:
            break
        }
        let (b, kind) = node(base, env)
        if limits {
            let over = sup.map { row($0, env.sup()) }
            let under = sub.map { row($0, env.sub()) }
            return (self.limits(b, over, under, italic: b.italic, gaps: operatorBase, env), kind)
        }
        let em = em(env)
        let supBox: Box? = sup.map { s in
            var primes = 0
            while primes < s.count, case .atom(_, "′") = s[primes] { primes += 1 }
            if primes == 0 { return row(s, env.sup()) }
            let drop = Self.primeDrop * self.em(env.sup())
            var b = row(Array(s[..<primes]), env.sup())
            b.shift(0, drop)
            b.height -= drop
            if primes < s.count {
                let rest = row(Array(s[primes...]), env.sup())
                b.height = max(b.height, rest.height)
                b.depth = max(b.depth, rest.depth)
                let x = b.width
                b.width += rest.width
                b.put(rest, x, 0)
            }
            return b
        }
        let subBox = sub.map { row($0, env.sub()) }
        var up = b.glyph ? 0 : b.height - Self.supDropMax * em
        var down = b.glyph ? 0 : b.depth + Self.subDropMin * em
        let shiftUp = (env.cramped ? Self.supShiftUpCramped : Self.supShiftUp) * em
        switch (supBox, subBox) {
        case (let p?, nil):
            up = max(up, shiftUp, p.depth + Self.supBottomMin * em)
        case (nil, let q?):
            down = max(down, Self.subShiftDown * em, q.height - Self.subTopMax * em)
        case (let p?, let q?):
            up = max(up, shiftUp, p.depth + Self.supBottomMin * em)
            down = max(down, Self.subShiftDown * em)
            let gap = (up - p.depth) - (q.height - down)
            if gap < Self.subSupGapMin * em {
                down += Self.subSupGapMin * em - gap
                let lift = Self.supBottomMaxWithSub * em - (up - p.depth)
                if lift > 0 {
                    up += lift
                    down -= lift
                }
            }
        case (nil, nil):
            return (b, kind)
        }
        let (supX, subX) = symbolBase ? (b.width, b.width - b.italic) : (b.width + b.italic, b.width)
        var out = Box.sized(b.width, b.height, b.depth)
        out.put(b, 0, 0)
        var right = out.width
        if let p = supBox {
            out.height = max(out.height, up + p.height)
            right = max(right, supX + p.width)
            out.put(p, supX, -up)
        }
        if let q = subBox {
            out.depth = max(out.depth, down + q.depth)
            right = max(right, subX + q.width)
            out.put(q, subX, down)
        }
        out.width = right + Self.spaceAfterScript * em
        return (out, kind)
    }

    /// `op` with `over` above and `under` below it, centred, the upper leaning right and the lower left by half
    /// of `italic`. `gaps`: an operator's limits, with TeX's room around them; else the tighter room of
    /// `\overset`.
    func limits(_ op: Box, _ over: Box?, _ under: Box?, italic: Double, gaps: Bool, _ env: Env) -> Box {
        let em = em(env)
        let width = max(op.width, over?.width ?? 0, under?.width ?? 0)
        var parts: [(Box, Double, Double)] = []
        var height = op.height, depth = op.depth
        if let p = over {
            let gap = gaps ? max(Self.upperLimitGapMin * em, Self.upperLimitRiseMin * em - p.depth) : Self.wideGap * em
            let y = -(op.height + gap + p.depth)
            height = op.height + gap + p.depth + p.height + (gaps ? Self.limitExtra * em : 0)
            parts.append((p, (width - p.width) / 2 + italic / 2, y))
        }
        if let q = under {
            let gap = gaps ? max(Self.lowerLimitGapMin * em, Self.lowerLimitDropMin * em - q.height) : Self.wideGap * em
            let y = op.depth + gap + q.height
            depth = op.depth + gap + q.height + q.depth + (gaps ? Self.limitExtra * em : 0)
            parts.append((q, (width - q.width) / 2 - italic / 2, y))
        }
        parts.append((op, (width - op.width) / 2, 0))
        let left = parts.map(\.1).reduce(0, min)
        let right = parts.map { $0.1 + $0.0.width }.reduce(width, max)
        var out = Box.sized(right - left, height, depth)
        for (b, x, y) in parts {
            out.put(b, x - left, y)
        }
        return out
    }

    func stack(_ over: [MathNode]?, _ under: [MathNode]?, _ base: [MathNode], _ rel: Bool, _ env: Env) -> (Box, MathClass) {
        var kind = MathClass.ord
        if rel {
            kind = .rel
        } else if base.count == 1, case .atom(let k, _) = base[0], k == .bin || k == .rel {
            kind = k
        }
        let b = row(base, env)
        let o = over.map { row($0, env.sup()) }
        let u = under.map { row($0, env.sub()) }
        return (limits(b, o, u, italic: 0, gaps: false, env), kind)
    }

    // MARK: Fractions and radicals

    func fraction(_ kind: MathFracKind, _ num: [MathNode], _ den: [MathNode], _ outer: Env) -> Box {
        var env = outer
        switch kind {
        case .dfrac, .dbinom, .cfrac: env = outer.with(level: .display)
        case .tfrac, .tbinom: env = outer.with(level: .text)
        default: break
        }
        let bar = !(kind == .binom || kind == .dbinom || kind == .tbinom)
        let em = em(env)
        let display = env.level == .display
        let (numEnv, denEnv) = kind == .cfrac ? (env, env.cramp()) : (env.num(), env.den())
        var n = row(num, numEnv)
        let d = row(den, denEnv)
        if kind == .cfrac {
            n.height = max(n.height, Self.cfracStrutHeight * em)
            n.depth = max(n.depth, Self.cfracStrutDepth * em)
        }
        let axis = Self.axisHeight * em
        let thick = bar ? Self.rule * em : 0
        var (up, down): (Double, Double)
        switch (bar, display) {
        case (true, true): (up, down) = (Self.fracNumShiftDisplay, Self.fracDenShiftDisplay)
        case (true, false): (up, down) = (Self.fracNumShift, Self.fracDenShift)
        case (false, true): (up, down) = (Self.stackTopShiftDisplay, Self.stackBottomShiftDisplay)
        case (false, false): (up, down) = (Self.stackTopShift, Self.stackBottomShift)
        }
        up *= em
        down *= em
        if bar {
            let gap = (display ? Self.fracGapDisplay : Self.fracGap) * em
            let above = (up - n.depth) - (axis + thick / 2)
            if above < gap { up += gap - above }
            let below = (axis - thick / 2) - (d.height - down)
            if below < gap { down += gap - below }
        } else {
            let gap = (display ? Self.stackGapDisplay : Self.stackGap) * em
            let clear = (up - n.depth) - (d.height - down)
            if clear < gap {
                up += (gap - clear) / 2
                down += (gap - clear) / 2
            }
        }
        let width = max(n.width, d.width)
        let pad = bar ? Self.nullDelimiter * em : 0
        var out = Box.sized(width + 2 * pad, up + n.height, down + d.depth)
        out.put(n, pad + (width - n.width) / 2, -up)
        out.put(d, pad + (width - d.width) / 2, down)
        if bar {
            out.rule(pad, -(axis + thick / 2), width, thick, env.color)
            return out
        }
        return delimited("(", out, ")", env)
    }

    func radical(_ index: [MathNode]?, _ body: [MathNode], _ env: Env) -> Box {
        let em = em(env)
        let b = row(body, env.cramp())
        let thick = Self.radicalRule * em
        let gap = (env.level == .display ? Self.radicalGapDisplay : Self.radicalGap) * em
        let inner = b.height + b.depth
        let total = max(inner + gap + thick, Self.surdMinHeight * em)
        let clearance = total - thick > inner + gap ? (gap + total - thick - inner) / 2 : gap
        let top = -(b.height + clearance + thick)
        let bottom = top + total
        let surd = MathShapes.surd(height: total, em: em)
        var out = Box()
        var x = 0.0
        var height = b.height + clearance + thick + Self.radicalExtraAscender * em
        if let index {
            let i = row(index, env.with(level: .scriptScript))
            let y = bottom - Self.radicalDegreeRaise * total - i.depth
            height = max(height, i.height - y)
            let before = Self.radicalKernBeforeDegree * em
            x = max(before + i.width + Self.radicalKernAfterDegree * em, 0)
            out.put(i, before, y)
        }
        out.items.append(MathItem.path(surd.cmds, fill: true, stroke: 0, color: env.color).shifted(x, top))
        let start = x + surd.width
        out.rule(start - 0.01 * em, top, b.width + 0.01 * em, thick, env.color)
        out.width = start + b.width
        out.height = height
        out.depth = max(b.depth, bottom)
        out.put(b, start, 0)
        return out
    }

    // MARK: Delimiters

    /// How tall the delimiters around something this high and deep are (TeX's rule for `\left` and `\right`).
    func delimiterSize(_ height: Double, _ depth: Double, _ env: Env) -> Double {
        let em = em(env)
        let axis = Self.axisHeight * em
        let reach = max(height - axis, depth + axis)
        return max(reach * 2 * Self.delimiterFactor, 2 * reach - Self.delimiterShortfall * em)
    }

    /// A delimiter about `height` tall, centred on the axis: the face's own where that is tall enough, else drawn.
    func delimiter(_ delim: String, _ height: Double, _ env: Env) -> Box {
        let em = em(env)
        if delim == "." { return .sized(Self.nullDelimiter * em, 0, 0) }
        var natural = 0.0
        if let c = delim.unicodeScalars.first, let (h, d) = MathSymbols.extent(c, slanted: false) {
            natural = (h + d) * em
        }
        if height <= natural * 1.01 {
            var b = glyphs(delim, delim, .math, slanted: false, em, env.color)
            b.glyph = false
            return b
        }
        guard let shape = MathShapes.delimiter(delim, height: height, em: em) else {
            return glyphs(delim, delim, .math, slanted: false, em, env.color)
        }
        let top = -(Self.axisHeight * em + height / 2)
        let path = MathItem.path(shape.cmds, fill: true, stroke: 0, color: env.color).shifted(0, top)
        return Box(width: shape.width, height: -top, depth: height + top, items: [path])
    }

    /// `inner` between delimiters sized to it.
    func delimited(_ left: String, _ inner: Box, _ right: String, _ env: Env) -> Box {
        let height = delimiterSize(inner.height, inner.depth, env)
        let l = delimiter(left, height, env)
        let r = delimiter(right, height, env)
        var out = Box.sized(0, max(inner.height, l.height, r.height), max(inner.depth, l.depth, r.depth))
        var x = 0.0
        for b in [l, inner, r] {
            out.put(b, x, 0)
            x += b.width
        }
        out.width = x
        return out
    }

    func leftRight(_ left: String, _ right: String, _ body: [MathNode], _ env: Env) -> Box {
        var plain = env
        plain.middle = 0
        var inner = row(body, plain)
        let height = delimiterSize(inner.height, inner.depth, env)
        if body.contains(where: { if case .middle = $0 { return true } else { return false } }) {
            var sized = env
            sized.middle = height
            inner = row(body, sized)
        }
        return delimited(left, inner, right, env)
    }

    // MARK: Accents

    func accent(_ accent: MathAccent, _ base: [MathNode], _ env: Env) -> Box {
        let em = em(env)
        let b = row(base, env.cramp())
        let color = env.color
        var out = Box.sized(b.width, b.height, b.depth)
        switch accent {
        case .overline, .underline:
            let thick = Self.rule * em
            if accent == .overline {
                let y = -(b.height + Self.overbarGap * em + thick)
                out.rule(0, y, b.width, thick, color)
                out.height = -y + Self.overbarExtra * em
            } else {
                let y = b.depth + Self.overbarGap * em
                out.rule(0, y, b.width, thick, color)
                out.depth = y + thick + Self.overbarExtra * em
            }
        case .overBrace, .underBrace:
            let over = accent == .overBrace
            let brace = MathShapes.wideBrace(width: b.width, em: em, over: over)
            let y = over ? -(b.height + Self.wideGap * em + brace.height) : b.depth + Self.wideGap * em
            out.items.append(MathItem.path(brace.cmds, fill: true, stroke: 0, color: color).shifted(0, y))
            if over {
                out.height = -y
            } else {
                out.depth = y + brace.height
            }
        case .overRightArrow, .overLeftArrow:
            let arrow = MathShapes.wideArrow(width: b.width, em: em, right: accent == .overRightArrow)
            let bottom = max(b.height, Self.accentBaseHeight * em) + Self.wideGap * em
            out.items.append(MathItem.path(arrow.cmds, fill: true, stroke: 0, color: color).shifted(0, -bottom))
            out.width = max(out.width, 0.5 * em)
            out.height = bottom + arrow.height
        default:
            let shape = MathShapes.accent(MathSymbols.accentName(accent), wide: b.width, em: em)
            let bottom = max(b.height, Self.accentBaseHeight * em) + Self.accentGap * em
            let center = b.width / 2 + b.skew
            let path = MathItem.path(shape.cmds, fill: shape.stroke == nil, stroke: shape.stroke ?? 0, color: color)
            out.items.append(path.shifted(center - shape.width / 2, -bottom))
            out.height = max(out.height, bottom + shape.height)
        }
        out.put(b, 0, 0)
        return out
    }

    // MARK: Arrays

    func array(_ array: MathArray, _ env: Env) -> Box {
        let name = array.env
        let inText = env.level <= .text ? MathLevel.text : env.level
        let aligned = ["aligned", "align", "align*", "split"].contains(name)
        let gathered = ["gathered", "gather", "gather*", "equation", "equation*"].contains(name)
        let level: MathLevel, stretch: Double, jot: Bool
        switch name {
        case "smallmatrix": (level, stretch, jot) = (.script, 0.5, false)
        case "cases", "rcases": (level, stretch, jot) = (inText, 1.2, false)
        case "lines": (level, stretch, jot) = (env.level, 1.0, false)
        case _ where gathered || aligned: (level, stretch, jot) = (.display, 1.0, true)
        default: (level, stretch, jot) = (inText, 1.0, false)
        }
        var cellEnv = env
        cellEnv.level = level
        cellEnv.cramped = false
        cellEnv.middle = 0
        let em = em(cellEnv)
        let preamble = array.columns.filter { $0 != .rule }.count
        let columns = max(array.rows.map(\.count).max() ?? 0, preamble)
        // The cells: in `aligned`, every second column starts after an empty atom, so a relation there is spaced
        // as it is after what stands left of the `&`.
        let cells: [[Box]] = array.rows.map { row in
            row.enumerated().map { j, cell in
                var pieces: [Piece] = []
                if aligned && j % 2 == 1 { pieces.append(.atom(Box(), .ord, cellEnv)) }
                collect(cell, cellEnv, into: &pieces)
                return join(pieces)
            }
        }
        let skip = Self.arraySkip * stretch * em
        let heights = cells.map { $0.map(\.height).reduce(0.7 * skip, max) }
        let depths = cells.map { $0.map(\.depth).reduce(0.3 * skip, max) + (jot ? Self.jot * em : 0) }
        var widths = Array(repeating: 0.0, count: columns)
        for row in cells {
            for (j, cell) in row.enumerated() { widths[j] = max(widths[j], cell.width) }
        }
        // Where each column starts, how its cells align, and where vertical rules stand.
        var starts = Array(repeating: 0.0, count: columns)
        var aligns = Array(repeating: MathColumn.center, count: columns)
        var rules: [Double] = []
        var x = 0.0
        if name == "array" {
            var j = 0
            var lastRule = false
            let missing = max(columns - preamble, 0)
            for column in array.columns + Array(repeating: MathColumn.center, count: missing) {
                if column == .rule {
                    if lastRule { x += Self.doubleRuleSep * em }
                    rules.append(x)
                    x += Self.arrayRule * em
                    lastRule = true
                    continue
                }
                lastRule = false
                if j < columns {
                    x += Self.columnSep * em
                    starts[j] = x
                    aligns[j] = column
                    x += widths[j] + Self.columnSep * em
                    j += 1
                }
            }
        } else {
            for j in 0..<columns {
                let gap: Double
                if j == 0 {
                    gap = 0
                } else if name == "smallmatrix" {
                    gap = 2 * Self.smallColumnSep * em
                } else if name == "cases" || name == "rcases" {
                    gap = Self.alignSep * em
                } else if aligned {
                    gap = j % 2 == 0 ? Self.alignSep * em : 0
                } else if name == "lines" || gathered {
                    gap = Self.alignSep * em
                } else {
                    gap = 2 * Self.columnSep * em
                }
                x += gap
                starts[j] = x
                if name == "cases" || name == "rcases" {
                    aligns[j] = .left
                } else if aligned {
                    aligns[j] = j % 2 == 0 ? .right : .left
                } else {
                    aligns[j] = .center
                }
                x += widths[j]
            }
        }
        let width = x
        let total = zip(heights, depths).map { $0 + $1 }.reduce(0, +)
        let axis = Self.axisHeight * self.em(env)
        let top = -(axis + total / 2)
        var out = Box.sized(width, -top, total + top)
        var y = top
        let rule = Self.arrayRule * em
        let step = Self.doubleRuleSep * em * 0.5 + rule
        func hline(_ y: Double, _ count: Int) {
            for k in 0..<count {
                let offset = Double(k) * step - (Double(count) - 1) * step / 2
                out.rule(0, y + offset - rule / 2, width, rule, env.color)
            }
        }
        for (i, row) in cells.enumerated() {
            hline(y, i < array.lines.count ? array.lines[i] : 0)
            let baseline = y + heights[i]
            for (j, cell) in row.enumerated() {
                let cx: Double
                switch aligns[j] {
                case .left: cx = starts[j]
                case .right: cx = starts[j] + widths[j] - cell.width
                default: cx = starts[j] + (widths[j] - cell.width) / 2
                }
                out.put(cell, cx, baseline)
            }
            y = baseline + depths[i]
        }
        hline(y, array.rows.count < array.lines.count ? array.lines[array.rows.count] : 0)
        for x in rules {
            out.rule(x, top, rule, total, env.color)
        }
        let fences: [String: (String, String)] = [
            "pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"), "vmatrix": ("|", "|"),
            "Vmatrix": ("‖", "‖"), "cases": ("{", "."), "rcases": (".", "}"),
        ]
        guard let (left, right) = fences[name] else { return out }
        return delimited(left, out, right, env)
    }

    // MARK: Boxes and tags

    func boxed(_ body: [MathNode], _ env: Env) -> Box {
        let em = em(env)
        let b = row(body, env.with(level: .display))
        let (pad, thick) = (Self.boxSep * em, Self.boxRule * em)
        let (w, h, d) = (b.width + 2 * (pad + thick), b.height + pad + thick, b.depth + pad + thick)
        var out = Box.sized(w, h, d)
        out.rule(0, -h, w, thick, env.color)
        out.rule(0, d - thick, w, thick, env.color)
        out.rule(0, -h, thick, h + d, env.color)
        out.rule(w - thick, -h, thick, h + d, env.color)
        out.put(b, pad + thick, 0)
        return out
    }

    func tag(_ body: [MathNode], parens: Bool, env: Env) -> Box {
        var pieces: [Piece] = []
        if parens { pieces.append(.atom(text("(", .normal, env), .ord, env)) }
        collect(body, env, into: &pieces)
        if parens { pieces.append(.atom(text(")", .normal, env), .ord, env)) }
        return join(pieces)
    }

    /// The text face for bold and italic.
    static func textFace(_ variant: MathVariant) -> MathFont {
        switch variant {
        case .italic: return .italic
        case .bold: return .bold
        case .boldItalic: return .boldItalic
        default: return .math
        }
    }
}
