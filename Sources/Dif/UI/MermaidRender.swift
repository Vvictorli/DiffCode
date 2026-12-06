import AppKit
import CoreText

/// Mermaid diagrams on the Markdown page: the engine's text measured in the interface face, its colours taken from
/// the page's, and its display list drawn by CoreGraphics and CoreText (scaled down when the column is narrower).
/// The Rust port is `windows/crates/ui/src/markdown/diagram.rs`.
enum MermaidRender {
    /// The size diagram text is drawn at on a page whose running text is `body` points.
    static func fontSize(body: CGFloat) -> CGFloat {
        (body * 0.9 * 2).rounded() / 2
    }

    /// Measures diagram text in the interface face, the way it is drawn.
    static let measure = Measure()

    /// What `measure` is: text measured by CoreText in the system's interface face.
    struct Measure: MermaidTextMeasure, Sendable {
        func measure(_ text: String, size: CGFloat, bold: Bool) -> CGSize {
            let line = MermaidFaces.shared.line(text, size: size, bold: bold, italic: false)
            return CGSize(width: line.width, height: line.height)
        }
    }

    /// The page's colours, as the roles of a diagram.
    static func theme(_ md: MarkdownTheme) -> MermaidTheme {
        let dark = md.isDark
        let bg = RGBA(md.background).opaque
        let text = RGBA(md.text)
        func ink(_ onDark: CGFloat, _ onLight: CGFloat) -> UInt32 {
            text.alpha(dark ? onDark : onLight).over(bg).packed
        }
        let yellow = RGBA(0xFFD60A)
        let red = RGBA(0xE5534B)
        return MermaidTheme(
            background: bg.packed,
            text: text.packed,
            secondaryText: RGBA(md.secondary).packed,
            nodeFill: ink(0.08, 0.045),
            nodeStroke: ink(0.4, 0.38),
            edge: RGBA(md.secondary).packed,
            edgeLabelBackground: bg.packed,
            clusterFill: text.alpha(dark ? 0.035 : 0.025).packed,
            clusterStroke: ink(0.22, 0.2),
            noteFill: yellow.alpha(dark ? 0.2 : 0.28).over(bg).packed,
            noteStroke: RGBA(dark ? 0x8F7B32 : 0xD4AE3A).packed,
            noteText: text.packed,
            actorFill: ink(0.08, 0.045),
            actorStroke: ink(0.4, 0.38),
            activationFill: ink(0.16, 0.1),
            activationStroke: ink(0.4, 0.38),
            grid: ink(0.13, 0.12),
            stripe: text.alpha(dark ? 0.035 : 0.03).packed,
            done: ink(0.3, 0.25),
            active: RGBA(md.accent).alpha(dark ? 0.55 : 0.4).over(bg).packed,
            critical: red.alpha(dark ? 0.75 : 0.6).over(bg).packed,
            series: dark ? MermaidTheme.paletteDark : MermaidTheme.paletteLight)
    }

    /// Draws a laid-out diagram with its top left corner at `origin`, every length times `scale`, in a context whose
    /// y runs down (a flipped view's).
    static func draw(_ diagram: MermaidDiagram, at origin: CGPoint, scale: CGFloat, theme: MermaidTheme, in context: CGContext) {
        // The text matrix is no part of the graphics state, so it is put back by hand.
        let matrix = context.textMatrix
        context.saveGState()
        defer {
            context.restoreGState()
            context.textMatrix = matrix
        }
        // Glyphs are drawn upright in a context whose y runs down.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for shape in diagram.shapes {
            draw(shape, origin, scale, theme, context)
        }
    }

    /// The same, in the current graphics context (a flipped view's).
    static func draw(_ diagram: MermaidDiagram, at origin: CGPoint, scale: CGFloat, theme: MermaidTheme) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        draw(diagram, at: origin, scale: scale, theme: theme, in: context)
    }

    private static func color(_ theme: MermaidTheme, _ paint: MermaidPaint) -> CGColor? {
        guard let value = theme.paint(paint), value & 0xFF > 0 else { return nil }
        return RGBA(packed: value).cgColor
    }

    private static func draw(_ shape: MermaidShape, _ origin: CGPoint, _ scale: CGFloat, _ theme: MermaidTheme, _ context: CGContext) {
        let fill = color(theme, shape.fill)
        let stroke = shape.strokeWidth > 0 ? color(theme, shape.stroke) : nil
        if case .text(let text) = shape.geometry {
            if let fill { draw(text, origin, scale, fill, context) }
            return
        }
        guard fill != nil || stroke != nil else { return }
        let path = CGMutablePath()
        switch shape.geometry {
        case .rect(let rect, let radius):
            let r = rect.cgRect.standardized
            let corner = max(min(radius, r.width / 2, r.height / 2), 0)
            if corner > 0 {
                path.addRoundedRect(in: r, cornerWidth: corner, cornerHeight: corner)
            } else {
                path.addRect(r)
            }
        case .ellipse(let center, let rx, let ry):
            path.addEllipse(in: CGRect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2).standardized)
        case .polygon(let points):
            guard let first = points.first else { return }
            path.move(to: first)
            for p in points.dropFirst() { path.addLine(to: p) }
            path.closeSubpath()
        case .path(let ops):
            for op in ops {
                switch op {
                case .move(let p): path.move(to: p)
                case .line(let p): if path.isEmpty { path.move(to: p) } else { path.addLine(to: p) }
                case .quad(let c, let p): if path.isEmpty { path.move(to: p) } else { path.addQuadCurve(to: p, control: c) }
                case .cubic(let c1, let c2, let p):
                    if path.isEmpty { path.move(to: p) } else { path.addCurve(to: p, control1: c1, control2: c2) }
                case .close: if !path.isEmpty { path.closeSubpath() }
                }
            }
        case .text:
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: scale, y: scale)
        if let fill {
            context.addPath(path)
            context.setFillColor(fill)
            context.fillPath()
        }
        if let stroke {
            context.setStrokeColor(stroke)
            // Never thinner than half a point on the page.
            context.setLineWidth(max(shape.strokeWidth, 0.5 / scale))
            if shape.dash.contains(where: { $0 > 0 }) {
                // Dashes laid along the outline as the other platforms lay them, so that they fall in the same places.
                let pieces = dashRuns(outline(shape.geometry), scale, shape.dash.map { $0 * scale })
                guard !pieces.isEmpty else { return }
                let dashes = CGMutablePath()
                for piece in pieces {
                    dashes.addLines(between: piece)
                }
                context.addPath(dashes)
            } else {
                context.addPath(path)
            }
            context.strokePath()
        }
    }

    /// A shape's outline as runs of points, for dashing: a rectangle from the top of its right corner, clockwise; an
    /// ellipse from its right end; curves cut into short straight pieces.
    private static func outline(_ geometry: MermaidGeometry) -> [[CGPoint]] {
        switch geometry {
        case .rect(let rect, let radius):
            return roundedRectPath(rect, radius)
        case .ellipse(let center, let rx, let ry):
            return [(0...64).map { k in
                let a = CGFloat(k) / 64 * 2 * .pi
                return CGPoint(x: center.x + rx * cos(a), y: center.y + ry * sin(a))
            }]
        case .polygon(let points):
            guard let first = points.first else { return [] }
            return [points + [first]]
        case .path(let ops):
            return flatten(ops)
        case .text:
            return []
        }
    }

    /// A rectangle's outline as runs of points, its corners rounded.
    static func roundedRectPath(_ r: MermaidRect, _ radius: CGFloat) -> [[CGPoint]] {
        let radius = max(min(radius, r.w / 2, r.h / 2), 0)
        let corners: [(x: CGFloat, y: CGFloat, start: CGFloat)] = [
            (r.x + r.w - radius, r.y + radius, -90),
            (r.x + r.w - radius, r.y + r.h - radius, 0),
            (r.x + radius, r.y + r.h - radius, 90),
            (r.x + radius, r.y + radius, 180),
        ]
        var points: [CGPoint] = []
        for corner in corners {
            for k in 0...6 {
                let a = (corner.start + 15 * CGFloat(k)) * .pi / 180
                points.append(CGPoint(x: corner.x + radius * cos(a), y: corner.y + radius * sin(a)))
            }
        }
        if let first = points.first { points.append(first) }
        return [points]
    }

    /// A path as runs of points, its curves cut into short straight pieces.
    static func flatten(_ ops: [MermaidPathOp]) -> [[CGPoint]] {
        var runs: [[CGPoint]] = []
        var current: [CGPoint] = []
        var start = CGPoint.zero
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        for op in ops {
            switch op {
            case .move(let p):
                if current.count > 1 { runs.append(current) }
                current = [p]
                start = p
            case .line(let p):
                current.append(p)
            case .quad(let c, let p):
                let from = current.last ?? p
                for k in 1...12 {
                    let t = CGFloat(k) / 12
                    current.append(lerp(lerp(from, c, t), lerp(c, p, t), t))
                }
            case .cubic(let c1, let c2, let p):
                let from = current.last ?? p
                for k in 1...16 {
                    let t = CGFloat(k) / 16
                    let (a, b, c) = (lerp(from, c1, t), lerp(c1, c2, t), lerp(c2, p, t))
                    current.append(lerp(lerp(a, b, t), lerp(b, c, t), t))
                }
            case .close:
                current.append(start)
            }
        }
        if current.count > 1 { runs.append(current) }
        return runs
    }

    /// The pieces of runs of points that a dash pattern (lengths on and off, in drawn units) leaves on.
    static func dashRuns(_ runs: [[CGPoint]], _ scale: CGFloat, _ pattern: [CGFloat]) -> [[CGPoint]] {
        guard pattern.reduce(0, +) > 0, let firstLength = pattern.first else { return runs }
        var out: [[CGPoint]] = []
        for run in runs {
            var (index, left, on) = (0, firstLength, true)
            var piece: [CGPoint] = run.first.map { [$0] } ?? []
            var i = 1
            while i < run.count {
                var a = run[i - 1]
                let b = run[i]
                var length = hypot(b.x - a.x, b.y - a.y) * scale
                while length > 0 {
                    let step = min(left, length)
                    let t = step / length
                    let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    if on { piece.append(p) }
                    length -= step
                    left -= step
                    a = p
                    if left <= 1e-4 {
                        if on && piece.count > 1 { out.append(piece) }
                        piece.removeAll()
                        on.toggle()
                        index = (index + 1) % pattern.count
                        left = max(pattern[index], 0.01)
                        if on { piece.append(a) }
                    }
                }
                i += 1
            }
            if on && piece.count > 1 { out.append(piece) }
        }
        return out
    }

    private static func draw(_ t: MermaidText, _ origin: CGPoint, _ scale: CGFloat, _ color: CGColor, _ context: CGContext) {
        let size = t.size * scale
        let lineHeight = t.lineHeight * scale
        context.setFillColor(color)
        for (i, text) in t.lines.enumerated() where !text.isEmpty {
            let line = MermaidFaces.shared.line(text, size: size, bold: t.bold, italic: t.italic)
            var x = origin.x + t.x * scale
            switch t.align {
            case .start: break
            case .middle: x -= line.width / 2
            case .end: x -= line.width
            }
            let y = origin.y + t.y * scale + CGFloat(i) * lineHeight + (lineHeight - line.height) / 2
            context.textPosition = CGPoint(x: x, y: y + line.baseline)
            CTLineDraw(line.line, context)
            if t.underline {
                let under = y + line.baseline + 1.5 * scale
                context.saveGState()
                context.setStrokeColor(color)
                context.setLineWidth(max(scale, 0.75))
                context.setLineCap(.round)
                context.move(to: CGPoint(x: x, y: under))
                context.addLine(to: CGPoint(x: x + line.width, y: under))
                context.strokePath()
                context.restoreGState()
            }
        }
    }

    /// A colour as the engine's arithmetic has it: sRGB components from 0 to 1.
    private struct RGBA {
        var r: CGFloat
        var g: CGFloat
        var b: CGFloat
        var a: CGFloat

        init(_ color: NSColor) {
            let c = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) ?? .black
            (r, g, b, a) = (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
        }

        init(_ rgb: UInt32) {
            (r, g, b, a) = (CGFloat((rgb >> 16) & 0xFF) / 255, CGFloat((rgb >> 8) & 0xFF) / 255, CGFloat(rgb & 0xFF) / 255, 1)
        }

        init(packed rgba: UInt32) {
            self.init(rgba >> 8)
            a = CGFloat(rgba & 0xFF) / 255
        }

        var opaque: RGBA { alpha(1) }

        func alpha(_ alpha: CGFloat) -> RGBA {
            var c = self
            c.a = alpha
            return c
        }

        /// This colour laid over `under`.
        func over(_ under: RGBA) -> RGBA {
            let alpha = a + under.a * (1 - a)
            guard alpha > 0 else { return RGBA(packed: 0) }
            func mix(_ s: CGFloat, _ u: CGFloat) -> CGFloat { (s * a + u * under.a * (1 - a)) / alpha }
            return RGBA(r: mix(r, under.r), g: mix(g, under.g), b: mix(b, under.b), a: alpha)
        }

        private init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
            (self.r, self.g, self.b, self.a) = (r, g, b, a)
        }

        /// 0xRRGGBBAA.
        var packed: UInt32 {
            func byte(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
            return byte(r) << 24 | byte(g) << 16 | byte(b) << 8 | byte(a)
        }

        var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    }
}

/// The interface face at the sizes diagrams use, and lines of text set in it, kept for the next frame.
final class MermaidFaces: @unchecked Sendable {
    static let shared = MermaidFaces()

    /// A line of text set in the interface face, with what layout and drawing need of it.
    struct Line {
        let line: CTLine
        /// Rounded up, as the page measures text.
        let width: CGFloat
        /// The height of a line in this face and size: its ascent and descent and a fifth of the size, rounded up.
        let height: CGFloat
        /// The baseline, down from the top of `height`.
        let baseline: CGFloat
    }

    private struct FaceKey: Hashable {
        let size: CGFloat
        let bold: Bool
        let italic: Bool
    }

    private struct LineKey: Hashable {
        let text: String
        let face: FaceKey
    }

    private let lock = NSLock()
    private var fonts: [FaceKey: CTFont] = [:]
    private var lines: [LineKey: Line] = [:]

    func line(_ text: String, size: CGFloat, bold: Bool, italic: Bool) -> Line {
        let face = FaceKey(size: size, bold: bold, italic: italic)
        let key = LineKey(text: text, face: face)
        lock.lock()
        defer { lock.unlock() }
        if let line = lines[key] { return line }
        let font = self.font(face)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var lineAscent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(ctLine, &lineAscent, nil, nil))
        let (ascent, descent) = (CTFontGetAscent(font), CTFontGetDescent(font))
        let height = (ascent + descent + size * 0.2).rounded(.up)
        let baseline = max(ascent, lineAscent) + ((height - ascent - descent) / 2).rounded(.down)
        let line = Line(line: ctLine, width: width.rounded(.up), height: height, baseline: baseline)
        // Diagrams are redrawn often and edited now and then: a full cache starts again.
        if lines.count >= 4000 { lines.removeAll(keepingCapacity: true) }
        lines[key] = line
        return line
    }

    private func font(_ face: FaceKey) -> CTFont {
        if let font = fonts[face] { return font }
        let base = CTFontCreateUIFontForLanguage(.system, face.size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, face.size, nil)
        var traits: CTFontSymbolicTraits = []
        if face.bold { traits.insert(.traitBold) }
        if face.italic { traits.insert(.traitItalic) }
        let font = traits.isEmpty ? base : CTFontCreateCopyWithSymbolicTraits(base, face.size, nil, traits, traits) ?? base
        fonts[face] = font
        return font
    }
}
