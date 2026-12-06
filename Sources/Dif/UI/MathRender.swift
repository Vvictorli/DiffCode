import AppKit
import CoreText

/// A formula set for the Markdown page: TeX laid out by `MathLayout`, its text measured and drawn by CoreText in
/// STIX Two Math (bold and italic text in STIX Two Text), its rules and shapes drawn by CoreGraphics. Where STIX
/// Two Math is missing a serif face stands in, with italic letters taken from its italic.
final class MathRender {
    /// The width, and the height above and below the baseline together.
    let size: NSSize
    /// The baseline, down from the top.
    let baseline: CGFloat
    /// What `\tag{…}` gave a displayed formula, set on its own for the caller to place at the right margin.
    let tag: MathRender?
    private let layout: MathLayout
    /// The text of each glyphs item, by the item's index.
    private let lines: [Int: CTLine]

    /// Sets `tex`, displayed (`$$…$$`) or in a line (`$…$`), with its text at `fontSize` points. Throws a
    /// `MathError` (with UTF-16 offsets into `tex`) where the TeX is broken.
    static func layout(_ tex: String, display: Bool, fontSize: CGFloat) throws -> MathRender {
        let faces = MathFaces.shared
        let layout = try MathLayout.layout(tex, display: display, size: Double(fontSize), measure: MathTextMeasure(faces: faces))
        return MathRender(layout, faces: faces)
    }

    private init(_ layout: MathLayout, faces: MathFaces) {
        self.layout = layout
        size = NSSize(width: layout.width, height: layout.ascent + layout.descent)
        baseline = layout.ascent
        var lines: [Int: CTLine] = [:]
        for (i, item) in layout.items.enumerated() {
            if case .glyphs(let text, let font, let size, _, _, _) = item {
                lines[i] = faces.line(text, font, size).line
            }
        }
        self.lines = lines
        tag = layout.tag.map { MathRender($0, faces: faces) }
    }

    /// Draws the formula with its top left at `topLeft` in a flipped context (y down), in `color` wherever the
    /// formula gives no colour of its own. The tag is not drawn: it is the caller's to place.
    func draw(at topLeft: CGPoint, color: NSColor, in context: CGContext) {
        let (ox, oy) = (topLeft.x, topLeft.y + baseline)
        let ink = color.cgColor
        let alpha = color.alphaComponent
        func tint(_ own: UInt32?) -> CGColor {
            guard let rgb = own else { return ink }
            let channel = { (shift: UInt32) in CGFloat((rgb >> shift) & 0xFF) / 255 }
            return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: alpha)
        }
        // The text matrix is no part of the graphics state, so it is put back by hand.
        let matrix = context.textMatrix
        context.saveGState()
        defer {
            context.restoreGState()
            context.textMatrix = matrix
        }
        // Glyphs are drawn upright in a context whose y runs down.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (i, item) in layout.items.enumerated() {
            switch item {
            case .glyphs(_, _, _, let x, let y, let own):
                guard let line = lines[i] else { continue }
                context.setFillColor(tint(own))
                context.textPosition = CGPoint(x: ox + x, y: oy + y)
                CTLineDraw(line, context)
            case .rule(let x, let y, let w, let h, let own):
                context.setFillColor(tint(own))
                context.fill(Self.sharp(CGRect(x: ox + x, y: oy + y, width: w, height: h), in: context))
            case .path(let cmds, let fill, let stroke, let own):
                let path = CGMutablePath()
                for cmd in cmds {
                    switch cmd {
                    case .move(let x, let y): path.move(to: CGPoint(x: ox + x, y: oy + y))
                    case .line(let x, let y): path.addLine(to: CGPoint(x: ox + x, y: oy + y))
                    case .quad(let x1, let y1, let x, let y):
                        path.addQuadCurve(to: CGPoint(x: ox + x, y: oy + y), control: CGPoint(x: ox + x1, y: oy + y1))
                    case .cubic(let x1, let y1, let x2, let y2, let x, let y):
                        path.addCurve(to: CGPoint(x: ox + x, y: oy + y), control1: CGPoint(x: ox + x1, y: oy + y1),
                                      control2: CGPoint(x: ox + x2, y: oy + y2))
                    case .close: path.closeSubpath()
                    }
                }
                context.addPath(path)
                if fill {
                    context.setFillColor(tint(own))
                    context.fillPath()
                } else {
                    context.setStrokeColor(tint(own))
                    context.setLineWidth(stroke)
                    context.setLineCap(.round)
                    context.strokePath()
                }
            }
        }
    }

    /// `rect` with the edges across its thin side on whole device pixels, at least one pixel apart, so bars and
    /// rules stay sharp.
    static func sharp(_ rect: CGRect, in context: CGContext) -> CGRect {
        var device = context.convertToDeviceSpace(rect).standardized
        if rect.height <= rect.width {
            let top = device.minY.rounded()
            device = CGRect(x: device.minX, y: top, width: device.width, height: max(device.height.rounded(), 1))
        } else {
            let left = device.minX.rounded()
            device = CGRect(x: left, y: device.minY, width: max(device.width.rounded(), 1), height: device.height)
        }
        return context.convertToUserSpace(device).standardized
    }
}

/// Measures a formula's text for `MathLayout` through the faces it will be drawn in.
private struct MathTextMeasure: MathMeasure {
    let faces: MathFaces

    func measure(_ text: String, font: MathFont, size: Double) -> MathMetrics {
        let line = faces.line(text, font, size)
        return MathMetrics(width: line.width, ascent: line.ascent, descent: line.descent)
    }

    var hasMathAlphanumerics: Bool { faces.hasMathAlphanumerics }
}

/// The faces formulas are set in, and the lines of text laid out in them, kept for the next formula.
final class MathFaces: @unchecked Sendable {
    static let shared = MathFaces()

    struct Line {
        let line: CTLine
        let width: Double
        let ascent: Double
        let descent: Double
    }

    private struct FontKey: Hashable {
        let font: MathFont
        let size: Double
    }

    private struct LineKey: Hashable {
        let text: String
        let font: MathFont
        let size: Double
    }

    /// Lines kept in all; past that they are dropped and laid out again as they are needed.
    private static let limit = 20_000

    /// The math face, and the face bold and italic text is set in.
    let mathFamily: String
    let textFamily: String
    /// Whether the math face has the Mathematical Alphanumeric Symbols, as STIX Two Math has.
    let hasMathAlphanumerics: Bool
    private let lock = NSLock()
    private var fonts: [FontKey: CTFont] = [:]
    private var lines: [LineKey: Line] = [:]

    init(math: String = "STIX Two Math", text: String = "STIX Two Text", fallback: String = "Times New Roman") {
        func installed(_ family: String) -> Bool {
            let font = CTFontCreateWithName(family as CFString, 12, nil)
            return CTFontCopyFamilyName(font) as String == family
        }
        mathFamily = installed(math) ? math : fallback
        textFamily = installed(text) ? text : fallback
        // Italic x and italic π: a face may have the Latin letters and not the Greek, and a formula is then set in
        // plain letters of an italic face, all alike, rather than with a missing π (as in the Rust port).
        let probe = CTFontCreateWithName(mathFamily as CFString, 12, nil)
        hasMathAlphanumerics = ["𝑥", "𝜋"].allSatisfy { letter in
            var units = Array(letter.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            return CTFontGetGlyphsForCharacters(probe, &units, &glyphs, units.count) && glyphs[0] != 0
        }
    }

    /// `text` laid out in `font` at `size` points, with its advance and the face's ascent and descent.
    func line(_ text: String, _ font: MathFont, _ size: Double) -> Line {
        let key = LineKey(text: text, font: font, size: size)
        lock.lock()
        defer { lock.unlock() }
        if let found = lines[key] { return found }
        let face = self.font(font, size)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: face,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let ctLine = CTLineCreateWithAttributedString(attributed)
        let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
        let line = Line(line: ctLine, width: width, ascent: CTFontGetAscent(face), descent: CTFontGetDescent(face))
        if lines.count >= Self.limit { lines.removeAll(keepingCapacity: true) }
        lines[key] = line
        return line
    }

    /// The face for `font` at `size`; the caller holds the lock.
    private func font(_ font: MathFont, _ size: Double) -> CTFont {
        let key = FontKey(font: font, size: size)
        if let found = fonts[key] { return found }
        let traits: CTFontSymbolicTraits
        switch font {
        case .math: traits = []
        case .italic: traits = .traitItalic
        case .bold: traits = .traitBold
        case .boldItalic: traits = [.traitBold, .traitItalic]
        }
        let base = CTFontCreateWithName((traits.isEmpty ? mathFamily : textFamily) as CFString, size, nil)
        let face = traits.isEmpty ? base : CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits) ?? base
        fonts[key] = face
        return face
    }
}
