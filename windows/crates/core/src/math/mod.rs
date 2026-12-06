//! TeX mathematics set natively, for the Markdown page: the part of TeX that KaTeX takes is read into a tree
//! (`parse`), set as TeX sets it into glyphs, rules and paths placed about a baseline (`layout`), or written as
//! MathML Core for the HTML export (`mathml`).
//!
//! Nothing here reads a font or draws: text is measured through `MathMeasure`, which the interface implements
//! over its own text layouts, and every other dimension is a fraction of the em, close to STIX Two Math's.
//! Delimiters, radicals and accents are paths sized to what they hold, so any face with the symbols will do.
//!
//! The Mac app has the same engine in Swift (`Sources/Dif/Core/Math*.swift`). Both are checked against
//! `Tests/Math/cases.txt`, which says what the parser makes of TeX in a printed tree, never in offsets.

mod layout;
mod mathml;
mod parse;
mod shapes;
mod symbols;
#[cfg(test)]
mod tests;

use std::ops::Range;

/// A face text of a formula is set in.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum MathFont {
    /// The math face, upright: symbols, operators, digits, function names and text, and letters in every
    /// alphabet when the face has the Mathematical Alphanumeric Symbols.
    Math,
    /// Italic letters where the math face has no Mathematical Alphanumeric Symbols, and `\textit`.
    Italic,
    /// Bold where the math face has no bold letters, and `\textbf`.
    Bold,
    BoldItalic,
}

/// What `MathMeasure` says of a piece of text: its advance, and the ascent and descent of the face it is set in.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct MathMetrics {
    pub width: f32,
    pub ascent: f32,
    pub descent: f32,
}

/// How the interface measures text for the layout.
pub trait MathMeasure {
    /// Width and the font's ascent and descent for `text` set in `font` at `size` points.
    fn measure(&mut self, text: &str, font: MathFont, size: f32) -> MathMetrics;
    /// Whether the math face has the Mathematical Alphanumeric Symbols (U+1D400…), so italic x is 𝑥.
    fn has_math_alphanumerics(&self) -> bool;
}

/// A step of a path, in points.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PathCmd {
    MoveTo(f32, f32),
    LineTo(f32, f32),
    /// A control point, then the end.
    QuadTo(f32, f32, f32, f32),
    /// Two control points, then the end.
    CubicTo(f32, f32, f32, f32, f32, f32),
    Close,
}

/// Something a formula draws, placed from the left end of its baseline with y growing downwards. A colour is
/// given only where `\color` gave one; None is the caller's text colour.
#[derive(Clone, Debug, PartialEq)]
pub enum MathItem {
    /// Text whose baseline starts at `x`, `y`.
    Glyphs { text: String, font: MathFont, size: f32, x: f32, y: f32, color: Option<u32> },
    /// A filled rectangle; `x`, `y` is its top left corner.
    Rule { x: f32, y: f32, w: f32, h: f32, color: Option<u32> },
    /// A shape, filled, or else stroked `stroke` points wide.
    Path { cmds: Vec<PathCmd>, fill: bool, stroke: f32, color: Option<u32> },
}

/// A formula laid out: how far it reaches right of, above and below the left end of its baseline, and what it draws.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct MathLayout {
    pub width: f32,
    pub ascent: f32,
    pub descent: f32,
    pub items: Vec<MathItem>,
    /// What `\tag{…}` gave a displayed formula, laid out on its own baseline for the caller to set at the right margin.
    pub tag: Option<Box<MathLayout>>,
}

/// Why TeX could not be read: its structure is broken (an unbalanced brace, `\left` without `\right`, a missing
/// argument). An unknown command is no error: it is drawn in red as its own name.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MathError {
    pub message: String,
    /// Bytes of the TeX.
    pub range: Range<usize>,
}

/// Lays out `tex`, displayed (`$$…$$`, a math block) or in a line (`$…$`), with its text at `size` points.
pub fn layout(tex: &str, display: bool, size: f32, measure: &mut dyn MathMeasure) -> Result<MathLayout, MathError> {
    let nodes = parse::parse(tex, display)?;
    Ok(layout::layout(&nodes, display, size, measure))
}

/// `tex` as MathML Core, for the HTML export: a `<math>` element with the TeX kept in an annotation.
pub fn to_mathml(tex: &str, display: bool) -> Result<String, MathError> {
    let nodes = parse::parse(tex, display)?;
    Ok(mathml::mathml(&nodes, tex, display))
}

impl PathCmd {
    fn shift(&mut self, dx: f32, dy: f32) {
        match self {
            PathCmd::MoveTo(x, y) | PathCmd::LineTo(x, y) => {
                *x += dx;
                *y += dy;
            }
            PathCmd::QuadTo(x1, y1, x, y) => {
                *x1 += dx;
                *y1 += dy;
                *x += dx;
                *y += dy;
            }
            PathCmd::CubicTo(x1, y1, x2, y2, x, y) => {
                *x1 += dx;
                *y1 += dy;
                *x2 += dx;
                *y2 += dy;
                *x += dx;
                *y += dy;
            }
            PathCmd::Close => {}
        }
    }
}

impl MathItem {
    fn shift(&mut self, dx: f32, dy: f32) {
        match self {
            MathItem::Glyphs { x, y, .. } | MathItem::Rule { x, y, .. } => {
                *x += dx;
                *y += dy;
            }
            MathItem::Path { cmds, .. } => cmds.iter_mut().for_each(|cmd| cmd.shift(dx, dy)),
        }
    }
}
