//! What TeX assembles from pieces of a font, drawn as paths of any size: delimiters, the radical sign, accents,
//! and braces and arrows as wide as what they stand over. Each is drawn in a frame of its own, from its top left;
//! the layout moves it into place.

use super::PathCmd::{self, *};

/// Where the control points of a parenthesis stand along its height.
const PAREN_CURVE: f32 = 0.3;

/// A path being drawn.
#[derive(Default)]
struct Pen(Vec<PathCmd>);

impl Pen {
    fn m(&mut self, x: f32, y: f32) -> &mut Self {
        self.0.push(MoveTo(x, y));
        self
    }

    fn l(&mut self, x: f32, y: f32) -> &mut Self {
        self.0.push(LineTo(x, y));
        self
    }

    fn c(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, x: f32, y: f32) -> &mut Self {
        self.0.push(CubicTo(x1, y1, x2, y2, x, y));
        self
    }

    fn z(&mut self) -> &mut Self {
        self.0.push(Close);
        self
    }

    fn rect(&mut self, x: f32, y: f32, w: f32, h: f32) -> &mut Self {
        self.m(x, y).l(x + w, y).l(x + w, y + h).l(x, y + h).z()
    }

    /// A circle, as four curves.
    fn circle(&mut self, cx: f32, cy: f32, r: f32) -> &mut Self {
        let k = 0.5523 * r;
        self.m(cx + r, cy)
            .c(cx + r, cy + k, cx + k, cy + r, cx, cy + r)
            .c(cx - k, cy + r, cx - r, cy + k, cx - r, cy)
            .c(cx - r, cy - k, cx - k, cy - r, cx, cy - r)
            .c(cx + k, cy - r, cx + r, cy - k, cx + r, cy)
            .z()
    }

    /// A polygon through `points`.
    fn polygon(&mut self, points: &[(f32, f32)]) -> &mut Self {
        for (i, &(x, y)) in points.iter().enumerate() {
            if i == 0 {
                self.m(x, y);
            } else {
                self.l(x, y);
            }
        }
        self.z()
    }

    fn take(&mut self) -> Vec<PathCmd> {
        std::mem::take(&mut self.0)
    }
}

/// `cmds` mirrored left to right within `width`.
fn mirrored(cmds: Vec<PathCmd>, width: f32) -> Vec<PathCmd> {
    cmds.into_iter()
        .map(|cmd| match cmd {
            MoveTo(x, y) => MoveTo(width - x, y),
            LineTo(x, y) => LineTo(width - x, y),
            QuadTo(x1, y1, x, y) => QuadTo(width - x1, y1, width - x, y),
            CubicTo(x1, y1, x2, y2, x, y) => CubicTo(width - x1, y1, width - x2, y2, width - x, y),
            Close => Close,
        })
        .collect()
}

/// `cmds` with x and y swapped: a shape drawn upright, laid on its side.
fn transposed(cmds: Vec<PathCmd>) -> Vec<PathCmd> {
    cmds.into_iter()
        .map(|cmd| match cmd {
            MoveTo(x, y) => MoveTo(y, x),
            LineTo(x, y) => LineTo(y, x),
            QuadTo(x1, y1, x, y) => QuadTo(y1, x1, y, x),
            CubicTo(x1, y1, x2, y2, x, y) => CubicTo(y1, x1, y2, x2, y, x),
            Close => Close,
        })
        .collect()
}

/// A delimiter `height` points tall, filled: its width with the space around it, and its outline from the top
/// left of that. None for what is not drawn this way. The proportions follow STIX Two Math's size variants, which
/// grow wider and heavier as they grow taller.
pub(crate) fn delimiter(delim: &str, height: f32, em: f32) -> Option<(f32, Vec<PathCmd>)> {
    // How much taller than the face's own delimiter, in ems.
    let taller = (height / em - 0.93).max(0.0);
    let grow = |base: f32, rate: f32, most: f32| em * (base + rate * taller).min(most);
    let mut pen = Pen::default();
    let (width, cmds, flip) = match delim {
        "(" | ")" => {
            let ink = grow(0.28, 0.075, 0.62);
            let thick = grow(0.082, 0.0135, 0.13);
            let left = grow(0.045, 0.019, 0.1);
            // The ends are cut level, `end` wide, the inner line ending right of the outer one.
            let end = 0.06 * em;
            let (near, far) = (left, left + ink);
            let outer = (4.0 * near - (far - end)) / 3.0;
            let inner = (4.0 * (near + thick) - far) / 3.0;
            let (a, b) = (PAREN_CURVE * height, (1.0 - PAREN_CURVE) * height);
            pen.m(far - end, 0.0).c(outer, a, outer, b, far - end, height).l(far, height).c(inner, b, inner, a, far, 0.0).z();
            (far + 0.03 * em, pen.take(), delim == ")")
        }
        "[" | "]" | "⌊" | "⌋" | "⌈" | "⌉" => {
            let stem = grow(0.079, 0.0115, 0.115);
            let bar = grow(0.056, 0.004, 0.07);
            let arm = grow(0.21, 0.037, 0.34);
            let x = grow(0.09, 0.017, 0.15);
            let (top, bottom) = match delim {
                "⌊" | "⌋" => (false, true),
                "⌈" | "⌉" => (true, false),
                _ => (true, true),
            };
            let mut points = vec![(x, 0.0)];
            if top {
                points.extend([(x + arm, 0.0), (x + arm, bar), (x + stem, bar)]);
            } else {
                points.push((x + stem, 0.0));
            }
            if bottom {
                points.extend([(x + stem, height - bar), (x + arm, height - bar), (x + arm, height)]);
            } else {
                points.push((x + stem, height));
            }
            points.push((x, height));
            pen.polygon(&points);
            (x + arm + 0.05 * em, pen.take(), matches!(delim, "]" | "⌋" | "⌉"))
        }
        "{" | "}" => {
            let ink = grow(0.257, 0.049, 0.45);
            let thick = grow(0.074, 0.014, 0.12);
            let left = grow(0.025, 0.012, 0.07);
            let mut cmds = brace(height, ink, thick, 0.035 * em);
            cmds.iter_mut().for_each(|cmd| cmd.shift(left, 0.0));
            (left + ink + 0.045 * em, cmds, delim == "}")
        }
        "|" | "‖" => {
            let bar = 0.057 * em;
            let side = 0.1 * em;
            pen.rect(side, 0.0, bar, height);
            let mut width = 2.0 * side + bar;
            if delim == "‖" {
                let gap = 0.12 * em;
                pen.rect(side + bar + gap, 0.0, bar, height);
                width += bar + gap;
            }
            (width, pen.take(), false)
        }
        "⟨" | "⟩" => {
            let ink = grow(0.259, 0.107, 0.62);
            let thick = 0.062 * em;
            let x = grow(0.04, 0.012, 0.08);
            pen.polygon(&[
                (x + ink - thick, 0.0),
                (x + ink, 0.0),
                (x + thick, height / 2.0),
                (x + ink, height),
                (x + ink - thick, height),
                (x, height / 2.0),
            ]);
            (x + ink + 0.04 * em, pen.take(), delim == "⟩")
        }
        "/" | "\\" => {
            let run = 0.36 * height;
            let thick = 0.075 * em;
            let x = 0.06 * em;
            pen.polygon(&[(x, height), (x + thick, height), (x + run + thick, 0.0), (x + run, 0.0)]);
            (2.0 * x + run + thick, pen.take(), delim == "\\")
        }
        "↑" | "↓" | "↕" | "⇑" | "⇓" | "⇕" => {
            let double = matches!(delim, "⇑" | "⇓" | "⇕");
            let head = 0.22 * em;
            let half = if double { 0.27 * em } else { 0.2 * em };
            let shaft = 0.05 * em;
            let side = 0.06 * em;
            let cx = side + half;
            let (up, down) = match delim {
                "↑" | "⇑" => (true, false),
                "↓" | "⇓" => (false, true),
                _ => (true, true),
            };
            let (from, to) = (if up { head * 0.6 } else { 0.0 }, if down { height - head * 0.6 } else { height });
            if double {
                let apart = 0.1 * em;
                pen.rect(cx - apart - shaft / 2.0, from, shaft, to - from).rect(cx + apart - shaft / 2.0, from, shaft, to - from);
            } else {
                pen.rect(cx - shaft / 2.0, from, shaft, to - from);
            }
            if up {
                pen.polygon(&[(cx, 0.0), (cx + half, head), (cx, head * 0.72), (cx - half, head)]);
            }
            if down {
                pen.polygon(&[(cx, height), (cx + half, height - head), (cx, height - head * 0.72), (cx - half, height - head)]);
            }
            (2.0 * (side + half), pen.take(), false)
        }
        _ => return None,
    };
    Some((width, if flip { mirrored(cmds, width) } else { cmds }))
}

/// A left brace `height` tall and `ink` wide, its point at the left, its stems `thick` wide and its tips `tip` thick.
fn brace(height: f32, ink: f32, thick: f32, tip: f32) -> Vec<PathCmd> {
    let middle = height / 2.0;
    let (left, right) = (ink / 2.0 - thick / 2.0, ink / 2.0 + thick / 2.0);
    // How far the hooks at the tips and the curves into the point reach along the height.
    let reach = (ink * 0.55).min(height / 4.0);
    let hook = (reach - tip).max(0.0);
    let mut pen = Pen::default();
    pen.m(ink, 0.0)
        .c(left + (ink - left) * 0.45, 0.0, left, reach * 0.45, left, reach)
        .l(left, middle - reach)
        .c(left, middle - reach * 0.45, left * 0.5, middle, 0.0, middle)
        .c(left * 0.5, middle, left, middle + reach * 0.45, left, middle + reach)
        .l(left, height - reach)
        .c(left, height - reach * 0.45, left + (ink - left) * 0.45, height, ink, height)
        .l(ink, height - tip)
        .c(right + (ink - right) * 0.5, height - tip, right, height - tip - hook * 0.5, right, height - reach)
        .l(right, middle + reach)
        .c(right, middle + reach * 0.35, thick * 0.6, middle, 0.0, middle)
        .c(thick * 0.6, middle, right, middle - reach * 0.35, right, middle - reach)
        .l(right, reach)
        .c(right, tip + hook * 0.5, right + (ink - right) * 0.5, tip, ink, tip)
        .z();
    pen.take()
}

/// The radical sign, `height` tall from its foot to the top of the bar it joins: its width (where the bar starts)
/// and its outline from its top left. The hook at its foot keeps its size; the long stroke reaches up to the bar.
pub(crate) fn surd(height: f32, em: f32) -> (f32, Vec<PathCmd>) {
    let k = height / em;
    let width = em * (0.8 + 0.25 * (k - 1.08).max(0.0)).min(1.06);
    let hair = 0.055 * em;
    let rule = 0.068 * em;
    // The hook, in ems up from the foot.
    let at = |x: f32, up: f32| (x * em, height - up * em);
    let a = at(0.0, 0.395);
    let b = at(0.02, 0.445);
    let c = at(0.17, 0.54);
    let d = at(0.42, 0.0);
    let e = at(0.33, 0.0);
    let f = at(0.11, 0.47);
    // Where the long stroke's upper edge meets the heavy stroke's right edge.
    let top_left = (width - hair, 0.0);
    let foot_left = (d.0 - hair, d.1);
    let j = intersection(c, d, foot_left, top_left).unwrap_or(d);
    let mut pen = Pen::default();
    pen.polygon(&[a, b, c, j, top_left, (width, 0.0), (width, rule), d, e, f]);
    (width, pen.take())
}

/// Where the line through `p1` and `p2` crosses the line through `p3` and `p4`.
fn intersection(p1: (f32, f32), p2: (f32, f32), p3: (f32, f32), p4: (f32, f32)) -> Option<(f32, f32)> {
    let d = (p1.0 - p2.0) * (p3.1 - p4.1) - (p1.1 - p2.1) * (p3.0 - p4.0);
    if d.abs() < 1e-6 {
        return None;
    }
    let t = ((p1.0 - p3.0) * (p3.1 - p4.1) - (p1.1 - p3.1) * (p3.0 - p4.0)) / d;
    Some((p1.0 + t * (p2.0 - p1.0), p1.1 + t * (p2.1 - p1.1)))
}

/// An accent's shape over an x-height letter: how wide and tall it is, its outline with its bottom left at 0, 0
/// (so it reaches up to `-height`), and the width of the line it is stroked with, or None where it is filled.
pub(crate) struct AccentShape {
    pub width: f32,
    pub height: f32,
    pub cmds: Vec<PathCmd>,
    pub stroke: Option<f32>,
}

/// The shape of a small accent, or of a wide one stretched to `wide` (the width of what it stands over).
pub(crate) fn accent(name: &str, wide: f32, em: f32) -> AccentShape {
    let mut pen = Pen::default();
    let mut stroke = None;
    let (width, height) = match name {
        "hat" | "widehat" | "check" => {
            let (w, h) = if name == "widehat" {
                let w = wide.max(0.3 * em);
                (w, (0.1 * em + 0.04 * w).clamp(0.14 * em, 0.28 * em))
            } else {
                (0.3 * em, 0.13 * em)
            };
            let t = 0.055 * em;
            if name == "check" {
                pen.polygon(&[(0.0, -h), (t, -h), (w / 2.0, -t * 1.5), (w - t, -h), (w, -h), (w / 2.0, 0.0)]);
            } else {
                pen.polygon(&[(0.0, 0.0), (w / 2.0, -h), (w, 0.0), (w - t, 0.0), (w / 2.0, -h + t * 1.5), (t, 0.0)]);
            }
            (w, h)
        }
        "tilde" | "widetilde" => {
            let (w, h) = if name == "widetilde" {
                let w = wide.max(0.33 * em);
                (w, (0.1 * em + 0.035 * w).clamp(0.13 * em, 0.24 * em))
            } else {
                (0.33 * em, 0.13 * em)
            };
            let t = 0.045 * em;
            // Its line rises to the top a third of the way along and falls to the bottom two thirds along.
            let (top, d) = (-h + t / 2.0, h - t);
            pen.m(t / 2.0, top + 0.6 * d).c(w * 0.3, top - 1.4 * d, w * 0.7, top + 2.4 * d, w - t / 2.0, top + 0.4 * d);
            stroke = Some(t);
            (w, h)
        }
        "acute" | "grave" => {
            let (w, h) = (0.2 * em, 0.17 * em);
            let points = [(0.0, -0.01 * em), (0.04 * em, 0.0), (w, -h + 0.03 * em), (w - 0.075 * em, -h)];
            if name == "acute" {
                pen.polygon(&points);
            } else {
                pen.polygon(&points.map(|(x, y)| (w - x, y)));
            }
            (w, h)
        }
        "dot" | "ddot" => {
            let r = 0.058 * em;
            if name == "dot" {
                pen.circle(r, -r, r);
                (2.0 * r, 2.0 * r)
            } else {
                let apart = 0.22 * em;
                pen.circle(r, -r, r).circle(r + apart, -r, r);
                (2.0 * r + apart, 2.0 * r)
            }
        }
        "breve" => {
            let (w, h) = (0.28 * em, 0.11 * em);
            let t = 0.045 * em;
            pen.m(t / 2.0, -h).c(t / 2.0, -h * 0.1, w * 0.25, t / 2.0 - h * 0.05, w / 2.0, -t / 2.0).c(w * 0.75, t / 2.0 - h * 0.05, w - t / 2.0, -h * 0.1, w - t / 2.0, -h);
            stroke = Some(t);
            (w, h)
        }
        "bar" => {
            let (w, h) = (0.32 * em, 0.05 * em);
            pen.rect(0.0, -h, w, h);
            (w, h)
        }
        "vec" => {
            let (w, h) = (0.38 * em, 0.17 * em);
            arrow_into(&mut pen, w, h, 0.045 * em, 0.13 * em, true);
            (w, h)
        }
        _ => {
            let r = 0.08 * em;
            let t = 0.038 * em;
            pen.circle(r + t / 2.0, -r - t / 2.0, r);
            stroke = Some(t);
            (2.0 * r + t, 2.0 * r + t)
        }
    };
    AccentShape { width, height, cmds: pen.take(), stroke }
}

/// A horizontal arrow `width` wide and `height` tall in a frame whose bottom is at 0: a shaft `shaft` thick and a
/// head `head` long, pointing right or left.
fn arrow_into(pen: &mut Pen, width: f32, height: f32, shaft: f32, head: f32, right: bool) {
    let mid = -height / 2.0;
    let mut points = vec![
        (0.0, mid - shaft / 2.0),
        (width - head * 0.55, mid - shaft / 2.0),
        (width - head, -height),
        (width, mid),
        (width - head, 0.0),
        (width - head * 0.55, mid + shaft / 2.0),
        (0.0, mid + shaft / 2.0),
    ];
    if !right {
        points.iter_mut().for_each(|p| p.0 = width - p.0);
    }
    pen.polygon(&points);
}

/// An arrow over (or under) something `width` wide: its height and its outline, bottom at 0.
pub(crate) fn wide_arrow(width: f32, em: f32, right: bool) -> (f32, Vec<PathCmd>) {
    let height = 0.24 * em;
    let mut pen = Pen::default();
    arrow_into(&mut pen, width.max(0.5 * em), height, 0.05 * em, 0.2 * em, right);
    (height, pen.take())
}

/// A brace laid on its side over (pointing up) or under (pointing down) something `width` wide: its height, and
/// its outline from its top left.
pub(crate) fn wide_brace(width: f32, em: f32, over: bool) -> (f32, Vec<PathCmd>) {
    let height = (0.2 * em + 0.02 * width).min(0.4 * em);
    let thick = 0.07 * em;
    let upright = brace(width, height, thick, 0.03 * em);
    let upright = if over { upright } else { mirrored(upright, height) };
    (height, transposed(upright))
}

/// A displayed integral: its width, how far right of its foot its top leans (its superscript goes that much further
/// right than its subscript), the outline of its signs from their top left, and the ring of a contour integral with
/// the width it is stroked at.
pub(crate) struct Integral {
    pub width: f32,
    pub lean: f32,
    pub signs: Vec<PathCmd>,
    pub ring: Option<(Vec<PathCmd>, f32)>,
}

/// A cubic piece of a stroke, with the half width of the stroke at its start and end.
struct StrokePiece {
    points: [(f32, f32); 4],
    from: f32,
    to: f32,
}

/// The middle line of an integral sign, in ems across and fractions of its height down: from the ball at its top
/// right, over its top, down its stem and round to the ball at its foot.
const INTEGRAL_STROKE: [StrokePiece; 5] = [
    StrokePiece { points: [(0.86, 0.0743), (0.86, 0.0338), (0.79, 0.0135), (0.70, 0.0135)], from: 0.08, to: 0.022 },
    StrokePiece { points: [(0.70, 0.0135), (0.61, 0.0135), (0.55, 0.0991), (0.53, 0.2027)], from: 0.022, to: 0.054 },
    StrokePiece { points: [(0.53, 0.2027), (0.513, 0.3018), (0.437, 0.6982), (0.42, 0.7973)], from: 0.054, to: 0.054 },
    StrokePiece { points: [(0.42, 0.7973), (0.40, 0.9009), (0.34, 0.9865), (0.25, 0.9865)], from: 0.054, to: 0.022 },
    StrokePiece { points: [(0.25, 0.9865), (0.16, 0.9865), (0.09, 0.9662), (0.09, 0.9257)], from: 0.022, to: 0.08 },
];

/// A point of a stroke's middle line: where it is, which way the line runs there, and half the stroke's width.
struct StrokeStep {
    at: (f32, f32),
    along: (f32, f32),
    half: f32,
}
/// How wide one sign is, with the space after it, and how far the next of a double or triple integral stands.
const INTEGRAL_WIDTH: f32 = 1.0;
const INTEGRAL_APART: f32 = 0.4;
const INTEGRAL_LEAN: f32 = 0.42;

/// `count` integral signs `height` tall side by side (∫, ∬, ∭), with a ring across them where `contour` (∮, ∯, ∰).
/// The strokes thin out from the balls at their ends and swell along the stem, as a face draws them.
pub(crate) fn integral(count: usize, contour: bool, height: f32, em: f32) -> Integral {
    let cubic = |p: &[(f32, f32); 4], u: f32| {
        let v = 1.0 - u;
        let (a, b, c, d) = (v * v * v, 3.0 * v * v * u, 3.0 * v * u * u, u * u * u);
        let point = (a * p[0].0 + b * p[1].0 + c * p[2].0 + d * p[3].0, a * p[0].1 + b * p[1].1 + c * p[2].1 + d * p[3].1);
        let (da, db, dc) = (3.0 * v * v, 6.0 * v * u, 3.0 * u * u);
        let slope = (
            da * (p[1].0 - p[0].0) + db * (p[2].0 - p[1].0) + dc * (p[3].0 - p[2].0),
            da * (p[1].1 - p[0].1) + db * (p[2].1 - p[1].1) + dc * (p[3].1 - p[2].1),
        );
        (point, slope)
    };
    // The middle line in points, with its direction and the stroke's half width at each step.
    let mut line: Vec<StrokeStep> = Vec::new();
    for (i, piece) in INTEGRAL_STROKE.iter().enumerate() {
        let points = piece.points.map(|(x, y)| (x * em, y * height));
        let steps = if i == 2 { 4 } else { 12 };
        for step in 0..=steps {
            if i > 0 && step == 0 {
                continue;
            }
            let u = step as f32 / steps as f32;
            let (at, (dx, dy)) = cubic(&points, u);
            let length = (dx * dx + dy * dy).sqrt().max(1e-6);
            // The balls fall away fast; the rest changes evenly.
            let t = match i {
                0 => 1.0 - (1.0 - u).powf(2.5),
                4 => u.powf(2.5),
                _ => u * u * (3.0 - 2.0 * u),
            };
            let swell = if i == 2 { 0.004 * (std::f32::consts::PI * u).sin() } else { 0.0 };
            let half = (piece.from + (piece.to - piece.from) * t + swell) * em;
            line.push(StrokeStep { at, along: (dx / length, dy / length), half });
        }
    }
    let side = |step: &StrokeStep, sign: f32| (step.at.0 - step.along.1 * step.half * sign, step.at.1 + step.along.0 * step.half * sign);
    // A round end: half a circle about the end of the line, ahead of it (`out` 1) or behind it (-1).
    let cap = |step: &StrokeStep, out: f32| {
        (1..8)
            .map(|k| {
                let angle = std::f32::consts::PI * k as f32 / 8.0;
                let (c, s) = (angle.cos(), angle.sin());
                let (dx, dy) = step.along;
                (step.at.0 + step.half * (-dy * c + dx * s * out), step.at.1 + step.half * (dx * c + dy * s * out))
            })
            .collect::<Vec<_>>()
    };
    let mut outline: Vec<(f32, f32)> = line.iter().map(|step| side(step, 1.0)).collect();
    if let (Some(first), Some(last)) = (line.first(), line.last()) {
        outline.extend(cap(last, 1.0));
        outline.extend(line.iter().rev().map(|step| side(step, -1.0)));
        outline.extend(cap(first, -1.0).into_iter().rev());
    }
    let mut pen = Pen::default();
    let apart = INTEGRAL_APART * em;
    for k in 0..count {
        let shifted: Vec<(f32, f32)> = outline.iter().map(|&(x, y)| (x + k as f32 * apart, y)).collect();
        pen.polygon(&shifted);
    }
    let signs = pen.take();
    let ring = contour.then(|| {
        let (cx, cy) = (0.475 * em + (count - 1) as f32 * apart / 2.0, height / 2.0);
        let (rx, ry) = (0.2 * em + (count - 1) as f32 * apart / 2.0, 0.2 * em);
        let (kx, ky) = (0.5523 * rx, 0.5523 * ry);
        let mut ring = Pen::default();
        ring.m(cx + rx, cy)
            .c(cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry)
            .c(cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy)
            .c(cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry)
            .c(cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy)
            .z();
        (ring.take(), 0.045 * em)
    });
    Integral { width: INTEGRAL_WIDTH * em + (count - 1) as f32 * apart, lean: INTEGRAL_LEAN * em, signs, ring }
}
