import CoreGraphics
import Foundation

// Mermaid diagrams drawn natively, for the Markdown page: each kind of diagram is read into a plain model, laid out,
// and turned into a display list of shapes in points, which the page draws itself (`MermaidRender`) or writes out as
// SVG (`MermaidSVG`). No browser, no script: flowcharts, sequence, pie, Gantt, class, state and ER diagrams.
//
// Text is measured through `MermaidTextMeasure`, so the layout fits the face the page draws in. Colours are roles the
// page's theme resolves (`MermaidTheme`), except where the source styled something itself. Nothing here reads a font
// or draws. The Rust port is `windows/crates/core/src/mermaid/`; both are held to `Tests/Mermaid/cases.txt`.

/// Measures text in the face diagrams are drawn in.
protocol MermaidTextMeasure {
    /// Width and height of `text` (one line) in the interface face at `size` points.
    func measure(_ text: String, size: CGFloat, bold: Bool) -> CGSize
}

/// A rectangle in points. Unlike `CGRect` it is never standardized: its edges are where the layout put them.
struct MermaidRect: Equatable {
    var x: CGFloat
    var y: CGFloat
    var w: CGFloat
    var h: CGFloat

    init(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    static let zero = MermaidRect(0, 0, 0, 0)

    static func centered(_ center: CGPoint, _ w: CGFloat, _ h: CGFloat) -> MermaidRect {
        MermaidRect(center.x - w / 2, center.y - h / 2, w, h)
    }

    var right: CGFloat { x + w }
    var bottom: CGFloat { y + h }
    var center: CGPoint { CGPoint(x: x + w / 2, y: y + h / 2) }

    /// Whether `p` is inside or on the edge.
    func contains(_ p: CGPoint) -> Bool {
        p.x >= x && p.x <= right && p.y >= y && p.y <= bottom
    }

    func union(_ o: MermaidRect) -> MermaidRect {
        let (ux, uy) = (min(x, o.x), min(y, o.y))
        return MermaidRect(ux, uy, max(right, o.right) - ux, max(bottom, o.bottom) - uy)
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

/// A colour of the theme, by what it is for.
enum MermaidRole: Hashable {
    case background
    case text
    /// Quieter text: edge labels, axis labels, cardinalities.
    case secondaryText
    case nodeFill
    case nodeStroke
    case edge
    case edgeLabelBackground
    case clusterFill
    case clusterStroke
    case noteFill
    case noteStroke
    case noteText
    case actorFill
    case actorStroke
    case activationFill
    case activationStroke
    case grid
    /// Behind every other row of a table or band of a chart.
    case stripe
    /// Gantt tasks: done, active, critical.
    case done
    case active
    case critical
    /// The palette of pie slices and Gantt sections, by index (taken round).
    case series(Int)
}

/// How a shape is filled or stroked.
enum MermaidPaint: Equatable {
    case none
    case role(MermaidRole)
    /// A colour the source gave, 0xRRGGBB.
    case rgb(UInt32)
    /// A colour the source gave with its opacity, 0xRRGGBBAA.
    case rgba(UInt32)
}

/// A step of a path, in points.
enum MermaidPathOp: Equatable {
    case move(CGPoint)
    case line(CGPoint)
    /// A control point, then the end.
    case quad(CGPoint, CGPoint)
    /// Two control points, then the end.
    case cubic(CGPoint, CGPoint, CGPoint)
    case close
}

/// Where lines of text stand from their anchor's x.
enum MermaidAlign: Equatable {
    case start
    case middle
    case end
}

/// Lines of text in the interface face. `y` is the top of the first line; each line is centred in its `lineHeight`.
/// `x` is the left edge, the middle or the right edge of every line, as `align` says; `width` is how wide the widest
/// line measured.
struct MermaidText: Equatable {
    var lines: [String]
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
    var align: MermaidAlign
    var size: CGFloat
    var lineHeight: CGFloat
    var bold: Bool
    var italic: Bool
    var underline: Bool
}

enum MermaidGeometry: Equatable {
    case rect(MermaidRect, radius: CGFloat)
    case ellipse(center: CGPoint, rx: CGFloat, ry: CGFloat)
    case polygon([CGPoint])
    case path([MermaidPathOp])
    /// Drawn in its fill.
    case text(MermaidText)
}

/// One thing drawn. `dash` is a pattern of lengths, on and off, for the stroke (empty: solid).
struct MermaidShape: Equatable {
    var geometry: MermaidGeometry
    var fill: MermaidPaint
    var stroke: MermaidPaint
    var strokeWidth: CGFloat
    var dash: [CGFloat] = []
}

/// A diagram laid out: its natural size in points and what is drawn, back to front.
struct MermaidDiagram: Equatable {
    var width: CGFloat
    var height: CGFloat
    var shapes: [MermaidShape]
}

/// Why a diagram is not drawn.
enum MermaidError: Error, Equatable, CustomStringConvertible, LocalizedError {
    /// A kind of diagram this engine does not draw: its keyword.
    case unsupported(String)
    /// What could not be read, and on which line of the source (from 1).
    case parse(message: String, line: Int)

    var description: String {
        switch self {
        case .unsupported(let kind): return "\(kind) diagrams are not supported"
        case .parse(let message, let line): return "line \(line): \(message)"
        }
    }

    var errorDescription: String? { description }
}

/// The colours roles stand for, 0xRRGGBBAA.
struct MermaidTheme: Equatable {
    var background: UInt32
    var text: UInt32
    var secondaryText: UInt32
    var nodeFill: UInt32
    var nodeStroke: UInt32
    var edge: UInt32
    var edgeLabelBackground: UInt32
    var clusterFill: UInt32
    var clusterStroke: UInt32
    var noteFill: UInt32
    var noteStroke: UInt32
    var noteText: UInt32
    var actorFill: UInt32
    var actorStroke: UInt32
    var activationFill: UInt32
    var activationStroke: UInt32
    var grid: UInt32
    var stripe: UInt32
    var done: UInt32
    var active: UInt32
    var critical: UInt32
    /// Never empty.
    var series: [UInt32]

    func color(_ role: MermaidRole) -> UInt32 {
        switch role {
        case .background: return background
        case .text: return text
        case .secondaryText: return secondaryText
        case .nodeFill: return nodeFill
        case .nodeStroke: return nodeStroke
        case .edge: return edge
        case .edgeLabelBackground: return edgeLabelBackground
        case .clusterFill: return clusterFill
        case .clusterStroke: return clusterStroke
        case .noteFill: return noteFill
        case .noteStroke: return noteStroke
        case .noteText: return noteText
        case .actorFill: return actorFill
        case .actorStroke: return actorStroke
        case .activationFill: return activationFill
        case .activationStroke: return activationStroke
        case .grid: return grid
        case .stripe: return stripe
        case .done: return done
        case .active: return active
        case .critical: return critical
        case .series(let i): return series.isEmpty ? text : series[((i % series.count) + series.count) % series.count]
        }
    }

    /// The colour a paint stands for, 0xRRGGBBAA; nil for no paint.
    func paint(_ paint: MermaidPaint) -> UInt32? {
        switch paint {
        case .none: return nil
        case .role(let role): return color(role)
        case .rgb(let rgb): return rgb << 8 | 0xFF
        case .rgba(let rgba): return rgba
        }
    }

    /// Neutral colours on white, for when there is no page to take them from.
    static let light = MermaidTheme(
        background: 0xFFFF_FFFF, text: 0x1F23_28FF, secondaryText: 0x5963_6EFF, nodeFill: 0xF4F6_F8FF,
        nodeStroke: 0x8C95_9FFF, edge: 0x5963_6EFF, edgeLabelBackground: 0xFFFF_FFFF, clusterFill: 0xF6F8_FA80,
        clusterStroke: 0xC8CE_D6FF, noteFill: 0xFFF8_C5FF, noteStroke: 0xD4A7_2CFF, noteText: 0x1F23_28FF,
        actorFill: 0xF4F6_F8FF, actorStroke: 0x8C95_9FFF, activationFill: 0xE6EA_EFFF, activationStroke: 0x8C95_9FFF,
        grid: 0xD0D7_DEFF, stripe: 0x1F23_2808, done: 0xAFB8_C1FF, active: 0x9ECB_FFFF, critical: 0xFF81_82FF,
        series: paletteLight)

    /// Neutral colours on a dark page.
    static let dark = MermaidTheme(
        background: 0x1E1F_22FF, text: 0xE6ED_F3FF, secondaryText: 0x9DA7_B3FF, nodeFill: 0x2B2D_31FF,
        nodeStroke: 0x6E76_81FF, edge: 0x9DA7_B3FF, edgeLabelBackground: 0x1E1F_22FF, clusterFill: 0xFFFF_FF08,
        clusterStroke: 0x4A50_59FF, noteFill: 0x3D3A_26FF, noteStroke: 0x8A7A_3AFF, noteText: 0xE6ED_F3FF,
        actorFill: 0x2B2D_31FF, actorStroke: 0x6E76_81FF, activationFill: 0x3A3D_43FF, activationStroke: 0x6E76_81FF,
        grid: 0x3A3F_47FF, stripe: 0xFFFF_FF0A, done: 0x5A62_6CFF, active: 0x2F5F_96FF, critical: 0xB046_4AFF,
        series: paletteDark)

    /// Pie slices and Gantt sections on a light page: distinct, not loud, dark text stays readable on each.
    static let paletteLight: [UInt32] = [
        0x7AA6_E0FF, 0xF2A6_5AFF, 0x7CC6_A4FF, 0xE58C_8AFF, 0xB59B_DCFF, 0xE8C9_5AFF, 0x6CC3_D5FF, 0xD99B_C2FF,
        0xA7C4_6AFF, 0xC9A2_7EFF, 0x9AA5_B1FF, 0x8EB8_E8FF,
    ]

    /// The same palette, deeper, for a dark page with light text.
    static let paletteDark: [UInt32] = [
        0x3F6F_B0FF, 0xB86E_28FF, 0x3E8C_6BFF, 0xAB4F_4DFF, 0x7A5F_A8FF, 0xA88A_22FF, 0x2F87_99FF, 0x9E5E_86FF,
        0x6C8A_30FF, 0x8C6A_4CFF, 0x5F6A_76FF, 0x4F7F_B8FF,
    ]
}

/// The engine: `layout` reads what stands inside a ```mermaid block and lays it out.
enum Mermaid {
    /// Lays out a diagram's source (what stands inside a ```mermaid block) with text at `fontSize` points. Throws a
    /// `MermaidError` for a kind of diagram it does not draw, or where the source cannot be read.
    static func layout(_ source: String, fontSize: CGFloat, measure: MermaidTextMeasure) throws -> MermaidDiagram {
        let source = Source(source)
        guard let (_, keyword) = source.keyword() else { throw MermaidError.parse(message: "empty diagram", line: 1) }
        let fonts = Fonts(size: fontSize, measure: measure)
        let diagram: MermaidDiagram
        switch keyword {
        case "flowchart", "graph", "flowchart-elk": diagram = try Flowchart.layout(source, fonts)
        case "sequenceDiagram": diagram = try Sequence.layout(source, fonts)
        case "pie": diagram = try Pie.layout(source, fonts)
        case "gantt": diagram = try Gantt.layout(source, fonts)
        case "classDiagram", "classDiagram-v2": diagram = try ClassDiagram.layout(source, fonts)
        case "stateDiagram", "stateDiagram-v2": diagram = try StateDiagram.layout(source, fonts)
        case "erDiagram": diagram = try ErDiagram.layout(source, fonts)
        default: throw MermaidError.unsupported(keyword)
        }
        return finish(diagram)
    }

    /// The diagram moved so that everything drawn is inside it, with a margin, and its size rounded up.
    static func finish(_ diagram: MermaidDiagram) -> MermaidDiagram {
        let margin: CGFloat = 8
        guard let bounds = Shapes.bounds(diagram.shapes) else { return MermaidDiagram(width: 0, height: 0, shapes: []) }
        let (dx, dy) = (margin - bounds.x, margin - bounds.y)
        var out = diagram
        for i in out.shapes.indices {
            Shapes.translate(&out.shapes[i], dx, dy)
        }
        out.width = (bounds.w + 2 * margin).rounded(.up)
        out.height = (bounds.h + 2 * margin).rounded(.up)
        return out
    }

    /// A diagram's source, read once: its front matter's title and its lines without comments.
    struct Source {
        /// The title of a YAML front matter (`---` / `title: …` / `---`).
        var title: String?
        /// Lines with comments taken out, each with its number in the source (from 1). Directives (`%%{…}%%`) and
        /// accessibility lines are dropped.
        var lines: [(number: Int, text: String)]

        init(_ text: String) {
            var title: String?
            // Cut at line feeds by scalars: a carriage return and a line feed are one Character.
            let raw: [Substring] = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { piece in
                let line = Substring(piece)
                return line.stripSuffix("\r") ?? line
            }
            var start = 0
            // Front matter: the first non-blank line is `---`, up to the next `---`.
            if let first = raw.firstIndex(where: { !$0.trim().isEmpty }), raw[first].trim() == "---" {
                if let end = raw[(first + 1)...].firstIndex(where: { $0.trim() == "---" }) {
                    for line in raw[(first + 1)..<end] {
                        if let value = line.stripPrefix("title:") {
                            let t = String(Mermaid.unquote(value.trim()))
                            title = t.isEmpty ? nil : t
                        }
                    }
                    start = end + 1
                }
            }
            var lines: [(number: Int, text: String)] = []
            var inDescription = false
            for i in raw.indices where i >= start {
                let line = raw[i]
                let trimmed = line.trim()
                if inDescription {
                    inDescription = trimmed.find("}") == nil
                    continue
                }
                if trimmed.startsWith("accTitle") || trimmed.startsWith("accDescr") {
                    inDescription = trimmed.startsWith("accDescr") && trimmed.find("{") != nil && trimmed.find("}") == nil
                    continue
                }
                lines.append((i + 1, String(Mermaid.stripComment(line))))
            }
            self.title = title
            self.lines = lines
        }

        /// The first word of the diagram (its kind) and its line, past blank lines.
        func keyword() -> (line: Int, word: String)? {
            guard let found = lines.first(where: { !$0.text[...].trim().isEmpty }) else { return nil }
            let word = found.text[...].trim().unicodeScalars.prefix { !$0.isWhitespace && $0 != ";" && $0 != ":" }
            return (found.number, String(String.UnicodeScalarView(word)))
        }

        /// What follows the keyword on its own line, and the lines after it.
        func body() -> (rest: String, lines: ArraySlice<(number: Int, text: String)>) {
            guard let at = lines.firstIndex(where: { !$0.text[...].trim().isEmpty }) else { return ("", []) }
            let first = lines[at].text[...].trim()
            let rest = first.find { $0.isWhitespace || $0 == ";" || $0 == ":" }.map { first.tail($0) } ?? ""
            return (String(rest.trim()), lines[(at + 1)...])
        }

        /// The whole text after the keyword, comments taken out, lines joined again, for readers that work on a
        /// stream; with the line each scalar of it (and its end) is on.
        func stream() -> (text: [Unicode.Scalar], numbers: [Int]) {
            let (rest, after) = body()
            var last = lines.first(where: { !$0.text[...].trim().isEmpty })?.number ?? 1
            var text = Array(rest.unicodeScalars)
            var numbers = [Int](repeating: last, count: text.count)
            for (number, line) in after {
                text.append("\n")
                let scalars = Array(line.unicodeScalars)
                text += scalars
                numbers += [Int](repeating: number, count: scalars.count + 1)
                last = number
            }
            numbers.append(last)
            return (text, numbers)
        }
    }

    /// A line without its `%%` comment (outside quotes); a directive line (`%%{…}%%`) is empty.
    static func stripComment(_ line: Substring) -> Substring {
        var quoted = false
        let scalars = line.unicodeScalars
        var i = scalars.startIndex
        while i < scalars.endIndex {
            let c = scalars[i]
            let next = scalars.index(after: i)
            if c == "\"" {
                quoted.toggle()
            } else if c == "%", !quoted, next < scalars.endIndex, scalars[next] == "%" {
                return line.head(i)
            }
            i = next
        }
        return line
    }

    /// Text without the quotes around it, if it has them.
    static func unquote(_ text: Substring) -> Substring {
        let t = text.trim()
        let scalars = t.unicodeScalars
        guard scalars.count >= 2, let first = scalars.first, let last = scalars.last,
              (first == "\"" && last == "\"") || (first == "'" && last == "'") else { return t }
        return Substring(scalars[scalars.index(after: scalars.startIndex)..<scalars.index(before: scalars.endIndex)])
    }

    static func unquote(_ text: String) -> Substring { unquote(text[...]) }

    /// A parse error at a line.
    static func error(_ message: String, _ line: Int) -> MermaidError {
        .parse(message: message, line: line)
    }
}
