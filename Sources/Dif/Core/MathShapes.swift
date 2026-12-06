import Foundation

/// What TeX assembles from pieces of a font, drawn as paths of any size: delimiters, the radical sign, accents,
/// braces and arrows as wide as what they stand over, and displayed integrals. Each is drawn in a frame of its
/// own, from its top left; the layout moves it into place. The Rust port is `windows/crates/core/src/math/shapes.rs`.
enum MathShapes {
    /// Where the control points of a parenthesis stand along its height.
    static let parenCurve = 0.3

    /// A path being drawn.
    final class Pen {
        private(set) var cmds: [MathPathCmd] = []

        @discardableResult func m(_ x: Double, _ y: Double) -> Pen {
            cmds.append(.move(x, y))
            return self
        }

        @discardableResult func l(_ x: Double, _ y: Double) -> Pen {
            cmds.append(.line(x, y))
            return self
        }

        @discardableResult func c(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double, _ y: Double) -> Pen {
            cmds.append(.cubic(x1, y1, x2, y2, x, y))
            return self
        }

        @discardableResult func z() -> Pen {
            cmds.append(.close)
            return self
        }

        @discardableResult func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Pen {
            m(x, y).l(x + w, y).l(x + w, y + h).l(x, y + h).z()
        }

        /// A circle, as four curves.
        @discardableResult func circle(_ cx: Double, _ cy: Double, _ r: Double) -> Pen {
            ellipse(cx, cy, r, r)
        }

        @discardableResult func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Pen {
            let (kx, ky) = (0.5523 * rx, 0.5523 * ry)
            return m(cx + rx, cy)
                .c(cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry)
                .c(cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy)
                .c(cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry)
                .c(cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy)
                .z()
        }

        /// A polygon through `points`.
        @discardableResult func polygon(_ points: [(Double, Double)]) -> Pen {
            for (i, p) in points.enumerated() {
                if i == 0 { m(p.0, p.1) } else { l(p.0, p.1) }
            }
            return z()
        }
    }

    /// `cmds` mirrored left to right within `width`.
    static func mirrored(_ cmds: [MathPathCmd], _ width: Double) -> [MathPathCmd] {
        cmds.map { cmd in
            switch cmd {
            case .move(let x, let y): return .move(width - x, y)
            case .line(let x, let y): return .line(width - x, y)
            case .quad(let x1, let y1, let x, let y): return .quad(width - x1, y1, width - x, y)
            case .cubic(let x1, let y1, let x2, let y2, let x, let y): return .cubic(width - x1, y1, width - x2, y2, width - x, y)
            case .close: return .close
            }
        }
    }

    /// `cmds` with x and y swapped: a shape drawn upright, laid on its side.
    static func transposed(_ cmds: [MathPathCmd]) -> [MathPathCmd] {
        cmds.map { cmd in
            switch cmd {
            case .move(let x, let y): return .move(y, x)
            case .line(let x, let y): return .line(y, x)
            case .quad(let x1, let y1, let x, let y): return .quad(y1, x1, y, x)
            case .cubic(let x1, let y1, let x2, let y2, let x, let y): return .cubic(y1, x1, y2, x2, y, x)
            case .close: return .close
            }
        }
    }

    /// A delimiter `height` points tall, filled: its width with the space around it, and its outline from the top
    /// left of that. Nil for what is not drawn this way. The proportions follow STIX Two Math's size variants,
    /// which grow wider and heavier as they grow taller.
    static func delimiter(_ delim: String, height: Double, em: Double) -> (width: Double, cmds: [MathPathCmd])? {
        // How much taller than the face's own delimiter, in ems.
        let taller = max(height / em - 0.93, 0)
        let grow = { (base: Double, rate: Double, most: Double) in em * min(base + rate * taller, most) }
        let pen = Pen()
        let width: Double
        var cmds: [MathPathCmd]
        let flip: Bool
        switch delim {
        case "(", ")":
            let ink = grow(0.28, 0.075, 0.62)
            let thick = grow(0.082, 0.0135, 0.13)
            let left = grow(0.045, 0.019, 0.1)
            // The ends are cut level, `end` wide, the inner line ending right of the outer one.
            let end = 0.06 * em
            let (near, far) = (left, left + ink)
            let outer = (4 * near - (far - end)) / 3
            let inner = (4 * (near + thick) - far) / 3
            let (a, b) = (parenCurve * height, (1 - parenCurve) * height)
            pen.m(far - end, 0).c(outer, a, outer, b, far - end, height).l(far, height).c(inner, b, inner, a, far, 0).z()
            (width, cmds, flip) = (far + 0.03 * em, pen.cmds, delim == ")")
        case "[", "]", "⌊", "⌋", "⌈", "⌉":
            let stem = grow(0.079, 0.0115, 0.115)
            let bar = grow(0.056, 0.004, 0.07)
            let arm = grow(0.21, 0.037, 0.34)
            let x = grow(0.09, 0.017, 0.15)
            let top = delim != "⌊" && delim != "⌋"
            let bottom = delim != "⌈" && delim != "⌉"
            var points = [(x, 0.0)]
            if top {
                points += [(x + arm, 0), (x + arm, bar), (x + stem, bar)]
            } else {
                points.append((x + stem, 0))
            }
            if bottom {
                points += [(x + stem, height - bar), (x + arm, height - bar), (x + arm, height)]
            } else {
                points.append((x + stem, height))
            }
            points.append((x, height))
            pen.polygon(points)
            (width, cmds, flip) = (x + arm + 0.05 * em, pen.cmds, delim == "]" || delim == "⌋" || delim == "⌉")
        case "{", "}":
            let ink = grow(0.257, 0.049, 0.45)
            let thick = grow(0.074, 0.014, 0.12)
            let left = grow(0.025, 0.012, 0.07)
            let shape = brace(height: height, ink: ink, thick: thick, tip: 0.035 * em).map { $0.shifted(left, 0) }
            (width, cmds, flip) = (left + ink + 0.045 * em, shape, delim == "}")
        case "|", "‖":
            let bar = 0.057 * em
            let side = 0.1 * em
            pen.rect(side, 0, bar, height)
            var w = 2 * side + bar
            if delim == "‖" {
                let gap = 0.12 * em
                pen.rect(side + bar + gap, 0, bar, height)
                w += bar + gap
            }
            (width, cmds, flip) = (w, pen.cmds, false)
        case "⟨", "⟩":
            let ink = grow(0.259, 0.107, 0.62)
            let thick = 0.062 * em
            let x = grow(0.04, 0.012, 0.08)
            pen.polygon([
                (x + ink - thick, 0), (x + ink, 0), (x + thick, height / 2),
                (x + ink, height), (x + ink - thick, height), (x, height / 2),
            ])
            (width, cmds, flip) = (x + ink + 0.04 * em, pen.cmds, delim == "⟩")
        case "/", "\\":
            let run = 0.36 * height
            let thick = 0.075 * em
            let x = 0.06 * em
            pen.polygon([(x, height), (x + thick, height), (x + run + thick, 0), (x + run, 0)])
            (width, cmds, flip) = (2 * x + run + thick, pen.cmds, delim == "\\")
        case "↑", "↓", "↕", "⇑", "⇓", "⇕":
            let double = delim == "⇑" || delim == "⇓" || delim == "⇕"
            let head = 0.22 * em
            let half = double ? 0.27 * em : 0.2 * em
            let shaft = 0.05 * em
            let side = 0.06 * em
            let cx = side + half
            let up = delim != "↓" && delim != "⇓"
            let down = delim != "↑" && delim != "⇑"
            let (from, to) = (up ? head * 0.6 : 0, down ? height - head * 0.6 : height)
            if double {
                let apart = 0.1 * em
                pen.rect(cx - apart - shaft / 2, from, shaft, to - from).rect(cx + apart - shaft / 2, from, shaft, to - from)
            } else {
                pen.rect(cx - shaft / 2, from, shaft, to - from)
            }
            if up {
                pen.polygon([(cx, 0), (cx + half, head), (cx, head * 0.72), (cx - half, head)])
            }
            if down {
                pen.polygon([(cx, height), (cx + half, height - head), (cx, height - head * 0.72), (cx - half, height - head)])
            }
            (width, cmds, flip) = (2 * (side + half), pen.cmds, false)
        default:
            return nil
        }
        if flip { cmds = mirrored(cmds, width) }
        return (width, cmds)
    }

    /// A left brace `height` tall and `ink` wide, its point at the left, its stems `thick` wide and its tips `tip`
    /// thick.
    static func brace(height: Double, ink: Double, thick: Double, tip: Double) -> [MathPathCmd] {
        let middle = height / 2
        let (left, right) = (ink / 2 - thick / 2, ink / 2 + thick / 2)
        // How far the hooks at the tips and the curves into the point reach along the height.
        let reach = min(ink * 0.55, height / 4)
        let hook = max(reach - tip, 0)
        let pen = Pen()
        pen.m(ink, 0)
            .c(left + (ink - left) * 0.45, 0, left, reach * 0.45, left, reach)
            .l(left, middle - reach)
            .c(left, middle - reach * 0.45, left * 0.5, middle, 0, middle)
            .c(left * 0.5, middle, left, middle + reach * 0.45, left, middle + reach)
            .l(left, height - reach)
            .c(left, height - reach * 0.45, left + (ink - left) * 0.45, height, ink, height)
            .l(ink, height - tip)
            .c(right + (ink - right) * 0.5, height - tip, right, height - tip - hook * 0.5, right, height - reach)
            .l(right, middle + reach)
            .c(right, middle + reach * 0.35, thick * 0.6, middle, 0, middle)
            .c(thick * 0.6, middle, right, middle - reach * 0.35, right, middle - reach)
            .l(right, reach)
            .c(right, tip + hook * 0.5, right + (ink - right) * 0.5, tip, ink, tip)
            .z()
        return pen.cmds
    }

    /// The radical sign, `height` tall from its foot to the top of the bar it joins: its width (where the bar
    /// starts) and its outline from its top left. The hook at its foot keeps its size; the long stroke reaches up
    /// to the bar.
    static func surd(height: Double, em: Double) -> (width: Double, cmds: [MathPathCmd]) {
        let k = height / em
        let width = em * min(0.8 + 0.25 * max(k - 1.08, 0), 1.06)
        let hair = 0.055 * em
        let rule = 0.068 * em
        // The hook, in ems up from the foot.
        let at = { (x: Double, up: Double) in (x * em, height - up * em) }
        let a = at(0, 0.395)
        let b = at(0.02, 0.445)
        let c = at(0.17, 0.54)
        let d = at(0.42, 0)
        let e = at(0.33, 0)
        let f = at(0.11, 0.47)
        // Where the long stroke's upper edge meets the heavy stroke's right edge.
        let topLeft = (width - hair, 0.0)
        let footLeft = (d.0 - hair, d.1)
        let j = intersection(c, d, footLeft, topLeft) ?? d
        let pen = Pen()
        pen.polygon([a, b, c, j, topLeft, (width, 0), (width, rule), d, e, f])
        return (width, pen.cmds)
    }

    /// Where the line through `p1` and `p2` crosses the line through `p3` and `p4`.
    static func intersection(_ p1: (Double, Double), _ p2: (Double, Double), _ p3: (Double, Double), _ p4: (Double, Double)) -> (Double, Double)? {
        let d = (p1.0 - p2.0) * (p3.1 - p4.1) - (p1.1 - p2.1) * (p3.0 - p4.0)
        if abs(d) < 1e-6 { return nil }
        let t = ((p1.0 - p3.0) * (p3.1 - p4.1) - (p1.1 - p3.1) * (p3.0 - p4.0)) / d
        return (p1.0 + t * (p2.0 - p1.0), p1.1 + t * (p2.1 - p1.1))
    }

    /// An accent's shape over an x-height letter: how wide and tall it is, its outline with its bottom left at 0, 0
    /// (so it reaches up to `-height`), and the width of the line it is stroked with, or nil where it is filled.
    struct AccentShape {
        var width: Double
        var height: Double
        var cmds: [MathPathCmd]
        var stroke: Double?
    }

    /// The shape of a small accent, or of a wide one stretched to `wide` (the width of what it stands over).
    static func accent(_ name: String, wide: Double, em: Double) -> AccentShape {
        let pen = Pen()
        var stroke: Double?
        let width: Double, height: Double
        switch name {
        case "hat", "widehat", "check":
            let w: Double, h: Double
            if name == "widehat" {
                w = max(wide, 0.3 * em)
                h = min(max(0.1 * em + 0.04 * w, 0.14 * em), 0.28 * em)
            } else {
                (w, h) = (0.3 * em, 0.13 * em)
            }
            let t = 0.055 * em
            if name == "check" {
                pen.polygon([(0, -h), (t, -h), (w / 2, -t * 1.5), (w - t, -h), (w, -h), (w / 2, 0)])
            } else {
                pen.polygon([(0, 0), (w / 2, -h), (w, 0), (w - t, 0), (w / 2, -h + t * 1.5), (t, 0)])
            }
            (width, height) = (w, h)
        case "tilde", "widetilde":
            let w: Double, h: Double
            if name == "widetilde" {
                w = max(wide, 0.33 * em)
                h = min(max(0.1 * em + 0.035 * w, 0.13 * em), 0.24 * em)
            } else {
                (w, h) = (0.33 * em, 0.13 * em)
            }
            let t = 0.045 * em
            // Its line rises to the top a third of the way along and falls to the bottom two thirds along.
            let (top, d) = (-h + t / 2, h - t)
            pen.m(t / 2, top + 0.6 * d).c(w * 0.3, top - 1.4 * d, w * 0.7, top + 2.4 * d, w - t / 2, top + 0.4 * d)
            stroke = t
            (width, height) = (w, h)
        case "acute", "grave":
            let (w, h) = (0.2 * em, 0.17 * em)
            let points = [(0, -0.01 * em), (0.04 * em, 0), (w, -h + 0.03 * em), (w - 0.075 * em, -h)]
            pen.polygon(name == "acute" ? points : points.map { (w - $0.0, $0.1) })
            (width, height) = (w, h)
        case "dot", "ddot":
            let r = 0.058 * em
            if name == "dot" {
                pen.circle(r, -r, r)
                (width, height) = (2 * r, 2 * r)
            } else {
                let apart = 0.22 * em
                pen.circle(r, -r, r).circle(r + apart, -r, r)
                (width, height) = (2 * r + apart, 2 * r)
            }
        case "breve":
            let (w, h) = (0.28 * em, 0.11 * em)
            let t = 0.045 * em
            pen.m(t / 2, -h)
                .c(t / 2, -h * 0.1, w * 0.25, t / 2 - h * 0.05, w / 2, -t / 2)
                .c(w * 0.75, t / 2 - h * 0.05, w - t / 2, -h * 0.1, w - t / 2, -h)
            stroke = t
            (width, height) = (w, h)
        case "bar":
            let (w, h) = (0.32 * em, 0.05 * em)
            pen.rect(0, -h, w, h)
            (width, height) = (w, h)
        case "vec":
            let (w, h) = (0.38 * em, 0.17 * em)
            arrow(into: pen, width: w, height: h, shaft: 0.045 * em, head: 0.13 * em, right: true)
            (width, height) = (w, h)
        default:
            let r = 0.08 * em
            let t = 0.038 * em
            pen.circle(r + t / 2, -r - t / 2, r)
            stroke = t
            (width, height) = (2 * r + t, 2 * r + t)
        }
        return AccentShape(width: width, height: height, cmds: pen.cmds, stroke: stroke)
    }

    /// A horizontal arrow `width` wide and `height` tall in a frame whose bottom is at 0: a shaft `shaft` thick and
    /// a head `head` long, pointing right or left.
    static func arrow(into pen: Pen, width: Double, height: Double, shaft: Double, head: Double, right: Bool) {
        let mid = -height / 2
        var points = [
            (0, mid - shaft / 2),
            (width - head * 0.55, mid - shaft / 2),
            (width - head, -height),
            (width, mid),
            (width - head, 0),
            (width - head * 0.55, mid + shaft / 2),
            (0, mid + shaft / 2),
        ]
        if !right { points = points.map { (width - $0.0, $0.1) } }
        pen.polygon(points)
    }

    /// An arrow over (or under) something `width` wide: its height and its outline, bottom at 0.
    static func wideArrow(width: Double, em: Double, right: Bool) -> (height: Double, cmds: [MathPathCmd]) {
        let height = 0.24 * em
        let pen = Pen()
        arrow(into: pen, width: max(width, 0.5 * em), height: height, shaft: 0.05 * em, head: 0.2 * em, right: right)
        return (height, pen.cmds)
    }

    /// A brace laid on its side over (pointing up) or under (pointing down) something `width` wide: its height,
    /// and its outline from its top left.
    static func wideBrace(width: Double, em: Double, over: Bool) -> (height: Double, cmds: [MathPathCmd]) {
        let height = min(0.2 * em + 0.02 * width, 0.4 * em)
        let thick = 0.07 * em
        let upright = brace(height: width, ink: height, thick: thick, tip: 0.03 * em)
        return (height, transposed(over ? upright : mirrored(upright, height)))
    }

    // MARK: - Integrals

    /// A displayed integral: its width, how far right of its foot its top leans (its superscript goes that much
    /// further right than its subscript), the outline of its signs from their top left, and the ring of a contour
    /// integral with the width it is stroked at.
    struct Integral {
        var width: Double
        var lean: Double
        var signs: [MathPathCmd]
        var ring: (cmds: [MathPathCmd], stroke: Double)?
    }

    /// A cubic piece of a stroke, with the half width of the stroke at its start and end.
    struct StrokePiece {
        var points: [(Double, Double)]
        var from: Double
        var to: Double
    }

    /// The middle line of an integral sign, in ems across and fractions of its height down: from the ball at its
    /// top right, over its top, down its stem and round to the ball at its foot.
    static let integralStroke = [
        StrokePiece(points: [(0.86, 0.0743), (0.86, 0.0338), (0.79, 0.0135), (0.70, 0.0135)], from: 0.08, to: 0.022),
        StrokePiece(points: [(0.70, 0.0135), (0.61, 0.0135), (0.55, 0.0991), (0.53, 0.2027)], from: 0.022, to: 0.054),
        StrokePiece(points: [(0.53, 0.2027), (0.513, 0.3018), (0.437, 0.6982), (0.42, 0.7973)], from: 0.054, to: 0.054),
        StrokePiece(points: [(0.42, 0.7973), (0.40, 0.9009), (0.34, 0.9865), (0.25, 0.9865)], from: 0.054, to: 0.022),
        StrokePiece(points: [(0.25, 0.9865), (0.16, 0.9865), (0.09, 0.9662), (0.09, 0.9257)], from: 0.022, to: 0.08),
    ]

    /// How wide one sign is, with the space after it, how far the next of a double or triple integral stands,
    /// and how far its top leans right of its foot, in ems.
    static let integralWidth = 1.0
    static let integralApart = 0.4
    static let integralLean = 0.42

    /// `count` integral signs `height` tall side by side (∫, ∬, ∭), with a ring across them where `contour` (∮, ∯,
    /// ∰). The strokes thin out from the balls at their ends and swell along the stem, as a face draws them.
    static func integral(count: Int, contour: Bool, height: Double, em: Double) -> Integral {
        func cubic(_ p: [(Double, Double)], _ u: Double) -> (point: (Double, Double), slope: (Double, Double)) {
            let v = 1 - u
            let (a, b, c, d) = (v * v * v, 3 * v * v * u, 3 * v * u * u, u * u * u)
            let point = (a * p[0].0 + b * p[1].0 + c * p[2].0 + d * p[3].0, a * p[0].1 + b * p[1].1 + c * p[2].1 + d * p[3].1)
            let (da, db, dc) = (3 * v * v, 6 * v * u, 3 * u * u)
            let slope = (
                da * (p[1].0 - p[0].0) + db * (p[2].0 - p[1].0) + dc * (p[3].0 - p[2].0),
                da * (p[1].1 - p[0].1) + db * (p[2].1 - p[1].1) + dc * (p[3].1 - p[2].1)
            )
            return (point, slope)
        }
        // The middle line in points: where it is, which way it runs, and the stroke's half width at each step.
        var line: [(at: (Double, Double), along: (Double, Double), half: Double)] = []
        for (i, piece) in integralStroke.enumerated() {
            let points = piece.points.map { ($0.0 * em, $0.1 * height) }
            let steps = i == 2 ? 4 : 12
            for step in 0...steps {
                if i > 0 && step == 0 { continue }
                let u = Double(step) / Double(steps)
                let (at, slope) = cubic(points, u)
                let length = max((slope.0 * slope.0 + slope.1 * slope.1).squareRoot(), 1e-6)
                // The balls fall away fast; the rest changes evenly.
                let t: Double
                switch i {
                case 0: t = 1 - pow(1 - u, 2.5)
                case 4: t = pow(u, 2.5)
                default: t = u * u * (3 - 2 * u)
                }
                let swell = i == 2 ? 0.004 * sin(Double.pi * u) : 0
                let half = (piece.from + (piece.to - piece.from) * t + swell) * em
                line.append((at, (slope.0 / length, slope.1 / length), half))
            }
        }
        func side(_ step: (at: (Double, Double), along: (Double, Double), half: Double), _ sign: Double) -> (Double, Double) {
            (step.at.0 - step.along.1 * step.half * sign, step.at.1 + step.along.0 * step.half * sign)
        }
        // A round end: half a circle about the end of the line, ahead of it (`out` 1) or behind it (-1).
        func cap(_ step: (at: (Double, Double), along: (Double, Double), half: Double), _ out: Double) -> [(Double, Double)] {
            (1..<8).map { k in
                let angle = Double.pi * Double(k) / 8
                let (c, s) = (cos(angle), sin(angle))
                let (dx, dy) = step.along
                return (step.at.0 + step.half * (-dy * c + dx * s * out), step.at.1 + step.half * (dx * c + dy * s * out))
            }
        }
        var outline = line.map { side($0, 1) }
        if let first = line.first, let last = line.last {
            outline += cap(last, 1)
            outline += line.reversed().map { side($0, -1) }
            outline += cap(first, -1).reversed()
        }
        let pen = Pen()
        let apart = integralApart * em
        for k in 0..<count {
            pen.polygon(outline.map { ($0.0 + Double(k) * apart, $0.1) })
        }
        var ring: (cmds: [MathPathCmd], stroke: Double)?
        if contour {
            let spread = Double(count - 1) * apart / 2
            let ellipse = Pen().ellipse(0.475 * em + spread, height / 2, 0.2 * em + spread, 0.2 * em)
            ring = (ellipse.cmds, 0.045 * em)
        }
        return Integral(width: integralWidth * em + Double(count - 1) * apart, lean: integralLean * em, signs: pen.cmds, ring: ring)
    }
}
