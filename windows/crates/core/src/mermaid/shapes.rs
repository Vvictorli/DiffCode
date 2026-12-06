//! What the diagrams build their display lists from: shapes, smooth curves through points, the markers at the
//! ends of edges, outlines to cut edges at, and bounds.

use super::{Align, Geometry, Paint, PathOp, Point, Rect, Role, Shape};

pub(crate) fn shape(geometry: Geometry, fill: Paint, stroke: Paint, stroke_width: f32) -> Shape {
    Shape { geometry, fill, stroke, stroke_width, dash: Vec::new() }
}

pub(crate) fn rect(r: Rect, radius: f32, fill: Paint, stroke: Paint, stroke_width: f32) -> Shape {
    shape(Geometry::Rect { rect: r, radius }, fill, stroke, stroke_width)
}

pub(crate) fn polygon(points: Vec<Point>, fill: Paint, stroke: Paint, stroke_width: f32) -> Shape {
    shape(Geometry::Polygon(points), fill, stroke, stroke_width)
}

pub(crate) fn path(ops: Vec<PathOp>, fill: Paint, stroke: Paint, stroke_width: f32) -> Shape {
    shape(Geometry::Path(ops), fill, stroke, stroke_width)
}

pub(crate) fn line(a: Point, b: Point, stroke: Paint, stroke_width: f32) -> Shape {
    path(vec![PathOp::Move(a), PathOp::Line(b)], Paint::None, stroke, stroke_width)
}

pub(crate) fn ellipse(center: Point, rx: f32, ry: f32, fill: Paint, stroke: Paint, stroke_width: f32) -> Shape {
    shape(Geometry::Ellipse { center, rx, ry }, fill, stroke, stroke_width)
}

fn add(a: Point, b: Point) -> Point {
    Point::new(a.x + b.x, a.y + b.y)
}

fn sub(a: Point, b: Point) -> Point {
    Point::new(a.x - b.x, a.y - b.y)
}

fn scale(a: Point, k: f32) -> Point {
    Point::new(a.x * k, a.y * k)
}

pub(crate) fn distance(a: Point, b: Point) -> f32 {
    (a.x - b.x).hypot(a.y - b.y)
}

/// The unit vector from `a` towards `b` (straight down when they are the same point).
pub(crate) fn direction(a: Point, b: Point) -> Point {
    let d = distance(a, b);
    if d < 1e-4 {
        Point::new(0.0, 1.0)
    } else {
        scale(sub(b, a), 1.0 / d)
    }
}

/// A smooth curve from the first point to the last that follows the ones between (a uniform B-spline, as
/// diagrams on the web draw edges). It leaves the first point towards the second and reaches the last from the
/// one before it.
pub(crate) fn basis(points: &[Point]) -> Vec<PathOp> {
    let mut ops = Vec::new();
    let Some(&first) = points.first() else { return ops };
    ops.push(PathOp::Move(first));
    match points.len() {
        1 => return ops,
        2 => {
            ops.push(PathOp::Line(points[1]));
            return ops;
        }
        _ => {}
    }
    let third = |a: Point, b: Point| add(scale(a, 2.0 / 3.0), scale(b, 1.0 / 3.0));
    ops.push(PathOp::Line(add(scale(points[0], 5.0 / 6.0), scale(points[1], 1.0 / 6.0))));
    for i in 2..=points.len() {
        let (p0, p1) = (points[i - 2], points[i - 1]);
        let p = if i < points.len() { points[i] } else { p1 };
        let end = add(scale(add(p0, p), 1.0 / 6.0), scale(p1, 4.0 / 6.0));
        ops.push(PathOp::Cubic(third(p0, p1), third(p1, p0), end));
    }
    ops.push(PathOp::Line(points[points.len() - 1]));
    ops
}

/// Cubic curves along a circle around `center` from angle `a0` to `a1` (radians, clockwise on the page), at most
/// a quarter turn each.
pub(crate) fn arc(center: Point, r: f32, a0: f32, a1: f32, ops: &mut Vec<PathOp>) {
    let pieces = ((a1 - a0).abs() / std::f32::consts::FRAC_PI_2).ceil().max(1.0) as usize;
    let step = (a1 - a0) / pieces as f32;
    let at = |a: f32| Point::new(center.x + r * a.cos(), center.y + r * a.sin());
    for i in 0..pieces {
        let (s, e) = (a0 + step * i as f32, a0 + step * (i + 1) as f32);
        let k = 4.0 / 3.0 * ((e - s) / 4.0).tan() * r;
        let (p0, p3) = (at(s), at(e));
        let c1 = Point::new(p0.x - k * s.sin(), p0.y + k * s.cos());
        let c2 = Point::new(p3.x + k * e.sin(), p3.y - k * e.cos());
        ops.push(PathOp::Cubic(c1, c2, p3));
    }
}

/// What stands at the end of an edge.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Marker {
    None,
    /// A filled arrowhead.
    Arrow,
    /// An arrowhead of two lines (asynchronous messages).
    OpenArrow,
    /// A filled dot.
    Circle,
    Cross,
    /// A hollow triangle (inheritance, realization).
    Triangle,
    /// A filled diamond (composition) and a hollow one (aggregation).
    Diamond,
    HollowDiamond,
    /// A hollow circle (a provided interface).
    Lollipop,
    /// Crow's feet: exactly one, zero or one, one or more, zero or more.
    One,
    ZeroOrOne,
    OneOrMore,
    ZeroOrMore,
}

impl Marker {
    /// How far back from the end the line stops, so that it meets the marker and not its tip.
    pub fn inset(self, size: f32) -> f32 {
        match self {
            Marker::None | Marker::OpenArrow | Marker::Cross => 0.0,
            Marker::One | Marker::ZeroOrOne | Marker::OneOrMore | Marker::ZeroOrMore => 0.0,
            Marker::Arrow => size * 0.9,
            Marker::Circle | Marker::Lollipop => size * 0.8,
            Marker::Triangle => size * 1.3,
            Marker::Diamond | Marker::HollowDiamond => size * 2.0,
        }
    }
}

/// The shapes of a marker whose tip is at `tip`, reached going along `dir` (a unit vector), `size` its length
/// scale. `paint` is the edge's colour; hollow markers are filled with the page's background.
pub(crate) fn marker(kind: Marker, tip: Point, dir: Point, size: f32, paint: Paint, width: f32, out: &mut Vec<Shape>) {
    let normal = Point::new(-dir.y, dir.x);
    let at = |along: f32, across: f32| add(tip, add(scale(dir, -along), scale(normal, across)));
    let background = Paint::Role(Role::Background);
    match kind {
        Marker::None => {}
        Marker::Arrow => out.push(polygon(vec![tip, at(size, size * 0.42), at(size, -size * 0.42)], paint, paint, width.min(1.0))),
        Marker::OpenArrow => {
            let ops = vec![PathOp::Move(at(size, size * 0.45)), PathOp::Line(tip), PathOp::Line(at(size, -size * 0.45))];
            out.push(path(ops, Paint::None, paint, width.max(1.0)));
        }
        Marker::Circle => {
            let r = size * 0.4;
            out.push(ellipse(at(r, 0.0), r, r, paint, paint, width.min(1.0)));
        }
        Marker::Cross => {
            let c = at(size * 0.75, 0.0);
            let s = size * 0.48;
            for (a, b) in [((s, s), (-s, -s)), ((s, -s), (-s, s))] {
                let p = add(c, add(scale(dir, a.0), scale(normal, a.1)));
                let q = add(c, add(scale(dir, b.0), scale(normal, b.1)));
                out.push(line(p, q, paint, width.max(1.5)));
            }
        }
        Marker::Triangle => out.push(polygon(vec![tip, at(size * 1.3, size * 0.7), at(size * 1.3, -size * 0.7)], background, paint, width.max(1.0))),
        Marker::Diamond | Marker::HollowDiamond => {
            let fill = if kind == Marker::Diamond { paint } else { background };
            let points = vec![tip, at(size, size * 0.55), at(size * 2.0, 0.0), at(size, -size * 0.55)];
            out.push(polygon(points, fill, paint, width.max(1.0)));
        }
        Marker::Lollipop => {
            let r = size * 0.4;
            out.push(ellipse(at(r, 0.0), r, r, background, paint, width.max(1.0)));
        }
        Marker::One | Marker::ZeroOrOne | Marker::OneOrMore | Marker::ZeroOrMore => {
            let many = matches!(kind, Marker::OneOrMore | Marker::ZeroOrMore);
            let zero = matches!(kind, Marker::ZeroOrOne | Marker::ZeroOrMore);
            let s = size;
            if many {
                // The foot spreads from a point on the line out to the outline.
                for across in [-0.65, 0.0, 0.65] {
                    out.push(line(at(s * 1.2, 0.0), at(0.0, s * across), paint, width));
                }
            } else {
                out.push(line(at(s * 0.6, s * 0.6), at(s * 0.6, -s * 0.6), paint, width));
            }
            let second = if many { s * 1.6 } else { s * 1.1 };
            if zero {
                let r = s * 0.42;
                out.push(ellipse(at(second + r, 0.0), r, r, background, paint, width));
            } else {
                out.push(line(at(second, s * 0.6), at(second, -s * 0.6), paint, width));
            }
        }
    }
}

/// Pulls the last point back towards the one before it by `by` (to end a line at a marker's base).
pub(crate) fn shorten_end(points: &mut [Point], by: f32) {
    let n = points.len();
    if n < 2 || by <= 0.0 {
        return;
    }
    let (a, b) = (points[n - 2], points[n - 1]);
    let d = distance(a, b);
    let by = by.min(d * 0.9);
    points[n - 1] = add(b, scale(direction(b, a), by));
}

pub(crate) fn shorten_start(points: &mut [Point], by: f32) {
    points.reverse();
    shorten_end(points, by);
    points.reverse();
}

/// A closed outline, for cutting edges where they meet a shape.
pub(crate) type Outline = Vec<Point>;

pub(crate) fn rect_outline(r: Rect) -> Outline {
    vec![Point::new(r.x, r.y), Point::new(r.right(), r.y), Point::new(r.right(), r.bottom()), Point::new(r.x, r.bottom())]
}

/// A rectangle with rounded corners, the corners as short runs of straight lines.
pub(crate) fn rounded_outline(r: Rect, radius: f32) -> Outline {
    let radius = radius.min(r.w / 2.0).min(r.h / 2.0);
    if radius < 0.5 {
        return rect_outline(r);
    }
    let mut out = Vec::new();
    let corners = [
        (r.right() - radius, r.y + radius, -90.0f32),
        (r.right() - radius, r.bottom() - radius, 0.0),
        (r.x + radius, r.bottom() - radius, 90.0),
        (r.x + radius, r.y + radius, 180.0),
    ];
    for (cx, cy, start) in corners {
        for k in 0..=4 {
            let a = (start + 22.5 * k as f32).to_radians();
            out.push(Point::new(cx + radius * a.cos(), cy + radius * a.sin()));
        }
    }
    out
}

pub(crate) fn ellipse_outline(center: Point, rx: f32, ry: f32) -> Outline {
    (0..48).map(|k| {
        let a = k as f32 / 48.0 * std::f32::consts::TAU;
        Point::new(center.x + rx * a.cos(), center.y + ry * a.sin())
    })
    .collect()
}

pub(crate) fn inside(outline: &[Point], p: Point) -> bool {
    let mut odd = false;
    let n = outline.len();
    for i in 0..n {
        let (a, b) = (outline[i], outline[(i + 1) % n]);
        if (a.y > p.y) != (b.y > p.y) {
            let x = a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x);
            if p.x < x {
                odd = !odd;
            }
        }
    }
    odd
}

/// Where the segment from `a` to `b` crosses the outline, the crossing nearest `b`.
fn crossing(outline: &[Point], a: Point, b: Point) -> Option<Point> {
    let n = outline.len();
    let mut best: Option<(f32, Point)> = None;
    for i in 0..n {
        let (c, d) = (outline[i], outline[(i + 1) % n]);
        let r = sub(b, a);
        let s = sub(d, c);
        let denominator = r.x * s.y - r.y * s.x;
        if denominator.abs() < 1e-9 {
            continue;
        }
        let ca = sub(c, a);
        let t = (ca.x * s.y - ca.y * s.x) / denominator;
        let u = (ca.x * r.y - ca.y * r.x) / denominator;
        if (-1e-4..=1.0 + 1e-4).contains(&t) && (-1e-4..=1.0 + 1e-4).contains(&u) && best.is_none_or(|(bt, _)| t > bt) {
            best = Some((t, add(a, scale(r, t))));
        }
    }
    best.map(|(_, p)| p)
}

/// Cuts the start of a run of points where it leaves the outline it starts inside.
pub(crate) fn clip_start(points: &mut Vec<Point>, outline: &[Point]) {
    if points.len() < 2 || outline.len() < 3 {
        return;
    }
    let Some(out) = points.iter().position(|p| !inside(outline, *p)) else { return };
    if out == 0 {
        return;
    }
    if let Some(p) = crossing(outline, points[out - 1], points[out]) {
        points.drain(..out);
        points.insert(0, p);
    }
}

/// Cuts the end of a run of points where it enters the outline it ends inside.
pub(crate) fn clip_end(points: &mut Vec<Point>, outline: &[Point]) {
    points.reverse();
    clip_start(points, outline);
    points.reverse();
}

/// Where a cluster's title is centred across: in the middle of its top, or else at its left or right end, whichever
/// no edge runs through.
pub(crate) fn title_x(r: Rect, w: f32, h: f32, top: f32, pad: f32, routes: &[&[Point]]) -> f32 {
    let candidates = [r.center().x, r.x + pad + w / 2.0, r.right() - pad - w / 2.0];
    let clear = |x: f32| {
        let area = Rect::new(x - w / 2.0 - 3.0, top - 1.0, w + 6.0, h + 2.0);
        !routes.iter().any(|points| points.windows(2).any(|s| segment_hits(s[0], s[1], area)))
    };
    candidates.iter().copied().find(|x| clear(*x)).unwrap_or(candidates[0])
}

/// Whether the segment from `a` to `b` passes through `r`.
pub(crate) fn segment_hits(a: Point, b: Point, r: Rect) -> bool {
    let (mut t0, mut t1) = (0.0f32, 1.0f32);
    let (dx, dy) = (b.x - a.x, b.y - a.y);
    for (p, q) in [(-dx, a.x - r.x), (dx, r.right() - a.x), (-dy, a.y - r.y), (dy, r.bottom() - a.y)] {
        if p == 0.0 {
            if q < 0.0 {
                return false;
            }
        } else {
            let t = q / p;
            if p < 0.0 {
                t0 = t0.max(t);
            } else {
                t1 = t1.min(t);
            }
            if t0 > t1 {
                return false;
            }
        }
    }
    true
}

/// The box around everything drawn (text by its measured width), None when nothing is.
pub(crate) fn bounds(shapes: &[Shape]) -> Option<Rect> {
    let mut out: Option<Rect> = None;
    for s in shapes {
        let half = if s.stroke == Paint::None { 0.0 } else { s.stroke_width / 2.0 };
        let r = match &s.geometry {
            Geometry::Rect { rect, .. } => Some(*rect),
            Geometry::Ellipse { center, rx, ry } => Some(Rect::new(center.x - rx, center.y - ry, rx * 2.0, ry * 2.0)),
            Geometry::Polygon(points) => points_bounds(points.iter().copied()),
            Geometry::Path(ops) => points_bounds(ops.iter().flat_map(|op| match *op {
                PathOp::Move(p) | PathOp::Line(p) => vec![p],
                PathOp::Quad(c, p) => vec![c, p],
                PathOp::Cubic(c1, c2, p) => vec![c1, c2, p],
                PathOp::Close => vec![],
            })),
            Geometry::Text(t) => {
                let left = match t.align {
                    Align::Start => t.x,
                    Align::Middle => t.x - t.width / 2.0,
                    Align::End => t.x - t.width,
                };
                Some(Rect::new(left, t.y, t.width, t.line_height * t.lines.len() as f32))
            }
        };
        if let Some(r) = r {
            let r = Rect::new(r.x - half, r.y - half, r.w + half * 2.0, r.h + half * 2.0);
            out = Some(out.map_or(r, |o| o.union(&r)));
        }
    }
    out
}

fn points_bounds(points: impl Iterator<Item = Point>) -> Option<Rect> {
    let mut out: Option<Rect> = None;
    for p in points {
        let r = Rect::new(p.x, p.y, 0.0, 0.0);
        out = Some(out.map_or(r, |o| o.union(&r)));
    }
    out
}

pub(crate) fn translate(shape: &mut Shape, dx: f32, dy: f32) {
    let mv = |p: &mut Point| {
        p.x += dx;
        p.y += dy;
    };
    match &mut shape.geometry {
        Geometry::Rect { rect, .. } => {
            rect.x += dx;
            rect.y += dy;
        }
        Geometry::Ellipse { center, .. } => mv(center),
        Geometry::Polygon(points) => points.iter_mut().for_each(mv),
        Geometry::Path(ops) => {
            for op in ops {
                match op {
                    PathOp::Move(p) | PathOp::Line(p) => mv(p),
                    PathOp::Quad(c, p) => {
                        mv(c);
                        mv(p);
                    }
                    PathOp::Cubic(c1, c2, p) => {
                        mv(c1);
                        mv(c2);
                        mv(p);
                    }
                    PathOp::Close => {}
                }
            }
        }
        Geometry::Text(t) => {
            t.x += dx;
            t.y += dy;
        }
    }
}

/// A colour for text on a fill the source chose: dark on light fills, light on dark ones.
pub(crate) fn text_on(fill: Paint) -> Option<Paint> {
    let rgb = match fill {
        Paint::Rgb(rgb) => rgb,
        Paint::Rgba(rgba) if rgba & 0xFF >= 0x99 => rgba >> 8,
        _ => return None,
    };
    let (r, g, b) = ((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
    let luminance = 0.299 * r as f32 + 0.587 * g as f32 + 0.114 * b as f32;
    Some(Paint::Rgb(if luminance > 150.0 { 0x1F2328 } else { 0xF5F7FA }))
}
