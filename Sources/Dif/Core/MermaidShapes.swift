import CoreGraphics
import Foundation

// What the diagrams build their display lists from: shapes, smooth curves through points, the markers at the ends of
// edges, outlines to cut edges at, and bounds. The Rust port is `mermaid/shapes.rs`.

extension MermaidShape {
    static func rect(_ r: MermaidRect, _ radius: CGFloat, _ fill: MermaidPaint, _ stroke: MermaidPaint, _ width: CGFloat) -> MermaidShape {
        MermaidShape(geometry: .rect(r, radius: radius), fill: fill, stroke: stroke, strokeWidth: width)
    }

    static func polygon(_ points: [CGPoint], _ fill: MermaidPaint, _ stroke: MermaidPaint, _ width: CGFloat) -> MermaidShape {
        MermaidShape(geometry: .polygon(points), fill: fill, stroke: stroke, strokeWidth: width)
    }

    static func path(_ ops: [MermaidPathOp], _ fill: MermaidPaint, _ stroke: MermaidPaint, _ width: CGFloat) -> MermaidShape {
        MermaidShape(geometry: .path(ops), fill: fill, stroke: stroke, strokeWidth: width)
    }

    static func line(_ a: CGPoint, _ b: CGPoint, _ stroke: MermaidPaint, _ width: CGFloat) -> MermaidShape {
        path([.move(a), .line(b)], .none, stroke, width)
    }

    static func ellipse(_ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat, _ fill: MermaidPaint, _ stroke: MermaidPaint,
                        _ width: CGFloat) -> MermaidShape {
        MermaidShape(geometry: .ellipse(center: center, rx: rx, ry: ry), fill: fill, stroke: stroke, strokeWidth: width)
    }

    /// The same shape with a dash pattern.
    func dashed(_ dash: [CGFloat]) -> MermaidShape {
        var shape = self
        shape.dash = dash
        return shape
    }
}

extension Mermaid {
    /// What stands at the end of an edge.
    enum Marker: Equatable {
        case none
        /// A filled arrowhead.
        case arrow
        /// An arrowhead of two lines (asynchronous messages).
        case openArrow
        /// A filled dot.
        case circle
        case cross
        /// A hollow triangle (inheritance, realization).
        case triangle
        /// A filled diamond (composition) and a hollow one (aggregation).
        case diamond
        case hollowDiamond
        /// A hollow circle (a provided interface).
        case lollipop
        /// Crow's feet: exactly one, zero or one, one or more, zero or more.
        case one
        case zeroOrOne
        case oneOrMore
        case zeroOrMore

        /// How far back from the end the line stops, so that it meets the marker and not its tip.
        func inset(_ size: CGFloat) -> CGFloat {
            switch self {
            case .none, .openArrow, .cross, .one, .zeroOrOne, .oneOrMore, .zeroOrMore: return 0
            case .arrow: return size * 0.9
            case .circle, .lollipop: return size * 0.8
            case .triangle: return size * 1.3
            case .diamond, .hollowDiamond: return size * 2
            }
        }
    }

    /// A closed outline, for cutting edges where they meet a shape.
    typealias Outline = [CGPoint]

    enum Shapes {
        static func add(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
        static func sub(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
        static func scale(_ a: CGPoint, _ k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }

        static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

        /// The unit vector from `a` towards `b` (straight down when they are the same point).
        static func direction(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            let d = distance(a, b)
            return d < 1e-4 ? CGPoint(x: 0, y: 1) : scale(sub(b, a), 1 / d)
        }

        /// A smooth curve from the first point to the last that follows the ones between (a uniform B-spline, as
        /// diagrams on the web draw edges). It leaves the first point towards the second and reaches the last from
        /// the one before it.
        static func basis(_ points: [CGPoint]) -> [MermaidPathOp] {
            guard let first = points.first else { return [] }
            var ops: [MermaidPathOp] = [.move(first)]
            if points.count == 1 { return ops }
            if points.count == 2 {
                ops.append(.line(points[1]))
                return ops
            }
            func third(_ a: CGPoint, _ b: CGPoint) -> CGPoint { add(scale(a, 2.0 / 3.0), scale(b, 1.0 / 3.0)) }
            ops.append(.line(add(scale(points[0], 5.0 / 6.0), scale(points[1], 1.0 / 6.0))))
            for i in 2...points.count {
                let (p0, p1) = (points[i - 2], points[i - 1])
                let p = i < points.count ? points[i] : p1
                let end = add(scale(add(p0, p), 1.0 / 6.0), scale(p1, 4.0 / 6.0))
                ops.append(.cubic(third(p0, p1), third(p1, p0), end))
            }
            ops.append(.line(points[points.count - 1]))
            return ops
        }

        /// Cubic curves along a circle around `center` from angle `a0` to `a1` (radians, clockwise on the page), at
        /// most a quarter turn each.
        static func arc(_ center: CGPoint, _ r: CGFloat, _ a0: CGFloat, _ a1: CGFloat, _ ops: inout [MermaidPathOp]) {
            let pieces = max((abs(a1 - a0) / (CGFloat.pi / 2)).rounded(.up), 1)
            let count = Int(pieces)
            let step = (a1 - a0) / pieces
            func at(_ a: CGFloat) -> CGPoint { CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a)) }
            for i in 0..<count {
                let (s, e) = (a0 + step * CGFloat(i), a0 + step * CGFloat(i + 1))
                let k = 4.0 / 3.0 * tan((e - s) / 4) * r
                let (p0, p3) = (at(s), at(e))
                let c1 = CGPoint(x: p0.x - k * sin(s), y: p0.y + k * cos(s))
                let c2 = CGPoint(x: p3.x + k * sin(e), y: p3.y - k * cos(e))
                ops.append(.cubic(c1, c2, p3))
            }
        }

        /// The shapes of a marker whose tip is at `tip`, reached going along `dir` (a unit vector), `size` its length
        /// scale. `paint` is the edge's colour; hollow markers are filled with the page's background.
        static func marker(_ kind: Marker, _ tip: CGPoint, _ dir: CGPoint, _ size: CGFloat, _ paint: MermaidPaint,
                           _ width: CGFloat, _ out: inout [MermaidShape]) {
            let normal = CGPoint(x: -dir.y, y: dir.x)
            func at(_ along: CGFloat, _ across: CGFloat) -> CGPoint { add(tip, add(scale(dir, -along), scale(normal, across))) }
            let background = MermaidPaint.role(.background)
            switch kind {
            case .none:
                break
            case .arrow:
                out.append(.polygon([tip, at(size, size * 0.42), at(size, -size * 0.42)], paint, paint, min(width, 1)))
            case .openArrow:
                let ops: [MermaidPathOp] = [.move(at(size, size * 0.45)), .line(tip), .line(at(size, -size * 0.45))]
                out.append(.path(ops, .none, paint, max(width, 1)))
            case .circle:
                let r = size * 0.4
                out.append(.ellipse(at(r, 0), r, r, paint, paint, min(width, 1)))
            case .cross:
                let c = at(size * 0.75, 0)
                let s = size * 0.48
                for (a, b) in [((s, s), (-s, -s)), ((s, -s), (-s, s))] {
                    let p = add(c, add(scale(dir, a.0), scale(normal, a.1)))
                    let q = add(c, add(scale(dir, b.0), scale(normal, b.1)))
                    out.append(.line(p, q, paint, max(width, 1.5)))
                }
            case .triangle:
                out.append(.polygon([tip, at(size * 1.3, size * 0.7), at(size * 1.3, -size * 0.7)], background, paint, max(width, 1)))
            case .diamond, .hollowDiamond:
                let fill = kind == .diamond ? paint : background
                let points = [tip, at(size, size * 0.55), at(size * 2, 0), at(size, -size * 0.55)]
                out.append(.polygon(points, fill, paint, max(width, 1)))
            case .lollipop:
                let r = size * 0.4
                out.append(.ellipse(at(r, 0), r, r, background, paint, max(width, 1)))
            case .one, .zeroOrOne, .oneOrMore, .zeroOrMore:
                let many = kind == .oneOrMore || kind == .zeroOrMore
                let zero = kind == .zeroOrOne || kind == .zeroOrMore
                let s = size
                if many {
                    // The foot spreads from a point on the line out to the outline.
                    for across: CGFloat in [-0.65, 0, 0.65] {
                        out.append(.line(at(s * 1.2, 0), at(0, s * across), paint, width))
                    }
                } else {
                    out.append(.line(at(s * 0.6, s * 0.6), at(s * 0.6, -s * 0.6), paint, width))
                }
                let second = many ? s * 1.6 : s * 1.1
                if zero {
                    let r = s * 0.42
                    out.append(.ellipse(at(second + r, 0), r, r, background, paint, width))
                } else {
                    out.append(.line(at(second, s * 0.6), at(second, -s * 0.6), paint, width))
                }
            }
        }

        /// Pulls the last point back towards the one before it by `by` (to end a line at a marker's base).
        static func shortenEnd(_ points: inout [CGPoint], _ by: CGFloat) {
            let n = points.count
            if n < 2 || by <= 0 { return }
            let (a, b) = (points[n - 2], points[n - 1])
            let d = distance(a, b)
            let amount = min(by, d * 0.9)
            points[n - 1] = add(b, scale(direction(b, a), amount))
        }

        static func shortenStart(_ points: inout [CGPoint], _ by: CGFloat) {
            points.reverse()
            shortenEnd(&points, by)
            points.reverse()
        }

        static func rectOutline(_ r: MermaidRect) -> Outline {
            [CGPoint(x: r.x, y: r.y), CGPoint(x: r.right, y: r.y), CGPoint(x: r.right, y: r.bottom), CGPoint(x: r.x, y: r.bottom)]
        }

        /// A rectangle with rounded corners, the corners as short runs of straight lines.
        static func roundedOutline(_ r: MermaidRect, _ radius: CGFloat) -> Outline {
            let radius = min(radius, r.w / 2, r.h / 2)
            if radius < 0.5 { return rectOutline(r) }
            var out: Outline = []
            out.reserveCapacity(20)
            let corners: [(CGFloat, CGFloat, CGFloat)] = [
                (r.right - radius, r.y + radius, -90),
                (r.right - radius, r.bottom - radius, 0),
                (r.x + radius, r.bottom - radius, 90),
                (r.x + radius, r.y + radius, 180),
            ]
            for (cx, cy, start) in corners {
                for k in 0...4 {
                    let a = (start + 22.5 * CGFloat(k)) * (.pi / 180)
                    out.append(CGPoint(x: cx + radius * cos(a), y: cy + radius * sin(a)))
                }
            }
            return out
        }

        static func ellipseOutline(_ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat) -> Outline {
            (0..<48).map { k in
                let a = CGFloat(k) / 48 * 2 * .pi
                return CGPoint(x: center.x + rx * cos(a), y: center.y + ry * sin(a))
            }
        }

        static func inside(_ outline: Outline, _ p: CGPoint) -> Bool {
            var odd = false
            let n = outline.count
            for i in 0..<n {
                let (a, b) = (outline[i], outline[(i + 1) % n])
                if (a.y > p.y) != (b.y > p.y) {
                    let x = a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x)
                    if p.x < x { odd.toggle() }
                }
            }
            return odd
        }

        /// Where the segment from `a` to `b` crosses the outline, the crossing nearest `b`.
        private static func crossing(_ outline: Outline, _ a: CGPoint, _ b: CGPoint) -> CGPoint? {
            let n = outline.count
            var best: (t: CGFloat, p: CGPoint)?
            for i in 0..<n {
                let (c, d) = (outline[i], outline[(i + 1) % n])
                let r = sub(b, a)
                let s = sub(d, c)
                let denominator = r.x * s.y - r.y * s.x
                if abs(denominator) < 1e-9 { continue }
                let ca = sub(c, a)
                let t = (ca.x * s.y - ca.y * s.x) / denominator
                let u = (ca.x * r.y - ca.y * r.x) / denominator
                if (-1e-4...(1 + 1e-4)).contains(t), (-1e-4...(1 + 1e-4)).contains(u), best.map({ t > $0.t }) ?? true {
                    best = (t, add(a, scale(r, t)))
                }
            }
            return best?.p
        }

        /// Cuts the start of a run of points where it leaves the outline it starts inside.
        static func clipStart(_ points: inout [CGPoint], _ outline: Outline) {
            if points.count < 2 || outline.count < 3 { return }
            guard let out = points.firstIndex(where: { !inside(outline, $0) }), out > 0 else { return }
            if let p = crossing(outline, points[out - 1], points[out]) {
                points.removeFirst(out)
                points.insert(p, at: 0)
            }
        }

        /// Cuts the end of a run of points where it enters the outline it ends inside.
        static func clipEnd(_ points: inout [CGPoint], _ outline: Outline) {
            points.reverse()
            clipStart(&points, outline)
            points.reverse()
        }

        /// Where a cluster's title is centred across: in the middle of its top, or else at its left or right end,
        /// whichever no edge runs through.
        static func titleX(_ r: MermaidRect, _ w: CGFloat, _ h: CGFloat, _ top: CGFloat, _ pad: CGFloat, _ routes: [[CGPoint]]) -> CGFloat {
            let candidates = [r.center.x, r.x + pad + w / 2, r.right - pad - w / 2]
            func clear(_ x: CGFloat) -> Bool {
                let area = MermaidRect(x - w / 2 - 3, top - 1, w + 6, h + 2)
                return !routes.contains { points in
                    points.count >= 2 && (1..<points.count).contains { segmentHits(points[$0 - 1], points[$0], area) }
                }
            }
            return candidates.first(where: clear) ?? candidates[0]
        }

        /// Whether the segment from `a` to `b` passes through `r`.
        static func segmentHits(_ a: CGPoint, _ b: CGPoint, _ r: MermaidRect) -> Bool {
            var (t0, t1): (CGFloat, CGFloat) = (0, 1)
            let (dx, dy) = (b.x - a.x, b.y - a.y)
            for (p, q) in [(-dx, a.x - r.x), (dx, r.right - a.x), (-dy, a.y - r.y), (dy, r.bottom - a.y)] {
                if p == 0 {
                    if q < 0 { return false }
                } else {
                    let t = q / p
                    if p < 0 {
                        t0 = max(t0, t)
                    } else {
                        t1 = min(t1, t)
                    }
                    if t0 > t1 { return false }
                }
            }
            return true
        }

        /// The box around everything drawn (text by its measured width), nil when nothing is.
        static func bounds(_ shapes: [MermaidShape]) -> MermaidRect? {
            var out: MermaidRect?
            for s in shapes {
                let half = s.stroke == .none ? 0 : s.strokeWidth / 2
                var r: MermaidRect?
                switch s.geometry {
                case .rect(let rect, _): r = rect
                case .ellipse(let center, let rx, let ry): r = MermaidRect(center.x - rx, center.y - ry, rx * 2, ry * 2)
                case .polygon(let points): r = pointsBounds(points)
                case .path(let ops):
                    var points: [CGPoint] = []
                    for op in ops {
                        switch op {
                        case .move(let p), .line(let p): points.append(p)
                        case .quad(let c, let p): points += [c, p]
                        case .cubic(let c1, let c2, let p): points += [c1, c2, p]
                        case .close: break
                        }
                    }
                    r = pointsBounds(points)
                case .text(let t):
                    let left: CGFloat
                    switch t.align {
                    case .start: left = t.x
                    case .middle: left = t.x - t.width / 2
                    case .end: left = t.x - t.width
                    }
                    r = MermaidRect(left, t.y, t.width, t.lineHeight * CGFloat(t.lines.count))
                }
                if let r {
                    let grown = MermaidRect(r.x - half, r.y - half, r.w + half * 2, r.h + half * 2)
                    out = out.map { $0.union(grown) } ?? grown
                }
            }
            return out
        }

        private static func pointsBounds(_ points: [CGPoint]) -> MermaidRect? {
            var out: MermaidRect?
            for p in points {
                let r = MermaidRect(p.x, p.y, 0, 0)
                out = out.map { $0.union(r) } ?? r
            }
            return out
        }

        static func translate(_ shape: inout MermaidShape, _ dx: CGFloat, _ dy: CGFloat) {
            func mv(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
            switch shape.geometry {
            case .rect(var rect, let radius):
                rect.x += dx
                rect.y += dy
                shape.geometry = .rect(rect, radius: radius)
            case .ellipse(let center, let rx, let ry):
                shape.geometry = .ellipse(center: mv(center), rx: rx, ry: ry)
            case .polygon(let points):
                shape.geometry = .polygon(points.map(mv))
            case .path(let ops):
                shape.geometry = .path(ops.map { op in
                    switch op {
                    case .move(let p): return .move(mv(p))
                    case .line(let p): return .line(mv(p))
                    case .quad(let c, let p): return .quad(mv(c), mv(p))
                    case .cubic(let c1, let c2, let p): return .cubic(mv(c1), mv(c2), mv(p))
                    case .close: return .close
                    }
                })
            case .text(var t):
                t.x += dx
                t.y += dy
                shape.geometry = .text(t)
            }
        }

        /// A colour for text on a fill the source chose: dark on light fills, light on dark ones.
        static func textOn(_ fill: MermaidPaint) -> MermaidPaint? {
            let rgb: UInt32
            switch fill {
            case .rgb(let value): rgb = value
            case .rgba(let value) where value & 0xFF >= 0x99: rgb = value >> 8
            default: return nil
            }
            let (r, g, b) = (Float((rgb >> 16) & 0xFF), Float((rgb >> 8) & 0xFF), Float(rgb & 0xFF))
            let luminance = 0.299 * r + 0.587 * g + 0.114 * b
            return .rgb(luminance > 150 ? 0x1F2328 : 0xF5F7FA)
        }
    }
}
