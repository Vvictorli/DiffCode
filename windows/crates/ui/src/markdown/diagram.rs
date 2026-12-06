//! Mermaid diagrams on the Markdown page: the engine's text measured in the interface face, its colours taken from
//! the page's, and its display list drawn with the page's painter (scaled down when the column is narrower).

use std::sync::Arc;

use super::model::MdTheme;
use crate::core::mermaid::{self, Align, Diagram, DiagramTheme, Geometry, Paint, PathOp, Shape, TextMeasure};
use crate::geom::{Color, Point, Rect};
use crate::paint::{Backend, Font, PathCmd, Placement, Painter, TextRequest, TextStyle, VectorPath, Weight};

/// Measures the engine's text in the interface face.
pub struct DiagramMeasure<'a> {
    pub backend: &'a dyn Backend,
}

impl TextMeasure for DiagramMeasure<'_> {
    fn measure(&mut self, text: &str, size: f32, bold: bool) -> (f32, f32) {
        let layout = self.backend.layout(&request(text, face(size, bold, false)));
        let size = layout.size();
        (size.w, size.h)
    }
}

fn face(size: f32, bold: bool, italic: bool) -> Font {
    let font = Font::ui(size).weight(if bold { Weight::Bold } else { Weight::Regular });
    if italic {
        font.italic()
    } else {
        font
    }
}

fn request(text: &str, font: Font) -> TextRequest {
    TextRequest { text: Arc::from(text), style: TextStyle::new(font), runs: Vec::new(), bold_ranges: Vec::new() }
}

/// The size diagram text is drawn at on a page whose running text is `body`.
pub fn font_size(body: f32) -> f32 {
    (body * 0.9 * 2.0).round() / 2.0
}

fn rgba(c: Color) -> u32 {
    let [r, g, b, a] = c.to_rgba8();
    (r as u32) << 24 | (g as u32) << 16 | (b as u32) << 8 | a as u32
}

/// The page's colours, as the roles of a diagram.
pub fn theme(md: &MdTheme) -> DiagramTheme {
    let dark = md.dark;
    let bg = md.background.with_alpha(1.0);
    let ink = |on_dark: f32, on_light: f32| rgba(md.text.with_alpha(if dark { on_dark } else { on_light }).over(bg));
    let yellow = Color::hex(0xFFD60A);
    let red = Color::hex(0xE5534B);
    DiagramTheme {
        background: rgba(bg),
        text: rgba(md.text),
        secondary_text: rgba(md.secondary),
        node_fill: ink(0.08, 0.045),
        node_stroke: ink(0.4, 0.38),
        edge: rgba(md.secondary),
        edge_label_background: rgba(bg),
        cluster_fill: rgba(md.text.with_alpha(if dark { 0.035 } else { 0.025 })),
        cluster_stroke: ink(0.22, 0.2),
        note_fill: rgba(yellow.with_alpha(if dark { 0.2 } else { 0.28 }).over(bg)),
        note_stroke: rgba(Color::hex(if dark { 0x8F7B32 } else { 0xD4AE3A })),
        note_text: rgba(md.text),
        actor_fill: ink(0.08, 0.045),
        actor_stroke: ink(0.4, 0.38),
        activation_fill: ink(0.16, 0.1),
        activation_stroke: ink(0.4, 0.38),
        grid: ink(0.13, 0.12),
        stripe: rgba(md.text.with_alpha(if dark { 0.035 } else { 0.03 })),
        done: ink(0.3, 0.25),
        active: rgba(md.accent.with_alpha(if dark { 0.55 } else { 0.4 }).over(bg)),
        critical: rgba(red.with_alpha(if dark { 0.75 } else { 0.6 }).over(bg)),
        series: if dark { mermaid::PALETTE_DARK.to_vec() } else { mermaid::PALETTE_LIGHT.to_vec() },
    }
}

/// Draws a laid-out diagram with its top left corner at `origin`, every length times `scale`.
pub fn draw(painter: &mut dyn Painter, backend: &dyn Backend, diagram: &Diagram, origin: Point, scale: f32, theme: &DiagramTheme) {
    for shape in &diagram.shapes {
        draw_shape(painter, backend, shape, origin, scale, theme);
    }
}

fn color(theme: &DiagramTheme, paint: Paint) -> Option<Color> {
    theme.paint(paint).map(Color::rgba).filter(|c| c.a > 0.0)
}

fn draw_shape(painter: &mut dyn Painter, backend: &dyn Backend, shape: &Shape, origin: Point, scale: f32, theme: &DiagramTheme) {
    let at = |p: mermaid::Point| Point::new(origin.x + p.x * scale, origin.y + p.y * scale);
    let fill = color(theme, shape.fill);
    let stroke = color(theme, shape.stroke).filter(|_| shape.stroke_width > 0.0);
    let width = (shape.stroke_width * scale).max(0.5);
    let dash: Vec<f32> = shape.dash.iter().map(|d| d * scale).collect();
    let dashed = dash.iter().any(|d| *d > 0.0);
    let placement = Placement { offset: origin, scale };
    match &shape.geometry {
        Geometry::Rect { rect, radius } => {
            let r = Rect::new(origin.x + rect.x * scale, origin.y + rect.y * scale, rect.w * scale, rect.h * scale);
            let corner = radius * scale;
            if let Some(c) = fill {
                if corner > 0.0 {
                    painter.fill_round_rect(r, corner, c);
                } else {
                    painter.fill_rect(r, c);
                }
            }
            if let Some(c) = stroke {
                if dashed {
                    stroke_dashed(painter, &rounded_rect_path(rect, *radius), placement, width, &dash, c);
                } else if corner > 0.0 {
                    painter.stroke_round_rect(r, corner, width, c);
                } else {
                    painter.stroke_rect(r, width, c);
                }
            }
        }
        Geometry::Ellipse { center, rx, ry } => {
            let c = at(*center);
            if let Some(f) = fill {
                painter.fill_ellipse(c, rx * scale, ry * scale, f);
            }
            if let Some(s) = stroke {
                if dashed {
                    let points: Vec<mermaid::Point> = (0..=64)
                        .map(|k| {
                            let a = k as f32 / 64.0 * std::f32::consts::TAU;
                            mermaid::Point::new(center.x + rx * a.cos(), center.y + ry * a.sin())
                        })
                        .collect();
                    stroke_dashed(painter, &[points], placement, width, &dash, s);
                } else {
                    painter.stroke_ellipse(c, rx * scale, ry * scale, width, s);
                }
            }
        }
        Geometry::Polygon(points) => {
            let mut path = VectorPath::new();
            for (i, p) in points.iter().enumerate() {
                if i == 0 {
                    path.move_to(p.x, p.y);
                } else {
                    path.line_to(p.x, p.y);
                }
            }
            path.close();
            if let Some(c) = fill {
                painter.fill_path(&path, placement, c);
            }
            if let Some(c) = stroke {
                if dashed {
                    let mut closed = points.clone();
                    closed.extend(points.first().copied());
                    stroke_dashed(painter, &[closed], placement, width, &dash, c);
                } else {
                    painter.stroke_path(&path, placement, width, c);
                }
            }
        }
        Geometry::Path(ops) => {
            let path = vector_path(ops);
            if let Some(c) = fill {
                painter.fill_path(&path, placement, c);
            }
            if let Some(c) = stroke {
                if dashed {
                    stroke_dashed(painter, &flatten(ops), placement, width, &dash, c);
                } else {
                    painter.stroke_path(&path, placement, width, c);
                }
            }
        }
        Geometry::Text(t) => {
            let Some(c) = fill else { return };
            let font = face(t.size * scale, t.bold, t.italic);
            let line_height = t.line_height * scale;
            for (i, line) in t.lines.iter().enumerate() {
                if line.is_empty() {
                    continue;
                }
                let layout = backend.layout(&request(line, font));
                let size = layout.size();
                let x = origin.x
                    + t.x * scale
                    - match t.align {
                        Align::Start => 0.0,
                        Align::Middle => size.w / 2.0,
                        Align::End => size.w,
                    };
                let y = origin.y + t.y * scale + i as f32 * line_height + (line_height - size.h) / 2.0;
                painter.text(layout.as_ref(), Point::new(x, y), c);
                if t.underline {
                    let baseline = y + layout.baseline() + 1.5 * scale;
                    painter.line(Point::new(x, baseline), Point::new(x + size.w, baseline), (scale).max(0.75), c);
                }
            }
        }
    }
}

fn vector_path(ops: &[PathOp]) -> VectorPath {
    let p = |q: mermaid::Point| Point::new(q.x, q.y);
    let mut path = VectorPath::new();
    for op in ops {
        path.cmds.push(match *op {
            PathOp::Move(a) => PathCmd::MoveTo(p(a)),
            PathOp::Line(a) => PathCmd::LineTo(p(a)),
            PathOp::Quad(c, a) => PathCmd::QuadTo(p(c), p(a)),
            PathOp::Cubic(c1, c2, a) => PathCmd::CubicTo(p(c1), p(c2), p(a)),
            PathOp::Close => PathCmd::Close,
        });
    }
    path
}

/// A rectangle's outline as runs of points, its corners rounded.
fn rounded_rect_path(r: &mermaid::Rect, radius: f32) -> Vec<Vec<mermaid::Point>> {
    let radius = radius.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
    let mut points = Vec::new();
    let corners = [
        (r.x + r.w - radius, r.y + radius, -90.0f32),
        (r.x + r.w - radius, r.y + r.h - radius, 0.0),
        (r.x + radius, r.y + r.h - radius, 90.0),
        (r.x + radius, r.y + radius, 180.0),
    ];
    for (cx, cy, start) in corners {
        for k in 0..=6 {
            let a = (start + 15.0 * k as f32).to_radians();
            points.push(mermaid::Point::new(cx + radius * a.cos(), cy + radius * a.sin()));
        }
    }
    points.extend(points.first().copied());
    vec![points]
}

/// A path as runs of points, its curves cut into short straight pieces.
pub fn flatten(ops: &[PathOp]) -> Vec<Vec<mermaid::Point>> {
    let mut runs: Vec<Vec<mermaid::Point>> = Vec::new();
    let mut current: Vec<mermaid::Point> = Vec::new();
    let mut start = mermaid::Point::default();
    let lerp = |a: mermaid::Point, b: mermaid::Point, t: f32| mermaid::Point::new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
    for op in ops {
        match *op {
            PathOp::Move(p) => {
                if current.len() > 1 {
                    runs.push(std::mem::take(&mut current));
                }
                current.clear();
                current.push(p);
                start = p;
            }
            PathOp::Line(p) => current.push(p),
            PathOp::Quad(c, p) => {
                let from = current.last().copied().unwrap_or(p);
                for k in 1..=12 {
                    let t = k as f32 / 12.0;
                    current.push(lerp(lerp(from, c, t), lerp(c, p, t), t));
                }
            }
            PathOp::Cubic(c1, c2, p) => {
                let from = current.last().copied().unwrap_or(p);
                for k in 1..=16 {
                    let t = k as f32 / 16.0;
                    let (a, b, c) = (lerp(from, c1, t), lerp(c1, c2, t), lerp(c2, p, t));
                    current.push(lerp(lerp(a, b, t), lerp(b, c, t), t));
                }
            }
            PathOp::Close => current.push(start),
        }
    }
    if current.len() > 1 {
        runs.push(current);
    }
    runs
}

/// The pieces of runs of points that a dash pattern (lengths on and off, in drawn units) leaves on.
pub fn dash_runs(runs: &[Vec<mermaid::Point>], scale: f32, pattern: &[f32]) -> Vec<Vec<mermaid::Point>> {
    let total: f32 = pattern.iter().sum();
    if total <= 0.0 {
        return runs.to_vec();
    }
    let mut out = Vec::new();
    for run in runs {
        let (mut index, mut left, mut on) = (0usize, pattern[0], true);
        let mut piece: Vec<mermaid::Point> = run.first().map(|p| vec![*p]).unwrap_or_default();
        for pair in run.windows(2) {
            let (mut a, b) = (pair[0], pair[1]);
            let mut length = (b.x - a.x).hypot(b.y - a.y) * scale;
            while length > 0.0 {
                let step = left.min(length);
                let t = step / length;
                let p = mermaid::Point::new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
                if on {
                    piece.push(p);
                }
                length -= step;
                left -= step;
                a = p;
                if left <= 1e-4 {
                    if on && piece.len() > 1 {
                        out.push(std::mem::take(&mut piece));
                    }
                    piece.clear();
                    on = !on;
                    index = (index + 1) % pattern.len();
                    left = pattern[index].max(0.01);
                    if on {
                        piece.push(a);
                    }
                }
            }
        }
        if on && piece.len() > 1 {
            out.push(piece);
        }
    }
    out
}

fn stroke_dashed(painter: &mut dyn Painter, runs: &[Vec<mermaid::Point>], placement: Placement, width: f32, dash: &[f32], color: Color) {
    let mut path = VectorPath::new();
    for piece in dash_runs(runs, placement.scale, dash) {
        for (i, p) in piece.iter().enumerate() {
            if i == 0 {
                path.move_to(p.x, p.y);
            } else {
                path.line_to(p.x, p.y);
            }
        }
    }
    if !path.cmds.is_empty() {
        painter.stroke_path(&path, placement, width, color);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dashes_follow_the_pattern() {
        let run = vec![vec![mermaid::Point::new(0.0, 0.0), mermaid::Point::new(10.0, 0.0), mermaid::Point::new(10.0, 10.0)]];
        let pieces = dash_runs(&run, 1.0, &[3.0, 1.0]);
        let lengths: Vec<f32> = pieces.iter().map(|p| p.windows(2).map(|w| (w[1].x - w[0].x).hypot(w[1].y - w[0].y)).sum()).collect();
        assert_eq!(pieces.len(), 5);
        assert!(lengths.iter().all(|l| (l - 3.0).abs() < 1e-3), "{lengths:?}");
        // A dash that turns the corner keeps both of its parts.
        assert_eq!(pieces[2].len(), 3);
        // Drawn at half the size, the pattern stays as long on the page and the dashes cover twice as much.
        assert_eq!(dash_runs(&run, 0.5, &[3.0, 1.0]).len(), 3);
    }

    #[test]
    fn curves_are_cut_into_pieces() {
        let ops = [
            PathOp::Move(mermaid::Point::new(0.0, 0.0)),
            PathOp::Cubic(mermaid::Point::new(0.0, 10.0), mermaid::Point::new(10.0, 10.0), mermaid::Point::new(10.0, 0.0)),
            PathOp::Move(mermaid::Point::new(20.0, 0.0)),
            PathOp::Line(mermaid::Point::new(30.0, 0.0)),
            PathOp::Close,
        ];
        let runs = flatten(&ops);
        assert_eq!(runs.len(), 2);
        assert_eq!(runs[0].len(), 17);
        assert_eq!(runs[0].last(), Some(&mermaid::Point::new(10.0, 0.0)));
        assert_eq!(runs[1], vec![mermaid::Point::new(20.0, 0.0), mermaid::Point::new(30.0, 0.0), mermaid::Point::new(20.0, 0.0)]);
    }

    #[test]
    fn the_page_colours_make_a_theme() {
        let theme = crate::theme::Theme::new(crate::theme_file::standard(), true, 13.0, 13.0);
        let md = MdTheme::of(&theme);
        let diagram = super::theme(&md);
        assert_eq!(diagram.background & 0xFF, 0xFF);
        assert_eq!(diagram.paint(Paint::Role(mermaid::Role::Text)), Some(rgba(md.text)));
        assert_eq!(diagram.paint(Paint::Rgb(0x123456)), Some(0x123456FF));
        assert!(!diagram.series.is_empty());
    }
}
