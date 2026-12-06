import Foundation

/// TeX as MathML Core, for the HTML export: what browsers draw by themselves, with the TeX kept in an annotation.
/// Alphabets are written as the Mathematical Alphanumeric Symbols, since MathML Core has no `mathvariant` but
/// `normal`; alignment, rules and frames are CSS. The Rust port is `windows/crates/core/src/math/mathml.rs`.
enum MathML {
    /// `tex` as a `<math>` element, displayed (`display="block"`) or in a line.
    static func string(_ tex: String, display: Bool) throws -> String {
        let nodes = try MathParser.parse(tex, display: display)
        var w = Writer()
        let ctx = Ctx(level: display ? .display : .text, variant: nil)
        // A tag stands at the right margin with the formula in the middle: the two side by side in an element the
        // page's style lays out (`.math-tagged`, a grid). A table across the line inside the formula is drawn by no
        // two browsers alike, and not at all by WebKit when the formula's semantics hold it.
        var formula = nodes
        var tag: (body: [MathNode], parens: Bool)?
        if case .tag(let body, let parens)? = nodes.last {
            formula.removeLast()
            tag = (body, parens)
            w.out += "<span class=\"math-tagged\">"
        }
        w.out += "<math xmlns=\"http://www.w3.org/1998/Math/MathML\""
        if display { w.out += " display=\"block\"" }
        w.out += "><semantics><mrow>"
        w.row(formula, ctx)
        w.out += "</mrow><annotation encoding=\"application/x-tex\">"
        w.text(tex)
        w.out += "</annotation></semantics></math>"
        if let tag {
            w.out += "<span class=\"math-tag\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\"><mrow>"
            if tag.parens { w.out += "<mtext>(</mtext>" }
            w.row(tag.body, ctx.with(level: .text))
            if tag.parens { w.out += "<mtext>)</mtext>" }
            w.out += "</mrow></math></span></span>"
        }
        return w.out
    }

    /// The style a piece is in, which says where limits go, and the alphabet its letters are in.
    struct Ctx {
        var level: MathLevel
        var variant: MathVariant?

        func script() -> Ctx {
            Ctx(level: level <= .text ? .script : .scriptScript, variant: variant)
        }

        func fraction() -> Ctx {
            let next: MathLevel
            switch level {
            case .display: next = .text
            case .text: next = .script
            default: next = .scriptScript
            }
            return Ctx(level: next, variant: variant)
        }

        func with(level: MathLevel) -> Ctx {
            Ctx(level: level, variant: variant)
        }
    }

    struct Writer {
        var out = ""

        /// Text with `&`, `<`, `>` and `"` escaped.
        mutating func text(_ text: String) {
            for c in text.unicodeScalars {
                switch c {
                case "&": out += "&amp;"
                case "<": out += "&lt;"
                case ">": out += "&gt;"
                case "\"": out += "&quot;"
                default: out.unicodeScalars.append(c)
                }
            }
        }

        /// An element holding text.
        mutating func token(_ tag: String, _ attributes: String, _ text: String) {
            out += "<\(tag)\(attributes)>"
            self.text(text)
            out += "</\(tag)>"
        }

        /// Nodes one after another, with an invisible function application after each function name.
        mutating func row(_ nodes: [MathNode], _ ctx: Ctx) {
            for (i, node) in nodes.enumerated() {
                self.node(node, ctx)
                var function = false
                switch node {
                case .op(_, false, _): function = true
                case .scripts(.op(_, false, _), _, _): function = true
                default: break
                }
                if function && i + 1 < nodes.count { out += "<mo>&#x2061;</mo>" }
            }
        }

        /// Nodes as one element: the node itself, or an `mrow` of them.
        mutating func one(_ nodes: [MathNode], _ ctx: Ctx) {
            if nodes.count == 1 {
                node(nodes[0], ctx)
            } else {
                out += "<mrow>"
                row(nodes, ctx)
                out += "</mrow>"
            }
        }

        /// Writes one element for `node`.
        mutating func node(_ node: MathNode, _ ctx: Ctx) {
            switch node {
            case .atom(let kind, let text):
                atom(kind, text, ctx)
            case .group(let body), .classed(_, let body):
                out += "<mrow>"
                row(body, ctx)
                out += "</mrow>"
            case .font(let variant, let body):
                one(body, Ctx(level: ctx.level, variant: variant))
            case .text(let variant, let text):
                mtext(variant, text)
            case .scripts(let base, let sub, let sup):
                scripts(base, sub, sup, ctx)
            case .op(let text, let symbol, _):
                op(text, symbol: symbol, limits: false)
            case .frac(let kind, let num, let den):
                fraction(kind, num, den, ctx)
            case .sqrt(let index?, let body):
                out += "<mroot>"
                one(body, ctx)
                one(index, ctx.with(level: .scriptScript))
                out += "</mroot>"
            case .sqrt(nil, let body):
                out += "<msqrt>"
                row(body, ctx)
                out += "</msqrt>"
            case .leftRight(let left, let right, let body):
                out += "<mrow>"
                fence(left, "prefix")
                row(body, ctx)
                fence(right, "postfix")
                out += "</mrow>"
            case .middle(let delim):
                token("mo", " stretchy=\"true\" lspace=\"0.05em\" rspace=\"0.05em\"", delim)
            case .big(let size, let kind, let delim):
                let em = ["1.2", "1.8", "2.4", "3"][min(max(size, 1), 4) - 1]
                let form: String
                switch kind {
                case .open: form = " form=\"prefix\""
                case .close: form = " form=\"postfix\""
                case .rel: form = " form=\"infix\""
                default: form = ""
                }
                token("mo", "\(form) stretchy=\"true\" minsize=\"\(em)em\" maxsize=\"\(em)em\"", delim)
            case .accent(let accent, let base):
                self.accent(accent, base, ctx)
            case .stack(let over, let under, let base, _):
                let tag = over != nil && under != nil ? "munderover" : over != nil ? "mover" : "munder"
                out += "<\(tag)>"
                one(base, ctx)
                if let under { one(under, ctx.script()) }
                if let over { one(over, ctx.script()) }
                out += "</\(tag)>"
            case .space(let mu):
                out += "<mspace width=\"\(MathML.number(mu / 18))em\"/>"
            case .style(let level, let body):
                let display = level == .display ? "true" : "false"
                let script = level == .script ? 1 : level == .scriptScript ? 2 : 0
                out += "<mstyle displaystyle=\"\(display)\" scriptlevel=\"\(script)\">"
                row(body, ctx.with(level: level))
                out += "</mstyle>"
            case .color(let color, let body):
                if let color {
                    out += "<mstyle mathcolor=\"#\(MathML.hex(color))\">"
                } else {
                    out += "<mstyle>"
                }
                row(body, ctx)
                out += "</mstyle>"
            case .array(let array):
                self.array(array, ctx)
            case .phantom(let body):
                out += "<mphantom>"
                row(body, ctx)
                out += "</mphantom>"
            case .boxed(let body):
                out += "<mrow style=\"border:0.05em solid;padding:0.3em\">"
                out += "<mstyle displaystyle=\"true\" scriptlevel=\"0\">"
                row(body, ctx.with(level: .display))
                out += "</mstyle></mrow>"
            case .tag(let body, _):
                one(body, ctx)
            case .unknown(let name):
                token("mtext", " mathcolor=\"#cc0000\"", name)
            }
        }

        mutating func atom(_ kind: MathClass, _ text: String, _ ctx: Ctx) {
            if kind != .ord {
                token("mo", kind == .open || kind == .close ? " stretchy=\"false\"" : "", text)
                return
            }
            if text == "′" {
                token("mo", " lspace=\"0\" rspace=\"0\"", text)
                return
            }
            let number = text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || $0 == "." }
            let variant = ctx.variant
            var mapped = String.UnicodeScalarView()
            for c in text.unicodeScalars {
                switch variant {
                case nil, .normal?, .italic?: mapped.append(c)
                case let v?: mapped.append(MathSymbols.alphanumeric(c, v) ?? c)
                }
            }
            let shown = String(mapped)
            if number {
                token("mn", "", shown)
                return
            }
            // A single letter is italic in MathML unless it says otherwise; TeX's are italic only if it says so.
            let first = text.unicodeScalars.first ?? " "
            let upright: Bool
            switch variant {
            case nil: upright = !MathSymbols.isItalicByDefault(first)
            case .normal?: upright = true
            case .italic?: upright = !first.properties.isAlphabetic
            case _?: upright = shown == text
            }
            token("mi", upright && text.unicodeScalars.count == 1 ? " mathvariant=\"normal\"" : "", shown)
        }

        /// A big operator or a function name; `limits`: under scripts that stand below and above it.
        mutating func op(_ text: String, symbol: Bool, limits: Bool) {
            if symbol {
                token("mo", limits ? " movablelimits=\"false\"" : "", text)
            } else {
                token("mi", text.unicodeScalars.count == 1 ? " mathvariant=\"normal\"" : "", text)
            }
        }

        mutating func mtext(_ variant: MathVariant, _ text: String) {
            let style: String
            switch variant {
            case .bold: style = " style=\"font-weight:bold\""
            case .italic: style = " style=\"font-style:italic\""
            case .sansSerif: style = " style=\"font-family:sans-serif\""
            case .monospace: style = " style=\"font-family:monospace\""
            default: style = ""
            }
            // Spaces at the ends of a token are dropped; no-break spaces are kept.
            let scalars = Array(text.unicodeScalars)
            let lead = scalars.prefix { $0 == " " }.count
            let trimmed = scalars.dropFirst(lead)
            let trail = trimmed.isEmpty ? 0 : scalars.reversed().prefix { $0 == " " }.count
            var kept = String(repeating: "\u{a0}", count: lead)
            kept.unicodeScalars.append(contentsOf: trimmed.dropLast(trail))
            kept += String(repeating: "\u{a0}", count: trail)
            token("mtext", style, kept)
        }

        mutating func fence(_ delim: String, _ form: String) {
            if delim != "." { token("mo", " fence=\"true\" form=\"\(form)\" stretchy=\"true\"", delim) }
        }

        mutating func scripts(_ base: MathNode, _ sub: [MathNode]?, _ sup: [MathNode]?, _ ctx: Ctx) {
            var limits = false
            switch base {
            case .op(_, _, let l): limits = l == .always || (l == .display && ctx.level == .display)
            case .accent(.overBrace, _): limits = sub == nil
            case .accent(.underBrace, _): limits = sup == nil
            default: break
            }
            let tag: String
            switch (sub != nil, sup != nil, limits) {
            case (true, true, true): tag = "munderover"
            case (true, false, true): tag = "munder"
            case (false, _, true): tag = "mover"
            case (true, true, false): tag = "msubsup"
            case (true, false, false): tag = "msub"
            case (false, _, false): tag = "msup"
            }
            out += "<\(tag)>"
            if case .op(let text, let symbol, _) = base {
                op(text, symbol: symbol, limits: limits)
            } else {
                node(base, ctx)
            }
            if let sub { one(sub, ctx.script()) }
            if let sup { one(sup, ctx.script()) }
            out += "</\(tag)>"
        }

        mutating func fraction(_ kind: MathFracKind, _ num: [MathNode], _ den: [MathNode], _ outer: Ctx) {
            var level: MathLevel?
            switch kind {
            case .dfrac, .dbinom, .cfrac: level = .display
            case .tfrac, .tbinom: level = .text
            default: level = nil
            }
            if let level {
                out += "<mstyle displaystyle=\"\(level == .display ? "true" : "false")\" scriptlevel=\"0\">"
            }
            let ctx = level.map { outer.with(level: $0) } ?? outer
            let binom = kind == .binom || kind == .dbinom || kind == .tbinom
            if binom {
                out += "<mrow>"
                fence("(", "prefix")
                out += "<mfrac linethickness=\"0\">"
            } else {
                out += "<mfrac>"
            }
            let inner = kind == .cfrac ? ctx : ctx.fraction()
            one(num, inner)
            one(den, inner)
            out += "</mfrac>"
            if binom {
                fence(")", "postfix")
                out += "</mrow>"
            }
            if level != nil { out += "</mstyle>" }
        }

        mutating func accent(_ accent: MathAccent, _ base: [MathNode], _ ctx: Ctx) {
            let mark: String, stretchy: Bool
            switch accent {
            case .hat: (mark, stretchy) = ("^", false)
            case .check: (mark, stretchy) = ("ˇ", false)
            case .tilde: (mark, stretchy) = ("~", false)
            case .acute: (mark, stretchy) = ("ˊ", false)
            case .grave: (mark, stretchy) = ("ˋ", false)
            case .dot: (mark, stretchy) = ("˙", false)
            case .ddot: (mark, stretchy) = ("¨", false)
            case .breve: (mark, stretchy) = ("˘", false)
            case .bar: (mark, stretchy) = ("ˉ", false)
            case .vec: (mark, stretchy) = ("→", false)
            case .ring: (mark, stretchy) = ("˚", false)
            case .wideHat: (mark, stretchy) = ("^", true)
            case .wideTilde: (mark, stretchy) = ("~", true)
            case .overline, .underline: (mark, stretchy) = ("‾", true)
            case .overRightArrow: (mark, stretchy) = ("→", true)
            case .overLeftArrow: (mark, stretchy) = ("←", true)
            case .overBrace: (mark, stretchy) = ("⏞", true)
            case .underBrace: (mark, stretchy) = ("⏟", true)
            }
            let open: String, close: String
            switch accent {
            case .underline: (open, close) = ("<munder accentunder=\"true\">", "</munder>")
            case .underBrace: (open, close) = ("<munder>", "</munder>")
            case .overBrace: (open, close) = ("<mover>", "</mover>")
            default: (open, close) = ("<mover accent=\"true\">", "</mover>")
            }
            out += open
            one(base, ctx)
            token("mo", stretchy ? " stretchy=\"true\"" : " stretchy=\"false\"", mark)
            out += close
        }

        mutating func array(_ array: MathArray, _ ctx: Ctx) {
            let name = array.env
            let aligned = ["aligned", "align", "align*", "split"].contains(name)
            let display = aligned || ["gathered", "gather", "gather*", "equation", "equation*"].contains(name)
                || (name == "lines" && ctx.level == .display)
            let fences: [String: (String, String)] = [
                "pmatrix": ("(", ")"), "bmatrix": ("[", "]"), "Bmatrix": ("{", "}"), "vmatrix": ("|", "|"),
                "Vmatrix": ("‖", "‖"), "cases": ("{", "."), "rcases": (".", "}"),
            ]
            let (left, right) = fences[name] ?? (".", ".")
            let fenced = left != "." || right != "."
            if fenced {
                out += "<mrow>"
                fence(left, "prefix")
            }
            if name == "smallmatrix" { out += "<mstyle scriptlevel=\"1\">" }
            // The preamble of `array`: how each column aligns and how many rules stand left of it, and the rules
            // right of the last.
            var columns: [(MathColumn, Int)] = []
            var rules = 0
            for column in array.columns {
                if column == .rule {
                    rules += 1
                } else {
                    columns.append((column, rules))
                    rules = 0
                }
            }
            let trailing = rules
            let border = { (count: Int) in count > 1 ? "0.18em double" : "0.06em solid" }
            out += "<mtable>"
            let lastRow = max(array.rows.count - 1, 0)
            for (i, row) in array.rows.enumerated() {
                out += "<mtr>"
                for (j, cell) in row.enumerated() {
                    var style: [String] = []
                    let align: MathColumn
                    if name == "array" {
                        align = j < columns.count ? columns[j].0 : .center
                    } else if name == "cases" || name == "rcases" {
                        align = .left
                    } else if aligned {
                        align = j % 2 == 0 ? .right : .left
                    } else {
                        align = .center
                    }
                    if align == .left { style.append("text-align:left") }
                    if align == .right { style.append("text-align:right") }
                    if aligned { style.append(j % 2 == 0 ? "padding-right:0" : "padding-left:0") }
                    if j < columns.count && columns[j].1 > 0 { style.append("border-left:\(border(columns[j].1))") }
                    if trailing > 0 && name == "array" && j + 1 == columns.count { style.append("border-right:\(border(trailing))") }
                    let above = i < array.lines.count ? array.lines[i] : 0
                    if above > 0 { style.append("border-top:\(border(above))") }
                    let below = i + 1 < array.lines.count ? array.lines[i + 1] : 0
                    if i == lastRow && below > 0 { style.append("border-bottom:\(border(below))") }
                    out += style.isEmpty ? "<mtd>" : "<mtd style=\"\(style.joined(separator: ";"))\">"
                    let cellCtx = display ? ctx.with(level: .display) : ctx.with(level: max(ctx.level, .text))
                    if display { out += "<mstyle displaystyle=\"true\" scriptlevel=\"0\">" }
                    // So a relation that starts the cell is spaced as one between two atoms.
                    if aligned && j % 2 == 1 { out += "<mi></mi>" }
                    self.row(cell, cellCtx)
                    if display { out += "</mstyle>" }
                    out += "</mtd>"
                }
                out += "</mtr>"
            }
            out += "</mtable>"
            if name == "smallmatrix" { out += "</mstyle>" }
            if fenced {
                fence(right, "postfix")
                out += "</mrow>"
            }
        }
    }

    /// A length in ems with at most four decimals and no trailing zeros.
    static func number(_ value: Double) -> String {
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    /// A colour as six lowercase hex digits.
    static func hex(_ rgb: UInt32) -> String {
        let digits = String(rgb, radix: 16)
        return String(repeating: "0", count: max(6 - digits.count, 0)) + digits
    }
}
