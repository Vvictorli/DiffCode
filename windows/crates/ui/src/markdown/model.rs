//! What rendered Markdown is made of between reading the text and drawing it: the colours and measures, how each
//! source line looks, and the runs of its text with what is known of each.
//!
//! The text shown is always the source itself: a run is a byte range of the document, drawn as it is or not drawn
//! (a marker the caret is not in), or standing for something drawn in its place (a picture, a table).

use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use crate::core::syntax::TokenKind;
use crate::geom::{Color, Size};
use crate::paint::{Font, Weight};
use crate::theme::Theme;

/// The colours rendered Markdown is drawn in, taken from the scheme in use.
#[derive(Clone, Debug, PartialEq)]
pub struct MdTheme {
    pub dark: bool,
    pub background: Color,
    pub text: Color,
    pub secondary: Color,
    pub tertiary: Color,
    pub accent: Color,
    /// Behind a code block, and behind code in a line.
    pub code_background: Color,
    pub chip_background: Color,
    pub border: Color,
    pub hairline: Color,
    pub quote_bar: Color,
    pub table_header: Color,
    pub table_stripe: Color,
    pub selection: Color,
    /// In `TokenKind` order.
    pub syntax: [Color; TokenKind::COUNT],
    /// The bars beside what changed, as in the diff.
    pub added: Color,
    pub modified: Color,
    pub deleted: Color,
    pub search_match: Color,
    pub search_current: Color,
    /// Behind text HTML marks (`<mark>`).
    pub mark: Color,
}

impl MdTheme {
    pub fn of(theme: &Theme) -> MdTheme {
        let dark = theme.dark;
        let text = theme.canvas.text;
        let a = |on_dark: f32, on_light: f32| text.with_alpha(if dark { on_dark } else { on_light });
        MdTheme {
            dark,
            background: theme.canvas.background,
            text,
            secondary: theme.text2,
            tertiary: theme.text3,
            accent: theme.accent,
            code_background: a(0.065, 0.045),
            chip_background: a(0.11, 0.075),
            border: a(0.16, 0.14),
            hairline: a(0.11, 0.1),
            quote_bar: a(0.22, 0.18),
            table_header: a(0.07, 0.05),
            table_stripe: a(0.03, 0.022),
            selection: theme.canvas.selection,
            syntax: theme.canvas.syntax,
            added: theme.canvas.added_mark,
            modified: theme.canvas.modified_mark,
            deleted: theme.canvas.deleted_mark,
            search_match: theme.canvas.search_match,
            search_current: theme.canvas.search_current,
            mark: Color::hexa(0xFFD60A, if dark { 0.3 } else { 0.4 }),
        }
    }
}

/// The faces and measures of rendered Markdown, all derived from one size.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MdMetrics {
    /// The size of running text.
    pub base: f32,
    pub body: Font,
    pub mono: Font,
    /// The height of a line of running text, of a line of code, and of an empty line between blocks.
    pub line_height: f32,
    pub code_line_height: f32,
    pub blank_height: f32,
    /// How far a list item's text stands from its marker's left edge, and a quote's from its bar.
    pub list_indent: f32,
    pub quote_indent: f32,
    /// The padding inside a code block: at its sides, and above and below (the height of a hidden fence).
    pub code_padding: f32,
    pub fence_height: f32,
    /// The widest the text gets, however wide the view is.
    pub max_width: f32,
}

impl MdMetrics {
    /// From the size code is shown at: running text is a little larger.
    pub fn new(code_size: f32) -> MdMetrics {
        let base = (code_size + 3.0).round();
        let mono = Font::mono((base * 0.87).round());
        MdMetrics {
            base,
            body: Font::ui(base),
            mono,
            line_height: (base * 1.62).round(),
            code_line_height: (mono.size * 1.55).round(),
            blank_height: (base * 0.9).round(),
            list_indent: (base * 1.7).round(),
            quote_indent: (base * 1.15).round(),
            code_padding: (base * 0.85).round(),
            fence_height: (base * 0.65).round(),
            max_width: (base * 54.0).round(),
        }
    }

    pub fn heading_size(&self, level: usize) -> f32 {
        const FACTORS: [f32; 6] = [1.85, 1.5, 1.25, 1.1, 1.0, 0.92];
        (self.base * FACTORS[level.clamp(1, 6) - 1]).round()
    }

    pub fn heading_font(&self, level: usize) -> Font {
        Font::ui(self.heading_size(level)).weight(if level <= 2 { Weight::Bold } else { Weight::Semibold })
    }

    pub fn heading_line_height(&self, level: usize) -> f32 {
        (self.heading_size(level) * 1.4).round()
    }
}

/// What of the source is shown as written: the things the selection lies inside.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Reveal {
    pub selection: Option<Range<usize>>,
    /// The selection is where text is typed, not a match Find shows: a table it is in stays a table, and the cell it
    /// is in shows as written (#42).
    pub editing: bool,
    /// Everything inside shows as written, whatever is selected: the cell of a table being edited.
    pub whole: Option<Range<usize>>,
}

impl Reveal {
    pub fn at(selection: Range<usize>) -> Reveal {
        Reveal { selection: Some(selection), ..Reveal::default() }
    }

    /// The selection of the page being typed in.
    pub fn editing(selection: Range<usize>) -> Reveal {
        Reveal { selection: Some(selection), editing: true, whole: None }
    }

    /// All of `range` as written.
    pub fn whole(range: Range<usize>) -> Reveal {
        Reveal { selection: None, editing: false, whole: Some(range) }
    }

    /// Whether the selection lies inside `range`, its ends included (or `range` inside what shows whole).
    pub fn shows(&self, range: &Range<usize>) -> bool {
        self.whole.as_ref().is_some_and(|w| w.start <= range.start && range.end <= w.end)
            || self.selection.as_ref().is_some_and(|s| range.start <= s.start && s.end <= range.end)
    }
}

/// What stands in the margin before a list item.
#[derive(Clone, Debug, PartialEq)]
pub enum Marker {
    /// A bullet, by how deep its list is.
    Bullet(usize),
    Number(String),
    Task { checked: bool },
}

/// Lines next to each other with the same panel share one background.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Panel {
    Code(usize),
    Table(usize),
    Html(usize),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum LineAlign {
    #[default]
    Left,
    Center,
    Right,
}

/// How one source line is laid out and what is drawn around its text.
#[derive(Clone, Debug, PartialEq)]
pub struct LineLook {
    /// The height of each of its visual rows.
    pub height: f32,
    /// The face the rows' baseline is placed for (the line's own, whatever its runs are drawn in).
    pub font: Font,
    /// Room above its first row and below its last, inside the line's own background.
    pub space_before: f32,
    pub space_after: f32,
    /// Room above all of that, outside the background: the line starts something new right under something else.
    pub gap_before: f32,
    /// How many of its quote bars carry on from the line above, through that room.
    pub quote_bars_above: usize,
    /// Where its text starts, and how much is kept free at both sides inside that (a panel's padding).
    pub indent: f32,
    pub padding: f32,
    /// The left edges of the quote bars it stands behind.
    pub quote_bars: Vec<f32>,
    pub marker: Option<Marker>,
    /// The left edge of the marker's column.
    pub marker_x: f32,
    pub panel: Option<Panel>,
    /// The left edge of the panel.
    pub panel_x: f32,
    /// A hairline under the line (the two largest headings).
    pub underline: bool,
    /// A rule across the line, in the place of its text.
    pub rule: bool,
    /// The line shows nothing of its own: its markers are hidden and it takes `height` and no more.
    pub collapsed: bool,
    pub align: LineAlign,
    /// The next source line flows on from this one, a space between them (inside rendered HTML).
    pub joins_next: bool,
    /// What the block of source this line closes makes, drawn under it while it is typed in (#42): its formula or
    /// its diagram.
    pub preview: Option<BoxContent>,
}

impl LineLook {
    pub fn new(height: f32, font: Font) -> LineLook {
        LineLook {
            height,
            font,
            space_before: 0.0,
            space_after: 0.0,
            gap_before: 0.0,
            quote_bars_above: 0,
            indent: 0.0,
            padding: 0.0,
            quote_bars: Vec::new(),
            marker: None,
            marker_x: 0.0,
            panel: None,
            panel_x: 0.0,
            underline: false,
            rule: false,
            collapsed: false,
            align: LineAlign::Left,
            joins_next: false,
            preview: None,
        }
    }
}

/// Something drawn in the place of a run of the source.
#[derive(Clone, Debug, PartialEq)]
pub enum BoxContent {
    /// Nothing: a little room (where the markers of code in a line are hidden).
    Spacer,
    /// A picture file on this computer.
    Image(PathBuf),
    /// A picture that is not shown (it is on the network, or missing): what it is called.
    Placeholder(String),
    /// A badge whose address says what it shows, so it is drawn without asking the network. `color` is 0xRRGGBB.
    Badge { label: String, message: String, color: u32 },
    /// An index into the document's tables. Its size is found when the line is laid out.
    Table(usize),
    /// A formula (#42): TeX, set when the line is laid out; `display` for one shown on its own, a block of its own
    /// (`block`) as wide as the column with the formula in the middle.
    Math { tex: Arc<str>, display: bool, block: bool },
    /// A Mermaid diagram's source (#42), laid out when the line is, as wide as the column.
    Diagram(Arc<str>),
}

#[derive(Clone, Debug, PartialEq)]
pub struct MdBox {
    pub content: BoxContent,
    pub size: Size,
}

impl MdBox {
    /// How far below the baseline it reaches: a small one sits in the line as a word does, a picture stands on it.
    pub fn descent(&self) -> f32 {
        match self.content {
            BoxContent::Badge { .. } | BoxContent::Placeholder(_) => 5.0,
            _ => 0.0,
        }
    }
}

/// What is known of a run of the source.
#[derive(Clone, Debug, PartialEq)]
pub struct Attrs {
    pub font: Font,
    pub color: Color,
    /// Takes no room: a marker the caret is not in.
    pub hidden: bool,
    /// Stands for something drawn in its place. The run is then one character; what follows of it is hidden.
    pub boxed: Option<MdBox>,
    /// A rounded background behind it: code in a line, a key.
    pub chip: bool,
    /// Where a link leads.
    pub link: Option<Arc<str>>,
    pub strike: bool,
    pub underline: bool,
    /// A marker pen's background (`<mark>`).
    pub marked: bool,
    /// Raised (positive) or lowered from the baseline.
    pub rise: f32,
}

impl Attrs {
    pub fn plain(font: Font, color: Color) -> Attrs {
        Attrs { font, color, hidden: false, boxed: None, chip: false, link: None, strike: false, underline: false, marked: false, rise: 0.0 }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Run {
    /// Bytes of the document.
    pub range: Range<usize>,
    pub attrs: Attrs,
}

/// The runs of a stretch of the source (a line, a table cell): in order, touching, covering all of it.
#[derive(Clone, Debug, PartialEq)]
pub struct Runs {
    pub runs: Vec<Run>,
}

impl Runs {
    /// One run over `range` (none when it is empty).
    pub fn new(range: Range<usize>, attrs: Attrs) -> Runs {
        Runs { runs: if range.is_empty() { Vec::new() } else { vec![Run { range, attrs }] } }
    }

    pub fn range(&self) -> Range<usize> {
        match (self.runs.first(), self.runs.last()) {
            (Some(first), Some(last)) => first.range.start..last.range.end,
            _ => 0..0,
        }
    }

    /// Makes `offset` a boundary between two runs, if it is inside one.
    fn split(&mut self, offset: usize) {
        let Some(i) = self.runs.iter().position(|r| r.range.start < offset && offset < r.range.end) else { return };
        let mut tail = self.runs[i].clone();
        tail.range.start = offset;
        self.runs[i].range.end = offset;
        self.runs.insert(i + 1, tail);
    }

    /// Changes what is known of the part of `range` that these runs cover. Offsets are on character boundaries.
    pub fn apply(&mut self, range: Range<usize>, mut change: impl FnMut(&mut Attrs)) {
        let whole = self.range();
        let range = range.start.max(whole.start)..range.end.min(whole.end);
        if range.start >= range.end {
            return;
        }
        self.split(range.start);
        self.split(range.end);
        for run in &mut self.runs {
            if run.range.start >= range.start && run.range.end <= range.end {
                change(&mut run.attrs);
            }
        }
    }

    /// What is known at `offset`.
    pub fn at(&self, offset: usize) -> Option<&Attrs> {
        self.runs.iter().find(|r| r.range.contains(&offset)).map(|r| &r.attrs)
    }
}

/// A source line ready to be laid out.
#[derive(Clone, Debug, PartialEq)]
pub struct StyledLine {
    pub look: LineLook,
    /// Covers the whole line (without its line break); empty for an empty line.
    pub runs: Runs,
}

/// The pictures of a document: where a reference leads, and how large the picture is.
pub trait Pictures {
    /// The file a reference names, if it is a file on this computer that exists.
    fn resolve(&mut self, reference: &str) -> Option<PathBuf>;
    /// The picture's size in points.
    fn size(&mut self, path: &Path) -> Option<Size>;
}

/// How wide a piece of text is in a face.
pub trait Measure {
    fn text_width(&mut self, text: &str, font: Font) -> f32;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn runs_split_where_a_change_starts_and_ends() {
        let plain = Attrs::plain(Font::ui(15.0), Color::hex(0));
        let mut runs = Runs::new(10..20, plain.clone());
        runs.apply(12..15, |a| a.hidden = true);
        runs.apply(14..30, |a| a.chip = true);
        let seen: Vec<(Range<usize>, bool, bool)> = runs.runs.iter().map(|r| (r.range.clone(), r.attrs.hidden, r.attrs.chip)).collect();
        assert_eq!(seen, vec![(10..12, false, false), (12..14, true, false), (14..15, true, true), (15..20, false, true)]);
        assert_eq!(runs.range(), 10..20);
        // Outside what the runs cover, nothing happens.
        runs.apply(0..5, |a| a.strike = true);
        assert!(runs.runs.iter().all(|r| !r.attrs.strike));
        assert!(Runs::new(4..4, plain).runs.is_empty());
    }

    #[test]
    fn a_selection_shows_what_it_lies_inside() {
        let reveal = Reveal::at(5..8);
        assert!(reveal.shows(&(5..8)));
        assert!(reveal.shows(&(0..20)));
        assert!(!reveal.shows(&(6..20)));
        assert!(!Reveal::default().shows(&(0..100)));
    }
}
