//! How each source line of a Markdown document looks: which markers hide, what is bold, what is a picture.
//!
//! Made over a text and read again whenever it changes. For every source line it gives the runs of its
//! characters and the look of the line, and a key that says both without making them: the layout keeps a line it
//! laid out for as long as its key stays the same, wherever the line has moved to.
//!
//! This follows `Sources/Dif/UI/MarkdownStyler.swift`, which sets the same things as attributes of the Mac's
//! text storage.

use std::collections::hash_map::DefaultHasher;
use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::ops::Range;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;

use super::layout::{LineSource, TableCell, TableCells};
use super::model::{Attrs, BoxContent, LineAlign, LineLook, Marker, MdBox, MdMetrics, MdTheme, Measure, Panel, Pictures, Reveal, Runs, StyledLine};
use crate::core::markdown::{Alignment, Flavor, HtmlTag, Line, LineKind, MarkdownDocument, Prefix, Span, SpanKind};
use crate::core::syntax::{self, Family, LanguageSpec, SyntaxSpan, TokenKind};
use crate::geom::{Color, Size};
use crate::paint::{Font, Weight};

// MARK: - Badges

/// What a badge's address says it shows (`https://img.shields.io/badge/label-message-colour`). `color` is 0xRRGGBB.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Badge {
    pub label: String,
    pub message: String,
    pub color: u32,
}

pub const BADGE_FONT: Font = Font::ui(11.0).weight(Weight::Medium);
pub const BADGE_HEIGHT: f32 = 20.0;
pub const BADGE_PADDING: f32 = 6.0;
/// The face a picture that is not shown is named in.
pub const PLACEHOLDER_FONT: Font = Font::ui(11.5);

/// How wide one half of a badge is: nothing for no text.
pub fn badge_width(text: &str, measure: &mut dyn Measure) -> f32 {
    if text.is_empty() {
        0.0
    } else {
        measure.text_width(text, BADGE_FONT).ceil() + BADGE_PADDING * 2.0
    }
}

/// The host and the path of an address, as written. None for one without a host.
fn host_and_path(address: &str) -> Option<(&str, &str)> {
    let mut rest = address;
    for end in ['#', '?'] {
        if let Some(at) = rest.find(end) {
            rest = &rest[..at];
        }
    }
    if let Some(colon) = rest.find(':') {
        let scheme = &rest[..colon];
        let named = scheme.starts_with(|c: char| c.is_ascii_alphabetic()) && scheme.chars().all(|c| c.is_ascii_alphanumeric() || "+-.".contains(c));
        if named {
            rest = &rest[colon + 1..];
        }
    }
    let rest = rest.strip_prefix("//")?;
    let (authority, path) = rest.split_at(rest.find('/').unwrap_or(rest.len()));
    let host = authority.rsplit('@').next().unwrap_or(authority);
    Some((host.split(':').next().unwrap_or(host), path))
}

/// `%41` as `A`, and so on. None when an escape is not one, or what they spell is not text.
fn percent_decoded(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let digit = |at: usize| bytes.get(at).and_then(|b| (*b as char).to_digit(16));
            out.push((digit(i + 1)? * 16 + digit(i + 2)?) as u8);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

fn badge_color(name: &str) -> u32 {
    const NAMED: &[(&str, u32)] = &[
        ("brightgreen", 0x44CC11),
        ("green", 0x97CA00),
        ("yellowgreen", 0xA4A61D),
        ("yellow", 0xDFB317),
        ("orange", 0xFE7D37),
        ("red", 0xE05D44),
        ("blue", 0x007EC6),
        ("lightgrey", 0x9F9F9F),
        ("lightgray", 0x9F9F9F),
        ("grey", 0x555555),
        ("gray", 0x555555),
        ("blueviolet", 0x8A2BE2),
        ("success", 0x44CC11),
        ("important", 0xFE7D37),
        ("critical", 0xE05D44),
        ("informational", 0x007EC6),
        ("inactive", 0x9F9F9F),
        ("black", 0x000000),
        ("white", 0xFFFFFF),
        ("purple", 0x800080),
        ("pink", 0xFFC0CB),
    ];
    let lower = name.to_lowercase();
    if let Some((_, value)) = NAMED.iter().find(|(named, _)| *named == lower) {
        return *value;
    }
    let mut hex = lower;
    if hex.chars().count() == 3 {
        hex = hex.chars().flat_map(|c| [c, c]).collect();
    }
    if hex.chars().count() == 6 {
        if let Ok(value) = u32::from_str_radix(&hex, 16) {
            return value;
        }
    }
    0x9F9F9F
}

/// Reads a badge from its address, so that it is drawn without asking the network. None for any other address.
pub fn parse_badge(address: &str) -> Option<Badge> {
    let (host, path) = host_and_path(address)?;
    let host = host.to_lowercase();
    if host != "img.shields.io" && host != "shields.io" {
        return None;
    }
    let mut rest = &path[path.find("/badge/")? + "/badge/".len()..];
    for suffix in [".svg", ".png"] {
        rest = rest.strip_suffix(suffix).unwrap_or(rest);
    }
    // "-" parts the fields, "--" is a dash, "__" an underscore, "_" a space.
    let mut fields = vec![String::new()];
    let mut characters = rest.chars().peekable();
    while let Some(character) = characters.next() {
        let field = fields.last_mut()?;
        match (character, characters.peek()) {
            ('-', Some('-')) | ('_', Some('_')) => {
                field.push(character);
                characters.next();
            }
            ('-', _) => fields.push(String::new()),
            ('_', _) => field.push(' '),
            _ => field.push(character),
        }
    }
    let mut fields = fields.into_iter().map(|field| percent_decoded(&field).unwrap_or(field));
    let (label, message, color) = match fields.len() {
        2 => (String::new(), fields.next()?, fields.next()?),
        3 => (fields.next()?, fields.next()?, fields.next()?),
        _ => return None,
    };
    Some(Badge { label, message, color: badge_color(&color) })
}

// MARK: - Languages

/// The language a code fence names (`swift`, `js`, `c++`…), by the names people write there.
pub fn language_named(name: &str) -> &'static LanguageSpec {
    const ALIASES: &[(&str, &str)] = &[
        ("javascript", "js"),
        ("typescript", "ts"),
        ("node", "js"),
        ("python", "py"),
        ("python3", "py"),
        ("kotlin", "kt"),
        ("rust", "rs"),
        ("ruby", "rb"),
        ("shell", "sh"),
        ("bash", "sh"),
        ("zsh", "sh"),
        ("console", "sh"),
        ("terminal", "sh"),
        ("shellscript", "sh"),
        ("c++", "cpp"),
        ("cxx", "cpp"),
        ("objective-c", "m"),
        ("objc", "m"),
        ("objectivec", "m"),
        ("csharp", "cs"),
        ("c#", "cs"),
        ("golang", "go"),
        ("yml", "yaml"),
        ("jsonc", "json"),
        ("html", "html"),
        ("markdown", "md"),
        ("protobuf", "proto"),
        ("dockerfile", "sh"),
        ("makefile", "sh"),
        ("make", "sh"),
        ("gradle", "gradle"),
        ("plist", "xml"),
        ("svg", "xml"),
        ("vue", "vue"),
        ("scss", "scss"),
        ("less", "less"),
        ("tsx", "tsx"),
        ("jsx", "jsx"),
        ("patch", "diff"),
    ];
    let lower = name.to_lowercase();
    if lower.is_empty() {
        return syntax::detect("");
    }
    let extension = ALIASES.iter().find(|(alias, _)| *alias == lower).map_or(lower.as_str(), |(_, extension)| extension);
    syntax::detect(&format!("x.{extension}"))
}

// MARK: - What is kept of a text

/// Where a line's text starts, and what stands before it.
#[derive(Clone, Default)]
struct Geometry {
    indent: f32,
    quote_bars: Vec<f32>,
    marker: Option<Marker>,
    marker_x: f32,
}

/// The colours of some lines of source, a row for each line (none at all for a language that has no colours).
type Colours = Arc<Vec<Vec<SyntaxSpan>>>;

#[derive(Clone, Default, PartialEq)]
struct HtmlStyle {
    bold: bool,
    italic: bool,
    code: bool,
    underline: bool,
    strike: bool,
    mark: bool,
    sub: bool,
    sup: bool,
    small: bool,
    link: Option<Arc<str>>,
    heading: usize,
    align: Option<LineAlign>,
}

/// What an `<img>` says of its picture.
#[derive(Clone, Default, Hash)]
struct HtmlImage {
    src: String,
    alt: String,
    width: Option<String>,
    height: Option<String>,
}

enum HtmlPiece {
    Text(Range<usize>, HtmlStyle),
    /// A picture: the tag's place, and the link it is inside.
    Image(Range<usize>, HtmlImage, Option<Arc<str>>),
    /// A tag that shows nothing itself; `true`: it edges code, and leaves a little room.
    Tag(Range<usize>, bool),
}

struct HtmlPlan {
    pieces: Vec<HtmlPiece>,
    align: LineAlign,
    heading: usize,
    /// Whether the line shows anything once its tags are hidden.
    visible: bool,
    rule: bool,
    /// Whether the line ends where what it shows ends: after `<br>` or a tag that makes a block.
    ends_block: bool,
    starts_block: bool,
    /// Whether the next line flows on from this one.
    joins: bool,
}

struct HtmlBlock {
    lines: Range<usize>,
    /// Only tags that are drawn here; anything else is shown as written.
    simple: bool,
    plans: Vec<HtmlPlan>,
    /// The block as HTML source.
    colours: Colours,
}

const BLOCK_TAGS: &[&str] = &["p", "div", "center", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "details", "summary", "br"];
const INLINE_TAGS: &[&str] = &[
    "b", "strong", "i", "em", "cite", "var", "code", "kbd", "samp", "tt", "u", "ins", "s", "del", "strike", "mark", "sub", "sup", "small", "a", "img",
    "span", "picture", "source", "font", "wbr", "!--",
];
const VOID_TAGS: &[&str] = &["br", "hr", "img", "source", "wbr", "!--"];

/// The tags open at a place in a block of HTML, each with what the text inside it looks like.
type TagStack = Vec<(String, HtmlStyle)>;

/// A line of HTML while it is read.
struct PlanReader<'a> {
    text: &'a str,
    plan: HtmlPlan,
    settled: bool,
    /// Nothing but spaces was seen so far.
    first: bool,
}

impl PlanReader<'_> {
    /// The line is laid out as its first visible thing asks.
    fn settle(&mut self, stack: &TagStack) {
        if self.settled {
            return;
        }
        self.settled = true;
        if let Some((_, style)) = stack.last() {
            self.plan.align = style.align.unwrap_or_default();
            self.plan.heading = style.heading;
        }
    }

    /// The text between two tags.
    fn text_piece(&mut self, range: Range<usize>, stack: &TagStack, in_comment: &mut bool) {
        if range.is_empty() {
            return;
        }
        let string = &self.text[range.clone()];
        if *in_comment {
            // Inside a comment that started on an earlier line: nothing of it shows.
            match string.find("-->") {
                Some(close) => {
                    *in_comment = false;
                    let after = range.start + close + 3;
                    self.plan.pieces.push(HtmlPiece::Tag(range.start..after, false));
                    self.text_piece(after..range.end, stack, in_comment);
                }
                None => self.plan.pieces.push(HtmlPiece::Tag(range, false)),
            }
            return;
        }
        if let Some(open) = string.find("<!--") {
            // A comment that goes on past this line.
            let before = range.start + open;
            self.text_piece(range.start..before, stack, in_comment);
            *in_comment = true;
            self.text_piece(before..range.end, stack, in_comment);
            return;
        }
        if !string.chars().all(|c| c == ' ' || c == '\t') {
            self.settle(stack);
            self.plan.visible = true;
            self.plan.ends_block = false;
            self.first = false;
        }
        self.plan.pieces.push(HtmlPiece::Text(range, stack.last().map(|(_, style)| style.clone()).unwrap_or_default()));
    }
}

/// What a picture's box is sized with: the files, the measure of text, and the width of the text column.
struct Sizing<'a> {
    pictures: &'a mut dyn Pictures,
    measure: &'a mut dyn Measure,
    width: f32,
}

/// Runs that are changed only inside `clip`.
struct Target<'a> {
    runs: &'a mut Runs,
    clip: Range<usize>,
    /// The colour of a marker shown as written.
    tertiary: Color,
}

impl Target<'_> {
    fn set(&mut self, range: Range<usize>, change: impl FnMut(&mut Attrs)) {
        self.runs.apply(range.start.max(self.clip.start)..range.end.min(self.clip.end), change);
    }

    /// A marker: stepped back when it is shown, else not there.
    fn mark(&mut self, range: Range<usize>, shown: bool) {
        let tertiary = self.tertiary;
        self.set(range, |a| if shown { a.color = tertiary } else { a.hidden = true });
    }

    fn refont(&mut self, range: Range<usize>, change: impl Fn(Font) -> Font) {
        self.set(range, |a| a.font = change(a.font));
    }
}

/// What is done to a line's runs once they have the line's own face and colour.
enum Extra<'a> {
    Nothing,
    /// Nothing of the line's own text shows.
    Hide,
    /// Running text: its spans, and the HTML in it.
    Text,
    Heading { marker: &'a Range<usize>, closing: &'a Range<usize>, shown: bool },
    Footnote(&'a Range<usize>),
    /// The language named after a fence.
    Info(&'a Range<usize>),
    /// The colours of a line of source.
    Source(&'a [SyntaxSpan]),
    TableSource(usize),
    TableBox(usize),
    /// A block of mathematics or a diagram, drawn in place of its lines.
    BlockBox(BoxContent),
    Html(&'a HtmlPlan),
}

#[derive(PartialEq)]
enum BlockClass {
    Text,
    Heading,
    Code(usize),
    Table(usize),
    Html,
    Rule,
    Blank,
}

fn block_class(line: &Line) -> BlockClass {
    match &line.kind {
        LineKind::Blank => BlockClass::Blank,
        LineKind::Paragraph | LineKind::Definition | LineKind::Footnote { .. } => BlockClass::Text,
        LineKind::Heading { .. } | LineKind::SetextUnderline { .. } => BlockClass::Heading,
        LineKind::ThematicBreak => BlockClass::Rule,
        LineKind::FenceOpen(block) | LineKind::FenceClose(block) | LineKind::Code(block) => BlockClass::Code(*block),
        LineKind::TableHeader(table) | LineKind::TableDelimiter(table) | LineKind::TableRow { table, .. } => BlockClass::Table(*table),
        LineKind::Html(_) => BlockClass::Html,
    }
}

/// Spaces and tabs taken off both ends (not line breaks).
fn trimmed(text: &str) -> &str {
    text.trim_matches(|c: char| c == '\t' || (c.is_whitespace() && !matches!(c, '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{85}' | '\u{2028}' | '\u{2029}')))
}

/// A length as HTML writes it: points, or a part of `whole`.
fn html_length(value: Option<&str>, whole: f32) -> Option<f32> {
    let value = trimmed(value?).to_lowercase();
    let number = |text: &str| text.parse::<f32>().ok().filter(|n| n.is_finite());
    match value.strip_suffix('%') {
        Some(part) => number(part).map(|n| n / 100.0 * whole),
        None => number(value.strip_suffix("px").unwrap_or(&value)),
    }
}

/// The last part of a path, a slash at its end apart.
fn last_path_component(path: &str) -> &str {
    let cut = path.trim_end_matches('/');
    if cut.is_empty() {
        return if path.is_empty() { "" } else { "/" };
    }
    cut.rsplit('/').next().unwrap_or(cut)
}

fn bits(hasher: &mut DefaultHasher, value: f32) {
    value.to_bits().hash(hasher);
}

/// A place in the text counted from `base`, which it may be before.
fn relative(offset: usize, base: usize) -> i64 {
    offset as i64 - base as i64
}

fn hash_range(hasher: &mut DefaultHasher, range: &Range<usize>, base: usize) {
    relative(range.start, base).hash(hasher);
    relative(range.end, base).hash(hasher);
}

fn hash_colours(hasher: &mut DefaultHasher, colours: &Colours, row: usize) {
    let spans = colours.get(row).map_or(&[][..], Vec::as_slice);
    spans.len().hash(hasher);
    for span in spans {
        (span.start, span.length, span.kind).hash(hasher);
    }
}

fn hash_plan(hasher: &mut DefaultHasher, plan: &HtmlPlan, base: usize) {
    (plan.align as u8, plan.heading, plan.rule, plan.visible, plan.joins, plan.pieces.len()).hash(hasher);
    for piece in &plan.pieces {
        match piece {
            HtmlPiece::Text(range, style) => {
                0u8.hash(hasher);
                hash_range(hasher, range, base);
                (style.bold, style.italic, style.code, style.underline, style.strike, style.mark, style.sub, style.sup, style.small).hash(hasher);
                (&style.link, style.heading, style.align.map(|align| align as u8)).hash(hasher);
            }
            HtmlPiece::Image(range, image, link) => {
                1u8.hash(hasher);
                hash_range(hasher, range, base);
                (image, link).hash(hasher);
            }
            HtmlPiece::Tag(range, spacer) => {
                2u8.hash(hasher);
                hash_range(hasher, range, base);
                spacer.hash(hasher);
            }
        }
    }
}

/// Every look gets a number no other has had, so that no two looks give a line the same key.
fn next_look() -> u64 {
    static LOOKS: AtomicU64 = AtomicU64::new(1);
    LOOKS.fetch_add(1, Ordering::Relaxed)
}

/// The colours of `lines` in `language`: taken from `old` when the same lines were coloured before.
fn coloured(lines: &[&str], language: &LanguageSpec, old: &HashMap<u64, Colours>, kept: &mut HashMap<u64, Colours>) -> Colours {
    if language.family == Family::Plain {
        return Colours::default();
    }
    let mut hasher = DefaultHasher::new();
    language.name.hash(&mut hasher);
    lines.hash(&mut hasher);
    let key = hasher.finish();
    let colours = match kept.get(&key).or_else(|| old.get(&key)) {
        Some(found) => found.clone(),
        None => Arc::new(syntax::highlight(lines, language)),
    };
    kept.insert(key, colours.clone());
    colours
}

// MARK: - The styler

/// Says how every source line of a Markdown text looks.
pub struct Styler {
    text: Arc<str>,
    doc: MarkdownDocument,
    theme: MdTheme,
    metrics: MdMetrics,
    /// The number of the look in use: part of every key.
    look: u64,
    /// For every line, the spans that reach into it, in the order they start.
    spans_by_line: Vec<Vec<usize>>,
    geometry: Vec<Geometry>,
    /// By the number the reader gave the block.
    html_blocks: HashMap<usize, HtmlBlock>,
    /// The colours of every block of code, its fences taking a row each.
    code_colours: Vec<Colours>,
    /// The blocks coloured for this text, by what they hold: typing outside a block does not colour it again.
    coloured: HashMap<u64, Colours>,
    /// For every line, everything its look depends on but the selection, as one number.
    contexts: Vec<u64>,
}

impl Styler {
    pub fn new(theme: MdTheme, metrics: MdMetrics) -> Styler {
        let mut styler = Styler {
            text: Arc::from(""),
            doc: MarkdownDocument::parse(""),
            theme,
            metrics,
            look: next_look(),
            spans_by_line: Vec::new(),
            geometry: Vec::new(),
            html_blocks: HashMap::new(),
            code_colours: Vec::new(),
            coloured: HashMap::new(),
            contexts: Vec::new(),
        };
        styler.rebuild();
        styler
    }

    /// Returns whether anything changed (then every key changes too).
    pub fn set_look(&mut self, theme: MdTheme, metrics: MdMetrics) -> bool {
        if theme == self.theme && metrics == self.metrics {
            return false;
        }
        self.theme = theme;
        self.metrics = metrics;
        self.look = next_look();
        self.rebuild();
        true
    }

    /// Reads the text again.
    pub fn set_text(&mut self, text: Arc<str>) {
        self.doc = MarkdownDocument::parse(&text);
        self.text = text;
        self.rebuild();
    }

    pub fn shared_text(&self) -> &Arc<str> {
        &self.text
    }

    pub fn doc(&self) -> &MarkdownDocument {
        &self.doc
    }

    pub fn theme(&self) -> &MdTheme {
        &self.theme
    }

    pub fn metrics(&self) -> &MdMetrics {
        &self.metrics
    }

    /// The spans that reach into a line, in the order they start.
    pub fn spans_of_line(&self, index: usize) -> &[usize] {
        &self.spans_by_line[index]
    }

    /// The lines of the block of code, table or HTML that `index` is a line of.
    pub fn block_lines(&self, index: usize) -> Option<Range<usize>> {
        match &self.doc.lines[index].kind {
            LineKind::FenceOpen(block) | LineKind::FenceClose(block) | LineKind::Code(block) => Some(self.doc.code_blocks[*block].lines.clone()),
            LineKind::TableHeader(table) | LineKind::TableDelimiter(table) | LineKind::TableRow { table, .. } => Some(self.doc.tables[*table].lines.clone()),
            LineKind::Html(number) => self.html_block(*number, index).map(|block| block.lines.clone()),
            _ => None,
        }
    }

    /// Makes anew what is kept of the text and the look.
    fn rebuild(&mut self) {
        let count = self.doc.lines.len();
        let mut spans_by_line = vec![Vec::new(); count];
        if count > 0 {
            for (index, span) in self.doc.spans.iter().enumerate() {
                let first = self.doc.line_index(span.range.start);
                let last = if span.range.is_empty() { first } else { self.doc.line_index(span.range.end - 1) };
                for of_line in &mut spans_by_line[first..=first.max(last)] {
                    of_line.push(index);
                }
            }
        }
        self.spans_by_line = spans_by_line;
        self.measure_prefixes();
        let old = std::mem::take(&mut self.coloured);
        let mut kept = HashMap::new();
        self.colour_code(&old, &mut kept);
        self.read_html_blocks(&old, &mut kept);
        self.coloured = kept;
        self.contexts = (0..count).map(|index| self.context(index)).collect();
    }

    // MARK: What stands before each line

    fn measure_prefixes(&mut self) {
        let metrics = &self.metrics;
        let mut geometry: Vec<Geometry> = Vec::with_capacity(self.doc.lines.len());
        // The number the next item of each open list takes, outermost first.
        let mut counters: Vec<(bool, usize)> = Vec::new();
        for (index, line) in self.doc.lines.iter().enumerate() {
            let is_blank = line.kind == LineKind::Blank;
            if line.prefixes.is_empty() && line.quote_depth + line.list_depth > 0 && index > 0 && !is_blank {
                // A line that carries on the paragraph above without repeating its markers.
                let mut above = geometry[index - 1].clone();
                above.marker = None;
                geometry.push(above);
                continue;
            }
            let mut result = Geometry::default();
            let mut x = 0.0;
            let mut level = 0;
            let mut has_item = false;
            for prefix in &line.prefixes {
                match prefix {
                    Prefix::Quote(_) => {
                        result.quote_bars.push(x);
                        x += metrics.quote_indent;
                    }
                    Prefix::Indent(_) => {
                        x += metrics.list_indent;
                        level += 1;
                    }
                    Prefix::Item { ordered, number, task, .. } => {
                        has_item = true;
                        let mut shown = *number;
                        if *ordered && counters.get(level).is_some_and(|counter| counter.0) {
                            shown = counters[level].1;
                        }
                        counters.truncate(level);
                        counters.resize(level, (false, 0));
                        counters.push((*ordered, shown.saturating_add(1)));
                        result.marker_x = x;
                        result.marker = Some(match task {
                            Some(task) => Marker::Task { checked: task.checked },
                            None if *ordered => Marker::Number(format!("{shown}.")),
                            None => Marker::Bullet(level),
                        });
                        x += metrics.list_indent;
                        level += 1;
                    }
                }
            }
            if !is_blank && !has_item && counters.len() > level {
                counters.truncate(level);
            }
            result.indent = x;
            geometry.push(result);
        }
        self.geometry = geometry;
    }

    // MARK: Ranges of blocks

    fn range_of_lines(&self, lines: &Range<usize>) -> Range<usize> {
        if lines.is_empty() {
            return 0..0;
        }
        self.doc.lines[lines.start].range.start..self.doc.lines[lines.end - 1].range.end
    }

    fn code_range(&self, block: usize) -> Range<usize> {
        self.range_of_lines(&self.doc.code_blocks[block].lines)
    }

    /// Whether a block of code is drawn as what it describes instead of its source (#42): a formula (`$$`, a
    /// `math` fence) or a Mermaid diagram, once it is closed. `Some(true)` for a diagram.
    fn drawn_kind(&self, block: usize) -> Option<bool> {
        let info = &self.doc.code_blocks[block];
        match info.flavor {
            _ if !info.closed => None,
            Flavor::Math => Some(false),
            Flavor::Fenced if info.language == "math" => Some(false),
            Flavor::Fenced if info.language == "mermaid" => Some(true),
            _ => None,
        }
    }

    /// Whether a block is drawn now: it is one that is, and the caret is not in it.
    fn is_drawn(&self, block: usize, reveal: &Reveal) -> bool {
        self.drawn_kind(block).is_some() && !reveal.shows(&self.code_range(block))
    }

    /// The text of a block of code between its fences, as the HTML export takes it.
    fn code_text(&self, block: usize) -> String {
        let info = &self.doc.code_blocks[block];
        let lines = info.lines.start..info.lines.end.min(self.doc.lines.len());
        self.doc.lines[lines]
            .iter()
            .filter(|line| line.kind == LineKind::Code(block))
            .map(|line| &self.text[line.content_start.min(line.range.end)..line.range.end])
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// What a drawn block stands for.
    fn drawn_content(&self, block: usize) -> BoxContent {
        let text = self.code_text(block);
        match self.drawn_kind(block) {
            Some(true) => BoxContent::Diagram(Arc::from(text)),
            _ => BoxContent::Math { tex: Arc::from(text.trim()), display: true, block: true },
        }
    }

    fn table_range(&self, table: usize) -> Range<usize> {
        self.range_of_lines(&self.doc.tables[table].lines)
    }

    /// The block of HTML a line is in.
    fn html_block(&self, number: usize, index: usize) -> Option<&HtmlBlock> {
        self.html_blocks.get(&number).filter(|block| block.lines.contains(&index))
    }

    /// Where the character that starts at `offset` ends.
    fn after_char(&self, offset: usize) -> usize {
        offset + self.text[offset..].chars().next().map_or(0, char::len_utf8)
    }

    // MARK: What the selection shows

    fn shows_underline(&self, index: usize, reveal: &Reveal) -> bool {
        let line = &self.doc.lines[index];
        let start = if index > 0 { self.doc.lines[index - 1].range.start } else { line.range.start };
        reveal.shows(&(start..line.range.end))
    }

    fn has_html(&self, index: usize) -> bool {
        self.spans_by_line[index].iter().any(|span| self.doc.spans[*span].kind == SpanKind::Html)
    }

    /// Adds what of line `index` the selection shows as written: only what the line's look asks of it, so that a
    /// selection that moves about elsewhere leaves the key as it is.
    fn hash_reveal(&self, hasher: &mut DefaultHasher, index: usize, reveal: &Reveal) {
        if reveal.selection.is_none() {
            return;
        }
        let line = &self.doc.lines[index];
        let line_shown = |hasher: &mut DefaultHasher| {
            if reveal.shows(&line.range) {
                1u8.hash(hasher);
            }
        };
        let block_shown = |hasher: &mut DefaultHasher, range: Range<usize>| {
            if reveal.shows(&range) {
                2u8.hash(hasher);
            }
        };
        let mut spans = false;
        match &line.kind {
            LineKind::Paragraph => {
                spans = true;
                if self.has_html(index) {
                    line_shown(hasher);
                }
            }
            LineKind::Heading { marker, closing, .. } => {
                spans = true;
                if !marker.is_empty() || !closing.is_empty() || self.has_html(index) {
                    line_shown(hasher);
                }
            }
            LineKind::Footnote { .. } => spans = true,
            LineKind::ThematicBreak => line_shown(hasher),
            LineKind::SetextUnderline { .. } => {
                if self.shows_underline(index, reveal) {
                    3u8.hash(hasher);
                }
            }
            LineKind::FenceOpen(block) | LineKind::FenceClose(block) => block_shown(hasher, self.code_range(*block)),
            LineKind::Code(block) if self.drawn_kind(*block).is_some() => block_shown(hasher, self.code_range(*block)),
            LineKind::TableHeader(table) | LineKind::TableDelimiter(table) | LineKind::TableRow { table, .. } => {
                block_shown(hasher, self.table_range(*table));
                if reveal.editing {
                    // The line stands for the table: which of its cells is being edited.
                    (5u8, self.open_cell(*table, reveal)).hash(hasher);
                }
            }
            LineKind::Html(number) => {
                // A block that is not simple is shown as written whatever is selected.
                if let Some(block) = self.html_block(*number, index).filter(|block| block.simple) {
                    block_shown(hasher, self.range_of_lines(&block.lines));
                }
            }
            LineKind::Blank | LineKind::Code(_) | LineKind::Definition => {}
        }
        if !spans {
            return;
        }
        // By where the span is in its line, not by its number: lines that keep their look through a change of the
        // text keep their key, and the spans are counted anew.
        for span in self.spans_by_line[index].iter().map(|span| &self.doc.spans[*span]) {
            if !matches!(span.kind, SpanKind::Html) && reveal.shows(&span.range) {
                (4u8, relative(span.range.start, line.range.start), span.range.len()).hash(hasher);
            }
        }
    }

    // MARK: What a line's look depends on

    fn hash_span(&self, hasher: &mut DefaultHasher, span: &Span, base: usize) {
        span.kind.hash(hasher);
        for range in [&span.range, &span.open, &span.close] {
            hash_range(hasher, range, base);
        }
        span.url.hash(hasher);
        // What is between the markers may be on other lines, and names the picture or is where the link leads.
        if matches!(span.kind, SpanKind::Image | SpanKind::Autolink) {
            self.text[span.content()].hash(hasher);
        }
        span.tag.is_some().hash(hasher);
        if let Some(tag) = &span.tag {
            (&tag.name, tag.closing, tag.self_closing).hash(hasher);
            let mut attributes: Vec<(&String, &String)> = tag.attributes.iter().collect();
            attributes.sort();
            attributes.hash(hasher);
        }
    }

    /// Everything the look of line `index` depends on but the selection, with places counted from the line's
    /// start: a line that only moved has the number it had.
    fn context(&self, index: usize) -> u64 {
        let line = &self.doc.lines[index];
        let base = line.range.start;
        let place = &self.geometry[index];
        let hasher = &mut DefaultHasher::new();
        self.text[line.range.clone()].hash(hasher);
        relative(line.text_start(), base).hash(hasher);
        (line.quote_depth, line.list_depth, line.prefixes.len()).hash(hasher);
        for prefix in &line.prefixes {
            match prefix {
                Prefix::Quote(range) => {
                    0u8.hash(hasher);
                    hash_range(hasher, range, base);
                }
                Prefix::Indent(range) => {
                    1u8.hash(hasher);
                    hash_range(hasher, range, base);
                }
                Prefix::Item { range, marker, ordered, number, task } => {
                    2u8.hash(hasher);
                    hash_range(hasher, range, base);
                    hash_range(hasher, marker, base);
                    (ordered, number, task.is_some()).hash(hasher);
                    if let Some(task) = task {
                        hash_range(hasher, &task.r#box, base);
                        task.checked.hash(hasher);
                    }
                }
            }
        }
        bits(hasher, place.indent);
        place.quote_bars.len().hash(hasher);
        for bar in &place.quote_bars {
            bits(hasher, *bar);
        }
        match &place.marker {
            None => 0u8.hash(hasher),
            Some(Marker::Bullet(depth)) => (1u8, depth).hash(hasher),
            Some(Marker::Number(number)) => (2u8, number).hash(hasher),
            Some(Marker::Task { checked }) => (3u8, checked).hash(hasher),
        }
        bits(hasher, place.marker_x);
        bits(hasher, self.gap_above(index));
        self.quote_bars_above(index).hash(hasher);

        let ends = |lines: &Range<usize>| (index == lines.start, index + 1 == lines.end);
        match &line.kind {
            LineKind::Blank => 0u8.hash(hasher),
            LineKind::Paragraph => 1u8.hash(hasher),
            LineKind::Heading { level, marker, closing } => {
                (2u8, level).hash(hasher);
                hash_range(hasher, marker, base);
                hash_range(hasher, closing, base);
                // The room above it.
                (index > 0, index > 0 && self.doc.lines[index - 1].kind == LineKind::Blank).hash(hasher);
            }
            LineKind::SetextUnderline { level } => (3u8, level).hash(hasher),
            LineKind::ThematicBreak => 4u8.hash(hasher),
            LineKind::FenceOpen(block) => {
                (5u8, block).hash(hasher);
                hash_range(hasher, &self.doc.code_blocks[*block].info, base);
                // A formula or a diagram is drawn on it.
                if let Some(diagram) = self.drawn_kind(*block) {
                    (diagram, self.doc.code_blocks[*block].lines.len(), self.code_text(*block)).hash(hasher);
                }
            }
            LineKind::FenceClose(block) => {
                (6u8, block).hash(hasher);
                // What is typed above it shows under it.
                if let Some(diagram) = self.drawn_kind(*block) {
                    (diagram, self.code_text(*block)).hash(hasher);
                }
            }
            LineKind::Code(block) => {
                let info = &self.doc.code_blocks[*block];
                (7u8, block, info.flavor, &info.language, ends(&info.lines)).hash(hasher);
                hash_colours(hasher, &self.code_colours[*block], index - info.lines.start);
            }
            LineKind::TableHeader(table) => {
                let info = &self.doc.tables[*table];
                (8u8, table, ends(&info.lines)).hash(hasher);
                // The line stands for the whole table.
                info.alignments.hash(hasher);
                info.rows.len().hash(hasher);
                for row in &info.rows {
                    row.len().hash(hasher);
                    for cell in row {
                        hash_range(hasher, cell, base);
                    }
                }
                for of_table in info.lines.clone() {
                    let range = &self.doc.lines[of_table].range;
                    relative(range.start, base).hash(hasher);
                    self.text[range.clone()].hash(hasher);
                    self.spans_by_line[of_table].len().hash(hasher);
                    for span in &self.spans_by_line[of_table] {
                        self.hash_span(hasher, &self.doc.spans[*span], base);
                    }
                }
            }
            LineKind::TableDelimiter(table) => (9u8, table, ends(&self.doc.tables[*table].lines)).hash(hasher),
            LineKind::TableRow { table, .. } => (10u8, table, ends(&self.doc.tables[*table].lines)).hash(hasher),
            LineKind::Html(number) => {
                let block = self.html_block(*number, index);
                (11u8, number, block.is_some()).hash(hasher);
                if let Some(block) = block {
                    let row = index - block.lines.start;
                    (block.simple, ends(&block.lines)).hash(hasher);
                    hash_plan(hasher, &block.plans[row], base);
                    hash_colours(hasher, &block.colours, row);
                    if block.plans[row].joins {
                        // Lines that flow on are laid out as one, the line break between them counted in.
                        self.doc.lines.get(index + 1).map(|next| next.range.start - base).hash(hasher);
                    }
                }
            }
            LineKind::Definition => 12u8.hash(hasher),
            LineKind::Footnote { marker } => {
                13u8.hash(hasher);
                hash_range(hasher, marker, base);
            }
        }
        self.spans_by_line[index].len().hash(hasher);
        for span in &self.spans_by_line[index] {
            self.hash_span(hasher, &self.doc.spans[*span], base);
        }
        hasher.finish()
    }

    // MARK: A line

    /// The room above a line that starts something new right under something else, the source having no
    /// empty line between the two.
    fn gap_above(&self, index: usize) -> f32 {
        if index == 0 {
            return 0.0;
        }
        let (line, above) = (&self.doc.lines[index], &self.doc.lines[index - 1]);
        let (here, there) = (block_class(line), block_class(above));
        if here == BlockClass::Blank || there == BlockClass::Blank || here == BlockClass::Heading || here == BlockClass::Html || there == BlockClass::Html {
            return 0.0;
        }
        let size = (self.metrics.base * 0.5).round();
        if here != there {
            return size;
        }
        if here != BlockClass::Text {
            return 0.0;
        }
        // A line that carries on a paragraph without its markers belongs to what is above it.
        let lazy = line.prefixes.is_empty() && line.quote_depth + line.list_depth > 0;
        if (!lazy && line.quote_depth != above.quote_depth) || (above.list_depth == 0 && line.list_depth > 0) {
            return size;
        }
        0.0
    }

    /// How many of a line's quote bars carry on from the line above.
    fn quote_bars_above(&self, index: usize) -> usize {
        if index == 0 {
            return 0;
        }
        self.geometry[index - 1].quote_bars.len().min(self.geometry[index].quote_bars.len())
    }

    /// Makes a line one shown as written: in the code face, on a panel. Returns that face.
    fn source(&self, look: &mut LineLook, panel: Panel) -> Font {
        look.height = self.metrics.code_line_height;
        look.panel = Some(panel);
        look.panel_x = look.indent;
        look.padding = self.metrics.code_padding;
        self.metrics.mono
    }

    /// A block without fences has its padding on its first and last line.
    fn pad_ends(&self, look: &mut LineLook, lines: &Range<usize>, index: usize) {
        if index == lines.start {
            look.space_before = self.metrics.fence_height;
        }
        if index + 1 == lines.end {
            look.space_after = self.metrics.fence_height;
        }
    }

    /// The runs of line `index` and its look.
    fn styled(&self, index: usize, reveal: &Reveal, sizing: &mut Sizing) -> StyledLine {
        let (metrics, theme) = (&self.metrics, &self.theme);
        let line = &self.doc.lines[index];
        let place = &self.geometry[index];
        let content = line.text_start()..line.range.end;

        let mut look = LineLook::new(metrics.line_height, metrics.body);
        look.indent = place.indent;
        look.quote_bars = place.quote_bars.clone();
        look.marker = place.marker.clone();
        look.marker_x = place.marker_x;
        look.gap_before = self.gap_above(index);
        look.quote_bars_above = self.quote_bars_above(index);
        let mut font = metrics.body;
        let mut color = theme.text;
        let mut extra = Extra::Nothing;
        let collapse = |look: &mut LineLook| {
            look.height = 0.01;
            look.collapsed = true;
            look.marker = None;
            Extra::Hide
        };

        match &line.kind {
            LineKind::Blank => {
                look.height = if place.marker.is_none() { metrics.blank_height } else { metrics.line_height };
            }
            LineKind::Paragraph => extra = Extra::Text,
            LineKind::Heading { level, marker, closing } => {
                font = metrics.heading_font(*level);
                look.height = metrics.heading_line_height(*level);
                look.underline = *level <= 2;
                if index > 0 {
                    let under_blank = self.doc.lines[index - 1].kind == LineKind::Blank;
                    look.space_before = (metrics.base * if under_blank { 0.35 } else { 0.9 }).round();
                }
                look.space_after = (metrics.base * if *level <= 2 { 0.45 } else { 0.15 }).round();
                if *level == 6 {
                    color = theme.secondary;
                }
                extra = Extra::Heading { marker, closing, shown: reveal.shows(&line.range) };
            }
            LineKind::SetextUnderline { .. } => {
                if self.shows_underline(index, reveal) {
                    font = metrics.mono;
                    color = theme.tertiary;
                } else {
                    extra = collapse(&mut look);
                }
            }
            LineKind::ThematicBreak => {
                if reveal.shows(&line.range) {
                    font = metrics.mono;
                    color = theme.tertiary;
                } else {
                    look.rule = true;
                    look.marker = None;
                    extra = Extra::Hide;
                }
            }
            LineKind::FenceOpen(block) | LineKind::FenceClose(block) | LineKind::Code(block) if self.is_drawn(*block, reveal) => {
                // A formula or a diagram, drawn on its first line; its other lines take no room (#42).
                let lines = self.doc.code_blocks[*block].lines.clone();
                if matches!(line.kind, LineKind::FenceOpen(_)) {
                    look.space_before = metrics.fence_height;
                    extra = Extra::BlockBox(self.drawn_content(*block));
                } else {
                    extra = collapse(&mut look);
                    if index + 1 == lines.end {
                        look.space_after = metrics.fence_height;
                    }
                }
            }
            LineKind::FenceOpen(block) | LineKind::FenceClose(block) => {
                font = self.source(&mut look, Panel::Code(*block));
                color = theme.tertiary;
                if !reveal.shows(&self.code_range(*block)) {
                    look.height = metrics.fence_height;
                    look.collapsed = true;
                    extra = Extra::Hide;
                } else if matches!(line.kind, LineKind::FenceOpen(_)) {
                    extra = Extra::Info(&self.doc.code_blocks[*block].info);
                } else if self.drawn_kind(*block).is_some() {
                    // A formula or a diagram being typed shows under its source as it goes (#42).
                    look.preview = Some(self.drawn_content(*block));
                }
            }
            LineKind::Code(block) => {
                font = self.source(&mut look, Panel::Code(*block));
                let info = &self.doc.code_blocks[*block];
                self.pad_ends(&mut look, &info.lines, index);
                if matches!(info.flavor, Flavor::FrontMatter | Flavor::Math) {
                    color = theme.secondary;
                }
                if let Some(spans) = self.code_colours[*block].get(index - info.lines.start) {
                    extra = Extra::Source(spans);
                }
            }
            LineKind::TableHeader(table) | LineKind::TableDelimiter(table) | LineKind::TableRow { table, .. } => {
                // A table being typed in stays a table, its cells edited where they are (#42); one Find shows a match
                // in shows as written.
                if reveal.shows(&self.table_range(*table)) && !reveal.editing {
                    font = self.source(&mut look, Panel::Table(*table));
                    self.pad_ends(&mut look, &self.doc.tables[*table].lines, index);
                    extra = Extra::TableSource(*table);
                } else if matches!(line.kind, LineKind::TableHeader(_)) && !content.is_empty() {
                    extra = Extra::TableBox(*table);
                } else {
                    extra = collapse(&mut look);
                }
            }
            LineKind::Html(number) => {
                if let Some(block) = self.html_block(*number, index) {
                    let row = index - block.lines.start;
                    if !block.simple || reveal.shows(&self.range_of_lines(&block.lines)) {
                        font = self.source(&mut look, Panel::Html(*number));
                        self.pad_ends(&mut look, &block.lines, index);
                        if let Some(spans) = block.colours.get(row) {
                            extra = Extra::Source(spans);
                        }
                    } else {
                        let plan = &block.plans[row];
                        look.align = plan.align;
                        if plan.heading > 0 {
                            font = metrics.heading_font(plan.heading);
                            look.height = metrics.heading_line_height(plan.heading);
                            look.space_after = (metrics.base * 0.2).round();
                        }
                        if plan.rule {
                            look.rule = true;
                            extra = Extra::Hide;
                        } else if !plan.visible {
                            extra = collapse(&mut look);
                        } else {
                            look.joins_next = plan.joins;
                            extra = Extra::Html(plan);
                        }
                    }
                }
            }
            LineKind::Definition => {
                color = theme.tertiary;
                font = metrics.body.size((metrics.base * 0.92).round());
            }
            LineKind::Footnote { marker } => extra = Extra::Footnote(marker),
        }

        look.font = font;
        let mut runs = Runs::new(line.range.clone(), Attrs::plain(font, color));
        // What stands before the text never shows as written: the caret does not go there.
        runs.apply(line.range.start..content.start, |a| a.hidden = true);
        match extra {
            Extra::Nothing => {}
            Extra::Hide => runs.apply(content, |a| a.hidden = true),
            Extra::Text => {
                self.style_spans(index, content, &mut runs, font, reveal, Some(sizing));
                self.style_inline_html(index, &mut runs, reveal, sizing);
            }
            Extra::Heading { marker, closing, shown } => {
                for range in [marker, closing] {
                    runs.apply(range.clone(), |a| if shown { a.color = theme.tertiary } else { a.hidden = true });
                }
                self.style_spans(index, content, &mut runs, font, reveal, Some(sizing));
                self.style_inline_html(index, &mut runs, reveal, sizing);
            }
            Extra::Footnote(marker) => {
                let small = metrics.body.size((metrics.base * 0.88).round());
                runs.apply(marker.clone(), |a| {
                    a.color = theme.accent;
                    a.font = small;
                });
                self.style_spans(index, content, &mut runs, font, reveal, Some(sizing));
            }
            Extra::Info(info) => runs.apply(info.clone(), |a| a.color = theme.secondary),
            Extra::Source(spans) => self.colour_source(&mut runs, content.start, spans),
            Extra::TableSource(table) => self.style_table_source(index, table, content, &mut runs),
            Extra::TableBox(table) => {
                // The table's size is found when the line is laid out.
                let first = self.after_char(content.start);
                runs.apply(content.start..first, |a| a.boxed = Some(MdBox { content: BoxContent::Table(table), size: Size::new(0.0, 0.0) }));
                runs.apply(first..content.end, |a| a.hidden = true);
            }
            Extra::BlockBox(boxed) => {
                // Its size too.
                let first = self.after_char(content.start);
                runs.apply(content.start..first, |a| {
                    a.boxed = Some(MdBox { content: boxed.clone(), size: Size::new(0.0, 0.0) });
                    a.font = metrics.body;
                });
                runs.apply(first..content.end, |a| a.hidden = true);
            }
            Extra::Html(plan) => self.apply_html(plan, index, &mut runs, font, true, sizing),
        }
        StyledLine { look, runs }
    }

    // MARK: Code

    fn colour_code(&mut self, old: &HashMap<u64, Colours>, kept: &mut HashMap<u64, Colours>) {
        let mut colours = Vec::with_capacity(self.doc.code_blocks.len());
        for block in &self.doc.code_blocks {
            let language = match block.flavor {
                Flavor::Fenced => language_named(&block.language),
                Flavor::FrontMatter => language_named("yaml"),
                Flavor::Indented | Flavor::Math => language_named(""),
            };
            let mut lines: Vec<&str> = Vec::with_capacity(block.lines.len());
            for line in &self.doc.lines[block.lines.clone()] {
                // A fence takes a row too, so that rows and lines keep step.
                lines.push(if matches!(line.kind, LineKind::Code(_)) { &self.text[line.text_start()..line.range.end] } else { "" });
            }
            colours.push(coloured(&lines, language, old, kept));
        }
        self.code_colours = colours;
    }

    /// Colours a line of source whose text starts at `start`.
    fn colour_source(&self, runs: &mut Runs, start: usize, spans: &[SyntaxSpan]) {
        for span in spans {
            let from = start + span.start as usize;
            let to = from + span.length as usize;
            if span.kind != TokenKind::Plain && self.text.is_char_boundary(from) && self.text.is_char_boundary(to) {
                runs.apply(from..to, |a| a.color = self.theme.syntax[span.kind as usize]);
            }
        }
    }

    // MARK: Tables

    /// The cell of a table being typed in that the selection is in, as (row, column): it shows as written.
    pub fn open_cell(&self, table: usize, reveal: &Reveal) -> Option<(usize, usize)> {
        if !reveal.editing {
            return None;
        }
        let info = self.doc.tables.get(table)?;
        info.rows.iter().enumerate().find_map(|(row, cells)| cells.iter().position(|cell| reveal.shows(cell)).map(|column| (row, column)))
    }

    /// The cells of a table as they read: styled, the markers in them hidden, but for the cell being edited, which
    /// shows its markers.
    fn cells(&self, table: usize, reveal: &Reveal, pictures: &mut dyn Pictures) -> TableCells {
        let info = &self.doc.tables[table];
        let open = self.open_cell(table, reveal);
        let mut rows = Vec::with_capacity(info.rows.len());
        for (row, cells) in info.rows.iter().enumerate() {
            let font = if row == 0 { self.metrics.body.weight(Weight::Bold) } else { self.metrics.body };
            let mut line = Vec::with_capacity(cells.len());
            for (column, cell) in cells.iter().enumerate() {
                line.push(if open == Some((row, column)) {
                    TableCell { runs: self.cell_text(cell, font, &Reveal::whole(cell.clone())), source: cell.clone(), picture: None }
                } else {
                    TableCell { runs: self.cell_text(cell, font, &Reveal::default()), source: cell.clone(), picture: self.cell_picture(cell, pictures) }
                });
            }
            rows.push(line);
        }
        let alignments = info.alignments.iter().map(|alignment| match alignment {
            Alignment::None | Alignment::Left => LineAlign::Left,
            Alignment::Center => LineAlign::Center,
            Alignment::Right => LineAlign::Right,
        });
        TableCells { rows, alignments: alignments.collect(), open, range: self.table_range(table) }
    }

    fn cell_text(&self, range: &Range<usize>, font: Font, reveal: &Reveal) -> Runs {
        let mut runs = Runs::new(range.clone(), Attrs::plain(font, self.theme.text));
        if range.is_empty() {
            return runs;
        }
        let line = self.doc.line_index(range.start);
        self.style_spans(line, range.clone(), &mut runs, font, reveal, None);
        // What is not drawn in the text is not part of the cell: the room hidden markers leave is not either.
        for run in &mut runs.runs {
            if run.attrs.boxed.take().is_some() {
                run.attrs.hidden = true;
            }
        }
        runs
    }

    /// The picture a cell holds, when it holds nothing else.
    fn cell_picture(&self, range: &Range<usize>, pictures: &mut dyn Pictures) -> Option<(std::path::PathBuf, Size)> {
        if range.is_empty() {
            return None;
        }
        let line = self.doc.line_index(range.start);
        for span in self.spans_by_line[line].iter().map(|span| &self.doc.spans[*span]) {
            if span.kind != SpanKind::Image || span.range != *range {
                continue;
            }
            if let Some(path) = pictures.resolve(&span.url) {
                if let Some(size) = pictures.size(&path) {
                    return Some((path, size));
                }
            }
        }
        None
    }

    /// A line of a table shown as written.
    fn style_table_source(&self, index: usize, table: usize, content: Range<usize>, runs: &mut Runs) {
        let tertiary = self.theme.tertiary;
        // The pipes step back, so that the cells stand out.
        let mut escaped = false;
        for (at, byte) in self.text[content.clone()].bytes().enumerate() {
            if escaped {
                escaped = false;
            } else if byte == b'\\' {
                escaped = true;
            } else if byte == b'|' {
                runs.apply(content.start + at..content.start + at + 1, |a| a.color = tertiary);
            }
        }
        match &self.doc.lines[index].kind {
            LineKind::TableDelimiter(_) => runs.apply(content, |a| a.color = tertiary),
            LineKind::TableHeader(_) => {
                let bold = self.metrics.mono.weight(Weight::Bold);
                for cell in self.doc.tables[table].rows.first().into_iter().flatten() {
                    runs.apply(cell.clone(), |a| a.font = bold);
                }
            }
            _ => {}
        }
    }

    // MARK: Spans

    /// Styles the spans of line `index` that lie in `clip`. `sizing`: pictures are shown (in a table cell a
    /// picture is its name).
    fn style_spans(&self, index: usize, clip: Range<usize>, runs: &mut Runs, font: Font, reveal: &Reveal, mut sizing: Option<&mut Sizing>) {
        let (metrics, theme) = (&self.metrics, &self.theme);
        let mut target = Target { runs, clip, tertiary: theme.tertiary };
        for span in self.spans_by_line[index].iter().map(|span| &self.doc.spans[*span]) {
            if span.range.start >= target.clip.end || span.range.end <= target.clip.start {
                continue;
            }
            let shown = reveal.shows(&span.range);
            let content = span.content();
            match span.kind {
                SpanKind::Strong => {
                    target.mark(span.open.clone(), shown);
                    target.mark(span.close.clone(), shown);
                    target.refont(content, |old| old.weight(Weight::Bold));
                }
                SpanKind::Emphasis => {
                    target.mark(span.open.clone(), shown);
                    target.mark(span.close.clone(), shown);
                    target.refont(content, Font::italic);
                }
                SpanKind::Strike => {
                    target.mark(span.open.clone(), shown);
                    target.mark(span.close.clone(), shown);
                    target.set(content, |a| {
                        a.strike = true;
                        a.color = theme.secondary;
                    });
                }
                SpanKind::Code => {
                    target.refont(content.clone(), |old| {
                        let face = metrics.mono.size((old.size * 0.88).round());
                        if old.weight >= Weight::Semibold {
                            face.weight(old.weight)
                        } else {
                            face
                        }
                    });
                    if shown {
                        target.mark(span.open.clone(), true);
                        target.mark(span.close.clone(), true);
                        target.set(span.range.clone(), |a| a.chip = true);
                    } else {
                        // The hidden markers leave a little room, so that the background does not touch its neighbours.
                        for marker in [&span.open, &span.close] {
                            if !marker.is_empty() {
                                let first = self.after_char(marker.start);
                                target.set(marker.start..first, |a| a.boxed = Some(MdBox { content: BoxContent::Spacer, size: Size::new(4.0, 0.0) }));
                                target.set(first..marker.end, |a| a.hidden = true);
                            }
                        }
                        target.set(content, |a| a.chip = true);
                    }
                }
                SpanKind::Link | SpanKind::Autolink => {
                    target.mark(span.open.clone(), shown);
                    target.mark(span.close.clone(), shown);
                    let address: Arc<str> = if span.url.is_empty() && span.kind == SpanKind::Autolink { Arc::from(&self.text[content.clone()]) } else { Arc::from(span.url.as_str()) };
                    target.set(content, |a| {
                        a.color = theme.accent;
                        a.link = Some(address.clone());
                    });
                }
                SpanKind::Image => {
                    let first = span.range.start;
                    let Some(sizing) = sizing.as_deref_mut().filter(|_| target.clip.contains(&first)) else {
                        target.mark(span.open.clone(), false);
                        target.mark(span.close.clone(), false);
                        target.set(content, |a| a.color = theme.secondary);
                        continue;
                    };
                    let boxed = self.picture_box(&span.url, &self.text[content], None, None, index, sizing);
                    let rest = self.after_char(first)..span.range.end;
                    target.set(first..rest.start, |a| a.boxed = Some(boxed.clone()));
                    if shown {
                        target.set(rest, |a| {
                            a.color = theme.tertiary;
                            a.font = metrics.mono.size((a.font.size * 0.85).round());
                        });
                    } else {
                        target.set(rest, |a| a.hidden = true);
                    }
                }
                SpanKind::Escape => target.mark(span.open.clone(), shown),
                SpanKind::Footnote => {
                    // `[^name]`: the name, raised.
                    if span.range.len() > 3 {
                        target.mark(span.range.start..span.range.start + 2, shown);
                        target.mark(span.range.end - 1..span.range.end, shown);
                        target.set(span.range.clone(), |a| {
                            a.color = theme.accent;
                            a.font = a.font.size((a.font.size * 0.78).round());
                            a.rise = font.size * 0.32;
                        });
                    }
                }
                // A formula is set (#42), but where the caret is, in a table's cell, and in a line being measured.
                SpanKind::Math if !shown && sizing.is_some() && target.clip.contains(&span.range.start) && span.range.end <= target.clip.end => {
                    let tex: Arc<str> = Arc::from(self.text[content].trim());
                    let first = self.after_char(span.range.start);
                    let display = span.open.len() == 2;
                    target.set(span.range.start..first, |a| a.boxed = Some(MdBox { content: BoxContent::Math { tex: tex.clone(), display, block: false }, size: Size::new(0.0, 0.0) }));
                    target.set(first..span.range.end, |a| a.hidden = true);
                }
                SpanKind::Math => target.set(span.range.clone(), |a| {
                    a.color = theme.secondary;
                    a.font = metrics.mono.size((a.font.size * 0.88).round());
                }),
                SpanKind::Html => {}
            }
        }
    }

    /// The box a picture is shown in: the picture itself when it is a file here, a badge when its address says
    /// what it shows, and otherwise its name.
    fn picture_box(&self, address: &str, alt: &str, wanted_width: Option<&str>, wanted_height: Option<&str>, line: usize, sizing: &mut Sizing) -> MdBox {
        let available = (sizing.width - self.geometry[line].indent).max(80.0);
        if let Some(path) = sizing.pictures.resolve(address) {
            if let Some(natural) = sizing.pictures.size(&path).filter(|size| size.w > 0.0 && size.h > 0.0) {
                let mut size = natural;
                if let Some(wanted) = html_length(wanted_width, available) {
                    size = Size::new(wanted, html_length(wanted_height, natural.h).unwrap_or(natural.h * wanted / natural.w));
                } else if let Some(wanted) = html_length(wanted_height, natural.h) {
                    size = Size::new(natural.w * wanted / natural.h, wanted);
                }
                if size.w > available {
                    size = Size::new(available, size.h * available / size.w);
                }
                return MdBox { content: BoxContent::Image(path), size: Size::new(size.w.round().max(1.0), size.h.round().max(1.0)) };
            }
        }
        if let Some(badge) = parse_badge(address) {
            let width = badge_width(&badge.label, sizing.measure) + badge_width(&badge.message, sizing.measure);
            return MdBox { content: BoxContent::Badge { label: badge.label, message: badge.message, color: badge.color }, size: Size::new(width, BADGE_HEIGHT) };
        }
        let mut name = trimmed(alt).to_string();
        if name.is_empty() {
            name = last_path_component(address).to_string();
        }
        if name.chars().count() > 60 {
            name = name.chars().take(59).chain(['…']).collect();
        }
        let text_width = sizing.measure.text_width(&name, PLACEHOLDER_FONT).ceil();
        MdBox { content: BoxContent::Placeholder(name), size: Size::new(available.min(text_width + 34.0), 22.0) }
    }

    // MARK: HTML

    fn read_html_blocks(&mut self, old: &HashMap<u64, Colours>, kept: &mut HashMap<u64, Colours>) {
        let mut blocks = HashMap::new();
        let lines = &self.doc.lines;
        let mut index = 0;
        while index < lines.len() {
            let LineKind::Html(number) = lines[index].kind else {
                index += 1;
                continue;
            };
            let mut end = index + 1;
            while end < lines.len() && lines[end].kind == LineKind::Html(number) {
                end += 1;
            }
            let mut simple = true;
            let mut plans = Vec::with_capacity(end - index);
            let (mut stack, mut in_comment) = (TagStack::new(), false);
            for line in index..end {
                plans.push(self.plan(line, &mut stack, &mut in_comment, &mut simple));
            }
            for row in 0..plans.len() - 1 {
                let (here, next) = (&plans[row], &plans[row + 1]);
                plans[row].joins = here.visible && next.visible && !here.ends_block && !next.starts_block && here.heading == next.heading && !here.rule && !next.rule;
            }
            let source: Vec<&str> = lines[index..end].iter().map(|line| &self.text[line.text_start()..line.range.end]).collect();
            let colours = coloured(&source, language_named("html"), old, kept);
            blocks.insert(number, HtmlBlock { lines: index..end, simple, plans, colours });
            index = end;
        }
        self.html_blocks = blocks;
    }

    /// What a line of HTML shows, given the tags open at its start.
    fn plan(&self, index: usize, stack: &mut TagStack, in_comment: &mut bool, simple: &mut bool) -> HtmlPlan {
        let line = &self.doc.lines[index];
        let end = line.range.end;
        let plan = HtmlPlan { pieces: Vec::new(), align: LineAlign::Left, heading: 0, visible: false, rule: false, ends_block: true, starts_block: false, joins: false };
        let mut reader = PlanReader { text: &self.text, plan, settled: false, first: true };
        let mut cursor = line.text_start();
        for span in self.spans_by_line[index].iter().map(|span| &self.doc.spans[*span]) {
            let Some(tag) = span.tag.as_ref().filter(|_| span.kind == SpanKind::Html && span.range.start >= cursor && span.range.end <= end) else { continue };
            reader.text_piece(cursor..span.range.start, stack, in_comment);
            cursor = span.range.end;
            if *in_comment {
                reader.plan.pieces.push(HtmlPiece::Tag(span.range.clone(), false));
                continue;
            }
            let name = tag.name.as_str();
            let is_block = BLOCK_TAGS.contains(&name);
            if !is_block && !INLINE_TAGS.contains(&name) {
                *simple = false;
            }
            if reader.first && is_block && name != "br" {
                reader.plan.starts_block = true;
            }
            reader.first = false;
            let edges_code = matches!(name, "code" | "kbd" | "samp" | "tt");
            if tag.closing {
                if let Some(open) = stack.iter().rposition(|(open, _)| open == name) {
                    stack.truncate(open);
                }
                reader.plan.pieces.push(HtmlPiece::Tag(span.range.clone(), edges_code));
            } else if name == "img" {
                reader.settle(stack);
                reader.plan.visible = true;
                let link = stack.last().and_then(|(_, style)| style.link.clone());
                reader.plan.pieces.push(HtmlPiece::Image(span.range.clone(), html_image(tag), link));
            } else if name == "hr" {
                reader.plan.rule = true;
                reader.plan.pieces.push(HtmlPiece::Tag(span.range.clone(), false));
            } else {
                reader.plan.pieces.push(HtmlPiece::Tag(span.range.clone(), edges_code));
                if !VOID_TAGS.contains(&name) && !tag.self_closing {
                    let mut style = stack.last().map(|(_, style)| style.clone()).unwrap_or_default();
                    match name {
                        "b" | "strong" | "summary" => style.bold = true,
                        "i" | "em" | "cite" | "var" => style.italic = true,
                        "code" | "kbd" | "samp" | "tt" => style.code = true,
                        "u" | "ins" => style.underline = true,
                        "s" | "del" | "strike" => style.strike = true,
                        "mark" => style.mark = true,
                        "sub" => style.sub = true,
                        "sup" => style.sup = true,
                        "small" => style.small = true,
                        "a" => style.link = tag.attributes.get("href").map(|href| Arc::from(href.as_str())),
                        "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => style.heading = name[1..].parse().unwrap_or(1),
                        "center" => style.align = Some(LineAlign::Center),
                        _ => {}
                    }
                    match tag.attributes.get("align").map(|align| align.to_lowercase()).as_deref() {
                        Some("center") => style.align = Some(LineAlign::Center),
                        Some("right") => style.align = Some(LineAlign::Right),
                        Some("left") => style.align = Some(LineAlign::Left),
                        _ => {}
                    }
                    stack.push((tag.name.clone(), style));
                }
            }
            reader.plan.ends_block = is_block && name != "img";
        }
        reader.text_piece(cursor..end, stack, in_comment);
        reader.settle(stack);
        reader.plan
    }

    /// Draws a line as its HTML asks: the tags hidden or stepped back, the text between them styled.
    fn apply_html(&self, plan: &HtmlPlan, line: usize, runs: &mut Runs, font: Font, hide_tags: bool, sizing: &mut Sizing) {
        let (metrics, theme) = (&self.metrics, &self.theme);
        for piece in &plan.pieces {
            match piece {
                HtmlPiece::Tag(range, spacer) => {
                    if !hide_tags {
                        runs.apply(range.clone(), |a| a.color = theme.tertiary);
                    } else if *spacer && range.len() > 1 {
                        let first = self.after_char(range.start);
                        runs.apply(range.start..first, |a| a.boxed = Some(MdBox { content: BoxContent::Spacer, size: Size::new(4.0, 0.0) }));
                        runs.apply(first..range.end, |a| a.hidden = true);
                    } else {
                        runs.apply(range.clone(), |a| a.hidden = true);
                    }
                }
                HtmlPiece::Image(range, image, link) => {
                    if !hide_tags {
                        runs.apply(range.clone(), |a| a.color = theme.tertiary);
                        continue;
                    }
                    let boxed = self.picture_box(&image.src, &image.alt, image.width.as_deref(), image.height.as_deref(), line, sizing);
                    let first = self.after_char(range.start);
                    runs.apply(range.start..first, |a| {
                        a.boxed = Some(boxed.clone());
                        if link.is_some() {
                            a.link = link.clone();
                        }
                    });
                    runs.apply(first..range.end, |a| a.hidden = true);
                }
                HtmlPiece::Text(range, style) => {
                    if *style == HtmlStyle::default() {
                        continue;
                    }
                    let mut face = font;
                    if style.heading > 0 {
                        face = metrics.heading_font(style.heading);
                    }
                    if style.code {
                        face = metrics.mono.size((face.size * 0.88).round());
                    }
                    if style.small || style.sub || style.sup {
                        face = face.size((face.size * 0.8).round());
                    }
                    if style.bold {
                        face = face.weight(Weight::Bold);
                    }
                    if style.italic {
                        face = face.italic();
                    }
                    runs.apply(range.clone(), |a| {
                        a.font = face;
                        a.chip |= style.code;
                        a.underline |= style.underline;
                        if style.strike {
                            a.strike = true;
                            a.color = theme.secondary;
                        }
                        a.marked |= style.mark;
                        if style.sub {
                            a.rise = -font.size * 0.15;
                        }
                        if style.sup {
                            a.rise = font.size * 0.32;
                        }
                        if let Some(link) = &style.link {
                            a.color = theme.accent;
                            a.link = Some(link.clone());
                        }
                    });
                }
            }
        }
    }

    /// The HTML inside a line of text: `<b>`, `<kbd>`, `<br>`, a picture.
    fn style_inline_html(&self, index: usize, runs: &mut Runs, reveal: &Reveal, sizing: &mut Sizing) {
        if !self.has_html(index) {
            return;
        }
        let line = &self.doc.lines[index];
        let (mut stack, mut in_comment, mut simple) = (TagStack::new(), false, true);
        let mut plan = self.plan(index, &mut stack, &mut in_comment, &mut simple);
        // The text between the tags keeps what Markdown made of it: only what the tags add is put on top.
        plan.pieces.retain(|piece| !matches!(piece, HtmlPiece::Text(_, style) if *style == HtmlStyle::default()));
        let font = runs.at(line.range.start).map_or(self.metrics.body, |a| a.font);
        self.apply_html(&plan, index, runs, font, !reveal.shows(&line.range), sizing);
    }
}

fn html_image(tag: &HtmlTag) -> HtmlImage {
    let of = |name: &str| tag.attributes.get(name).cloned();
    HtmlImage { src: of("src").unwrap_or_default(), alt: of("alt").unwrap_or_default(), width: of("width"), height: of("height") }
}

impl LineSource for Styler {
    fn text(&self) -> &str {
        &self.text
    }

    fn line_count(&self) -> usize {
        self.doc.lines.len()
    }

    fn line_range(&self, index: usize) -> Range<usize> {
        self.doc.lines[index].range.clone()
    }

    fn key(&self, index: usize, reveal: &Reveal) -> u64 {
        let mut hasher = DefaultHasher::new();
        (self.look, self.contexts[index]).hash(&mut hasher);
        self.hash_reveal(&mut hasher, index, reveal);
        hasher.finish()
    }

    fn joins_next(&self, index: usize, reveal: &Reveal) -> bool {
        let LineKind::Html(number) = self.doc.lines[index].kind else { return false };
        let Some(block) = self.html_block(number, index) else { return false };
        if !block.simple || reveal.shows(&self.range_of_lines(&block.lines)) {
            return false;
        }
        let plan = &block.plans[index - block.lines.start];
        plan.joins && plan.visible && !plan.rule
    }

    fn style(&mut self, index: usize, reveal: &Reveal, width: f32, pictures: &mut dyn Pictures, measure: &mut dyn Measure) -> StyledLine {
        self.styled(index, reveal, &mut Sizing { pictures, measure, width })
    }

    fn table_cells(&mut self, table: usize, reveal: &Reveal, pictures: &mut dyn Pictures) -> TableCells {
        self.cells(table, reveal, pictures)
    }
}

#[cfg(test)]
mod tests {
    use std::path::{Path, PathBuf};

    use super::*;

    /// Every character is half as wide as its face is tall.
    struct HalfWide;

    impl Measure for HalfWide {
        fn text_width(&mut self, text: &str, font: Font) -> f32 {
            text.chars().count() as f32 * font.size * 0.5
        }
    }

    /// Pictures whose name starts with `here` are files on this computer, 200 by 100.
    struct Folder;

    impl Pictures for Folder {
        fn resolve(&mut self, reference: &str) -> Option<PathBuf> {
            reference.starts_with("here").then(|| PathBuf::from(format!("/pictures/{reference}")))
        }
        fn size(&mut self, _path: &Path) -> Option<Size> {
            Some(Size::new(200.0, 100.0))
        }
    }

    /// Colours that tell each other apart: the text's is 1, the secondary 2, the tertiary 3, the accent 4, and
    /// the syntax colours count on from 0x100.
    fn theme() -> MdTheme {
        let c = Color::hex;
        MdTheme {
            dark: false,
            background: c(0xFFFFFF),
            text: c(1),
            secondary: c(2),
            tertiary: c(3),
            accent: c(4),
            code_background: c(5),
            chip_background: c(6),
            border: c(7),
            hairline: c(8),
            quote_bar: c(9),
            table_header: c(10),
            table_stripe: c(11),
            selection: c(12),
            syntax: std::array::from_fn(|kind| c(0x100 + kind as u32)),
            added: c(13),
            modified: c(14),
            deleted: c(15),
            search_match: c(16),
            search_current: c(17),
            mark: c(18),
        }
    }

    const WIDTH: f32 = 600.0;

    fn styler(text: &str) -> Styler {
        let mut styler = Styler::new(theme(), MdMetrics::new(12.0));
        styler.set_text(Arc::from(text));
        styler
    }

    fn style(styler: &mut Styler, index: usize, reveal: &Reveal) -> StyledLine {
        styler.style(index, reveal, WIDTH, &mut Folder, &mut HalfWide)
    }

    /// What some runs show: their text without what is hidden, and what stands in the text's place by its name.
    fn reading(text: &str, runs: &Runs) -> String {
        let mut out = String::new();
        for run in &runs.runs {
            match &run.attrs.boxed {
                _ if run.attrs.hidden => {}
                None => out += &text[run.range.clone()],
                Some(MdBox { content: BoxContent::Spacer, .. }) => out.push('·'),
                Some(MdBox { content: BoxContent::Image(path), .. }) => out += &format!("<{}>", path.display()),
                Some(MdBox { content: BoxContent::Placeholder(name), .. }) => out += &format!("[{name}]"),
                Some(MdBox { content: BoxContent::Badge { label, message, .. }, .. }) => out += &format!("{{{label}|{message}}}"),
                Some(MdBox { content: BoxContent::Table(table), .. }) => out += &format!("<table {table}>"),
                Some(MdBox { content: BoxContent::Math { tex, display, block }, .. }) => out += &format!("<math {tex:?}{}{}>", if *display { " display" } else { "" }, if *block { " block" } else { "" }),
                Some(MdBox { content: BoxContent::Diagram(source), .. }) => out += &format!("<diagram {source:?}>"),
            }
        }
        out
    }

    fn shown(styler: &mut Styler, index: usize, reveal: &Reveal) -> String {
        let styled = style(styler, index, reveal);
        reading(styler.text(), &styled.runs)
    }

    /// What is known of the place in line `index` where `needle` starts.
    fn attrs(styler: &mut Styler, index: usize, reveal: &Reveal, needle: &str) -> Attrs {
        let range = styler.line_range(index);
        let at = range.start + styler.text()[range].find(needle).expect("the line holds the needle");
        style(styler, index, reveal).runs.at(at).expect("the runs cover the line").clone()
    }

    /// A caret inside the first `needle` of the text.
    fn caret_in(styler: &Styler, needle: &str) -> Reveal {
        let at = styler.text().find(needle).expect("the text holds the needle") + 1;
        Reveal::at(at..at)
    }

    fn none() -> Reveal {
        Reveal::default()
    }

    #[test]
    fn markers_hide_until_the_caret_is_in_what_they_mark() {
        let (theme, metrics) = (theme(), MdMetrics::new(12.0));
        let mut s = styler("**bold** and *slanted*\n# Title ##\n[text](https://a.b) <https://c.d>\nsome `code` here\n~~gone~~ \\* [^1]");
        assert_eq!(shown(&mut s, 0, &none()), "bold and slanted");
        assert_eq!(attrs(&mut s, 0, &none(), "bold").font, metrics.body.weight(Weight::Bold));
        assert_eq!(attrs(&mut s, 0, &none(), "slanted").font, metrics.body.italic());
        assert_eq!(attrs(&mut s, 0, &none(), " and").font, metrics.body);
        // The caret in the bold word shows its markers, stepped back; the other span stays as it reads.
        let inside = caret_in(&s, "bold");
        assert_eq!(shown(&mut s, 0, &inside), "**bold** and slanted");
        assert_eq!(attrs(&mut s, 0, &inside, "**").color, theme.tertiary);
        assert_eq!(attrs(&mut s, 0, &inside, "bold").color, theme.text);

        let heading = style(&mut s, 1, &none());
        assert_eq!(reading(s.text(), &heading.runs), "Title");
        assert_eq!((heading.look.font, heading.look.height, heading.look.underline), (metrics.heading_font(1), metrics.heading_line_height(1), true));
        assert_eq!(attrs(&mut s, 1, &none(), "Title").font, metrics.heading_font(1));
        let inside = caret_in(&s, "Title");
        assert_eq!(shown(&mut s, 1, &inside), "# Title ##");
        assert_eq!(attrs(&mut s, 1, &inside, "# ").color, theme.tertiary);
        assert_eq!(attrs(&mut s, 1, &inside, " ##").color, theme.tertiary);

        assert_eq!(shown(&mut s, 2, &none()), "text https://c.d");
        let link = attrs(&mut s, 2, &none(), "text");
        assert_eq!((link.link.as_deref(), link.color), (Some("https://a.b"), theme.accent));
        assert_eq!(attrs(&mut s, 2, &none(), "https://c.d").link.as_deref(), Some("https://c.d"));
        let inside = caret_in(&s, "text");
        assert_eq!(shown(&mut s, 2, &inside), "[text](https://a.b) https://c.d");

        // Code in a line: a little room where its markers are, and a background behind what is between them.
        assert_eq!(shown(&mut s, 3, &none()), "some ·code· here");
        let code = attrs(&mut s, 3, &none(), "code");
        assert_eq!((code.chip, code.font), (true, metrics.mono.size((metrics.base * 0.88).round())));
        let tick = attrs(&mut s, 3, &none(), "`");
        assert_eq!((tick.boxed, tick.chip), (Some(MdBox { content: BoxContent::Spacer, size: Size::new(4.0, 0.0) }), false));
        let inside = caret_in(&s, "code");
        assert_eq!(shown(&mut s, 3, &inside), "some `code` here");
        let tick = attrs(&mut s, 3, &inside, "`");
        assert_eq!((tick.chip, tick.color), (true, theme.tertiary));

        assert_eq!(shown(&mut s, 4, &none()), "gone * 1");
        let gone = attrs(&mut s, 4, &none(), "gone");
        assert_eq!((gone.strike, gone.color), (true, theme.secondary));
        let note = attrs(&mut s, 4, &none(), "1]");
        assert_eq!((note.rise, note.color, note.font.size), (metrics.base * 0.32, theme.accent, (metrics.base * 0.78).round()));
    }

    #[test]
    fn a_picture_is_a_file_a_badge_or_its_name() {
        let mut s = styler(
            "![alt text](https://example.com/x.png)\n![](https://example.com/dir/pic.png)\n![b](https://img.shields.io/badge/build-passing-green)\n> ![a](here.png) after\n![wide](here-wide.png)",
        );
        assert_eq!(shown(&mut s, 0, &none()), "[alt text]");
        // 8 characters of 11.5 half as wide, and the room around the name.
        let placeholder = attrs(&mut s, 0, &none(), "!");
        assert_eq!(placeholder.boxed.map(|boxed| boxed.size), Some(Size::new(46.0 + 34.0, 22.0)));
        assert_eq!(shown(&mut s, 1, &none()), "[pic.png]");
        assert_eq!(shown(&mut s, 2, &none()), "{build|passing}");
        let badge = attrs(&mut s, 2, &none(), "!").boxed.expect("a badge");
        assert_eq!(badge.content, BoxContent::Badge { label: "build".into(), message: "passing".into(), color: 0x97CA00 });
        // 5 and 7 characters of 11 half as wide, each with its padding.
        assert_eq!(badge.size, Size::new(28.0 + 12.0 + 39.0 + 12.0, BADGE_HEIGHT));
        assert_eq!(shown(&mut s, 3, &none()), "</pictures/here.png> after");
        assert_eq!(attrs(&mut s, 3, &none(), "!").boxed.map(|boxed| boxed.size), Some(Size::new(200.0, 100.0)));
        // The caret in it: the picture stays, and what is written shows after it.
        let inside = caret_in(&s, "[a]");
        assert_eq!(shown(&mut s, 3, &inside), "</pictures/here.png>[a](here.png) after");
        // No wider than what is left of the text column after the line's indent.
        let narrow = s.style(3, &none(), 114.0, &mut Folder, &mut HalfWide);
        let indent = narrow.look.indent;
        assert!(indent > 0.0);
        assert_eq!(narrow.runs.runs.iter().find_map(|run| run.attrs.boxed.clone()).map(|boxed| boxed.size), Some(Size::new(114.0 - indent, ((114.0 - indent) / 2.0).round())));
        let narrow = s.style(4, &none(), 50.0, &mut Folder, &mut HalfWide);
        assert_eq!(narrow.runs.runs[0].attrs.boxed.as_ref().map(|boxed| boxed.size), Some(Size::new(80.0, 40.0)));
    }

    #[test]
    fn lists_and_quotes_stand_in_from_the_edge() {
        let metrics = MdMetrics::new(12.0);
        let (list, quote) = (metrics.list_indent, metrics.quote_indent);
        let mut s = styler("- a\n  - b\n    - c\n1. x\n1. y\n1. z\n- [ ] todo\n- [x] done\n> quote\n> > deeper\nlazy");
        let looks: Vec<LineLook> = (0..s.line_count()).map(|index| style(&mut s, index, &none()).look).collect();
        let markers: Vec<Option<Marker>> = looks.iter().map(|look| look.marker.clone()).collect();
        let number = |n: &str| Some(Marker::Number(n.to_string()));
        assert_eq!(
            markers,
            [
                Some(Marker::Bullet(0)),
                Some(Marker::Bullet(1)),
                Some(Marker::Bullet(2)),
                number("1."),
                number("2."),
                number("3."),
                Some(Marker::Task { checked: false }),
                Some(Marker::Task { checked: true }),
                None,
                None,
                None
            ]
        );
        assert_eq!(looks.iter().map(|look| look.indent).collect::<Vec<_>>(), [list, list * 2.0, list * 3.0, list, list, list, list, list, quote, quote * 2.0, quote * 2.0]);
        assert_eq!(looks.iter().take(3).map(|look| look.marker_x).collect::<Vec<_>>(), [0.0, list, list * 2.0]);
        assert_eq!(looks[8].quote_bars, [0.0]);
        assert_eq!(looks[9].quote_bars, [0.0, quote]);
        // A line that carries on without its markers stands where the line above does.
        assert_eq!(looks[10].quote_bars, [0.0, quote]);
        assert_eq!(looks.iter().map(|look| look.quote_bars_above).collect::<Vec<_>>(), [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2]);
        // The markers are never shown as written, wherever the caret is.
        assert_eq!(shown(&mut s, 1, &none()), "b");
        let inside = caret_in(&s, "- b");
        assert_eq!(shown(&mut s, 1, &inside), "b");
        assert_eq!(shown(&mut s, 6, &none()), "todo");
        assert_eq!(shown(&mut s, 9, &none()), "deeper");
        // Something new right under something else gets a little room: the quote under the list, the deeper quote.
        let gap = (metrics.base * 0.5).round();
        assert_eq!(looks.iter().map(|look| look.gap_before).collect::<Vec<_>>(), [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, gap, gap, 0.0]);
    }

    #[test]
    fn a_fenced_block_shows_its_fences_to_the_caret_inside() {
        let (theme, metrics) = (theme(), MdMetrics::new(12.0));
        let mut s = styler("```rust\nlet x = 1;\n```\nafter");
        let open = style(&mut s, 0, &none());
        assert_eq!((open.look.collapsed, open.look.height, open.look.panel), (true, metrics.fence_height, Some(Panel::Code(0))));
        assert_eq!(reading(s.text(), &open.runs), "");
        let close = style(&mut s, 2, &none());
        assert_eq!((close.look.collapsed, close.look.height, close.look.panel), (true, metrics.fence_height, Some(Panel::Code(0))));
        let code = style(&mut s, 1, &none());
        assert_eq!((code.look.panel, code.look.height, code.look.font, code.look.padding), (Some(Panel::Code(0)), metrics.code_line_height, metrics.mono, metrics.code_padding));
        assert_eq!((code.look.space_before, code.look.space_after), (0.0, 0.0));
        assert_eq!(attrs(&mut s, 1, &none(), "let").color, theme.syntax[TokenKind::Keyword as usize]);
        assert_eq!(attrs(&mut s, 1, &none(), "1").color, theme.syntax[TokenKind::Number as usize]);
        assert_eq!(attrs(&mut s, 1, &none(), "x").color, theme.text);
        assert_eq!(style(&mut s, 3, &none()).look.gap_before, (metrics.base * 0.5).round());
        assert_eq!(s.block_lines(1), Some(0..3));
        assert_eq!(s.block_lines(3), None);

        let inside = caret_in(&s, "let");
        let open = style(&mut s, 0, &inside);
        assert_eq!((open.look.collapsed, open.look.height), (false, metrics.code_line_height));
        assert_eq!(reading(s.text(), &open.runs), "```rust");
        assert_eq!((attrs(&mut s, 0, &inside, "```").color, attrs(&mut s, 0, &inside, "rust").color), (theme.tertiary, theme.secondary));
        assert_eq!(shown(&mut s, 2, &inside), "```");
        // The code itself looks the same either way.
        assert_eq!(style(&mut s, 1, &inside), code);
        assert_eq!(s.key(1, &inside), s.key(1, &none()));
        assert_ne!(s.key(0, &inside), s.key(0, &none()));

        // A block without fences has its padding on its first and last line.
        let mut s = styler("text\n\n    one\n    two\n");
        let (first, last) = (style(&mut s, 2, &none()).look, style(&mut s, 3, &none()).look);
        assert_eq!((first.space_before, first.space_after, last.space_before, last.space_after), (metrics.fence_height, 0.0, 0.0, metrics.fence_height));
        assert_eq!(shown(&mut s, 2, &none()), "one");
    }

    #[test]
    fn code_is_coloured_once_for_as_long_as_it_stays_the_same() {
        let mut s = styler("one\n\n```js\nvar a = 1\n```\n\n```js\nvar b = 2\n```\n");
        let before = s.code_colours.clone();
        s.set_text(Arc::from("one more\n\n```js\nvar a = 1\n```\n\n```js\nvar b = 3\n```\n"));
        assert!(Arc::ptr_eq(&before[0], &s.code_colours[0]));
        assert!(!Arc::ptr_eq(&before[1], &s.code_colours[1]));
        // Only what the text holds now is kept.
        assert_eq!(s.coloured.len(), 2);
    }

    /// The cells of a table as they read, row by row.
    fn cell_readings(s: &mut Styler, table: usize) -> Vec<Vec<String>> {
        let cells = s.table_cells(table, &Reveal::default(), &mut Folder);
        cells.rows.iter().map(|row| row.iter().map(|cell| reading(s.text(), &cell.runs)).collect()).collect()
    }

    #[test]
    fn a_table_is_one_box_until_the_caret_is_in_it() {
        let (theme, metrics) = (theme(), MdMetrics::new(12.0));
        let mut s = styler("| a | **b** | c |\n|---|:-:|--:|\n| 1 | `2` | ![p](here.png) |\n|  | ![q](https://x.y/q.png) |\n\nafter");
        let header = style(&mut s, 0, &none());
        assert_eq!(reading(s.text(), &header.runs), "<table 0>");
        assert_eq!(header.runs.runs[0].range, 0..1);
        assert_eq!((header.look.panel, header.look.collapsed), (None, false));
        for index in 1..4 {
            let line = style(&mut s, index, &none());
            assert!(line.look.collapsed && line.look.height < 1.0 && reading(s.text(), &line.runs).is_empty(), "line {index}");
        }
        assert_eq!(s.block_lines(2), Some(0..4));

        let cells = s.table_cells(0, &Reveal::default(), &mut Folder);
        assert_eq!(cells.alignments, [LineAlign::Left, LineAlign::Center, LineAlign::Right]);
        // The markers in a cell are hidden, with no room left where code's were; a picture that is not shown is its name.
        assert_eq!(cell_readings(&mut s, 0), [vec!["a", "b", "c"], vec!["1", "2", "p"], vec!["", "q"]]);
        assert_eq!(cells.rows[0][0].runs.runs[0].attrs.font, metrics.body.weight(Weight::Bold));
        assert_eq!(cells.rows[1][0].runs.runs[0].attrs.font, metrics.body);
        assert!(cells.rows[1][1].runs.runs.iter().all(|run| run.attrs.boxed.is_none()));
        assert!(cells.rows[1][1].runs.runs.iter().any(|run| run.attrs.chip));
        // A cell that is a picture and nothing else shows it.
        assert_eq!(cells.rows[1][2].picture, Some((PathBuf::from("/pictures/here.png"), Size::new(200.0, 100.0))));
        assert_eq!((cells.rows[2][0].runs.runs.len(), &cells.rows[2][1].picture), (0, &None));

        let inside = caret_in(&s, "1 |");
        for index in 0..4 {
            let line = style(&mut s, index, &inside);
            assert_eq!((line.look.panel, line.look.font, line.look.collapsed), (Some(Panel::Table(0)), metrics.mono, false), "line {index}");
            assert_eq!(reading(s.text(), &line.runs), &s.text()[s.line_range(index)], "line {index}");
        }
        let header = style(&mut s, 0, &inside);
        assert_eq!((header.look.space_before, style(&mut s, 3, &inside).look.space_after), (metrics.fence_height, metrics.fence_height));
        assert_eq!(attrs(&mut s, 0, &inside, "a").font, metrics.mono.weight(Weight::Bold));
        assert_eq!((attrs(&mut s, 0, &inside, "|").color, attrs(&mut s, 0, &inside, "a").color), (theme.tertiary, theme.text));
        assert_eq!(attrs(&mut s, 1, &inside, "-").color, theme.tertiary);
        assert_eq!(attrs(&mut s, 2, &inside, "1").font, metrics.mono);
    }

    #[test]
    fn simple_html_is_drawn_and_the_rest_shown_as_written() {
        let (theme, metrics) = (theme(), MdMetrics::new(12.0));
        let html = "<h1 align=\"center\">Title</h1>\n<p align=\"center\">\n  <b>bold</b> <kbd>K</kbd> text<br>\n  <a href=\"https://a.b\"><img src=\"here.png\" width=\"100\" alt=\"logo\"></a>\n  flows\n  on\n</p>\n<hr>\n\n<table>\n<tr><td>x</td></tr>\n</table>\n\ntext <b>bold</b> and <mark>marked</mark><br>";
        let mut s = styler(html);
        let title = style(&mut s, 0, &none());
        assert_eq!(reading(s.text(), &title.runs), "Title");
        assert_eq!((title.look.align, title.look.font, title.look.height, title.look.panel), (LineAlign::Center, metrics.heading_font(1), metrics.heading_line_height(1), None));
        // A line of tags alone takes no room.
        let open = style(&mut s, 1, &none());
        assert!(open.look.collapsed && reading(s.text(), &open.runs).is_empty());
        let line = style(&mut s, 2, &none());
        assert_eq!(reading(s.text(), &line.runs), "bold ·K· text");
        assert_eq!((line.look.align, line.look.joins_next), (LineAlign::Center, false));
        assert_eq!(attrs(&mut s, 2, &none(), "bold").font, metrics.body.weight(Weight::Bold));
        let key = attrs(&mut s, 2, &none(), "K");
        assert_eq!((key.chip, key.font), (true, metrics.mono.size((metrics.base * 0.88).round())));
        // A picture as wide as it asks to be, leading where the link around it leads.
        let picture = style(&mut s, 3, &none());
        assert_eq!(reading(s.text(), &picture.runs), "</pictures/here.png>");
        let boxed = picture.runs.runs.iter().find(|run| run.attrs.boxed.is_some()).expect("a picture");
        assert_eq!((boxed.attrs.boxed.as_ref().map(|boxed| boxed.size), boxed.attrs.link.as_deref()), (Some(Size::new(100.0, 50.0)), Some("https://a.b")));
        // Lines of text flow on as one paragraph; not past a `<br>` or into a tag that makes a block.
        let joins: Vec<bool> = (0..8).map(|index| s.joins_next(index, &none())).collect();
        assert_eq!(joins, [false, false, false, true, true, false, false, false]);
        for (index, joins) in joins.iter().enumerate() {
            assert_eq!(style(&mut s, index, &none()).look.joins_next, *joins, "line {index}");
        }
        let rule = style(&mut s, 7, &none());
        assert!(rule.look.rule && reading(s.text(), &rule.runs).is_empty());
        assert_eq!(s.block_lines(3), Some(0..8));

        // The caret in the block shows all of it as written, coloured as HTML.
        let inside = caret_in(&s, "flows");
        for index in 0..8 {
            let line = style(&mut s, index, &inside);
            assert_eq!((line.look.panel, line.look.font, line.look.joins_next, line.look.align), (Some(Panel::Html(1)), metrics.mono, false, LineAlign::Left), "line {index}");
            assert!(!s.joins_next(index, &inside));
        }
        assert_eq!(shown(&mut s, 2, &inside), "<b>bold</b> <kbd>K</kbd> text<br>");
        assert_eq!(attrs(&mut s, 2, &inside, "b>").color, theme.syntax[TokenKind::Tag as usize]);

        // A tag that is not drawn here: the block is shown as written whatever is selected.
        for index in 9..12 {
            let line = style(&mut s, index, &none());
            assert_eq!((line.look.panel, line.look.font), (Some(Panel::Html(2)), metrics.mono), "line {index}");
            assert_eq!(reading(s.text(), &line.runs), &s.text()[s.line_range(index)], "line {index}");
        }
        assert_eq!(attrs(&mut s, 9, &none(), "table").color, theme.syntax[TokenKind::Tag as usize]);
        assert_eq!((style(&mut s, 9, &none()).look.space_before, style(&mut s, 11, &none()).look.space_after), (metrics.fence_height, metrics.fence_height));

        // HTML inside a line of text: the tags hide until the caret is on the line.
        assert_eq!(shown(&mut s, 13, &none()), "text bold and marked");
        assert_eq!(attrs(&mut s, 13, &none(), "bold").font, metrics.body.weight(Weight::Bold));
        assert!(attrs(&mut s, 13, &none(), "marked").marked);
        let inside = caret_in(&s, "text <b>");
        assert_eq!(shown(&mut s, 13, &inside), "text <b>bold</b> and <mark>marked</mark><br>");
        assert_eq!(attrs(&mut s, 13, &inside, "<b>").color, theme.tertiary);
    }

    #[test]
    fn a_badge_is_read_from_its_address() {
        let badge = |label: &str, message: &str, color: u32| Some(Badge { label: label.into(), message: message.into(), color });
        assert_eq!(parse_badge("https://img.shields.io/badge/build-passing-brightgreen"), badge("build", "passing", 0x44CC11));
        // "--" is a dash, "__" an underscore, "_" a space; what follows the path does not count.
        assert_eq!(parse_badge("https://img.shields.io/badge/code--style-snake__case_ok-blue.svg?style=flat#top"), badge("code-style", "snake_case ok", 0x007EC6));
        assert_eq!(parse_badge("https://img.shields.io/badge/100%25-%E4%B8%AD%E6%96%87-f80"), badge("100%", "中文", 0xFF8800));
        // An escape that is not one stays as written.
        assert_eq!(parse_badge("https://img.shields.io/badge/100%-done-red"), badge("100%", "done", 0xE05D44));
        assert_eq!(parse_badge("//SHIELDS.IO/badge/stable-1E90FF.png"), badge("", "stable", 0x1E90FF));
        assert_eq!(parse_badge("http://user@img.shields.io:8080/x/badge/a-b-nocolour"), badge("a", "b", 0x9F9F9F));
        assert_eq!(parse_badge("https://img.shields.io/badge/a-b-c-d"), None);
        assert_eq!(parse_badge("https://img.shields.io/badge/alone"), None);
        assert_eq!(parse_badge("https://img.shields.io/github/stars/a/b"), None);
        assert_eq!(parse_badge("https://example.com/badge/a-b-red"), None);
        assert_eq!(parse_badge("img.shields.io/badge/a-b-red"), None);
        assert_eq!(parse_badge("badge.png"), None);
        assert_eq!(badge_width("", &mut HalfWide), 0.0);
        assert_eq!(badge_width("abc", &mut HalfWide), 17.0 + BADGE_PADDING * 2.0);
    }

    #[test]
    fn a_fence_names_its_language_as_people_write_it() {
        for (name, language) in [
            ("swift", "x.swift"),
            ("Rust", "x.rs"),
            ("javascript", "x.js"),
            ("ts", "x.ts"),
            ("python3", "x.py"),
            ("c++", "x.cpp"),
            ("objective-c", "x.m"),
            ("C#", "x.cs"),
            ("bash", "x.sh"),
            ("console", "x.sh"),
            ("yml", "x.yaml"),
            ("html", "x.html"),
            ("dockerfile", "x.sh"),
            ("jsonc", "x.json"),
        ] {
            assert_eq!(language_named(name).name, syntax::detect(language).name, "{name}");
            assert_ne!(language_named(name).family, Family::Plain, "{name}");
        }
        for name in ["", "text", "nonesuch"] {
            assert_eq!(language_named(name).family, Family::Plain, "{name:?}");
        }
    }

    // MARK: Keys

    /// What the layout makes of a line, places counted from the line's start: its look and runs, whether the next
    /// line flows on from it, and the cells of the table it stands for.
    type Laid = (StyledLine, bool, Vec<Vec<(Runs, Option<(PathBuf, Size)>)>>, Vec<LineAlign>);

    fn moved(mut runs: Runs, base: usize) -> Runs {
        for run in &mut runs.runs {
            run.range = run.range.start - base..run.range.end - base;
        }
        runs
    }

    fn laid(s: &mut Styler, index: usize, reveal: &Reveal) -> Laid {
        let base = s.line_range(index).start;
        let mut styled = style(s, index, reveal);
        styled.runs = moved(styled.runs, base);
        let joins = s.joins_next(index, reveal);
        assert_eq!(styled.look.joins_next, joins, "line {index} of {:?}", s.text());
        let table = styled.runs.runs.iter().find_map(|run| match &run.attrs.boxed {
            Some(MdBox { content: BoxContent::Table(table), .. }) => Some(*table),
            _ => None,
        });
        let cells = table.map(|table| s.table_cells(table, &Reveal::default(), &mut Folder)).unwrap_or_default();
        let rows = cells.rows.into_iter().map(|row| row.into_iter().map(|cell| (moved(cell.runs, base), cell.picture)).collect()).collect();
        (styled, joins, rows, cells.alignments)
    }

    /// The selections a text is tried with: none, a caret at the start, the middle and the end of every line,
    /// every line selected whole, and a selection from the middle of every line into the next.
    fn reveals(s: &Styler) -> Vec<Reveal> {
        let text = s.text();
        let middle = |range: &Range<usize>| (range.start..=(range.start + range.end) / 2).rev().find(|at| text.is_char_boundary(*at)).unwrap_or(range.start);
        let mut out = vec![Reveal::default()];
        for index in 0..s.line_count() {
            let range = s.line_range(index);
            for at in [range.start, middle(&range), range.end] {
                out.push(Reveal::at(at..at));
            }
            out.push(Reveal::at(range.clone()));
            if index + 1 < s.line_count() {
                out.push(Reveal::at(middle(&range)..middle(&s.line_range(index + 1))));
            }
        }
        out
    }

    /// Records what every line of the text is laid out as under `reveal`, by its key: the same key must always
    /// come with the same thing.
    fn record(s: &mut Styler, reveal: &Reveal, seen: &mut HashMap<u64, (Laid, String)>) {
        for index in 0..s.line_count() {
            let key = s.key(index, reveal);
            let value = laid(s, index, reveal);
            let place = format!("line {index} with {:?} of {:?}", reveal.selection, s.text());
            match seen.get(&key) {
                Some((before, other)) => assert_eq!(*before, value, "one key for two looks: {place}\nand {other}"),
                None => {
                    seen.insert(key, (value, place));
                }
            }
        }
    }

    fn case_sources() -> Vec<String> {
        let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../Tests/Markdown/cases.txt");
        let whole = std::fs::read_to_string(path).expect("Tests/Markdown/cases.txt is read");
        let mut sources: Vec<String> = Vec::new();
        let mut in_source = false;
        for line in whole.split('\n') {
            if line.starts_with("=== ") {
                sources.push(String::new());
                in_source = true;
            } else if line == "--->" {
                in_source = false;
            } else if let Some(source) = sources.last_mut().filter(|_| in_source) {
                if !source.is_empty() {
                    source.push('\n');
                }
                source.push_str(line);
            }
        }
        // Texts that put more of what is drawn into play than the reader's cases do.
        sources.push("![a](here.png) ![b](https://img.shields.io/badge/a-b-red) ![c](https://x.y/c.png)\n\n| ![p](here.png) | `x` |\n|:-:|--:|\n| **1** | [2](u) |".into());
        sources.push("<h2 align=\"right\">T</h2>\n<p align=\"center\">\n  <b>one</b> <kbd>K</kbd><br>\n  <a href=\"u\"><img src=\"here.png\" width=\"50%\"></a>\n  two\n  three <!-- not\n  shown --> four\n</p>\n<hr>\n\n<div>\n<table><tr><td>x</td></tr></table>\n</div>".into());
        sources.push("1. one\n1. two\n   - [x] done\n   - [ ] todo\n\n   ```js\n   var a = /* open\n   still */ 1\n   ```\n1. three\n> quote\nlazy\n> > deeper *and\n> > on*".into());
        // The same line in places that make it look different: only its key tells them apart.
        sources.push("1. same\n1. same\n1. same\n\n- same\n  - same\n\n> same\n> same\nsame\n\nsame\n- same".into());
        sources.push("# T\n\n# T\ntext\n# T\n\nT\n===\n\n---\n\n---\ntext\n---".into());
        sources.push("```js\nvar a\n```\n\n```\nvar a\n```\n\n```js\n/*\nvar a\n*/\n```\n\n    same\n    same\n    same".into());
        sources.push("| a |\n|---|\n| 1 |\n\n| a |\n|---|\n| 1 |\n\n| a |\n|---|\n| 2 |".into());
        sources.push("<p align=\"center\">\nsame\nsame\n</p>\n\n<p>\nsame\n</p>\n\n<b>\nsame\n</b>\n\n<div>\nsame\n<table></table>\n</div>".into());
        sources.push("*a\nsame\nb*\n\nsame\n\n![alt\nmore](https://x.y/z.png)\n\n![alt\nless](https://x.y/z.png)\n\n[text\nmore](one)\n\n[text\nmore](two)".into());
        sources.push("```js\nvar a\n```\n\n```js\nvar a\n```\n\ntext\n[a]: b\n\n[a]: b".into());
        sources.push("<div>\nsame\n<b>\nsame\n</b>\n<center>\nsame\n</center>\n</div>\n\n<table>\n<td\nsame\n>\nsame\nsame\n</table>".into());
        // And in texts that differ somewhere else: a link that leads nowhere in one, a tag that is not drawn in the other.
        sources.push("| a |\n|---|\n| [a] |\n| 1 |\n| 1 |\n\n[a]: u".into());
        sources.push("| a |\n|---|\n| [a] |\n| 1 |\n| 1 |\n\n[a]: v".into());
        sources.push("<div>\nsame\n</div>".into());
        sources.push("<div>\nsame\n<table></table>\n</div>".into());
        sources
    }

    #[test]
    fn one_key_never_stands_for_two_looks() {
        let sources = case_sources();
        assert!(sources.len() > 20, "only {} cases", sources.len());
        // One styler for all of them: every look has a number of its own.
        let mut s = Styler::new(theme(), MdMetrics::new(12.0));
        let mut seen: HashMap<u64, (Laid, String)> = HashMap::new();
        let (mut lines, mut kept) = (0, 0);
        for source in &sources {
            s.set_text(Arc::from(source.as_str()));
            for reveal in reveals(&s) {
                record(&mut s, &reveal, &mut seen);
            }
            let carets: Vec<usize> = (0..s.line_count()).map(|index| s.line_range(index).end).collect();
            let before: Vec<(u64, u64)> = carets.iter().enumerate().map(|(index, caret)| (s.key(index, &none()), s.key(index, &Reveal::at(*caret..*caret)))).collect();

            // Something typed above: the lines below only moved, and most keep their keys.
            let above = "new line\n\n";
            s.set_text(Arc::from(format!("{above}{source}")));
            for reveal in reveals(&s) {
                record(&mut s, &reveal, &mut seen);
            }
            if s.line_count() != before.len() + 2 {
                continue;
            }
            for (index, (plain, with_caret)) in before.iter().enumerate() {
                let caret = carets[index] + above.len();
                lines += 2;
                kept += usize::from(*plain == s.key(index + 2, &none())) + usize::from(*with_caret == s.key(index + 2, &Reveal::at(caret..caret)));
            }
        }
        assert!(lines > 400 && kept * 10 >= lines * 9, "{kept} of {lines} keys were kept");
    }

    #[test]
    fn a_line_keeps_its_key_when_it_only_moves() {
        let text = "# Title\n\nSome *text* with `code`.\n\n1. one\n1. two\n\n```js\nvar a = 1\nvar b = 2\n```\n\n<p align=\"center\">\n  shown\n</p>\n\n| a | b |\n|---|---|\n| 1 | 2 |\n";
        let mut s = styler(text);
        let keys = |s: &Styler| (0..s.line_count()).map(|index| s.key(index, &none())).collect::<Vec<u64>>();
        let before = keys(&s);
        s.set_text(Arc::from(format!("Typed above.\n\n{text}")));
        let after = keys(&s);
        let changed: Vec<usize> = (0..before.len()).filter(|index| before[*index] != after[index + 2]).collect();
        // The title has something above it now.
        assert_eq!(changed, [0]);
        // The same text, the same keys.
        s.set_text(Arc::from(text));
        assert_eq!(keys(&s), before);
        // A change in a line changes its key, and that of what depends on it: the number of the item after it,
        // the code after a comment it opens, the table it is a row of.
        let mut changed_by = |from: &str, to: &str| {
            s.set_text(Arc::from(text.replace(from, to)));
            let after = keys(&s);
            (0..before.len()).filter(|index| before[*index] != after[*index]).collect::<Vec<usize>>()
        };
        assert_eq!(changed_by("1. one", "5. one"), [4, 5]);
        assert_eq!(changed_by("var a", "/*r a"), [8, 9]);
        assert_eq!(changed_by("| 1 |", "| 3 |"), [16, 18]);
    }

    #[test]
    fn the_caret_changes_the_keys_of_what_it_shows_and_no_others() {
        let mut s = styler("plain text\n**bold** and *slanted*\n# Title\n\n---\n\nTitle\n=====\n");
        let keys = |s: &Styler, reveal: &Reveal| (0..s.line_count()).map(|index| s.key(index, reveal)).collect::<Vec<u64>>();
        let plain = keys(&s, &none());
        let changed = |s: &Styler, reveal: &Reveal| {
            let with = keys(s, reveal);
            (0..plain.len()).filter(|index| plain[*index] != with[*index]).collect::<Vec<usize>>()
        };
        // In text that has nothing to show.
        assert!(changed(&s, &caret_in(&s, "plain")).is_empty());
        assert!(changed(&s, &caret_in(&s, " and")).is_empty());
        assert_eq!(changed(&s, &caret_in(&s, "bold")), [1]);
        assert_ne!(s.key(1, &caret_in(&s, "bold")), s.key(1, &caret_in(&s, "slanted")));
        assert_eq!(s.key(1, &caret_in(&s, "bold")), s.key(1, &caret_in(&s, "old")));
        assert_eq!(changed(&s, &caret_in(&s, "Title")), [2]);
        assert_eq!(changed(&s, &caret_in(&s, "---")), [4]);
        // A heading's underline is shown from the heading's own line.
        assert_eq!(changed(&s, &caret_in(&s, "Title\n=")), [7]);
        assert_eq!(changed(&s, &caret_in(&s, "====")), [7]);
        assert_eq!(shown(&mut s, 7, &none()), "");
        let inside = caret_in(&s, "Title\n=");
        assert_eq!(shown(&mut s, 7, &inside), "=====");
    }

    #[test]
    fn another_look_changes_every_key() {
        let mut s = styler("# Title\n\ntext\n\n```\ncode\n```\n");
        let keys = |s: &Styler| (0..s.line_count()).map(|index| s.key(index, &none())).collect::<Vec<u64>>();
        let before = keys(&s);
        assert!(!s.set_look(theme(), MdMetrics::new(12.0)));
        assert_eq!(keys(&s), before);
        assert!(s.set_look(theme(), MdMetrics::new(14.0)));
        let larger = keys(&s);
        assert!(before.iter().zip(&larger).all(|(a, b)| a != b));
        assert_eq!((s.metrics().base, style(&mut s, 2, &none()).look.font), (17.0, Font::ui(17.0)));
        let mut dark = theme();
        dark.dark = true;
        dark.text = Color::hex(0xEEEEEE);
        assert!(s.set_look(dark, MdMetrics::new(14.0)));
        assert!(larger.iter().zip(&keys(&s)).all(|(a, b)| a != b));
        assert_eq!(style(&mut s, 2, &none()).runs.runs[0].attrs.color, Color::hex(0xEEEEEE));
        // Back to the first look: its keys are not used again, since what was laid out for them is gone.
        assert!(s.set_look(theme(), MdMetrics::new(12.0)));
        assert!(before.iter().zip(&keys(&s)).all(|(a, b)| a != b));
    }

    #[test]
    fn an_empty_text_is_one_empty_line() {
        let mut s = Styler::new(theme(), MdMetrics::new(12.0));
        assert_eq!((s.text(), s.line_count(), s.line_range(0)), ("", 1, 0..0));
        let line = style(&mut s, 0, &Reveal::at(0..0));
        assert!(line.runs.runs.is_empty());
        assert_eq!(line.look.height, MdMetrics::new(12.0).blank_height);
        assert!(s.spans_of_line(0).is_empty());
        s.set_text(Arc::from("a *b*"));
        assert_eq!((s.shared_text().as_ref(), s.doc().spans.len(), s.spans_of_line(0)), ("a *b*", 1, &[0][..]));
    }
}
