import AppKit
import XCTest
@testable import DifKit

/// Mermaid diagrams drawn natively: the readers held to `Tests/Mermaid/cases.txt` (as the Rust engine is), every
/// layout checked for numbers and bounds, and the gallery drawn to pictures to compare with the Rust engine's.
final class MermaidTests: XCTestCase {
    // MARK: - The cases both engines are held to

    func testFlowchartCases() throws { try checkCases(.flowchart) }
    func testSequenceCases() throws { try checkCases(.sequence) }
    func testPieCases() throws { try checkCases(.pie) }
    func testGanttCases() throws { try checkCases(.gantt) }
    func testClassCases() throws { try checkCases(.classes) }
    func testStateCases() throws { try checkCases(.states) }
    func testERCases() throws { try checkCases(.entities) }
    func testOtherCases() throws { try checkCases(.other) }

    func testTheCasesAreRead() throws {
        let cases = try MermaidCases.load()
        XCTAssertGreaterThan(cases.count, 10)
        XCTAssertEqual(Set(cases.map(\.name)).count, cases.count, "every case has a name of its own")
    }

    private func checkCases(_ kind: MermaidCases.Kind) throws {
        let cases = try MermaidCases.load().filter { $0.kind == kind }
        var failures: [String] = []
        for c in cases {
            guard let got = MermaidDescribe.describe(c.source) else {
                throw XCTSkip("the reader of \(kind) diagrams is not ported yet")
            }
            if got != c.expected {
                failures.append("=== \(c.name)\n--- expected\n\(c.expected)\n--- got\n\(got)")
            }
        }
        XCTAssert(failures.isEmpty, "\(failures.count) of \(cases.count) cases differ:\n\(failures.joined(separator: "\n\n"))")
    }

    // MARK: - Layouts

    func testGalleryDiagramsLayOut() throws {
        let files = try MermaidCases.gallery()
        XCTAssertGreaterThan(files.count, 5)
        for (name, source) in files where Self.isPorted(source) {
            for size: CGFloat in [9, 13.5] {
                let d = try Mermaid.layout(source, fontSize: size, measure: MermaidFixed())
                Self.check(name, d)
                XCTAssertFalse(d.shapes.isEmpty, name)
                let svg = MermaidSVG.string(d, theme: .light)
                XCTAssert(svg.hasPrefix("<svg") && svg.hasSuffix("</svg>"), name)
            }
        }
    }

    func testEveryCaseLaysOutOrSaysWhyNot() throws {
        for c in try MermaidCases.load() {
            do {
                Self.check(c.name, try Mermaid.layout(c.source, fontSize: 13, measure: MermaidFixed()))
            } catch {
                XCTAssertFalse("\(error)".isEmpty, c.name)
                XCTAssertNotNil(error as? MermaidError, c.name)
            }
        }
    }

    func testABigFlowchartIsQuick() throws {
        let source = try String(contentsOf: MermaidCases.folder.appendingPathComponent("gallery/flow-big.mmd"), encoding: .utf8)
        let chart = try Mermaid.Flowchart.parse(Mermaid.Source(source))
        XCTAssertGreaterThanOrEqual(chart.nodes.count, 50)
        _ = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
        let started = Date()
        let rounds = 5
        var d: MermaidDiagram?
        for _ in 0..<rounds {
            d = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
        }
        let each = Date().timeIntervalSince(started) / Double(rounds)
        Self.check("flow-big", try XCTUnwrap(d))
        // Unoptimised, as tests are built.
        XCTAssertLessThan(each, 0.02, String(format: "%.1f ms", each * 1000))
    }

    /// With the face the page draws in: every gallery diagram lays out, quickly, and text measures as CoreText sets it.
    func testTheInterfaceFaceMeasures() throws {
        let measure = MermaidRender.measure
        let narrow = measure.measure("Hello", size: 14.5, bold: false)
        let bold = measure.measure("Hello", size: 14.5, bold: true)
        XCTAssertGreaterThan(narrow.width, 20)
        XCTAssertGreaterThanOrEqual(bold.width, narrow.width)
        XCTAssertEqual(narrow.width, narrow.width.rounded(.up))
        XCTAssertGreaterThanOrEqual(narrow.height, 14.5)
        XCTAssertEqual(measure.measure("", size: 14.5, bold: false).width, 0)
        let started = Date()
        for (name, source) in try MermaidCases.gallery() where Self.isPorted(source) {
            Self.check(name, try Mermaid.layout(source, fontSize: 14.5, measure: measure))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    /// Whether the diagram's type is drawn yet (while the types are ported one by one).
    static func isPorted(_ source: String) -> Bool {
        do {
            _ = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
        } catch MermaidError.unsupported {
            return false
        } catch {}
        return true
    }

    func testUnknownDiagramsAreUnsupported() {
        XCTAssertThrowsError(try Mermaid.layout("mindmap\n  root", fontSize: 13, measure: MermaidFixed())) {
            XCTAssertEqual($0 as? MermaidError, .unsupported("mindmap"))
            XCTAssertEqual("\($0)", "mindmap diagrams are not supported")
        }
        for empty in ["", "%% only a comment\n"] {
            XCTAssertThrowsError(try Mermaid.layout(empty, fontSize: 13, measure: MermaidFixed())) {
                guard case .parse(_, let line)? = $0 as? MermaidError else { return XCTFail("\($0)") }
                XCTAssertEqual(line, 1)
            }
        }
    }

    func testErrorsNameTheirLine() {
        XCTAssertThrowsError(try Mermaid.layout("flowchart TD\n  A --> B\n  C --> [\n", fontSize: 13, measure: MermaidFixed())) {
            guard case .parse(_, let line)? = $0 as? MermaidError else { return XCTFail("\($0)") }
            XCTAssertEqual(line, 3)
            XCTAssert(($0 as? LocalizedError)?.errorDescription?.hasPrefix("line 3: ") == true)
        }
    }

    func testSVGNamesEveryShape() throws {
        let d = try Mermaid.layout("flowchart LR\n  A[One] -.->|two| B((Three))\n  style A fill:#ff0000\n", fontSize: 13,
                                   measure: MermaidFixed())
        let svg = MermaidSVG.string(d, theme: .dark)
        XCTAssert(svg.contains(##"fill="#ff0000""##), svg)
        XCTAssert(svg.contains("<ellipse") && svg.contains("<path") && svg.contains(">One</tspan>"), svg)
        // Each line says its baseline: WebKit does not hand it down from the text, so the words sat high in Safari.
        XCTAssert(svg.contains(#" dominant-baseline="central">One</tspan>"#), svg)
        XCTAssert(svg.contains("stroke-dasharray"), svg)
    }

    func testSVGNumbersAreShort() {
        XCTAssertEqual(MermaidSVG.number(12), "12")
        XCTAssertEqual(MermaidSVG.number(12.5), "12.5")
        XCTAssertEqual(MermaidSVG.number(12.256), "12.26")
        XCTAssertEqual(MermaidSVG.number(-0.004), "0")
    }

    func testRustNumbersAreWrittenAsRustWritesThem() {
        XCTAssertEqual(Mermaid.display(42), "42")
        XCTAssertEqual(Mermaid.display(42.96), "42.96")
        XCTAssertEqual(Mermaid.display(0.1), "0.1")
        XCTAssertEqual(Mermaid.display(1e20), "100000000000000000000")
        XCTAssertEqual(Mermaid.display(1.5e-7), "0.00000015")
        XCTAssertNil(Mermaid.number("0x10"))
        XCTAssertNil(Mermaid.number(" 1"))
        XCTAssertEqual(Mermaid.number("5."), 5)
        XCTAssertEqual(Mermaid.number(".5"), 0.5)
        XCTAssertEqual(Mermaid.number("-2e3"), -2000)
    }

    func testThemesResolvePaints() {
        XCTAssertEqual(MermaidTheme.light.paint(.rgb(0x123456)), 0x1234_56FF)
        XCTAssertEqual(MermaidTheme.light.paint(.rgba(0x1234_5680)), 0x1234_5680)
        XCTAssertNil(MermaidTheme.dark.paint(.none))
        XCTAssertEqual(MermaidTheme.dark.paint(.role(.series(13))), MermaidTheme.paletteDark[1])
        XCTAssertEqual(MermaidRender.fontSize(body: 16), 14.5)
    }

    @MainActor
    func testThePageColoursMakeATheme() {
        for dark in [false, true] {
            let md = MarkdownTheme(dark: dark)
            let theme = MermaidRender.theme(md)
            XCTAssertEqual(theme.background & 0xFF, 0xFF)
            XCTAssertEqual(theme.series, dark ? MermaidTheme.paletteDark : MermaidTheme.paletteLight)
            XCTAssertNotEqual(theme.nodeFill, theme.background)
        }
    }

    func testDashesFollowThePattern() {
        let run = [[CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)]]
        let pieces = MermaidRender.dashRuns(run, 1, [3, 1])
        let lengths = pieces.map { piece in zip(piece, piece.dropFirst()).reduce(CGFloat(0)) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } }
        XCTAssertEqual(pieces.count, 5)
        XCTAssert(lengths.allSatisfy { abs($0 - 3) < 1e-3 }, "\(lengths)")
        // A dash that turns the corner keeps both of its parts.
        XCTAssertEqual(pieces[2].count, 3)
        // Drawn at half the size, the pattern stays as long on the page and the dashes cover twice as much.
        XCTAssertEqual(MermaidRender.dashRuns(run, 0.5, [3, 1]).count, 3)
    }

    func testCurvesAreCutIntoPieces() {
        let ops: [MermaidPathOp] = [
            .move(CGPoint(x: 0, y: 0)),
            .cubic(CGPoint(x: 0, y: 10), CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 0)),
            .move(CGPoint(x: 20, y: 0)),
            .line(CGPoint(x: 30, y: 0)),
            .close,
        ]
        let runs = MermaidRender.flatten(ops)
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs.first?.count, 17)
        XCTAssertEqual(runs.first?.last, CGPoint(x: 10, y: 0))
        XCTAssertEqual(runs.last, [CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 20, y: 0)])
        // A rectangle's outline starts at the top of its right corner and goes round, closed.
        let outline = MermaidRender.roundedRectPath(MermaidRect(0, 0, 40, 20), 5)
        XCTAssertEqual(outline.first?.count, 29)
        XCTAssertEqual(outline.first?.first?.x ?? 0, 35, accuracy: 1e-9)
        XCTAssertEqual(outline.first?.first?.y ?? 1, 0, accuracy: 1e-9)
    }

    /// Every number is a number, and everything drawn is inside the diagram's size.
    static func check(_ name: String, _ d: MermaidDiagram, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssert(d.width.isFinite && d.height.isFinite && d.width >= 0 && d.height >= 0, "\(name): size \(d.width) x \(d.height)",
                  file: file, line: line)
        for shape in d.shapes {
            XCTAssert(numbers(shape).allSatisfy(\.isFinite), "\(name): \(shape)", file: file, line: line)
        }
        if let b = Mermaid.Shapes.bounds(d.shapes) {
            XCTAssert(b.x >= -0.5 && b.y >= -0.5 && b.right <= d.width + 0.5 && b.bottom <= d.height + 0.5,
                      "\(name): \(b) outside \(d.width) x \(d.height)", file: file, line: line)
        }
    }

    static func numbers(_ shape: MermaidShape) -> [CGFloat] {
        var out = [shape.strokeWidth] + shape.dash
        func point(_ p: CGPoint) { out += [p.x, p.y] }
        switch shape.geometry {
        case .rect(let r, let radius): out += [r.x, r.y, r.w, r.h, radius]
        case .ellipse(let center, let rx, let ry): out += [center.x, center.y, rx, ry]
        case .polygon(let points): points.forEach(point)
        case .path(let ops):
            for op in ops {
                switch op {
                case .move(let p), .line(let p): point(p)
                case .quad(let a, let b): [a, b].forEach(point)
                case .cubic(let a, let b, let c): [a, b, c].forEach(point)
                case .close: break
                }
            }
        case .text(let t): out += [t.x, t.y, t.width, t.size, t.lineHeight]
        }
        return out
    }

    /// The text drawn in a diagram: each text shape's lines and where it stands.
    static func texts(_ d: MermaidDiagram) -> [(text: String, x: CGFloat, y: CGFloat)] {
        d.shapes.compactMap { shape in
            guard case .text(let t) = shape.geometry else { return nil }
            return (t.lines.joined(separator: "\n"), t.x, t.y)
        }
    }

    // MARK: - Pictures

    /// Draws the gallery in light and dark into `DIF_MERMAID_GALLERY` (one picture a kind of diagram, `flow.png`,
    /// `flow-dark.png`, …), laid out as the Rust harness lays out its own, to compare the two engines side by side.
    @MainActor
    func testGalleryPictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["DIF_MERMAID_GALLERY"], !folder.isEmpty else {
            throw XCTSkip("set DIF_MERMAID_GALLERY to a folder to draw the gallery into")
        }
        let out = URL(fileURLWithPath: folder)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let files = try MermaidCases.gallery()
        for prefix in ["flow", "seq", "pie", "gantt", "class", "state", "er"] {
            let chosen = files.filter { $0.name.hasPrefix(prefix) }
            for dark in [false, true] {
                let png = try XCTUnwrap(Self.picture(chosen, MarkdownTheme(dark: dark)))
                try png.write(to: out.appendingPathComponent(dark ? "\(prefix)-dark.png" : "\(prefix).png"))
            }
        }
    }

    /// Diagrams one under another on the page's background at twice the size, each under a caption with its name
    /// and size, scaled down to the column (864 points, the page's widest at a 13-point code size) when wider.
    @MainActor
    static func picture(_ files: [(name: String, source: String)], _ md: MarkdownTheme) -> Data? {
        let margin: CGFloat = 24, captionHeight: CGFloat = 22, column: CGFloat = 864, scale: CGFloat = 2
        let colors = MermaidRender.theme(md)
        let size = MermaidRender.fontSize(body: 16)
        let laid = files.map { file in
            (file.name, Result { try Mermaid.layout(file.source, fontSize: size, measure: MermaidRender.measure) })
        }
        func fit(_ d: MermaidDiagram) -> CGFloat { min(column / max(d.width, 1), 1) }
        var height: CGFloat = 0
        for (_, result) in laid {
            height += captionHeight + ((try? result.get()).map { $0.height * fit($0) } ?? 30) + margin
        }
        let canvas = CGSize(width: column + 2 * margin, height: height + margin)
        let pixels = (Int((canvas.width * scale).rounded(.up)), Int((canvas.height * scale).rounded(.up)))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels.0, pixelsHigh: pixels.1, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let ctx = graphics.cgContext
        // Flipped, in points: y runs down from the top left.
        ctx.translateBy(x: 0, y: CGFloat(pixels.1))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setFillColor(md.background.withAlphaComponent(1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: canvas))
        func caption(_ text: String, _ y: CGFloat, _ color: NSColor) {
            let line = MermaidFaces.shared.line(text, size: 11, bold: false, italic: false)
            let matrix = ctx.textMatrix
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.setFillColor(color.cgColor)
            ctx.textPosition = CGPoint(x: margin, y: y + line.baseline)
            CTLineDraw(line.line, ctx)
            ctx.textMatrix = matrix
        }
        var y = margin
        for (name, result) in laid {
            switch result {
            case .success(let d):
                let fit = fit(d)
                let size = String(format: "%.0f x %.0f", Double(d.width), Double(d.height))
                caption(fit < 1 ? "\(name)  (\(size), shown at \(String(format: "%.0f", Double(fit * 100)))%)" : "\(name)  (\(size))", y,
                        md.tertiary)
                y += captionHeight
                MermaidRender.draw(d, at: CGPoint(x: margin, y: y), scale: fit, theme: colors, in: ctx)
                y += d.height * fit + margin
            case .failure(let error):
                caption(name, y, md.tertiary)
                y += captionHeight
                caption("\(error)", y, md.deleted)
                y += 30 + margin
            }
        }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Text as wide as its characters, so that layouts come out the same everywhere.
struct MermaidFixed: MermaidTextMeasure {
    func measure(_ text: String, size: CGFloat, bold: Bool) -> CGSize {
        let per: CGFloat = bold ? 0.62 : 0.58
        let wide = CGFloat(text.unicodeScalars.filter { $0.value >= 0x2E80 }.count)
        let narrow = CGFloat(text.unicodeScalars.count) - wide
        return CGSize(width: (narrow * per + wide) * size, height: size * 1.25)
    }
}

/// A case both engines are held to: `=== name`, the source, `--->`, what the reader makes of it.
struct MermaidCase {
    let name: String
    let source: String
    let expected: String

    /// The kind of diagram, by its keyword.
    var kind: MermaidCases.Kind {
        switch Mermaid.Source(source).keyword()?.word {
        case "flowchart", "graph", "flowchart-elk": return .flowchart
        case "sequenceDiagram": return .sequence
        case "pie": return .pie
        case "gantt": return .gantt
        case "classDiagram", "classDiagram-v2": return .classes
        case "stateDiagram", "stateDiagram-v2": return .states
        case "erDiagram": return .entities
        default: return .other
        }
    }
}

enum MermaidCases {
    enum Kind {
        case flowchart, sequence, pie, gantt, classes, states, entities, other
    }

    /// `Tests/Mermaid`, shared with the Rust engine's tests.
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Mermaid")

    static func load() throws -> [MermaidCase] {
        let whole = try String(contentsOf: folder.appendingPathComponent("cases.txt"), encoding: .utf8)
        var cases: [MermaidCase] = []
        var name: String?
        var source: [String] = [], expected: [String] = []
        var inExpected = false
        func close() {
            if let name {
                // The line break before the next case's header is the file's, not the case's.
                var text = expected.joined(separator: "\n")
                while text.unicodeScalars.last == "\n" { text.unicodeScalars.removeLast() }
                cases.append(MermaidCase(name: name, source: source.joined(separator: "\n"), expected: text))
            }
            source = []
            expected = []
        }
        for piece in whole.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(String.UnicodeScalarView(piece))
            if line.hasPrefix("=== ") {
                close()
                inExpected = false
                name = String(line.dropFirst(4))
            } else if line == "--->" {
                inExpected = true
            } else if inExpected {
                expected.append(line)
            } else {
                source.append(line)
            }
        }
        close()
        return cases
    }

    /// The gallery's diagrams, by file name, in order.
    static func gallery() throws -> [(name: String, source: String)] {
        let dir = folder.appendingPathComponent("gallery")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".mmd") }.sorted()
        return try names.map { ($0, try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)) }
    }
}

/// Thrown by the describer of a kind of diagram whose reader is not ported yet.
struct MermaidNotPorted: Error {}

/// What a reader makes of a diagram's source, in the words of `Tests/Mermaid/cases.txt`.
enum MermaidDescribe {
    /// The description, or nil where the reader of that kind of diagram is not ported yet.
    static func describe(_ text: String) -> String? {
        let source = Mermaid.Source(text)
        guard let (_, keyword) = source.keyword() else { return "empty" }
        var out: String
        do {
            switch keyword {
            case "flowchart", "graph", "flowchart-elk": out = try flowchart(source)
            case "sequenceDiagram": out = try sequence(source)
            case "pie": out = try pie(source)
            case "gantt": out = try gantt(source)
            case "classDiagram", "classDiagram-v2": out = try classes(source)
            case "stateDiagram", "stateDiagram-v2": out = try states(source)
            case "erDiagram": out = try entities(source)
            default: throw MermaidError.unsupported(keyword)
            }
        } catch MermaidError.unsupported(let what) {
            out = "unsupported \(what)"
        } catch MermaidError.parse(let message, let line) {
            out = "error line \(line): \(message)"
        } catch {
            return nil
        }
        if let title = source.title {
            out = "title «\(title)»\n" + out
        }
        return out
    }

    /// ` style …` for a style that sets something, else nothing.
    static func styled(_ style: Mermaid.Style) -> String {
        style.isEmpty ? "" : " style \(style.described)"
    }

    static func paint(_ paint: MermaidPaint) -> String {
        switch paint {
        case .rgb(let rgb): return "#" + String(format: "%06x", rgb)
        case .rgba(let rgba): return "#" + String(format: "%08x", rgba)
        case .none: return "none"
        case .role(let role): return role.described
        }
    }
}

extension Mermaid.Label {
    /// As the test cases print it: lines joined with `\n` (written as such), bold in `**`, italic in `*`.
    var described: String {
        lines.map { spans in
            spans.map { s -> String in
                switch (s.bold, s.italic) {
                case (true, true): return "***\(s.text)***"
                case (true, false): return "**\(s.text)**"
                case (false, true): return "*\(s.text)*"
                case (false, false): return s.text
                }
            }.joined()
        }.joined(separator: "\\n")
    }
}

extension Mermaid.Style {
    /// As the test cases print it: `fill=#ff99ff stroke=#333333 width=4`.
    var described: String {
        var parts: [String] = []
        if let p = fill { parts.append("fill=\(MermaidDescribe.paint(p))") }
        if let p = stroke { parts.append("stroke=\(MermaidDescribe.paint(p))") }
        if let w = strokeWidth { parts.append("width=\(Mermaid.display(Double(w)))") }
        if let d = dash { parts.append("dash=" + d.map { Mermaid.display(Double($0)) }.joined(separator: ",")) }
        if let p = color { parts.append("color=\(MermaidDescribe.paint(p))") }
        if let b = bold { parts.append("bold=\(b)") }
        if let i = italic { parts.append("italic=\(i)") }
        return parts.joined(separator: " ")
    }
}

extension MermaidRole {
    /// The role's name as Rust writes it (`{:?}`).
    var described: String {
        switch self {
        case .background: return "Background"
        case .text: return "Text"
        case .secondaryText: return "SecondaryText"
        case .nodeFill: return "NodeFill"
        case .nodeStroke: return "NodeStroke"
        case .edge: return "Edge"
        case .edgeLabelBackground: return "EdgeLabelBackground"
        case .clusterFill: return "ClusterFill"
        case .clusterStroke: return "ClusterStroke"
        case .noteFill: return "NoteFill"
        case .noteStroke: return "NoteStroke"
        case .noteText: return "NoteText"
        case .actorFill: return "ActorFill"
        case .actorStroke: return "ActorStroke"
        case .activationFill: return "ActivationFill"
        case .activationStroke: return "ActivationStroke"
        case .grid: return "Grid"
        case .stripe: return "Stripe"
        case .done: return "Done"
        case .active: return "Active"
        case .critical: return "Critical"
        case .series(let i): return "Series(\(i))"
        }
    }
}
