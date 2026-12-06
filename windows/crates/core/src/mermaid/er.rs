//! Entity relationship diagrams: entities as tables of their attributes (type, name, keys and comment), and the
//! relationships between them as lines with crow's feet for how many of each take part, laid out in layers.

use std::collections::{BTreeMap, HashMap};

use super::class::generics;
use super::flowchart::{edge_shapes, resolved, titled, Measures};
use super::layered::{self, Dir, End};
use super::shapes::{self, Marker};
use super::style::Style;
use super::text::{Block, Fonts, Label, Span};
use super::{error, unquote, Align, Diagram, DiagramError, Paint, Point, Rect, Role, Shape, Source};

/// How many of an entity take part in a relationship with one of the other.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Card {
    One,
    ZeroOrOne,
    OneOrMore,
    ZeroOrMore,
}

impl Card {
    fn marker(self) -> Marker {
        match self {
            Card::One => Marker::One,
            Card::ZeroOrOne => Marker::ZeroOrOne,
            Card::OneOrMore => Marker::OneOrMore,
            Card::ZeroOrMore => Marker::ZeroOrMore,
        }
    }

    /// How it is written on the left of a relationship, and on the right.
    #[cfg(test)]
    pub fn symbols(self) -> (&'static str, &'static str) {
        match self {
            Card::One => ("||", "||"),
            Card::ZeroOrOne => ("|o", "o|"),
            Card::OneOrMore => ("}|", "|{"),
            Card::ZeroOrMore => ("}o", "o{"),
        }
    }
}

/// The ways a cardinality may be written, on either side, a longer one before any it starts with.
const CARDS: [(&str, Card); 21] = [
    ("one or zero", Card::ZeroOrOne),
    ("one or more", Card::OneOrMore),
    ("one or many", Card::OneOrMore),
    ("zero or one", Card::ZeroOrOne),
    ("zero or more", Card::ZeroOrMore),
    ("zero or many", Card::ZeroOrMore),
    ("only one", Card::One),
    ("many(0)", Card::ZeroOrMore),
    ("many(1)", Card::OneOrMore),
    ("many", Card::ZeroOrMore),
    ("one", Card::One),
    ("1+", Card::OneOrMore),
    ("0+", Card::ZeroOrMore),
    ("1", Card::One),
    ("||", Card::One),
    ("|o", Card::ZeroOrOne),
    ("o|", Card::ZeroOrOne),
    ("}|", Card::OneOrMore),
    ("|{", Card::OneOrMore),
    ("}o", Card::ZeroOrMore),
    ("o{", Card::ZeroOrMore),
];

/// The ways the line between the cardinalities may be written, and whether each identifies.
const LINES: [(&str, bool); 6] = [("optionally to", false), ("to", true), ("--", true), ("..", false), (".-", false), ("-.", false)];

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Attribute {
    /// Its type, with `~T~` generics written out.
    pub kind: String,
    pub name: String,
    /// `PK`, `FK` and `UK`, in the order given.
    pub keys: Vec<String>,
    pub comment: String,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Entity {
    pub id: String,
    /// What it is shown as (`id[alias]`).
    pub alias: Option<String>,
    pub attributes: Vec<Attribute>,
    pub classes: Vec<String>,
    pub style: Style,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Relationship {
    pub from: String,
    pub to: String,
    /// How many of `from` one of `to` has, drawn at `from`'s end; and the other way round.
    pub from_card: Card,
    pub to_card: Card,
    /// Drawn as a solid line; one that does not identify is dashed.
    pub identifying: bool,
    pub label: String,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct ErDiagram {
    pub dir: Dir,
    pub entities: Vec<Entity>,
    pub relationships: Vec<Relationship>,
    pub class_defs: Vec<(String, Style)>,
}

pub(crate) fn layout(source: &Source, fonts: &mut Fonts) -> Result<Diagram, DiagramError> {
    let diagram = parse(source)?;
    Ok(draw(&diagram, source.title.as_deref(), fonts))
}

// MARK: - Reading

struct Reader {
    d: ErDiagram,
    index: HashMap<String, usize>,
    /// The entity whose attributes are being read, and the line its `{` is on.
    open: Option<(usize, usize)>,
}

pub(crate) fn parse(source: &Source) -> Result<ErDiagram, DiagramError> {
    let (rest, lines) = source.body();
    let mut r = Reader { d: ErDiagram { dir: Dir::Down, entities: Vec::new(), relationships: Vec::new(), class_defs: Vec::new() }, index: HashMap::new(), open: None };
    if !rest.trim().is_empty() {
        r.line(&rest, source.keyword().map_or(1, |k| k.0))?;
    }
    for (number, line) in lines {
        r.line(line, *number)?;
    }
    if let Some((_, line)) = r.open {
        return Err(error("this entity's `{` is never closed", line));
    }
    Ok(r.d)
}

/// Whether `c` may be part of an entity's name written without quotes.
fn name_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_' || c == '-'
}

/// An entity's name at the start of `text`, in quotes or not, and what follows it.
fn entity_name(text: &str) -> Option<(&str, &str)> {
    let text = text.trim_start();
    if let Some(quoted) = text.strip_prefix('"') {
        let close = quoted.find('"')?;
        return Some((&quoted[..close], &quoted[close + 1..]));
    }
    let end = text.find(|c: char| !name_char(c)).unwrap_or(text.len());
    (end > 0).then(|| text.split_at(end))
}

fn starts_with_ignoring_case(text: &str, prefix: &str) -> bool {
    text.get(..prefix.len()).is_some_and(|start| start.eq_ignore_ascii_case(prefix))
}

/// A cardinality at the start of `text`, and what follows it.
fn card(text: &str) -> Option<(Card, &str)> {
    let text = text.trim_start();
    CARDS.iter().find(|(written, _)| starts_with_ignoring_case(text, written)).map(|(written, card)| (*card, &text[written.len()..]))
}

/// The line between the cardinalities at the start of `text`, whether it identifies, and what follows it.
fn line_kind(text: &str) -> Option<(bool, &str)> {
    let text = text.trim_start();
    LINES.iter().find(|(written, _)| starts_with_ignoring_case(text, written)).map(|(written, identifying)| (*identifying, &text[written.len()..]))
}

/// A piece of an attribute block.
#[derive(Clone, Debug, PartialEq)]
enum Word {
    Plain(String),
    Comma,
    /// Text in quotes.
    Comment(String),
}

/// Reads the words of an attribute block in `text` up to a `}`, and gives what follows the `}`.
fn block_words<'a>(text: &'a str, line: usize, words: &mut Vec<Word>) -> Result<Option<&'a str>, DiagramError> {
    let mut rest = text;
    loop {
        rest = rest.trim_start();
        let Some(c) = rest.chars().next() else { return Ok(None) };
        match c {
            '}' => return Ok(Some(&rest[1..])),
            ',' => {
                words.push(Word::Comma);
                rest = &rest[1..];
            }
            '"' => {
                let close = rest[1..].find('"').ok_or_else(|| error("unclosed quote", line))? + 1;
                words.push(Word::Comment(rest[1..close].to_string()));
                rest = &rest[close + 1..];
            }
            _ => {
                // A word runs to a space, comma, quote or brace, except inside a `~…~` that closes.
                let stop = |c: char| c.is_whitespace() || matches!(c, ',' | '"' | '}');
                let mut end = rest.find(stop).unwrap_or(rest.len());
                let mut from = 0;
                while let Some(open) = rest[from..end].find('~').map(|i| from + i) {
                    let Some(close) = rest[open + 1..].find('~').map(|i| open + 1 + i) else { break };
                    from = close + 1;
                    end = end.max(from + rest[from..].find(stop).unwrap_or(rest.len() - from));
                }
                words.push(Word::Plain(rest[..end].to_string()));
                rest = &rest[end..];
            }
        }
    }
}

fn is_key(word: &str) -> bool {
    ["PK", "FK", "UK"].iter().any(|k| word.eq_ignore_ascii_case(k))
}

/// The attributes written on one line of a block: a type and a name, then keys and a comment if any.
fn attributes(words: &[Word], line: usize, out: &mut Vec<Attribute>) -> Result<(), DiagramError> {
    let mut i = 0;
    while i < words.len() {
        let Word::Plain(kind) = &words[i] else { return Err(error("expected an attribute's type", line)) };
        let Some(Word::Plain(name)) = words.get(i + 1) else { return Err(error(format!("expected a name after the type `{kind}`"), line)) };
        i += 2;
        let mut keys = Vec::new();
        while let Some(word) = words.get(i) {
            match word {
                Word::Plain(key) if is_key(key) => keys.push(key.to_ascii_uppercase()),
                Word::Comma if matches!(words.get(i + 1), Some(Word::Plain(key)) if is_key(key)) => {}
                _ => break,
            }
            i += 1;
        }
        let mut comment = String::new();
        if let Some(Word::Comment(text)) = words.get(i) {
            comment = text.clone();
            i += 1;
        }
        out.push(Attribute { kind: generics(kind), name: name.clone(), keys, comment });
    }
    Ok(())
}

impl Reader {
    fn entity(&mut self, id: &str) -> usize {
        if let Some(&i) = self.index.get(id) {
            return i;
        }
        let i = self.d.entities.len();
        self.d.entities.push(Entity { id: id.to_string(), alias: None, attributes: Vec::new(), classes: Vec::new(), style: Style::default() });
        self.index.insert(id.to_string(), i);
        i
    }

    fn line(&mut self, text: &str, number: usize) -> Result<(), DiagramError> {
        let t = text.trim();
        if let Some((entity, _)) = self.open {
            let mut words = Vec::new();
            let after = block_words(t, number, &mut words)?;
            attributes(&words, number, &mut self.d.entities[entity].attributes)?;
            if let Some(after) = after {
                self.open = None;
                return self.line(after, number);
            }
            return Ok(());
        }
        if t.is_empty() {
            return Ok(());
        }
        let (word, rest) = match t.find(char::is_whitespace) {
            Some(i) => (&t[..i], t[i..].trim()),
            None => (t, ""),
        };
        match word {
            "direction" => self.d.dir = Dir::parse(rest).ok_or_else(|| error(format!("unknown direction `{rest}`"), number))?,
            "classDef" => {
                let (names, declarations) = rest.split_once(char::is_whitespace).unwrap_or((rest, ""));
                let style = Style::parse(declarations);
                for name in names.split(',').map(str::trim).filter(|n| !n.is_empty()) {
                    self.d.class_defs.push((name.to_string(), style.clone()));
                }
            }
            "class" => {
                let (ids, name) = rest.rsplit_once(char::is_whitespace).unwrap_or((rest, ""));
                for id in ids.split(',').map(str::trim).filter(|n| !n.is_empty()) {
                    let i = self.entity(id);
                    self.d.entities[i].classes.push(name.trim().to_string());
                }
            }
            "style" => {
                let (id, declarations) = rest.split_once(char::is_whitespace).unwrap_or((rest, ""));
                let i = self.entity(id);
                self.d.entities[i].style.merge(&Style::parse(declarations));
            }
            _ => self.statement(t, number)?,
        }
        Ok(())
    }

    /// An entity, with its alias, class and attribute block if given, or a relationship from it.
    fn statement(&mut self, t: &str, number: usize) -> Result<(), DiagramError> {
        let (id, mut rest) = entity_name(t).ok_or_else(|| error(format!("expected an entity, found `{t}`"), number))?;
        let entity = self.entity(id);
        if let Some(after) = rest.trim_start().strip_prefix('[') {
            let close = after.find(']').ok_or_else(|| error("expected `]` after the alias", number))?;
            self.d.entities[entity].alias = Some(unquote(&after[..close]).to_string());
            rest = &after[close + 1..];
        }
        if let Some(after) = rest.trim_start().strip_prefix(":::") {
            let end = after.find(|c: char| c.is_whitespace() || c == '{').unwrap_or(after.len());
            self.d.entities[entity].classes.push(after[..end].to_string());
            rest = &after[end..];
        }
        let rest = rest.trim();
        if rest.is_empty() {
            return Ok(());
        }
        if let Some(body) = rest.strip_prefix('{') {
            self.open = Some((entity, number));
            return self.line(body, number);
        }
        self.relationship(id, rest, number)
    }

    /// `from ||--o{ to : label`, with the cardinalities and the line written in symbols or in words.
    fn relationship(&mut self, from: &str, text: &str, number: usize) -> Result<(), DiagramError> {
        let (from_card, rest) = card(text).ok_or_else(|| error(format!("expected a cardinality like `||` or `}}o` after `{from}`"), number))?;
        let (identifying, rest) = line_kind(rest).ok_or_else(|| error("expected `--` or `..` after the first cardinality", number))?;
        let (to_card, rest) = card(rest).ok_or_else(|| error("expected a cardinality like `||` or `o{` after the line", number))?;
        let (to, rest) = entity_name(rest).ok_or_else(|| error("expected an entity after the relationship", number))?;
        let label = rest.trim_start().strip_prefix(':').ok_or_else(|| error(format!("expected `:` and a label after `{to}`"), number))?;
        self.entity(to);
        self.d.relationships.push(Relationship { from: from.to_string(), to: to.to_string(), from_card, to_card, identifying, label: unquote(label).to_string() });
        Ok(())
    }
}

// MARK: - Drawing

/// An entity's text, laid out, and where it goes in its box.
struct Table {
    name: Block,
    /// Each attribute's type, name, keys and comment.
    rows: Vec<[Block; 4]>,
    /// Where each column starts, from the box's left.
    columns: [f32; 4],
    row_h: Vec<f32>,
    header_h: f32,
    w: f32,
    h: f32,
}

fn table(entity: &Entity, fonts: &mut Fonts, style: &Style) -> Table {
    let f = fonts.size;
    let name = fonts.lay(&Label::plain(entity.alias.as_deref().unwrap_or(&entity.id)), f, style.bold.unwrap_or(true), None);
    let rows: Vec<[Block; 4]> = entity
        .attributes
        .iter()
        .map(|a| {
            let comment = Label { lines: vec![vec![Span { text: a.comment.clone(), bold: false, italic: true }]] };
            [
                fonts.lay(&Label::plain(&a.kind), f * 0.92, false, None),
                fonts.lay(&Label::plain(&a.name), f * 0.92, false, None),
                fonts.lay(&Label::plain(&a.keys.join(", ")), f * 0.85, false, None),
                fonts.lay(&comment, f * 0.85, false, Some(f * 16.0)),
            ]
        })
        .collect();
    let pad = f * 0.7;
    let mut columns = [0.0; 4];
    let mut x = pad;
    let mut right = 0.0;
    for (c, start) in columns.iter_mut().enumerate() {
        *start = x;
        let widest = rows.iter().map(|r| r[c].w).fold(0.0, f32::max);
        if widest > 0.0 {
            right = x + widest + pad;
            x += widest + f * 1.1;
        }
    }
    let row_h: Vec<f32> = rows.iter().map(|r| r.iter().filter(|b| !b.is_empty()).map(|b| b.h).fold(f * 0.92, f32::max) + f * 0.45).collect();
    let header_h = name.h + if rows.is_empty() { f * 1.3 } else { f * 0.9 };
    let w = (name.w + f * 2.0).max(right).max(f * 5.0);
    let h = header_h + row_h.iter().sum::<f32>();
    Table { name, rows, columns, row_h, header_h, w, h }
}

/// Where the ends of relationships meet an entity's side: how far they stay from its corners, and from each other.
struct Ends {
    margin: f32,
    gap: f32,
    /// How far an end runs straight out of its side, for its crow's foot.
    reach: f32,
}

impl Ends {
    /// How long a side must be for `count` ends.
    fn room(&self, count: usize) -> f32 {
        if count == 0 {
            0.0
        } else {
            (count - 1) as f32 * self.gap + 2.0 * self.margin
        }
    }
}

fn draw(d: &ErDiagram, title: Option<&str>, fonts: &mut Fonts) -> Diagram {
    let f = fonts.size;
    let m = Measures::new(f);
    let styles: Vec<Style> = d.entities.iter().map(|e| resolved(&e.classes, &e.style, &d.class_defs)).collect();
    let mut tables: Vec<Table> = d.entities.iter().zip(&styles).map(|(e, s)| table(e, fonts, s)).collect();
    let labels: Vec<Block> = d.relationships.iter().map(|r| fonts.lay(&Label::parse(&r.label), f * 0.92, false, Some(m.wrap))).collect();
    let label_pad = (f * 0.3, f * 0.12);
    let marker = f * 0.75;
    let ends = Ends { margin: m.radius + f * 0.6, gap: f * 1.5, reach: marker * 2.5 + f * 0.3 };
    let across = matches!(d.dir, Dir::Right | Dir::Left);
    let index: HashMap<&str, usize> = d.entities.iter().enumerate().map(|(i, e)| (e.id.as_str(), i)).collect();
    let pairs: Vec<(usize, usize)> = d.relationships.iter().map(|r| (index[r.from.as_str()], index[r.to.as_str()])).collect();

    // An entity is long enough across the flow for the ends that meet it on each side: at first those coming in on
    // one side and those going out on the other, then, laid out, those on each side as it turned out.
    let mut before = vec![0usize; tables.len()];
    let mut after = vec![0usize; tables.len()];
    for &(a, b) in pairs.iter().filter(|(a, b)| a != b) {
        after[a] += 1;
        before[b] += 1;
    }
    // The crow's feet stand between an entity and the labels beside it.
    let rank_sep = (ends.reach + f * 0.2) * 2.0;
    let mut graph = layered::Graph { dir: d.dir, node_sep: f * 2.5, rank_sep, edge_sep: f * 1.2, loop_size: ends.reach + f * 0.8, nodes: Vec::new(), edges: Vec::new(), clusters: Vec::new() };
    for t in &tables {
        graph.nodes.push(layered::Node { w: t.w, h: t.h, cluster: None });
    }
    for (k, &(a, b)) in pairs.iter().enumerate() {
        let label = (!labels[k].is_empty()).then(|| (labels[k].w + 2.0 * label_pad.0, labels[k].h + 2.0 * label_pad.1));
        graph.edges.push(layered::Edge { from: End::Node(a), to: End::Node(b), minlen: 1, weight: 1, label });
    }
    let mut placed = layered::Layout::default();
    for pass in 0..3 {
        let mut grown = false;
        for (i, node) in graph.nodes.iter_mut().enumerate() {
            let room = ends.room(before[i].max(after[i]));
            let length = if across { &mut node.h } else { &mut node.w };
            if room > *length + 0.5 {
                *length = room;
                grown = true;
            }
        }
        if pass > 0 && !grown {
            break;
        }
        placed = layered::layout(&graph);
        before.iter_mut().chain(after.iter_mut()).for_each(|c| *c = 0);
        for &(a, b) in pairs.iter().filter(|(a, b)| a != b) {
            let (p, q) = (placed.nodes[a].center(), placed.nodes[b].center());
            let onward = if across { q.x > p.x } else { q.y > p.y };
            let (a_side, b_side) = if onward { (&mut after, &mut before) } else { (&mut before, &mut after) };
            a_side[a] += 1;
            b_side[b] += 1;
        }
    }
    for (t, node) in tables.iter_mut().zip(&graph.nodes) {
        if t.rows.is_empty() {
            t.header_h += node.h - t.h;
        }
        t.w = node.w;
        t.h = node.h;
    }
    let mut out: Vec<Shape> = Vec::new();

    let mut routes: Vec<Vec<Point>> = Vec::new();
    let mut loops = vec![0usize; tables.len()];
    for (k, route) in placed.edges.iter().enumerate() {
        let (a, b) = pairs[k];
        if a == b {
            let r = placed.nodes[a];
            let spread = f * 0.8 + loops[a] as f32 * f * 0.7;
            loops[a] += 1;
            routes.push(self_loop(r, across, ends.reach, graph.loop_size * loops[a] as f32, spread, m.radius));
            continue;
        }
        let mut points = route.points.clone();
        if points.len() >= 2 {
            shapes::clip_start(&mut points, &shapes::rounded_outline(placed.nodes[a], m.radius));
            shapes::clip_end(&mut points, &shapes::rounded_outline(placed.nodes[b], m.radius));
        }
        routes.push(points);
    }
    let label_points: Vec<Option<Point>> = placed.edges.iter().map(|e| e.label).collect();
    attach(&mut routes, &pairs, &placed.nodes, &label_points, across, &ends);

    let mut texts: Vec<(Point, &Block)> = Vec::new();
    for (k, points) in routes.iter().enumerate() {
        if points.len() < 2 {
            continue;
        }
        let r = &d.relationships[k];
        let dash: &[f32] = if r.identifying { &[] } else { &[5.0, 3.5] };
        edge_shapes(points, r.from_card.marker(), r.to_card.marker(), Paint::Role(Role::Edge), m.edge, dash, marker, &mut out);
        if let Some(at) = label_points[k].filter(|_| !labels[k].is_empty()) {
            texts.push((at, &labels[k]));
        }
    }

    for (i, t) in tables.iter().enumerate() {
        let r = placed.nodes[i];
        let style = &styles[i];
        let fill = style.fill.unwrap_or(Paint::Role(Role::NodeFill));
        let stroke = style.stroke.unwrap_or(Paint::Role(Role::NodeStroke));
        let width = style.stroke_width.unwrap_or(m.stroke);
        let mut shape = shapes::rect(r, m.radius, fill, stroke, width);
        shape.dash = style.dash.clone().unwrap_or_default();
        out.push(shape);
        let ink = style.color.or_else(|| shapes::text_on(fill));
        let color = ink.unwrap_or(Paint::Role(Role::Text));
        let secondary = ink.unwrap_or(Paint::Role(Role::SecondaryText));
        t.name.draw(r.center().x, r.y + (t.header_h - t.name.h) / 2.0, Align::Middle, color, &mut out);
        if t.rows.is_empty() {
            continue;
        }
        let mut y = r.y + t.header_h;
        out.push(shapes::line(Point::new(r.x, y), Point::new(r.right(), y), stroke, width));
        for (k, row) in t.rows.iter().enumerate() {
            let h = t.row_h[k];
            // Every other row is shaded, to read across.
            if k % 2 == 1 {
                out.push(shapes::rect(Rect::new(r.x + width / 2.0, y, r.w - width, h), 0.0, Paint::Role(Role::Stripe), Paint::None, 0.0));
            }
            for (c, block) in row.iter().enumerate() {
                let paint = if c == 1 { color } else { secondary };
                block.draw(r.x + t.columns[c], y + (h - block.h) / 2.0, Align::Start, paint, &mut out);
            }
            y += h;
        }
    }

    for (at, block) in texts {
        let r = Rect::centered(at, block.w + 2.0 * label_pad.0, block.h + 2.0 * label_pad.1);
        out.push(shapes::rect(r, 2.0, Paint::Role(Role::EdgeLabelBackground), Paint::None, 0.0));
        block.draw(at.x, at.y - block.h / 2.0, Align::Middle, Paint::Role(Role::Text), &mut out);
    }
    titled(&mut out, title, fonts);
    Diagram { width: placed.width, height: placed.height, shapes: out }
}

/// A relationship from an entity to itself: out of its right side, or out of its bottom when the layout runs across,
/// and back in, `far` out and its ends `spread` either side of the middle. Its ends run straight for `reach`, so
/// that their crow's feet lie along them.
fn self_loop(r: Rect, across: bool, reach: f32, far: f32, spread: f32, radius: f32) -> Vec<Point> {
    let c = r.center();
    let (start, end, n) = if across {
        let half = spread.min(r.w / 2.0 - radius - 1.0).max(0.0);
        (Point::new(c.x - half, r.bottom()), Point::new(c.x + half, r.bottom()), Point::new(0.0, 1.0))
    } else {
        let half = spread.min(r.h / 2.0 - radius - 1.0).max(0.0);
        (Point::new(r.right(), c.y - half), Point::new(r.right(), c.y + half), Point::new(1.0, 0.0))
    };
    let out = |p: Point, by: f32| Point::new(p.x + n.x * by, p.y + n.y * by);
    let far = far.max(reach + 1.0);
    vec![start, out(start, reach * 0.75), out(start, reach), out(start, far), out(end, far), out(end, reach), out(end, reach * 0.75), end]
}

/// Moves the ends of the relationships onto the sides of their entities that face along the flow, spread so that
/// their crow's feet stand apart, each in line with where its route goes next; and lets each end run straight out of
/// its side for the reach, so that its crow's foot lies along the line. Loops are left as they are.
fn attach(routes: &mut [Vec<Point>], pairs: &[(usize, usize)], boxes: &[Rect], labels: &[Option<Point>], across: bool, ends: &Ends) {
    // Every end on each side of each entity (the side's outward direction, 0 to 3), with the route it ends and
    // whether the route starts there.
    let normals = [Point::new(-1.0, 0.0), Point::new(1.0, 0.0), Point::new(0.0, -1.0), Point::new(0.0, 1.0)];
    let mut sides: BTreeMap<(usize, usize), Vec<(usize, bool)>> = BTreeMap::new();
    for (k, route) in routes.iter().enumerate() {
        let (a, b) = pairs[k];
        if a == b || route.len() < 2 {
            continue;
        }
        for (start, this, other) in [(true, a, b), (false, b, a)] {
            let (p, q) = (boxes[this].center(), boxes[other].center());
            let side = if across { usize::from(q.x > p.x) } else { 2 + usize::from(q.y > p.y) };
            sides.entry((this, side)).or_default().push((k, start));
        }
    }
    let mut placed: HashMap<(usize, bool), (Point, Point)> = HashMap::new();
    for ((entity, side), group) in sides {
        let r = boxes[entity];
        let down = side < 2;
        let along = |p: Point| if down { p.y } else { p.x };
        let (lo, hi) = if down { (r.y, r.bottom()) } else { (r.x, r.right()) };
        let (lo, hi) = (lo + ends.margin, hi - ends.margin);
        // In the order of where the routes go next.
        let mut items: Vec<(f32, usize, bool)> = group
            .iter()
            .map(|&(k, start)| {
                let route = &routes[k];
                let next = if start { route[1] } else { route[route.len() - 2] };
                (along(next), k, start)
            })
            .collect();
        items.sort_by(|a, b| a.0.total_cmp(&b.0));
        let n = items.len();
        let mut at: Vec<f32> = items.iter().map(|i| i.0.clamp(lo.min(hi), hi.max(lo))).collect();
        let mean = at.iter().sum::<f32>() / n as f32;
        for i in 1..n {
            at[i] = at[i].max(at[i - 1] + ends.gap);
        }
        let shift = mean - at.iter().sum::<f32>() / n as f32;
        at.iter_mut().for_each(|v| *v += shift);
        if hi <= lo {
            at.iter_mut().for_each(|v| *v = (lo + hi) / 2.0);
        } else if at[n - 1] - at[0] > hi - lo {
            for (i, v) in at.iter_mut().enumerate() {
                *v = lo + (hi - lo) * i as f32 / (n - 1) as f32;
            }
        } else {
            let fit = (lo - at[0]).max(0.0) + (hi - at[n - 1]).min(0.0);
            at.iter_mut().for_each(|v| *v += fit);
        }
        let edge = [r.x, r.right(), r.y, r.bottom()][side];
        for (i, &(_, k, start)) in items.iter().enumerate() {
            let p = if down { Point::new(edge, at[i]) } else { Point::new(at[i], edge) };
            placed.insert((k, start), (p, normals[side]));
        }
    }
    let out = |p: Point, n: Point, by: f32| Point::new(p.x + n.x * by, p.y + n.y * by);
    for (k, route) in routes.iter_mut().enumerate() {
        let (Some(&(s, sn)), Some(&(t, tn))) = (placed.get(&(k, true)), placed.get(&(k, false))) else { continue };
        // Bends within the straight ends are left out, but never the label's.
        let covered = |p: &Point, e: Point, n: Point| {
            let label = labels[k].is_some_and(|l| shapes::distance(l, *p) < 0.5);
            !label && (p.x - e.x) * n.x + (p.y - e.y) * n.y <= ends.reach + 1.0
        };
        let mut inner: Vec<Point> = route[1..route.len() - 1].to_vec();
        while inner.first().is_some_and(|p| covered(p, s, sn)) {
            inner.remove(0);
        }
        while inner.last().is_some_and(|p| covered(p, t, tn)) {
            inner.pop();
        }
        let mut points = vec![s, out(s, sn, ends.reach * 0.75), out(s, sn, ends.reach)];
        points.extend(inner);
        points.extend([out(t, tn, ends.reach), out(t, tn, ends.reach * 0.75), t]);
        *route = points;
    }
}
