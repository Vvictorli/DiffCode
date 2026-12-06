import AppKit

/// A formula or a diagram on the Markdown page (#42): TeX or Mermaid set to be drawn in the box that stands for it,
/// or, where it cannot be, its source with why. As `windows/crates/ui/src/markdown/figure.rs` has it.
@MainActor
final class MarkdownFigure {
    enum Kind {
        /// A formula with its top left at `origin` in the box, its tag at the box's right end.
        case math(MathRender, origin: CGPoint)
        /// A diagram with its top left at `x` (it stands in the middle of the column), every length times `scale`.
        case diagram(MarkdownDiagram, x: CGFloat, scale: CGFloat)
        /// What could not be set: why, and the source as written (`$…$` in a line, the lines of a block).
        case error(message: String, source: String, block: Bool)
    }

    let kind: Kind
    let size: NSSize
    /// How far below the baseline it reaches: a formula in a line sits on the line's baseline as its text does.
    let descent: CGFloat

    private init(_ kind: Kind, size: NSSize, descent: CGFloat = 0) {
        self.kind = kind
        self.size = size
        self.descent = descent
    }

    /// How much larger a formula is set than the text around it: math faces look small beside interface text.
    static let mathScale: CGFloat = 1.12
    /// The smallest a formula on its own is set to fit the column, as a part of its size.
    private static let minFit: CGFloat = 0.55
    private static let errorPadding: CGFloat = 10
    private static let errorFontSize: CGFloat = 12

    private struct Key: Hashable {
        var source: String
        var kind: Int
        var fontSize: CGFloat
        var width: CGFloat
        var monoSize: CGFloat
    }

    /// Figures set before, for the restyling of lines that did not change.
    private static var cache: [Key: MarkdownFigure] = [:]

    private static func cached(_ key: Key, _ make: () -> MarkdownFigure) -> MarkdownFigure {
        if let found = cache[key] { return found }
        if cache.count > 400 { cache.removeAll() }
        let made = make()
        cache[key] = made
        return made
    }

    // MARK: Formulas

    /// `tex` set in a line (`block` false), its size from `font`, the text around it; or on its own in a box as wide
    /// as `width`, set smaller when it is wider than that.
    static func formula(_ tex: String, display: Bool, block: Bool, font: NSFont, mono: NSFont, width: CGFloat) -> MarkdownFigure {
        let key = Key(source: tex, kind: (display ? 1 : 0) + (block ? 2 : 0), fontSize: font.pointSize, width: block ? width : 0,
                      monoSize: mono.pointSize)
        return cached(key) { makeFormula(tex, display: display, block: block, font: font, mono: mono, width: width) }
    }

    private static func makeFormula(_ tex: String, display: Bool, block: Bool, font: NSFont, mono: NSFont, width: CGFloat) -> MarkdownFigure {
        let size = font.pointSize * mathScale
        var render: MathRender
        do {
            render = try MathRender.layout(tex, display: display, fontSize: size)
        } catch {
            return self.error((error as? MathError)?.message ?? "\(error)", source: tex, block: block, font: font, mono: mono, width: width)
        }
        if !block {
            return MarkdownFigure(.math(render, origin: .zero), size: render.size, descent: render.size.height - render.baseline)
        }
        // On its own: in the middle of the column with its tag at the right end (room for one each side keeps it in
        // the middle), set smaller when it is wider than the column.
        func room(_ render: MathRender) -> CGFloat { render.size.width + (render.tag.map { 2 * ($0.size.width + size) } ?? 0) }
        if room(render) > width, room(render) > 0, let again = try? MathRender.layout(tex, display: display, fontSize: size * max(minFit, width / room(render))) {
            render = again
        }
        let ascent = max(render.baseline, render.tag?.baseline ?? 0)
        let descent = max(render.size.height - render.baseline, render.tag.map { $0.size.height - $0.baseline } ?? 0)
        let w = max(width, render.size.width)
        let origin = CGPoint(x: max(0, (w - render.size.width) / 2).rounded(), y: ascent - render.baseline)
        return MarkdownFigure(.math(render, origin: origin), size: NSSize(width: w, height: ceil(ascent + descent)))
    }

    // MARK: Diagrams

    /// A Mermaid diagram as wide as `width`, scaled down to it when it is wider; `font` is the page's running text.
    static func diagram(_ source: String, font: NSFont, mono: NSFont, width: CGFloat) -> MarkdownFigure {
        let key = Key(source: source, kind: 4, fontSize: font.pointSize, width: width, monoSize: mono.pointSize)
        return cached(key) {
            switch MarkdownDiagram.layout(source, fontSize: MarkdownDiagram.fontSize(body: font.pointSize)) {
            case .success(let diagram):
                let scale = diagram.size.width > width && diagram.size.width > 0 ? width / diagram.size.width : 1
                let x = max(0, (width - diagram.size.width * scale) / 2).rounded()
                let size = NSSize(width: max(width, diagram.size.width * scale), height: ceil(diagram.size.height * scale))
                return MarkdownFigure(.diagram(diagram, x: x, scale: scale), size: size)
            case .failure(let failure):
                return self.error(failure.message, source: source, block: true, font: font, mono: mono, width: width)
            }
        }
    }

    // MARK: What could not be set

    /// In a line, the TeX between its dollars, red on a chip; on its own, a box with why over the source.
    private static func error(_ message: String, source: String, block: Bool, font: NSFont, mono: NSFont, width: CGFloat) -> MarkdownFigure {
        if !block {
            let face = MarkdownFonts.resized(mono, to: (font.pointSize * 0.88).rounded())
            let shown = "$\(source)$"
            let textWidth = (shown as NSString).size(withAttributes: [.font: face]).width
            let height = ceil(face.ascender - face.descender + 4)
            return MarkdownFigure(.error(message: message, source: shown, block: false), size: NSSize(width: ceil(textWidth) + 8, height: height),
                                  descent: -face.descender + 2)
        }
        let lines = CGFloat(max(1, source.components(separatedBy: "\n").count))
        let height = errorPadding * 2 + errorFontSize * 1.5 + 4 + lines * (mono.pointSize * 1.5).rounded()
        return MarkdownFigure(.error(message: message, source: source, block: true), size: NSSize(width: width, height: ceil(height)))
    }

    // MARK: Drawing

    private static func red(_ theme: MarkdownTheme) -> NSColor {
        theme.isDark ? NSColor(srgbRed: 1, green: 0x6B / 255.0, blue: 0x6B / 255.0, alpha: 1)
            : NSColor(srgbRed: 0xD1 / 255.0, green: 0x2F / 255.0, blue: 0x2F / 255.0, alpha: 1)
    }

    /// Draws the figure in `rect` (the box laid out for it), in the current context, which is flipped.
    func draw(in rect: NSRect, theme: MarkdownTheme, mono: NSFont) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        switch kind {
        case .math(let render, let origin):
            render.draw(at: CGPoint(x: rect.minX + origin.x, y: rect.minY + origin.y), color: theme.text, in: context)
            if let tag = render.tag {
                let baseline = rect.minY + origin.y + render.baseline
                tag.draw(at: CGPoint(x: rect.maxX - tag.size.width, y: baseline - tag.baseline), color: theme.text, in: context)
            }
        case .diagram(let diagram, let x, let scale):
            diagram.draw(at: CGPoint(x: rect.minX + x, y: rect.minY), scale: scale, theme: theme, in: context)
        case .error(let message, let source, false):
            _ = message
            theme.chipBackground.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let face = MarkdownFonts.resized(mono, to: max(8, ((rect.height - 4) / 1.25).rounded()))
            let height = face.ascender - face.descender
            (source as NSString).draw(at: NSPoint(x: rect.minX + 4, y: rect.minY + ((rect.height - height) / 2).rounded()),
                                      withAttributes: [.font: face, .foregroundColor: Self.red(theme)])
        case .error(let message, let source, true):
            theme.codeBackground.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: rect).addClip()
            let left = rect.minX + Self.errorPadding
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let room = NSRect(x: left, y: rect.minY + Self.errorPadding, width: max(0, rect.width - 2 * Self.errorPadding), height: Self.errorFontSize * 1.5)
            (message as NSString).draw(in: room, withAttributes: [.font: NSFont.systemFont(ofSize: Self.errorFontSize),
                                                                  .foregroundColor: Self.red(theme), .paragraphStyle: style])
            let step = (mono.pointSize * 1.5).rounded()
            var y = room.maxY + 4
            let height = mono.ascender - mono.descender
            for line in source.components(separatedBy: "\n") {
                if !line.isEmpty {
                    (line as NSString).draw(at: NSPoint(x: left, y: y + ((step - height) / 2).rounded()),
                                            withAttributes: [.font: mono, .foregroundColor: theme.secondary])
                }
                y += step
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// A Mermaid diagram laid out for the page (#42) by the engine (`Sources/Dif/Core/Mermaid*.swift`), drawn in the
/// page's colours by `MermaidRender`. As `windows/crates/ui/src/markdown/figure.rs` and `diagram.rs` have it.
@MainActor
final class MarkdownDiagram {
    struct Failure: Error {
        var message: String
    }

    let diagram: MermaidDiagram
    var size: NSSize { NSSize(width: diagram.width, height: diagram.height) }

    private init(_ diagram: MermaidDiagram) {
        self.diagram = diagram
    }

    /// Whether diagrams are drawn at all (the engine is there).
    static let isAvailable = true

    /// The size diagram text is drawn at on a page whose running text is `body`.
    static func fontSize(body: CGFloat) -> CGFloat { MermaidRender.fontSize(body: body) }

    static func layout(_ source: String, fontSize: CGFloat) -> Result<MarkdownDiagram, Failure> {
        do {
            return .success(MarkdownDiagram(try Mermaid.layout(source, fontSize: fontSize, measure: MermaidRender.measure)))
        } catch let error as MermaidError {
            return .failure(Failure(message: message(error)))
        } catch {
            return .failure(Failure(message: "\(error)"))
        }
    }

    /// Why a diagram is not drawn, in the interface's language as far as the engine's words allow.
    static func message(_ error: MermaidError) -> String {
        switch error {
        case .unsupported(let kind) where kind.isEmpty:
            return L("Not a kind of Mermaid diagram DiffCode draws", "不是 DiffCode 能画的 Mermaid 图")
        case .unsupported(let kind):
            return L("DiffCode doesn't draw this kind of Mermaid diagram yet:", "DiffCode 暂不支持这种 Mermaid 图：") + " " + kind
        case .parse(let message, let line):
            return "\(message) (\(L("line \(line)", "第 \(line) 行")))"
        }
    }

    func draw(at topLeft: CGPoint, scale: CGFloat, theme: MarkdownTheme, in context: CGContext) {
        MermaidRender.draw(diagram, at: topLeft, scale: scale, theme: MermaidRender.theme(theme), in: context)
    }

    /// A diagram as SVG for a web page, in light colours and in dark ones (the page's style shows one), as
    /// `diagram_svg` in `windows/crates/ui/src/markdown/export.rs` writes it; nil for one the engine does not draw.
    static func svg(_ source: String) -> String? {
        guard let diagram = try? Mermaid.layout(source, fontSize: fontSize(body: 16), measure: MermaidRender.measure) else { return nil }
        func classed(_ theme: MermaidTheme, _ name: String) -> String {
            let svg = MermaidSVG.string(diagram, theme: theme)
            guard let open = svg.range(of: "<svg ") else { return svg }
            return svg.replacingCharacters(in: open, with: "<svg class=\"\(name)\" ")
        }
        return classed(.light, "diagram-light") + classed(.dark, "diagram-dark")
    }
}
