//! Formulas and diagrams on the Markdown page (#42): TeX and Mermaid set when the line they stand in is laid out,
//! and drawn in its place. What cannot be set is shown as written, with why.

use std::fmt;
use std::sync::Arc;

use super::diagram::{self, DiagramMeasure};
use super::math::{self, MathCache, MathText};
use super::model::{BoxContent, MdTheme};
use crate::core::lang::l;
use crate::core::math::MathLayout;
use crate::core::mermaid::{self, Diagram, DiagramError};
use crate::geom::{Color, Point, Rect, Size};
use crate::paint::{Backend, Font, TextRequest, TextStyle};
use crate::ui::Ui;

/// How much larger a formula is set than the text around it: math faces look small beside interface text.
pub const MATH_SCALE: f32 = 1.12;
/// The smallest a formula on its own is set to fit the column, as a part of its size.
const MIN_FIT: f32 = 0.55;
/// Room around what could not be set.
const ERROR_PADDING: f32 = 10.0;
const ERROR_FONT: f32 = 12.0;

pub enum FigureKind {
    /// A formula, the left end of its baseline at `origin` from the figure's top left; a tag at the right end.
    Math { layout: MathLayout, origin: Point },
    /// A diagram with its top left at `x` (it is in the middle of the column), every length times `scale`.
    Diagram { diagram: Diagram, x: f32, scale: f32 },
    /// What could not be set: why, and the source as written (`$…$` in a line, the lines of a block).
    Error { message: String, source: String, block: bool },
}

/// A formula or a diagram, laid out.
pub struct Figure {
    pub kind: FigureKind,
    pub size: Size,
    /// How far below the baseline it reaches: a formula in a line sits on the line's baseline as its text does.
    pub descent: f32,
}

impl fmt::Debug for Figure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let kind = match self.kind {
            FigureKind::Math { .. } => "math",
            FigureKind::Diagram { .. } => "diagram",
            FigureKind::Error { .. } => "error",
        };
        write!(f, "Figure({kind}, {}×{})", self.size.w, self.size.h)
    }
}

fn red(theme: &MdTheme) -> Color {
    if theme.dark {
        Color::hex(0xFF6B6B)
    } else {
        Color::hex(0xD12F2F)
    }
}

fn request(text: &str, font: Font) -> TextRequest {
    TextRequest { text: Arc::from(text), style: TextStyle::new(font), runs: Vec::new(), bold_ranges: Vec::new() }
}

impl Figure {
    /// Lays out what `content` stands for: `font` is that of the text around it, `mono` the page's code face and
    /// `width` the column's. `None` for a box that is not a formula or a diagram.
    pub fn lay_out(content: &BoxContent, font: Font, mono: Font, width: f32, backend: &dyn Backend, cache: &mut MathCache) -> Option<Figure> {
        match content {
            BoxContent::Math { tex, display, block } => Some(Self::formula(tex, *display, *block, font, mono, width, backend, cache)),
            BoxContent::Diagram(source) => Some(Self::diagram(source, font, mono, width, backend)),
            _ => None,
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn formula(tex: &str, display: bool, block: bool, font: Font, mono: Font, width: f32, backend: &dyn Backend, cache: &mut MathCache) -> Figure {
        let size = font.size * MATH_SCALE;
        let mut text = MathText::new(backend, cache);
        let mut layout = match text.layout_tex(tex, display, size) {
            Ok(layout) => layout,
            Err(error) => return Self::error(error.message, tex, block, font, mono, width, backend),
        };
        if !block {
            let (ascent, descent) = (layout.ascent, layout.descent);
            return Figure { size: Size::new(layout.width, ascent + descent), descent, kind: FigureKind::Math { layout, origin: Point::new(0.0, ascent) } };
        }
        // On its own: in the middle of the column with its tag at the right end (room for one each side keeps it in
        // the middle), set smaller when it is wider than the column.
        let room = |layout: &MathLayout| layout.width + layout.tag.as_ref().map_or(0.0, |tag| 2.0 * (tag.width + size));
        if room(&layout) > width && room(&layout) > 0.0 {
            let smaller = size * (width / room(&layout)).max(MIN_FIT);
            if let Ok(again) = text.layout_tex(tex, display, smaller) {
                layout = again;
            }
        }
        let ascent = layout.tag.as_ref().map_or(layout.ascent, |tag| tag.ascent.max(layout.ascent));
        let descent = layout.tag.as_ref().map_or(layout.descent, |tag| tag.descent.max(layout.descent));
        let w = width.max(layout.width);
        let x = ((w - layout.width) / 2.0).max(0.0).round();
        Figure { size: Size::new(w, (ascent + descent).ceil()), descent: 0.0, kind: FigureKind::Math { layout, origin: Point::new(x, ascent) } }
    }

    fn diagram(source: &str, font: Font, mono: Font, width: f32, backend: &dyn Backend) -> Figure {
        let mut measure = DiagramMeasure { backend };
        match mermaid::layout(source, diagram::font_size(font.size), &mut measure) {
            Ok(diagram) => {
                let scale = if diagram.width > width && diagram.width > 0.0 { width / diagram.width } else { 1.0 };
                let x = ((width - diagram.width * scale) / 2.0).max(0.0).round();
                let size = Size::new(width.max(diagram.width * scale), (diagram.height * scale).ceil());
                Figure { size, descent: 0.0, kind: FigureKind::Diagram { diagram, x, scale } }
            }
            Err(DiagramError::Unsupported(kind)) => {
                let message = if kind.is_empty() {
                    l("Not a kind of Mermaid diagram DiffCode draws", "不是 DiffCode 能画的 Mermaid 图").to_string()
                } else {
                    format!("{} {kind}", l("DiffCode doesn't draw this kind of Mermaid diagram yet:", "DiffCode 暂不支持这种 Mermaid 图："))
                };
                Self::error(message, source, true, font, mono, width, backend)
            }
            Err(DiagramError::Parse { message, line }) => {
                let message = format!("{message} ({})", l(&format!("line {line}"), &format!("第 {line} 行")));
                Self::error(message, source, true, font, mono, width, backend)
            }
        }
    }

    /// What could not be set, shown as written: in a line, the TeX between its dollars; on its own, a box with why
    /// over the source.
    fn error(message: String, source: &str, block: bool, font: Font, mono: Font, width: f32, backend: &dyn Backend) -> Figure {
        if !block {
            let face = mono.size((font.size * 0.88).round());
            let shown = format!("${source}$");
            let layout = backend.layout(&request(&shown, face));
            let metrics = backend.metrics(face);
            let size = Size::new(layout.size().w + 8.0, (metrics.ascent + metrics.descent + 4.0).ceil());
            return Figure { size, descent: metrics.descent + 2.0, kind: FigureKind::Error { message, source: shown, block } };
        }
        let lines = source.lines().count().max(1) as f32;
        let height = ERROR_PADDING * 2.0 + ERROR_FONT * 1.5 + 4.0 + lines * (mono.size * 1.5).round();
        Figure { size: Size::new(width, height.ceil()), descent: 0.0, kind: FigureKind::Error { message, source: source.to_string(), block } }
    }
}

/// Draws `figure` in `rect`, where its line laid it out.
pub fn draw(ui: &mut Ui, figure: &Figure, rect: Rect, theme: &MdTheme, mono: Font, cache: &mut MathCache) {
    if !ui.is_visible(&rect) {
        return;
    }
    match &figure.kind {
        FigureKind::Math { layout, origin } => {
            let mut text = MathText::new(ui.backend, cache);
            let baseline = Point::new(rect.x + origin.x, rect.y + origin.y);
            math::draw(ui.painter, &mut text, layout, baseline, theme.text);
            if let Some(tag) = &layout.tag {
                math::draw(ui.painter, &mut text, tag, Point::new(rect.right() - tag.width, baseline.y), theme.text);
            }
        }
        FigureKind::Diagram { diagram, x, scale } => {
            diagram::draw(ui.painter, ui.backend, diagram, Point::new(rect.x + x, rect.y), *scale, &diagram::theme(theme));
        }
        FigureKind::Error { message, source, block: false } => {
            let _ = message;
            ui.round(rect, 4.0, theme.chip_background);
            let face = mono.size(((rect.h - 4.0) / 1.25).round().max(8.0));
            let layout = ui.text_layout(source, TextStyle::new(face));
            let y = rect.y + ((rect.h - layout.size().h) / 2.0).round();
            ui.painter.text(layout.as_ref(), Point::new(rect.x + 4.0, y), red(theme));
        }
        FigureKind::Error { message, source, block: true } => {
            ui.round(rect, 6.0, theme.code_background);
            ui.painter.push_clip(rect);
            let left = rect.x + ERROR_PADDING;
            let room = Rect::new(left, rect.y + ERROR_PADDING, (rect.w - 2.0 * ERROR_PADDING).max(0.0), ERROR_FONT * 1.5);
            ui.label(room, message, Font::ui(ERROR_FONT), red(theme));
            let step = (mono.size * 1.5).round();
            let mut y = room.bottom() + 4.0;
            for line in source.lines() {
                if !line.is_empty() {
                    let layout = ui.text_layout(line, TextStyle::new(mono));
                    ui.painter.text(layout.as_ref(), Point::new(left, y + ((step - layout.size().h) / 2.0).round()), theme.secondary);
                }
                y += step;
            }
            ui.painter.pop_clip();
        }
    }
}
