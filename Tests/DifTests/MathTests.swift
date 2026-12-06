import AppKit
import XCTest
@testable import DifKit

/// The TeX engine: what the parser makes of TeX against `Tests/Math/cases.txt` (the Rust parser is held to the
/// same file), how the layout sets it, the MathML it writes, and the formulas CoreText draws.
///
/// `DIF_MATH_SNAPSHOTS=<folder> swift test --filter MathTests` writes a gallery of formulas there, light and dark.
final class MathTests: XCTestCase {
    private static let casesFile = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Math/cases.txt")

    // MARK: - The printed tree

    /// What the parser makes of `tex`, in the words of the cases file: it names text, never offsets.
    static func describe(_ tex: String, display: Bool) -> String {
        do {
            return try MathParser.parse(tex, display: display).map(node).joined(separator: " ")
        } catch let error as MathError {
            let units = Array(tex.utf16)
            let text = String(decoding: units[error.range], as: UTF16.self)
            return "error: \(error.message) @ \(text)"
        } catch {
            return "error: \(error)"
        }
    }

    /// A row: its one node, or its nodes in braces.
    static func row(_ nodes: [MathNode]) -> String {
        nodes.count == 1 ? node(nodes[0]) : "{\(items(nodes))}"
    }

    static func items(_ nodes: [MathNode]) -> String {
        nodes.map(node).joined(separator: " ")
    }

    /// `head` and what follows it, in parentheses, with no space before nothing.
    static func list(_ head: String, _ rest: String) -> String {
        rest.isEmpty ? "(\(head))" : "(\(head) \(rest))"
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func className(_ kind: MathClass) -> String {
        switch kind {
        case .ord: return "ord"
        case .op: return "op"
        case .bin: return "bin"
        case .rel: return "rel"
        case .open: return "open"
        case .close: return "close"
        case .punct: return "punct"
        case .inner: return "inner"
        }
    }

    static func variantName(_ variant: MathVariant) -> String {
        switch variant {
        case .normal: return "normal"
        case .italic: return "italic"
        case .bold: return "bold"
        case .boldItalic: return "bolditalic"
        case .script: return "script"
        case .fraktur: return "fraktur"
        case .doubleStruck: return "doublestruck"
        case .sansSerif: return "sans"
        case .monospace: return "mono"
        }
    }

    static func node(_ n: MathNode) -> String {
        switch n {
        case .atom(.ord, let text):
            return text
        case .atom(let kind, let text):
            return "\(className(kind)):\(text)"
        case .group(let body):
            return "{\(items(body))}"
        case .font(let variant, let body):
            return list(variantName(variant), row(body))
        case .classed(let kind, let body):
            return list("math\(className(kind))", row(body))
        case .text(let variant, let text):
            let name: String
            switch variant {
            case .bold: name = "textbf"
            case .italic: name = "textit"
            case .sansSerif: name = "textsf"
            case .monospace: name = "texttt"
            default: name = "text"
            }
            return list(name, quoted(text))
        case .scripts(let base, let sub, let sup):
            switch (sub, sup) {
            case (let b?, let p?): return list("subsup", "\(node(base)) \(row(b)) \(row(p))")
            case (let b?, nil): return list("sub", "\(node(base)) \(row(b))")
            case (nil, let p?): return list("sup", "\(node(base)) \(row(p))")
            case (nil, nil): return node(base)
            }
        case .op(let text, let symbol, let limits):
            let natural: MathLimits = MathSymbols.naturalLimits(text, symbol: symbol) ? .display : .never
            let name = text.contains(" ") ? quoted(text) : text
            var suffix = ""
            if limits != natural {
                switch limits {
                case .always: suffix = " limits"
                case .never: suffix = " nolimits"
                case .display: suffix = " displaylimits"
                }
            }
            return "(\(symbol ? "op" : "fn") \(name)\(suffix))"
        case .frac(let kind, let num, let den):
            let name: String
            switch kind {
            case .frac: name = "frac"
            case .dfrac: name = "dfrac"
            case .tfrac: name = "tfrac"
            case .cfrac: name = "cfrac"
            case .binom: name = "binom"
            case .dbinom: name = "dbinom"
            case .tbinom: name = "tbinom"
            }
            return list(name, "\(row(num)) \(row(den))")
        case .sqrt(let index?, let body):
            return list("root", "\(row(index)) \(row(body))")
        case .sqrt(nil, let body):
            return list("sqrt", row(body))
        case .leftRight(let left, let right, let body):
            let inner = items(body)
            return "(left \(quoted(left)) \(inner.isEmpty ? "" : inner + " ")right \(quoted(right)))"
        case .middle(let delim):
            return list("middle", quoted(delim))
        case .big(let size, let kind, let delim):
            let stem = ["big", "Big", "bigg", "Bigg"][min(max(size, 1), 4) - 1]
            let suffix = kind == .open ? "l" : kind == .close ? "r" : kind == .rel ? "m" : ""
            return list(stem + suffix, quoted(delim))
        case .accent(let accent, let base):
            return list(MathSymbols.accentName(accent), row(base))
        case .stack(let over, let under, let base, let rel):
            switch (over, under) {
            case (let o?, _) where rel: return list("stackrel", "\(row(o)) \(row(base))")
            case (let o?, nil): return list("overset", "\(row(o)) \(row(base))")
            case (nil, let u?): return list("underset", "\(row(u)) \(row(base))")
            case (let o?, let u?): return list("overunderset", "\(row(o)) \(row(u)) \(row(base))")
            case (nil, nil): return row(base)
            }
        case .space(let mu):
            return mu.truncatingRemainder(dividingBy: 1) == 0 ? "(space \(Int(mu)))" : String(format: "(space %.1f)", mu)
        case .style(let level, let body):
            let name: String
            switch level {
            case .display: name = "displaystyle"
            case .text: name = "textstyle"
            case .script: name = "scriptstyle"
            case .scriptScript: name = "scriptscriptstyle"
            }
            return list(name, items(body))
        case .color(let color, let body):
            return list("color \(color.map { "#" + MathML.hex($0) } ?? "none")", items(body))
        case .array(let array):
            var parts: [String] = []
            if array.env == "array" {
                parts.append(quoted(String(array.columns.map { c -> Character in
                    switch c {
                    case .left: return "l"
                    case .center: return "c"
                    case .right: return "r"
                    case .rule: return "|"
                    }
                })))
            }
            for (i, cells) in array.rows.enumerated() {
                parts += Array(repeating: "hline", count: i < array.lines.count ? array.lines[i] : 0)
                parts.append("(" + cells.map(row).joined(separator: " & ") + ")")
            }
            let after = array.rows.count < array.lines.count ? array.lines[array.rows.count] : 0
            parts += Array(repeating: "hline", count: after)
            return list(array.env, parts.joined(separator: " "))
        case .phantom(let body):
            return list("phantom", row(body))
        case .boxed(let body):
            return list("boxed", row(body))
        case .tag(let body, let parens):
            return list(parens ? "tag" : "tag*", row(body))
        case .unknown(let name):
            return list("unknown", name)
        }
    }

    struct Case {
        var name: String
        var tex: String
        var expected: String
        /// A name ending in `[inline]` is read as a formula in a line, the others as displayed.
        var display: Bool { !name.hasSuffix("[inline]") }
    }

    static func loadCases() throws -> [Case] {
        let whole = try String(contentsOf: casesFile, encoding: .utf8)
        var cases: [Case] = []
        var name: String?
        var tex: [String] = [], expected: [String] = []
        var inExpected = false
        func close() {
            if let name {
                var text = expected.joined(separator: "\n")
                while text.hasSuffix("\n") { text.removeLast() }
                cases.append(Case(name: name, tex: tex.joined(separator: "\n"), expected: text))
            }
            tex = []
            expected = []
        }
        for line in whole.components(separatedBy: "\n") {
            if line.hasPrefix("=== ") {
                close()
                inExpected = false
                name = String(line.dropFirst(4))
            } else if line == "--->" {
                inExpected = true
            } else if inExpected {
                expected.append(line)
            } else {
                tex.append(line)
            }
        }
        close()
        return cases
    }

    func testCases() throws {
        let cases = try Self.loadCases()
        XCTAssertGreaterThan(cases.count, 40)
        for c in cases {
            XCTAssertEqual(Self.describe(c.tex, display: c.display), c.expected, "case: \(c.name)\n  tex: \(c.tex)")
        }
    }

    func testDeepNestingIsRefusedRatherThanOverflowing() {
        let braces = String(repeating: "{", count: 150) + "x" + String(repeating: "}", count: 150)
        XCTAssertEqual((try? MathParser.parse(braces, display: true)) == nil, true)
        XCTAssertEqual(Self.describe(braces, display: true).hasPrefix("error: Formula nested too deeply"), true)
        let roots = String(repeating: "\\sqrt", count: 5000) + "x"
        XCTAssertTrue(Self.describe(roots, display: true).hasPrefix("error: Formula nested too deeply"))
        let fine = String(repeating: "{", count: 40) + "x" + String(repeating: "}", count: 40)
        XCTAssertNoThrow(try MathParser.parse(fine, display: true))
    }

    /// Error ranges are UTF-16 offsets, whatever stands before them.
    func testErrorsSayWhereInUTF16() {
        let tex = "𝑥中 + \\frac{a"
        XCTAssertThrowsError(try MathParser.parse(tex, display: true)) { error in
            guard let error = error as? MathError else { return XCTFail("\(error)") }
            XCTAssertEqual(error.message, "Missing } for this {")
            let units = Array(tex.utf16)
            XCTAssertEqual(String(decoding: units[error.range], as: UTF16.self), "{")
            XCTAssertEqual(error.range, 11..<12)
        }
    }

    // MARK: - Layout

    /// Measures as a face of fixed proportions would: every character half an em wide (math alphanumerics too).
    struct Fixed: MathMeasure {
        var hasMathAlphanumerics = true

        func measure(_ text: String, font: MathFont, size: Double) -> MathMetrics {
            MathMetrics(width: Double(text.unicodeScalars.count) * size * 0.5, ascent: size * 0.9, descent: size * 0.25)
        }
    }

    func set(_ tex: String, display: Bool, alphanumerics: Bool = true) throws -> MathLayout {
        try MathLayout.layout(tex, display: display, size: 20, measure: Fixed(hasMathAlphanumerics: alphanumerics))
    }

    /// The first glyphs drawn with `text`: their x, baseline, size, face and colour.
    func glyph(_ layout: MathLayout, _ text: String, file: StaticString = #filePath, line: UInt = #line)
        -> (x: Double, y: Double, size: Double, font: MathFont, color: UInt32?) {
        for item in layout.items {
            if case .glyphs(let t, let font, let size, let x, let y, let color) = item, t == text { return (x, y, size, font, color) }
        }
        XCTFail("no glyphs \(text) in \(layout.items)", file: file, line: line)
        return (0, 0, 0, .math, nil)
    }

    func glyphs(_ layout: MathLayout, _ text: String) -> [Double] {
        layout.items.compactMap { item in
            if case .glyphs(let t, _, _, let x, _, _) = item, t == text { return x }
            return nil
        }
    }

    /// The top and bottom of the ink of every path.
    func pathExtents(_ layout: MathLayout) -> [(top: Double, bottom: Double)] {
        layout.items.compactMap { item in
            guard case .path(let cmds, _, _, _) = item else { return nil }
            var ys: [Double] = []
            for cmd in cmds {
                switch cmd {
                case .move(_, let y), .line(_, let y): ys.append(y)
                case .quad(_, let y1, _, let y): ys += [y1, y]
                case .cubic(_, let y1, _, let y2, _, let y): ys += [y1, y2, y]
                case .close: break
                }
            }
            return (ys.min() ?? 0, ys.max() ?? 0)
        }
    }

    func testLettersAreItalicThroughTheAlphanumericsOrTheItalicFace() throws {
        let with = try set("x + 2", display: false)
        _ = glyph(with, "𝑥")
        _ = glyph(with, "2")
        let without = try set("x", display: false, alphanumerics: false)
        XCTAssertEqual(glyph(without, "x").font, .italic)
        // The letterlike symbols serve where the face has no alphanumerics.
        _ = glyph(try set("\\mathbb{R}", display: false, alphanumerics: false), "ℝ")
        _ = glyph(try set("\\mathbf{x}\\mathcal{L}\\mathfrak{g}", display: false), "𝐱")
    }

    func testClassesAreSpacedAsTeXSpacesThem() throws {
        let em = 20.0
        let plus = try set("a+b", display: false)
        let a = glyph(plus, "𝑎").x, p = glyph(plus, "+").x
        XCTAssertEqual(p, a + 0.5 * em + 4 * em / 18, accuracy: 0.01, "medium space around +")
        XCTAssertEqual(glyph(try set("a=b", display: false), "=").x, 0.5 * em + 5 * em / 18, accuracy: 0.01, "thick space around =")
        XCTAssertEqual(glyph(try set("-a", display: false), "𝑎").x, 0.5 * em, accuracy: 0.01, "a leading minus is no binary operator")
        // Scripts leave out the medium and thick spaces.
        let script = try set("x^{a+b}", display: false)
        let sa = glyph(script, "𝑎"), sp = glyph(script, "+")
        XCTAssertEqual(sp.x, sa.x + 0.5 * sa.size, accuracy: 0.01)
    }

    func testScriptsAreSmallerAndShifted() throws {
        let up = glyph(try set("x^2", display: false), "2")
        XCTAssertTrue(up.y < -4 && abs(up.size - 14) < 0.01, "superscript raised and at 0.7: \(up)")
        XCTAssertGreaterThan(glyph(try set("x_2", display: false), "2").y, 2, "subscript lowered")
        let both = try set("x_2^3", display: false)
        let two = glyph(both, "2"), three = glyph(both, "3")
        XCTAssertTrue(three.y < 0 && two.y > 0 && abs(two.x - three.x) < 3)
        XCTAssertEqual(glyph(try set("x^{y^2}", display: false), "2").size, 10, accuracy: 0.01, "scripts of scripts at 0.5")
    }

    func testNumeratorIsAboveTheBarAndDenominatorBelow() throws {
        let f = try set("\\frac{a}{b}", display: false)
        let ya = glyph(f, "𝑎").y, yb = glyph(f, "𝑏").y
        var bar: (y: Double, h: Double)?
        for item in f.items {
            if case .rule(_, let y, _, let h, _) = item { bar = (y, h) }
        }
        let rule = try XCTUnwrap(bar, "a fraction bar")
        XCTAssertTrue(ya < rule.y && yb > rule.y + rule.h)
        XCTAssertEqual(rule.y + rule.h / 2, -0.258 * 20, accuracy: 0.01, "on the axis")
        let displayed = glyph(try set("\\frac{a}{b}", display: true), "𝑎")
        XCTAssertTrue(displayed.y < ya && displayed.size > glyph(f, "𝑎").size, "displayed fractions are larger and taller")
    }

    func testDelimitersGrowWithBig() throws {
        var last = 0.0
        for command in ["\\big(", "\\Big(", "\\bigg(", "\\Bigg("] {
            let l = try set(command, display: false)
            XCTAssertGreaterThan(l.ascent + l.descent, last, command)
            last = l.ascent + l.descent
        }
        let tall = pathExtents(try set("\\left( \\frac{\\frac{a}{b}}{c} \\right)", display: true))
        XCTAssertEqual(tall.count, 2, "both parentheses drawn")
        let inner = try set("\\frac{\\frac{a}{b}}{c}", display: true)
        XCTAssertGreaterThanOrEqual(tall[0].bottom - tall[0].top, (inner.ascent + inner.descent) * 0.85)
    }

    func testDisplayedOperatorsAreLargerWithLimitsAboveAndBelow() throws {
        let inline = try set("\\sum_{i=0}^n x", display: false)
        let display = try set("\\sum_{i=0}^n x", display: true)
        let small = glyph(inline, "∑"), large = glyph(display, "∑")
        XCTAssertGreaterThan(large.size, small.size)
        let n = glyph(display, "𝑛")
        XCTAssertLessThan(n.y, -large.size * 0.5, "upper limit above")
        XCTAssertEqual(n.x + 0.25 * 14, large.x + 0.25 * large.size, accuracy: 0.01, "centred over the sign")
        XCTAssertGreaterThanOrEqual(glyph(inline, "𝑛").x, small.x + small.size * 0.5 - 0.01, "inline limits are scripts")
        XCTAssertLessThan(glyph(try set("\\sum\\limits_{i} x", display: false), "𝑖").x, small.size * 0.5)
        XCTAssertGreaterThanOrEqual(glyph(try set("\\sum\\nolimits_{i} x", display: true), "𝑖").x, large.size * 0.5 - 0.01)
    }

    func testDisplayedIntegralsAreDrawnTallAndLean() throws {
        let i = try set("\\int_0^1 f", display: true)
        let sign = try XCTUnwrap(pathExtents(i).first)
        XCTAssertEqual(sign.bottom - sign.top, 2.22 * 20, accuracy: 3, "twice the face's own")
        XCTAssertGreaterThan(glyph(i, "1").x, glyph(i, "0").x, "the upper limit leans right with the sign")
        XCTAssertEqual(pathExtents(try set("\\oint", display: true)).count, 2, "a contour integral has its ring")
    }

    func testMatrixColumnsAreAligned() throws {
        let m = try set("\\begin{matrix} 1 & 22 \\\\ 333 & 4 \\end{matrix}", display: false)
        func center(_ text: String) -> Double {
            let g = glyph(m, text)
            return g.x + Double(text.count) * g.size * 0.25
        }
        XCTAssertEqual(center("1"), center("333"), accuracy: 0.01)
        XCTAssertEqual(center("22"), center("4"), accuracy: 0.01)
        XCTAssertGreaterThan(glyph(m, "333").y, glyph(m, "1").y)
    }

    func testAlignedColumnsMeetAtTheAmpersand() throws {
        let a = try set("\\begin{aligned} a &= b + c \\\\ ccc &= d \\end{aligned}", display: true)
        let equals = glyphs(a, "=")
        XCTAssertEqual(equals.count, 2)
        XCTAssertEqual(equals[0], equals[1], accuracy: 0.01)
        let cases = try set("f(x) = \\begin{cases} 1 & x > 3 \\\\ 22 & \\text{otherwise} \\end{cases}", display: true)
        XCTAssertEqual(glyph(cases, "1").x, glyph(cases, "22").x, accuracy: 0.01, "cases are left aligned")
    }

    func testRadicalsCoverWhatTheyHold() throws {
        let r = try set("\\sqrt{x}", display: false)
        let surd = pathExtents(r)[0]
        let x = glyph(r, "𝑥")
        XCTAssertTrue(x.x > 0 && surd.top < x.y - 0.48 * 20 && surd.bottom > x.y)
        let tall = pathExtents(try set("\\sqrt{\\frac{a}{b}}", display: true))[0]
        XCTAssertGreaterThan(tall.bottom - tall.top, surd.bottom - surd.top)
        XCTAssertEqual(glyph(try set("\\sqrt[3]{x}", display: false), "3").size, 10, accuracy: 0.01, "the index in scriptscript style")
    }

    func testAccentsStandOverTheirLetter() throws {
        let hat = pathExtents(try set("\\hat{x}", display: false))[0]
        XCTAssertTrue(hat.bottom < -0.4 * 20 && hat.top < hat.bottom)
        let wide = try set("\\widehat{xyz}", display: false)
        var xs: [Double] = []
        for item in wide.items {
            guard case .path(let cmds, _, _, _) = item else { continue }
            for cmd in cmds {
                if case .move(let x, _) = cmd { xs.append(x) }
                if case .line(let x, _) = cmd { xs.append(x) }
            }
        }
        XCTAssertGreaterThan((xs.max() ?? 0) - (xs.min() ?? 0), 25, "a wide hat spans its base")
    }

    func testColourIsGivenOnlyWhereAsked() throws {
        let c = try set("a \\color{red} b \\textcolor{#00ff00}{c} d", display: false)
        XCTAssertNil(glyph(c, "𝑎").color)
        XCTAssertEqual(glyph(c, "𝑏").color, 0xFF0000)
        XCTAssertEqual(glyph(c, "𝑐").color, 0x00FF00)
        XCTAssertEqual(glyph(c, "𝑑").color, 0xFF0000)
    }

    func testUnknownCommandsAreDrawnRedAndTheRestIsSet() throws {
        let u = try set("\\foo + x", display: false)
        XCTAssertEqual(glyph(u, "\\foo").color, 0xCC0000)
        _ = glyph(u, "𝑥")
    }

    func testTagsAreSetApart() throws {
        let t = try set("E = mc^2 \\tag{1}", display: true)
        let tag = try XCTUnwrap(t.tag, "a tag")
        XCTAssertGreaterThan(tag.width, 0)
        XCTAssertTrue(glyphs(t, "1").isEmpty)
        XCTAssertThrowsError(try set("x \\tag{1}", display: false))
    }

    func testEveryCaseLaysOutFiniteAndNonNegative() throws {
        for c in try Self.loadCases() {
            for alphanumerics in [true, false] {
                guard let l = try? MathLayout.layout(c.tex, display: c.display, size: 16, measure: Fixed(hasMathAlphanumerics: alphanumerics)) else { continue }
                for v in [l.width, l.ascent, l.descent] {
                    XCTAssertTrue(v.isFinite && v >= 0, "case \(c.name): \(v)")
                }
                for item in l.items {
                    var values: [Double] = []
                    switch item {
                    case .glyphs(_, _, let size, let x, let y, _):
                        values = [x, y, size]
                    case .rule(let x, let y, let w, let h, _):
                        XCTAssertTrue(w >= 0 && h >= 0, "case \(c.name): rule \(w)×\(h)")
                        values = [x, y, w, h]
                    case .path(let cmds, _, let stroke, _):
                        values = [stroke]
                        for cmd in cmds {
                            switch cmd {
                            case .move(let x, let y), .line(let x, let y): values += [x, y]
                            case .quad(let a, let b, let x, let y): values += [a, b, x, y]
                            case .cubic(let a, let b, let c, let d, let x, let y): values += [a, b, c, d, x, y]
                            case .close: break
                            }
                        }
                    }
                    XCTAssertTrue(values.allSatisfy(\.isFinite), "case \(c.name): \(item)")
                }
            }
        }
    }

    func testATypicalFormulaIsSetQuickly() throws {
        let tex = "f(x) = \\sum_{n=0}^{\\infty} \\frac{f^{(n)}(a)}{n!} (x-a)^n + \\sqrt{\\frac{\\alpha}{\\beta}}"
        let rounds = 200
        let start = Date()
        for _ in 0..<rounds { _ = try set(tex, display: true) }
        let each = Date().timeIntervalSince(start) / Double(rounds)
        // Unoptimised, as tests are built; an optimised build is many times faster.
        XCTAssertLessThan(each, 0.01, String(format: "%.3f ms a formula", each * 1000))
    }

    // MARK: - MathML

    func testMathMLIsWrittenForTheExport() throws {
        let m = try MathML.string("\\frac{a}{b} < c", display: true)
        XCTAssertTrue(m.hasPrefix("<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"block\"><semantics><mrow>"), m)
        XCTAssertTrue(m.contains("<mfrac><mi>a</mi><mi>b</mi></mfrac><mo>&lt;</mo><mi>c</mi>"), m)
        XCTAssertTrue(m.hasSuffix("<annotation encoding=\"application/x-tex\">\\frac{a}{b} &lt; c</annotation></semantics></math>"), m)
        let inline = try MathML.string("\\sum_{i=1}^n \\sin x", display: false)
        XCTAssertFalse(inline.contains("display="))
        XCTAssertTrue(inline.contains("<msubsup><mo>∑</mo>"), inline)
        XCTAssertTrue(inline.contains("<mi>sin</mi><mo>&#x2061;</mo><mi>x</mi>"), inline)
        let display = try MathML.string("\\sum_{i=1}^n", display: true)
        XCTAssertTrue(display.contains("<munderover><mo movablelimits=\"false\">∑</mo>"), display)
        let fonts = try MathML.string("\\mathbb{R} \\mathbf{v} \\Gamma \\mathrm{d}", display: false)
        XCTAssertTrue(fonts.contains("<mi>ℝ</mi><mi>𝐯</mi><mi mathvariant=\"normal\">Γ</mi><mi mathvariant=\"normal\">d</mi>"), fonts)
        XCTAssertTrue(try MathML.string("\\foo", display: false).contains("<mtext mathcolor=\"#cc0000\">\\foo</mtext>"))
        XCTAssertTrue(try MathML.string("\\, \\quad \\!", display: false).contains("<mspace width=\"0.1667em\"/><mspace width=\"1em\"/><mspace width=\"-0.1667em\"/>"))
        XCTAssertThrowsError(try MathML.string("\\frac{a", display: false))
        // A tag beside the formula, in an element the page lays out: no table across the line.
        let tagged = try MathML.string("E = mc^2 \\tag{1}", display: true)
        XCTAssertTrue(tagged.hasPrefix("<span class=\"math-tagged\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"block\"><semantics><mrow><mi>E</mi>"), tagged)
        XCTAssertTrue(tagged.hasSuffix("</semantics></math><span class=\"math-tag\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\"><mrow><mtext>(</mtext><mtext>1</mtext><mtext>)</mtext></mrow></math></span></span>"), tagged)
        XCTAssertFalse(tagged.contains("mtable"))
    }

    /// Whether every element that opens is closed, in order.
    static func balanced(_ xml: String) -> Bool {
        var open: [Substring] = []
        var rest = Substring(xml)
        while let start = rest.firstIndex(of: "<") {
            guard let end = rest[start...].firstIndex(of: ">") else { return false }
            let tag = rest[rest.index(after: start)..<end]
            rest = rest[rest.index(after: end)...]
            if tag.hasPrefix("/") {
                if open.popLast() != tag.dropFirst() { return false }
            } else if !tag.hasSuffix("/") {
                open.append(tag.split(separator: " ").first ?? "")
            }
        }
        return open.isEmpty
    }

    func testMathMLOfEveryCaseIsBalanced() throws {
        for c in try Self.loadCases() {
            guard let m = try? MathML.string(c.tex, display: c.display) else { continue }
            XCTAssertTrue(Self.balanced(m), "case \(c.name): \(m)")
        }
    }

    // MARK: - CoreText

    func testFormulasAreMeasuredInTheMathFace() throws {
        let faces = MathFaces.shared
        XCTAssertEqual(faces.mathFamily, "STIX Two Math")
        XCTAssertTrue(faces.hasMathAlphanumerics)
        let r = try MathRender.layout("\\frac{a}{b} + \\sqrt{x}", display: true, fontSize: 20)
        XCTAssertGreaterThan(r.size.width, 40)
        XCTAssertGreaterThan(r.baseline, 10)
        XCTAssertGreaterThan(r.size.height - r.baseline, 5)
        XCTAssertNil(r.tag)
        XCTAssertNotNil(try MathRender.layout("E = mc^2 \\tag{1}", display: true, fontSize: 20).tag)
        XCTAssertThrowsError(try MathRender.layout("\\left( x", display: false, fontSize: 15)) { error in
            XCTAssertEqual((error as? MathError)?.message, "Missing \\right for this \\left")
            XCTAssertEqual((error as? MathError)?.range, 0..<5)
        }
    }

    func testDrawingInksTheBitmapAndLeavesTheContextAsItWas() throws {
        let r = try MathRender.layout("\\sqrt{x^2+1} = \\frac{a}{b}", display: false, fontSize: 20)
        let (width, height) = (Int(r.size.width.rounded(.up)) + 4, Int(r.size.height.rounded(.up)) + 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        let matrix = CGAffineTransform(translationX: 3, y: 4)
        ctx.textMatrix = matrix
        r.draw(at: CGPoint(x: 2, y: 2), color: .black, in: ctx)
        XCTAssertEqual(ctx.textMatrix, matrix)
        let bytes = try XCTUnwrap(ctx.data).bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * height)
        var inked = 0
        for y in 0..<height {
            for x in 0..<width where bytes[y * ctx.bytesPerRow + x * 4 + 3] > 0 { inked += 1 }
        }
        XCTAssertGreaterThan(inked, 100)
    }

    /// A serif face stands in where the math face is missing, its italic giving the italic letters.
    func testASerifFaceStandsInForAMissingMathFace() {
        let faces = MathFaces(math: "No Such Math Face", text: "No Such Text Face")
        XCTAssertEqual(faces.mathFamily, "Times New Roman")
        XCTAssertFalse(faces.hasMathAlphanumerics)
        XCTAssertGreaterThan(faces.line("x", .italic, 20).width, 0)
    }

    func testFormulasAreSetQuicklyWithCoreText() throws {
        let formulas = Self.inline + Self.displayed.filter { !$0.hasSuffix("{b") }
        for tex in formulas { _ = try? MathRender.layout(tex, display: true, fontSize: 20) }
        let rounds = 5
        let start = Date()
        for _ in 0..<rounds {
            for tex in formulas { _ = try? MathRender.layout(tex, display: true, fontSize: 20) }
        }
        let each = Date().timeIntervalSince(start) / Double(rounds * formulas.count)
        // Unoptimised, as tests are built, and the gallery's formulas are long ones.
        XCTAssertLessThan(each, 0.02, String(format: "%.3f ms a formula", each * 1000))
    }

    /// Draws the gallery, the same formulas as the Rust harness (`DiffCode --math`), light and dark.
    func testGallerySnapshots() throws {
        guard let folder = ProcessInfo.processInfo.environment["DIF_MATH_SNAPSHOTS"] else { throw XCTSkip("no snapshot folder given") }
        for dark in [false, true] {
            let data = try XCTUnwrap(Self.gallery(dark: dark))
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(dark ? "swift-dark.png" : "swift-light.png"))
        }
    }

    /// The gallery as a PNG: formulas in a line between words, then displayed ones centred with their TeX
    /// beneath, a tag at the right margin, and the message of the one that is broken.
    static func gallery(dark: Bool) -> Data? {
        let width: CGFloat = 1300, margin: CGFloat = 24, scale: CGFloat = 2
        let background = dark ? NSColor(srgbRed: 0x1E / 255, green: 0x1F / 255, blue: 0x22 / 255, alpha: 1) : .white
        let ink = dark ? NSColor(srgbRed: 0xDF / 255, green: 0xE1 / 255, blue: 0xE5 / 255, alpha: 1)
            : NSColor(srgbRed: 0x1F / 255, green: 0x23 / 255, blue: 0x28 / 255, alpha: 1)
        let muted = NSColor(srgbRed: dark ? 0x8C / 255 : 0x6E / 255, green: dark ? 0x8F / 255 : 0x77 / 255,
                            blue: dark ? 0x94 / 255 : 0x81 / 255, alpha: 1)
        let guide = dark ? NSColor(srgbRed: 0x2F / 255, green: 0x31 / 255, blue: 0x36 / 255, alpha: 1)
            : NSColor(srgbRed: 0xEE / 255, green: 0xF0 / 255, blue: 0xF2 / 255, alpha: 1)
        let font = NSFont.systemFont(ofSize: 15), small = NSFont.systemFont(ofSize: 11)
        func label(_ text: String, _ font: NSFont, _ color: NSColor) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        // Everything is set first, to size the picture.
        let lines = inline.map { try? MathRender.layout($0, display: false, fontSize: 15) }
        let blocks: [Result<MathRender, Error>] = displayed.map { tex in Result { try MathRender.layout(tex, display: true, fontSize: 20) } }
        var height = margin + CGFloat(lines.count) * 30 + 20
        for block in blocks {
            height += (try? block.get()).map { $0.size.height } ?? 24
            height += 38
        }
        height += margin
        let pixels = (Int(width * scale), Int(height * scale))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels.0, pixelsHigh: pixels.1, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let ctx = graphics.cgContext
        // Flipped, in points: y runs down from the top left.
        ctx.translateBy(x: 0, y: CGFloat(pixels.1))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setFillColor(background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        func draw(_ line: CTLine, _ x: CGFloat, _ baseline: CGFloat) {
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, ctx)
        }
        var y = margin
        for (tex, render) in zip(inline, lines) {
            let baseline = y + 20
            ctx.setFillColor(guide.cgColor)
            ctx.fill(CGRect(x: margin, y: baseline, width: width - 2 * margin, height: 0.5))
            var x = margin
            let before = label("Text before ", font, ink)
            draw(before, x, baseline)
            x += CTLineGetTypographicBounds(before, nil, nil, nil)
            if let render {
                render.draw(at: CGPoint(x: x, y: baseline - render.baseline), color: ink, in: ctx)
                x += render.size.width
            }
            let after = label(" and after.", font, ink)
            draw(after, x, baseline)
            draw(label(tex, small, muted), width / 2 + 40, baseline)
            y += 30
        }
        y += 20
        for (tex, block) in zip(displayed, blocks) {
            switch block {
            case .success(let render):
                let x = (width - render.size.width) / 2
                render.draw(at: CGPoint(x: x, y: y), color: ink, in: ctx)
                if let tag = render.tag {
                    tag.draw(at: CGPoint(x: width - margin - tag.size.width, y: y + render.baseline - tag.baseline), color: ink, in: ctx)
                }
                y += render.size.height
            case .failure(let error):
                let message = (error as? MathError).map { "\($0.message) (\($0.range))" } ?? "\(error)"
                draw(label(message, font, .systemRed), margin, y + 17)
                y += 24
            }
            let caption = label(tex, small, muted)
            let captionWidth = CTLineGetTypographicBounds(caption, nil, nil, nil)
            draw(caption, max(margin, (width - captionWidth) / 2), y + 22)
            y += 38
        }
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - The gallery

    static let inline = [
        #"x^2 + y^2 = z^2"#,
        #"e^{i\pi} + 1 = 0"#,
        #"\frac{a}{b}"#,
        #"\sum_{i=1}^n i"#,
        #"\int_0^1 f(x)\,dx"#,
        #"\sqrt{2}"#,
        #"\lim_{x \to 0} \frac{\sin x}{x} = 1"#,
        #"\binom{n}{k}"#,
        #"\left( \frac{1}{2} \right)"#,
        #"\mathbb{R}^n"#,
    ]
    static let displayed = [
        #"\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}"#,
        #"\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}"#,
        #"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#,
        #"\left( \sum_{k=1}^n a_k b_k \right)^2 \le \left( \sum_{k=1}^n a_k^2 \right) \left( \sum_{k=1}^n b_k^2 \right)"#,
        #"\big( \Big( \bigg( \Bigg( \quad \big[ \Big[ \bigg[ \Bigg[ \quad \big\{ \Big\{ \bigg\{ \Bigg\{ \quad \big\langle \Big\langle \bigg\langle \Bigg\langle \quad \big| \Big| \bigg\| \Bigg\| \quad \big\lfloor \Big\rceil \bigg/ \Bigg\backslash \quad \Big\uparrow \Bigg\Downarrow"#,
        #"\left\{ x \in \mathbb{R} \;\middle|\; x^2 < 2 \right\} \quad \left. \frac{df}{dx} \right|_{x=0} \quad \left\lVert \vec{v} \right\rVert"#,
        #"\sqrt{x} \quad \sqrt{\frac{a}{b}} \quad \sqrt[3]{x^3+y^3} \quad \sqrt{\sqrt{\sqrt{x}}} \quad \sqrt{\frac{\frac{1}{2}}{3}}"#,
        #"\hat{a} \check{b} \tilde{c} \acute{d} \grave{e} \dot{f} \ddot{g} \breve{h} \bar{i} \vec{v} \mathring{A} \quad \widehat{xyz} \widetilde{abc} \overline{AB} \underline{CD} \overrightarrow{AB} \overleftarrow{BA}"#,
        #"\overbrace{a + b + c}^{\text{three}} \quad \underbrace{x_1 + \cdots + x_n}_{n} \quad \overset{!}{=} \quad \underset{n \to \infty}{\longrightarrow} \quad \stackrel{\text{def}}{=}"#,
        #"\mathbb{N} \subset \mathbb{Z} \subset \mathbb{Q} \subset \mathbb{R} \subset \mathbb{C} \quad \mathcal{L}\{f\} \quad \mathfrak{g} \quad \mathbf{F} = m\mathbf{a} \quad \boldsymbol{\alpha} \quad \mathsf{T} \mathtt{x} \quad \mathrm{d}x"#,
        #"A = \begin{pmatrix} a_{11} & a_{12} & \cdots & a_{1n} \\ a_{21} & a_{22} & \cdots & a_{2n} \\ \vdots & \vdots & \ddots & \vdots \\ a_{m1} & a_{m2} & \cdots & a_{mn} \end{pmatrix}"#,
        #"\begin{bmatrix} 1 & 0 \\ 0 & 1 \end{bmatrix} \begin{vmatrix} a & b \\ c & d \end{vmatrix} \begin{Bmatrix} x \\ y \end{Bmatrix} \begin{Vmatrix} u \end{Vmatrix} \left( \begin{smallmatrix} a & b \\ c & d \end{smallmatrix} \right) \begin{matrix} 1 & 2 \end{matrix}"#,
        #"|x| = \begin{cases} x & \text{if } x \ge 0 \\ -x & \text{otherwise} \end{cases}"#,
        #"\begin{aligned} f(x) &= (x+1)^2 \\ &= x^2 + 2x + 1 \\ g &\le h \end{aligned} \qquad \begin{gathered} a = b \\ c + d = e \end{gathered}"#,
        #"\begin{array}{c|cc} \oplus & 0 & 1 \\ \hline 0 & 0 & 1 \\ 1 & 1 & 0 \end{array} \qquad \begin{array}{|l|r|} \hline \text{left} & 1 \\ \hline \text{text} & 22 \\ \hline \end{array}"#,
        #"E = mc^2 \tag{1}"#,
        #"\nabla \times \mathbf{B} = \mu_0 \mathbf{J} + \mu_0 \varepsilon_0 \frac{\partial \mathbf{E}}{\partial t}"#,
        #"\prod_{p \text{ prime}} \frac{1}{1 - p^{-s}} \quad \bigcup_{i \in I} A_i \quad \bigoplus_{k} V_k \quad \oint_C \mathbf{F} \cdot d\mathbf{r} \quad \iint_S f \quad \int\limits_a^b g"#,
        #"f'(x) = \lim_{h \to 0} \frac{f(x+h) - f(x)}{h} \quad \max_{x \in X} g(x) \quad \operatorname*{arg\,min}_\theta L(\theta) \quad f''(x) \quad g'^2"#,
        #"a \to b \Rightarrow c \longrightarrow d \mapsto e \Longleftrightarrow f \hookrightarrow g \uparrow \Downarrow \quad a \not= b \not\in C \not\subset D \ne E"#,
        #"\color{red} x^2 + \color{blue} y^2 \quad \textcolor{#0a0}{z} \quad \boxed{E = mc^2} \quad a\phantom{bbb}c \quad \foo + \text{text, \textbf{bold} and \textit{italic}}"#,
        #"\cfrac{1}{1 + \cfrac{1}{1 + \cfrac{1}{1 + x}}} \qquad \frac{1}{1 + \frac{1}{1 + \frac{1}{x}}} \qquad \dbinom{n}{k} \tbinom{n}{k}"#,
        #"\textstyle\sum_{i} x_i \quad \scriptstyle \sum_i x_i \quad \displaystyle \frac{\int_0^1 f}{\tfrac{1}{2}} \quad x_{i_{j_k}}^{2^{2^2}}"#,
        #"\forall \epsilon > 0\; \exists \delta > 0 : |x - a| < \delta \implies |f(x) - f(a)| < \epsilon"#,
        #"\hbar \ell \Re \Im \aleph \infty \partial \emptyset \varnothing \angle \triangle \top \bot \therefore \because \cdots \ldots \vdots \ddots \pm \mp \times \div \cdot \circ \oplus \otimes \cup \cap \wedge \vee"#,
        #"a = b + c \\ d = e"#,
        #"\alpha \beta \gamma \delta \epsilon \varepsilon \zeta \eta \theta \vartheta \iota \kappa \lambda \mu \nu \xi \pi \rho \sigma \tau \upsilon \phi \varphi \chi \psi \omega \Gamma \Delta \Theta \Lambda \Xi \Pi \Sigma \Phi \Psi \Omega"#,
        #"\frac{a}{b"#,
    ]
}
