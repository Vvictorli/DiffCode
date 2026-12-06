//! Mermaid diagrams drawn natively: each kind of diagram is read into a plain model, laid out, and turned into a
//! display list of shapes in points, which a page draws with its own painter (or `to_svg` writes out). No browser,
//! no script: flowcharts, sequence, pie, Gantt, class, state and ER diagrams.
//!
//! Text is measured through `TextMeasure`, so the layout fits the face the page draws in. Colours are roles the
//! page's theme resolves (`DiagramTheme`), except where the source styled something itself.
//!
//! The readers are checked against `Tests/Mermaid/cases.txt`, which prints each model by the text it names, so the
//! Mac version of this engine can be held to the same file.

mod class;
mod er;
mod flowchart;
mod gantt;
mod layered;
mod pie;
mod sequence;
mod shapes;
mod state;
mod style;
mod svg;
mod text;

pub use svg::to_svg;

/// Measures text in the face diagrams are drawn in.
pub trait TextMeasure {
    /// Width and height of `text` (one line) in the interface face at `size` points.
    fn measure(&mut self, text: &str, size: f32, bold: bool) -> (f32, f32);
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    pub x: f32,
    pub y: f32,
}

impl Point {
    pub const fn new(x: f32, y: f32) -> Point {
        Point { x, y }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Rect {
    pub const fn new(x: f32, y: f32, w: f32, h: f32) -> Rect {
        Rect { x, y, w, h }
    }

    pub fn centered(center: Point, w: f32, h: f32) -> Rect {
        Rect::new(center.x - w / 2.0, center.y - h / 2.0, w, h)
    }

    pub fn right(&self) -> f32 {
        self.x + self.w
    }

    pub fn bottom(&self) -> f32 {
        self.y + self.h
    }

    pub fn center(&self) -> Point {
        Point::new(self.x + self.w / 2.0, self.y + self.h / 2.0)
    }

    pub fn contains(&self, p: Point) -> bool {
        p.x >= self.x && p.x <= self.right() && p.y >= self.y && p.y <= self.bottom()
    }

    pub fn union(&self, o: &Rect) -> Rect {
        let (x, y) = (self.x.min(o.x), self.y.min(o.y));
        Rect::new(x, y, self.right().max(o.right()) - x, self.bottom().max(o.bottom()) - y)
    }
}

/// A colour of the theme, by what it is for.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Role {
    Background,
    Text,
    /// Quieter text: edge labels, axis labels, cardinalities.
    SecondaryText,
    NodeFill,
    NodeStroke,
    Edge,
    EdgeLabelBackground,
    ClusterFill,
    ClusterStroke,
    NoteFill,
    NoteStroke,
    NoteText,
    ActorFill,
    ActorStroke,
    ActivationFill,
    ActivationStroke,
    Grid,
    /// Behind every other row of a table or band of a chart.
    Stripe,
    /// Gantt tasks: done, active, critical.
    Done,
    Active,
    Critical,
    /// The palette of pie slices and Gantt sections, by index (taken round).
    Series(u8),
}

/// How a shape is filled or stroked.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Paint {
    None,
    Role(Role),
    /// A colour the source gave, 0xRRGGBB.
    Rgb(u32),
    /// A colour the source gave with its opacity, 0xRRGGBBAA.
    Rgba(u32),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PathOp {
    Move(Point),
    Line(Point),
    Quad(Point, Point),
    Cubic(Point, Point, Point),
    Close,
}

/// Where lines of text stand from their anchor's x.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Align {
    Start,
    Middle,
    End,
}

/// Lines of text in the interface face. `y` is the top of the first line; each line is centred in its
/// `line_height`. `x` is the left edge, the middle or the right edge of every line, as `align` says; `width` is
/// how wide the widest line measured.
#[derive(Clone, Debug, PartialEq)]
pub struct Text {
    pub lines: Vec<String>,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub align: Align,
    pub size: f32,
    pub line_height: f32,
    pub bold: bool,
    pub italic: bool,
    pub underline: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Geometry {
    Rect { rect: Rect, radius: f32 },
    Ellipse { center: Point, rx: f32, ry: f32 },
    Polygon(Vec<Point>),
    Path(Vec<PathOp>),
    /// Drawn in its fill.
    Text(Text),
}

/// One thing drawn. `dash` is a pattern of lengths, on and off, for the stroke (empty: solid).
#[derive(Clone, Debug, PartialEq)]
pub struct Shape {
    pub geometry: Geometry,
    pub fill: Paint,
    pub stroke: Paint,
    pub stroke_width: f32,
    pub dash: Vec<f32>,
}

/// A diagram laid out: its natural size in points and what is drawn, back to front.
#[derive(Clone, Debug, PartialEq)]
pub struct Diagram {
    pub width: f32,
    pub height: f32,
    pub shapes: Vec<Shape>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum DiagramError {
    /// A kind of diagram this engine does not draw: its keyword.
    Unsupported(String),
    /// What could not be read, and on which line of the source (from 1).
    Parse { message: String, line: usize },
}

impl std::fmt::Display for DiagramError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            DiagramError::Unsupported(kind) => write!(f, "{kind} diagrams are not supported"),
            DiagramError::Parse { message, line } => write!(f, "line {line}: {message}"),
        }
    }
}

/// The colours roles stand for, 0xRRGGBBAA.
#[derive(Clone, Debug, PartialEq)]
pub struct DiagramTheme {
    pub background: u32,
    pub text: u32,
    pub secondary_text: u32,
    pub node_fill: u32,
    pub node_stroke: u32,
    pub edge: u32,
    pub edge_label_background: u32,
    pub cluster_fill: u32,
    pub cluster_stroke: u32,
    pub note_fill: u32,
    pub note_stroke: u32,
    pub note_text: u32,
    pub actor_fill: u32,
    pub actor_stroke: u32,
    pub activation_fill: u32,
    pub activation_stroke: u32,
    pub grid: u32,
    pub stripe: u32,
    pub done: u32,
    pub active: u32,
    pub critical: u32,
    /// Never empty.
    pub series: Vec<u32>,
}

impl DiagramTheme {
    pub fn color(&self, role: Role) -> u32 {
        match role {
            Role::Background => self.background,
            Role::Text => self.text,
            Role::SecondaryText => self.secondary_text,
            Role::NodeFill => self.node_fill,
            Role::NodeStroke => self.node_stroke,
            Role::Edge => self.edge,
            Role::EdgeLabelBackground => self.edge_label_background,
            Role::ClusterFill => self.cluster_fill,
            Role::ClusterStroke => self.cluster_stroke,
            Role::NoteFill => self.note_fill,
            Role::NoteStroke => self.note_stroke,
            Role::NoteText => self.note_text,
            Role::ActorFill => self.actor_fill,
            Role::ActorStroke => self.actor_stroke,
            Role::ActivationFill => self.activation_fill,
            Role::ActivationStroke => self.activation_stroke,
            Role::Grid => self.grid,
            Role::Stripe => self.stripe,
            Role::Done => self.done,
            Role::Active => self.active,
            Role::Critical => self.critical,
            Role::Series(i) => self.series[i as usize % self.series.len().max(1)],
        }
    }

    /// The colour a paint stands for, 0xRRGGBBAA; None for no paint.
    pub fn paint(&self, paint: Paint) -> Option<u32> {
        match paint {
            Paint::None => None,
            Paint::Role(role) => Some(self.color(role)),
            Paint::Rgb(rgb) => Some(rgb << 8 | 0xFF),
            Paint::Rgba(rgba) => Some(rgba),
        }
    }

    /// Neutral colours on white, for when there is no page to take them from.
    pub fn light() -> DiagramTheme {
        DiagramTheme {
            background: 0xFFFFFFFF,
            text: 0x1F2328FF,
            secondary_text: 0x59636EFF,
            node_fill: 0xF4F6F8FF,
            node_stroke: 0x8C959FFF,
            edge: 0x59636EFF,
            edge_label_background: 0xFFFFFFFF,
            cluster_fill: 0xF6F8FA80,
            cluster_stroke: 0xC8CED6FF,
            note_fill: 0xFFF8C5FF,
            note_stroke: 0xD4A72CFF,
            note_text: 0x1F2328FF,
            actor_fill: 0xF4F6F8FF,
            actor_stroke: 0x8C959FFF,
            activation_fill: 0xE6EAEFFF,
            activation_stroke: 0x8C959FFF,
            grid: 0xD0D7DEFF,
            stripe: 0x1F232808,
            done: 0xAFB8C1FF,
            active: 0x9ECBFFFF,
            critical: 0xFF8182FF,
            series: PALETTE_LIGHT.to_vec(),
        }
    }

    /// Neutral colours on a dark page.
    pub fn dark() -> DiagramTheme {
        DiagramTheme {
            background: 0x1E1F22FF,
            text: 0xE6EDF3FF,
            secondary_text: 0x9DA7B3FF,
            node_fill: 0x2B2D31FF,
            node_stroke: 0x6E7681FF,
            edge: 0x9DA7B3FF,
            edge_label_background: 0x1E1F22FF,
            cluster_fill: 0xFFFFFF08,
            cluster_stroke: 0x4A5059FF,
            note_fill: 0x3D3A26FF,
            note_stroke: 0x8A7A3AFF,
            note_text: 0xE6EDF3FF,
            actor_fill: 0x2B2D31FF,
            actor_stroke: 0x6E7681FF,
            activation_fill: 0x3A3D43FF,
            activation_stroke: 0x6E7681FF,
            grid: 0x3A3F47FF,
            stripe: 0xFFFFFF0A,
            done: 0x5A626CFF,
            active: 0x2F5F96FF,
            critical: 0xB0464AFF,
            series: PALETTE_DARK.to_vec(),
        }
    }
}

/// Pie slices and Gantt sections on a light page: distinct, not loud, dark text stays readable on each.
pub const PALETTE_LIGHT: [u32; 12] = [
    0x7AA6E0FF, 0xF2A65AFF, 0x7CC6A4FF, 0xE58C8AFF, 0xB59BDCFF, 0xE8C95AFF, 0x6CC3D5FF, 0xD99BC2FF, 0xA7C46AFF,
    0xC9A27EFF, 0x9AA5B1FF, 0x8EB8E8FF,
];

/// The same palette, deeper, for a dark page with light text.
pub const PALETTE_DARK: [u32; 12] = [
    0x3F6FB0FF, 0xB86E28FF, 0x3E8C6BFF, 0xAB4F4DFF, 0x7A5FA8FF, 0xA88A22FF, 0x2F8799FF, 0x9E5E86FF, 0x6C8A30FF,
    0x8C6A4CFF, 0x5F6A76FF, 0x4F7FB8FF,
];

/// Lays out a diagram's source (what stands inside a ```mermaid block) with text at `font_size` points.
pub fn layout(source: &str, font_size: f32, measure: &mut dyn TextMeasure) -> Result<Diagram, DiagramError> {
    let source = Source::read(source);
    let Some((line, keyword)) = source.keyword() else {
        return Err(DiagramError::Parse { message: "empty diagram".into(), line: 1 });
    };
    let mut fonts = text::Fonts::new(font_size, measure);
    let diagram = match keyword.as_str() {
        "flowchart" | "graph" | "flowchart-elk" => flowchart::layout(&source, &mut fonts)?,
        "sequenceDiagram" => sequence::layout(&source, &mut fonts)?,
        "pie" => pie::layout(&source, &mut fonts)?,
        "gantt" => gantt::layout(&source, &mut fonts)?,
        "classDiagram" | "classDiagram-v2" => class::layout(&source, &mut fonts)?,
        "stateDiagram" | "stateDiagram-v2" => state::layout(&source, &mut fonts)?,
        "erDiagram" => er::layout(&source, &mut fonts)?,
        _ => {
            let _ = line;
            return Err(DiagramError::Unsupported(keyword));
        }
    };
    Ok(finish(diagram))
}

/// The diagram moved so that everything drawn is inside it, with a margin, and its size rounded up.
fn finish(mut diagram: Diagram) -> Diagram {
    const MARGIN: f32 = 8.0;
    let Some(bounds) = shapes::bounds(&diagram.shapes) else {
        return Diagram { width: 0.0, height: 0.0, shapes: Vec::new() };
    };
    let (dx, dy) = (MARGIN - bounds.x, MARGIN - bounds.y);
    for shape in &mut diagram.shapes {
        shapes::translate(shape, dx, dy);
    }
    diagram.width = (bounds.w + 2.0 * MARGIN).ceil();
    diagram.height = (bounds.h + 2.0 * MARGIN).ceil();
    diagram
}

/// A diagram's source, read once: its front matter's title and its lines without comments.
pub(crate) struct Source {
    /// The title of a YAML front matter (`---` / `title: …` / `---`).
    pub title: Option<String>,
    /// Lines with comments taken out, each with its number in the source (from 1). Directives (`%%{…}%%`) and
    /// accessibility lines are dropped.
    pub lines: Vec<(usize, String)>,
}

impl Source {
    pub fn read(text: &str) -> Source {
        let mut title = None;
        let raw: Vec<&str> = text.split('\n').map(|l| l.strip_suffix('\r').unwrap_or(l)).collect();
        let mut start = 0;
        // Front matter: the first non-blank line is `---`, up to the next `---`.
        if let Some(first) = raw.iter().position(|l| !l.trim().is_empty()) {
            if raw[first].trim() == "---" {
                if let Some(end) = raw.iter().skip(first + 1).position(|l| l.trim() == "---") {
                    for line in &raw[first + 1..first + 1 + end] {
                        if let Some(value) = line.strip_prefix("title:") {
                            title = Some(unquote(value.trim()).to_string()).filter(|t| !t.is_empty());
                        }
                    }
                    start = first + end + 2;
                }
            }
        }
        let mut lines = Vec::new();
        let mut in_description = false;
        for (i, line) in raw.iter().enumerate().skip(start) {
            let trimmed = line.trim();
            if in_description {
                in_description = !trimmed.contains('}');
                continue;
            }
            if trimmed.starts_with("accTitle") || trimmed.starts_with("accDescr") {
                in_description = trimmed.starts_with("accDescr") && trimmed.contains('{') && !trimmed.contains('}');
                continue;
            }
            lines.push((i + 1, strip_comment(line).to_string()));
        }
        Source { title, lines }
    }

    /// The first word of the diagram (its kind) and its line, past blank lines.
    pub fn keyword(&self) -> Option<(usize, String)> {
        let (number, line) = self.lines.iter().find(|(_, l)| !l.trim().is_empty())?;
        let word: String = line.trim().chars().take_while(|c| !c.is_whitespace() && *c != ';' && *c != ':').collect();
        Some((*number, word))
    }

    /// The lines after the keyword's, and what follows the keyword on its own line.
    pub fn body(&self) -> (String, &[(usize, String)]) {
        let Some(at) = self.lines.iter().position(|(_, l)| !l.trim().is_empty()) else { return (String::new(), &[]) };
        let first = self.lines[at].1.trim();
        let rest = first.find(|c: char| c.is_whitespace() || c == ';' || c == ':').map_or("", |i| &first[i..]);
        (rest.trim().to_string(), &self.lines[at + 1..])
    }

    /// The whole text after the keyword, comments taken out, lines joined again, for readers that work on a stream;
    /// with the line each byte of it (and its end) is on.
    pub fn stream(&self) -> (String, Vec<usize>) {
        let (rest, lines) = self.body();
        let mut last = self.lines.iter().find(|(_, l)| !l.trim().is_empty()).map_or(1, |l| l.0);
        let mut text = rest;
        let mut numbers = vec![last; text.len()];
        for (number, line) in lines {
            text.push('\n');
            text.push_str(line);
            numbers.extend(std::iter::repeat_n(*number, line.len() + 1));
            last = *number;
        }
        numbers.push(last);
        (text, numbers)
    }
}

/// A line without its `%%` comment (outside quotes); a directive line (`%%{…}%%`) is empty.
fn strip_comment(line: &str) -> &str {
    let mut quoted = false;
    let bytes = line.as_bytes();
    for i in 0..bytes.len() {
        match bytes[i] {
            b'"' => quoted = !quoted,
            b'%' if !quoted && bytes.get(i + 1) == Some(&b'%') => return &line[..i],
            _ => {}
        }
    }
    line
}

/// Text without the quotes around it, if it has them.
pub(crate) fn unquote(text: &str) -> &str {
    let t = text.trim();
    if t.len() >= 2 && ((t.starts_with('"') && t.ends_with('"')) || (t.starts_with('\'') && t.ends_with('\''))) {
        &t[1..t.len() - 1]
    } else {
        t
    }
}

/// A parse error at a line.
pub(crate) fn error(message: impl Into<String>, line: usize) -> DiagramError {
    DiagramError::Parse { message: message.into(), line }
}

#[cfg(test)]
mod tests;
