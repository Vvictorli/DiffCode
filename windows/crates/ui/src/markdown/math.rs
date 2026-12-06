//! Formulas on the Markdown page: TeX set by `core::math`, measured and drawn with the toolkit's own text layouts
//! in the backend's math face (`FontKind::Math`).

use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;

use crate::core::math::{self, MathFont, MathItem, MathLayout, MathMeasure, MathMetrics};
use crate::geom::{Color, Point, Rect};
use crate::paint::{Backend, Font, FontKind, Painter, PathCmd, Placement, TextLayout, TextRequest, TextStyle, VectorPath, Weight};

/// The layouts formulas were measured with, kept to draw them with and to measure the same text again.
#[derive(Default)]
pub struct MathCache {
    layouts: HashMap<Font, HashMap<Box<str>, (Rc<dyn TextLayout>, f32)>>,
    count: usize,
    /// Whether the math face has the Mathematical Alphanumeric Symbols, once asked.
    alphanumerics: Option<bool>,
}

impl MathCache {
    /// Pieces of text kept in all; past that everything is dropped and laid out again as it is needed.
    const LIMIT: usize = 20_000;

    /// Drops every layout, for when the faces change.
    pub fn clear(&mut self) {
        self.layouts.clear();
        self.count = 0;
        self.alphanumerics = None;
    }
}

/// The face a formula's text in `font` is drawn in at `size` points.
pub fn face(font: MathFont, size: f32) -> Font {
    let math = Font { kind: FontKind::Math, size, weight: Weight::Regular, italic: false };
    match font {
        MathFont::Math => math,
        MathFont::Italic => math.italic(),
        MathFont::Bold => math.weight(Weight::Bold),
        MathFont::BoldItalic => math.weight(Weight::Bold).italic(),
    }
}

/// Lays out and measures a formula's text through the backend, for `core::math::layout` and for `draw`.
pub struct MathText<'a> {
    backend: &'a dyn Backend,
    cache: &'a mut MathCache,
}

impl<'a> MathText<'a> {
    pub fn new(backend: &'a dyn Backend, cache: &'a mut MathCache) -> Self {
        let mut text = MathText { backend, cache };
        if text.cache.alphanumerics.is_none() {
            // A face without italic x draws what it draws for a character no face has. Italic π too: where no math
            // face is installed (Linux), the serif face found instead may have the Latin letters and not the Greek, and
            // a formula is then set in plain letters of an italic face, all alike, rather than with a box for π.
            let probe = face(MathFont::Math, 100.0);
            let missing = text.layout("\u{10FFFD}", probe).1;
            let present = ["𝑥", "𝜋"].iter().all(|probe_text| {
                let width = text.layout(probe_text, probe).1;
                width > 1.0 && (width - missing).abs() > 0.5
            });
            text.cache.alphanumerics = Some(present);
        }
        text
    }

    /// Lays out `tex` at `size` points, displayed or in a line.
    pub fn layout_tex(&mut self, tex: &str, display: bool, size: f32) -> Result<MathLayout, math::MathError> {
        math::layout(tex, display, size, self)
    }

    /// The layout of `text` in `font`, and its advance.
    fn layout(&mut self, text: &str, font: Font) -> (Rc<dyn TextLayout>, f32) {
        if let Some(found) = self.cache.layouts.get(&font).and_then(|by_text| by_text.get(text)) {
            return found.clone();
        }
        let request = TextRequest { text: Arc::from(text), style: TextStyle::new(font), runs: Vec::new(), bold_ranges: Vec::new() };
        let layout = self.backend.layout(&request);
        let width = layout.clusters(text).last().map_or(0.0, |end| end.1);
        if self.cache.count >= MathCache::LIMIT {
            self.cache.layouts.clear();
            self.cache.count = 0;
        }
        self.cache.count += 1;
        self.cache.layouts.entry(font).or_default().insert(text.into(), (layout.clone(), width));
        (layout, width)
    }
}

impl MathMeasure for MathText<'_> {
    fn measure(&mut self, text: &str, font: MathFont, size: f32) -> MathMetrics {
        let font = face(font, size);
        let width = self.layout(text, font).1;
        let metrics = self.backend.metrics(font);
        MathMetrics { width, ascent: metrics.ascent, descent: metrics.descent }
    }

    fn has_math_alphanumerics(&self) -> bool {
        self.cache.alphanumerics.unwrap_or(true)
    }
}

/// Draws `layout` with the left end of its baseline at `origin`, in `color` wherever the formula gives no colour of
/// its own. A tag (`layout.tag`) is the caller's to place and draw.
pub fn draw(painter: &mut dyn Painter, text: &mut MathText, layout: &MathLayout, origin: Point, color: Color) {
    let scale = painter.scale().max(1.0);
    let tint = |own: Option<u32>| own.map_or(color, |rgb| Color::hexa(rgb, color.a));
    for item in &layout.items {
        match item {
            MathItem::Glyphs { text: glyphs, font, size, x, y, color: own } => {
                let (laid, _) = text.layout(glyphs, face(*font, *size));
                let top = Point::new(origin.x + x, origin.y + y - laid.baseline());
                painter.text(laid.as_ref(), top, tint(*own));
            }
            MathItem::Rule { x, y, w, h, color: own } => {
                // Bars on whole device pixels, at least one thick, so they stay sharp.
                let top = ((origin.y + y) * scale).round() / scale;
                let height = (h * scale).round().max(1.0) / scale;
                painter.fill_rect(Rect::new(origin.x + x, top, *w, height), tint(*own));
            }
            MathItem::Path { cmds, fill, stroke, color: own } => {
                let point = |x: f32, y: f32| Point::new(x, y);
                let cmds = cmds
                    .iter()
                    .map(|cmd| match *cmd {
                        math::PathCmd::MoveTo(x, y) => PathCmd::MoveTo(point(x, y)),
                        math::PathCmd::LineTo(x, y) => PathCmd::LineTo(point(x, y)),
                        math::PathCmd::QuadTo(x1, y1, x, y) => PathCmd::QuadTo(point(x1, y1), point(x, y)),
                        math::PathCmd::CubicTo(x1, y1, x2, y2, x, y) => PathCmd::CubicTo(point(x1, y1), point(x2, y2), point(x, y)),
                        math::PathCmd::Close => PathCmd::Close,
                    })
                    .collect();
                let path = VectorPath { id: 0, cmds, even_odd: false };
                let at = Placement { offset: origin, scale: 1.0 };
                if *fill {
                    painter.fill_path(&path, at, tint(*own));
                } else {
                    painter.stroke_path(&path, at, *stroke, tint(*own));
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::markdown::layout::tests::FakeBackend;
    use crate::paint::ImageSource;

    /// Records what is drawn: text with its origin and colour, rectangles, and paths with whether they are filled.
    #[derive(Default)]
    struct Recorder {
        texts: Vec<(Point, Color)>,
        rects: Vec<Rect>,
        paths: Vec<bool>,
    }

    impl Painter for Recorder {
        fn scale(&self) -> f32 {
            2.0
        }
        fn fill_rect(&mut self, r: Rect, _: Color) {
            self.rects.push(r);
        }
        fn fill_round_rect(&mut self, _: Rect, _: f32, _: Color) {}
        fn stroke_rect(&mut self, _: Rect, _: f32, _: Color) {}
        fn stroke_round_rect(&mut self, _: Rect, _: f32, _: f32, _: Color) {}
        fn line(&mut self, _: Point, _: Point, _: f32, _: Color) {}
        fn dashed_line(&mut self, _: Point, _: Point, _: f32, _: f32, _: Color) {}
        fn fill_path(&mut self, _: &VectorPath, _: Placement, _: Color) {
            self.paths.push(true);
        }
        fn stroke_path(&mut self, _: &VectorPath, _: Placement, _: f32, _: Color) {
            self.paths.push(false);
        }
        fn fill_ellipse(&mut self, _: Point, _: f32, _: f32, _: Color) {}
        fn stroke_ellipse(&mut self, _: Point, _: f32, _: f32, _: f32, _: Color) {}
        fn text(&mut self, _: &dyn TextLayout, origin: Point, color: Color) {
            self.texts.push((origin, color));
        }
        fn image(&mut self, _: &ImageSource, _: Rect) {}
        fn shadow(&mut self, _: Rect, _: f32, _: f32, _: Color) {}
        fn push_clip(&mut self, _: Rect) {}
        fn pop_clip(&mut self) {}
    }

    #[test]
    fn formulas_are_measured_and_drawn_through_the_backend() {
        let backend = FakeBackend;
        let mut cache = MathCache::default();
        let mut text = MathText::new(&backend, &mut cache);
        let layout = text.layout_tex("\\frac{a}{b} + \\sqrt{x} \\color{red} y", true, 20.0).expect("the TeX is read");
        assert!(layout.width > 0.0 && layout.ascent > 0.0 && layout.descent > 0.0);
        let mut painter = Recorder::default();
        let ink = Color::hex(0x202020);
        draw(&mut painter, &mut text, &layout, Point::new(10.0, 50.0), ink);
        assert_eq!(painter.texts.len(), 5, "a, b, +, x and y");
        assert!(painter.texts[..4].iter().all(|(_, color)| *color == ink));
        assert_eq!(painter.texts[4].1, Color::hex(0xFF0000));
        // The fraction bar and the radical's bar, on whole device pixels.
        assert_eq!(painter.rects.len(), 2);
        for rect in &painter.rects {
            assert_eq!((rect.y * 2.0).fract(), 0.0);
            assert!(rect.h >= 0.5);
        }
        assert_eq!(painter.paths, vec![true], "the radical sign");
    }

    #[test]
    fn layouts_are_kept_and_dropped_past_the_limit() {
        let backend = FakeBackend;
        let mut cache = MathCache::default();
        {
            let mut text = MathText::new(&backend, &mut cache);
            text.layout_tex("x + y", false, 16.0).unwrap();
        }
        let kept = cache.count;
        assert!(kept > 0);
        {
            let mut text = MathText::new(&backend, &mut cache);
            text.layout_tex("x + y", false, 16.0).unwrap();
        }
        assert_eq!(cache.count, kept, "the same text is not laid out again");
        cache.clear();
        assert_eq!(cache.count, 0);
        assert!(cache.alphanumerics.is_none());
    }
}
