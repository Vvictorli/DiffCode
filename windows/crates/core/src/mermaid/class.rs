//! Class diagrams: classes with their attributes and methods, annotations and generics, the relations between them
//! with cardinalities and labels, namespaces and notes, laid out in layers.

use std::collections::HashMap;

use super::flowchart::{edge_shapes, resolved, titled, Measures};
use super::layered::{self, Dir, End};
use super::shapes::{self, Marker};
use super::style::Style;
use super::text::{Block, Fonts, Label, Span};
use super::{error, unquote, Align, Diagram, DiagramError, Paint, Point, Rect, Role, Shape, Source};

/// What stands at one end of a relation.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Head {
    None,
    /// `<|` or `|>`: inheritance, or realization on a dashed line.
    Triangle,
    /// `*`: composition.
    Diamond,
    /// `o`: aggregation.
    HollowDiamond,
    /// `<` or `>`: association, or dependency on a dashed line.
    Arrow,
    /// `()`: a provided interface.
    Lollipop,
}

impl Head {
    fn marker(self) -> Marker {
        match self {
            Head::None => Marker::None,
            Head::Triangle => Marker::Triangle,
            Head::Diamond => Marker::Diamond,
            Head::HollowDiamond => Marker::HollowDiamond,
            Head::Arrow => Marker::Arrow,
            Head::Lollipop => Marker::Lollipop,
        }
    }
}

/// An attribute or method as it is shown.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Member {
    pub text: String,
    /// `*`: abstract, shown in italics.
    pub abstract_: bool,
    /// `$`: static, shown underlined.
    pub static_: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Class {
    pub id: String,
    /// Shown in place of the id (`class A["…"]`).
    pub label: Option<String>,
    /// The type parameter (`class Box~T~`).
    pub generic: Option<String>,
    pub annotations: Vec<String>,
    pub attributes: Vec<Member>,
    pub methods: Vec<Member>,
    pub namespace: Option<usize>,
    pub classes: Vec<String>,
    pub style: Style,
}

impl Class {
    /// The name as shown: the label or the id, with its type parameter.
    pub fn name(&self) -> String {
        let name = self.label.clone().unwrap_or_else(|| self.id.clone());
        match &self.generic {
            Some(g) => format!("{name}<{}>", generics(g)),
            None => name,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Relation {
    pub from: String,
    pub to: String,
    pub start: Head,
    pub end: Head,
    pub dashed: bool,
    pub label: String,
    /// Cardinalities, written beside each end (`"1" --> "*"`).
    pub from_card: String,
    pub to_card: String,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Note {
    pub text: String,
    /// The class it is attached to (`note for X`).
    pub class: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct ClassDiagram {
    pub dir: Dir,
    pub classes: Vec<Class>,
    pub relations: Vec<Relation>,
    pub notes: Vec<Note>,
    pub namespaces: Vec<String>,
    pub class_defs: Vec<(String, Style)>,
}

pub(crate) fn layout(source: &Source, fonts: &mut Fonts) -> Result<Diagram, DiagramError> {
    let diagram = parse(source)?;
    Ok(draw(&diagram, source.title.as_deref(), fonts))
}

// MARK: - Reading

struct Reader {
    d: ClassDiagram,
    index: HashMap<String, usize>,
    namespaces: Vec<usize>,
    /// The class whose `{ … }` is open, and the line it opened on.
    body: Option<(usize, usize)>,
}

pub(crate) fn parse(source: &Source) -> Result<ClassDiagram, DiagramError> {
    let (rest, lines) = source.body();
    let mut r = Reader {
        d: ClassDiagram { dir: Dir::Down, classes: Vec::new(), relations: Vec::new(), notes: Vec::new(), namespaces: Vec::new(), class_defs: Vec::new() },
        index: HashMap::new(),
        namespaces: Vec::new(),
        body: None,
    };
    if !rest.is_empty() {
        let first = source.keyword().map_or(1, |k| k.0);
        r.line(&rest, first)?;
    }
    for (number, line) in lines {
        r.line(line, *number)?;
    }
    if let Some((_, line)) = r.body {
        return Err(error("this class's `{` is never closed", line));
    }
    Ok(r.d)
}

/// Whether `c` can be part of a class's name.
fn name_char(c: char) -> bool {
    !c.is_whitespace() && !"~[]{}:\"'<>*()|,;`".contains(c)
}

/// A class's name at the start of `text` (in backticks, or plain, with its `~type~`): the id, the type, and what
/// follows.
fn read_name(text: &str) -> Option<(String, Option<String>, &str)> {
    let text = text.trim_start();
    let (id, mut rest) = if let Some(quoted) = text.strip_prefix('`') {
        let close = quoted.find('`')?;
        (quoted[..close].to_string(), &quoted[close + 1..])
    } else {
        let end = text.find(|c: char| !name_char(c)).unwrap_or(text.len());
        (text[..end].to_string(), &text[end..])
    };
    if id.is_empty() {
        return None;
    }
    let mut generic = None;
    if let Some(after) = rest.strip_prefix('~') {
        let close = after.find('~')?;
        generic = Some(after[..close].to_string());
        rest = &after[close + 1..];
    }
    Some((id, generic, rest))
}

/// The index of the first `:` in `text` outside double quotes.
fn colon(text: &str) -> Option<usize> {
    let mut quoted = false;
    for (i, c) in text.char_indices() {
        match c {
            '"' => quoted = !quoted,
            ':' if !quoted => return Some(i),
            _ => {}
        }
    }
    None
}

/// The line of a relation (`--` or `..`) outside double quotes: where it starts, and whether it is dashed.
fn line_token(text: &str) -> Option<(usize, bool)> {
    let bytes = text.as_bytes();
    let mut quoted = false;
    for i in 0..bytes.len() {
        match bytes[i] {
            b'"' => quoted = !quoted,
            b'-' | b'.' if !quoted && bytes.get(i + 1) == Some(&bytes[i]) => return Some((i, bytes[i] == b'.')),
            _ => {}
        }
    }
    None
}

impl Reader {
    fn class(&mut self, id: &str) -> usize {
        if let Some(&i) = self.index.get(id) {
            return i;
        }
        let i = self.d.classes.len();
        self.d.classes.push(Class {
            id: id.to_string(),
            label: None,
            generic: None,
            annotations: Vec::new(),
            attributes: Vec::new(),
            methods: Vec::new(),
            namespace: self.namespaces.last().copied(),
            classes: Vec::new(),
            style: Style::default(),
        });
        self.index.insert(id.to_string(), i);
        i
    }

    /// The class named by a reference, made when it is new, its type kept when it has none yet.
    fn named(&mut self, id: String, generic: Option<String>) -> usize {
        let i = self.class(&id);
        if self.d.classes[i].generic.is_none() {
            self.d.classes[i].generic = generic;
        }
        i
    }

    fn line(&mut self, text: &str, number: usize) -> Result<(), DiagramError> {
        let t = text.trim();
        if t.is_empty() {
            return Ok(());
        }
        if let Some((class, _)) = self.body {
            let (inner, closed) = match t.find('}') {
                Some(i) => (&t[..i], true),
                None => (t, false),
            };
            self.member(class, inner);
            if closed {
                self.body = None;
            }
            return Ok(());
        }
        if t == "}" {
            self.namespaces.pop();
            return Ok(());
        }
        let (word, rest) = match t.find(char::is_whitespace) {
            Some(i) => (&t[..i], t[i..].trim()),
            None => (t, ""),
        };
        match word {
            "direction" => self.d.dir = Dir::parse(rest).ok_or_else(|| error(format!("unknown direction `{rest}`"), number))?,
            "namespace" => {
                let name = rest.trim_end_matches('{').trim();
                let name = name.strip_prefix('`').and_then(|n| n.strip_suffix('`')).unwrap_or(name);
                self.d.namespaces.push(name.to_string());
                self.namespaces.push(self.d.namespaces.len() - 1);
            }
            "class" => self.declaration(rest, number)?,
            "note" => {
                let (class, text) = match rest.strip_prefix("for ") {
                    Some(after) => {
                        let (id, generic, text) = read_name(after).ok_or_else(|| error("expected a class after `note for`", number))?;
                        self.named(id.clone(), generic);
                        (Some(id), text.trim())
                    }
                    None => (None, rest),
                };
                self.d.notes.push(Note { text: unquote(text).replace("\\n", "\n"), class });
            }
            "style" => {
                let (id, declarations) = rest.split_once(char::is_whitespace).unwrap_or((rest, ""));
                let i = self.class(id);
                self.d.classes[i].style.merge(&Style::parse(declarations));
            }
            "classDef" => {
                let (names, declarations) = rest.split_once(char::is_whitespace).unwrap_or((rest, ""));
                let style = Style::parse(declarations);
                for name in names.split(',').map(str::trim).filter(|n| !n.is_empty()) {
                    self.d.class_defs.push((name.to_string(), style.clone()));
                }
            }
            "cssClass" => {
                let (ids, name) = rest.rsplit_once(char::is_whitespace).unwrap_or((rest, ""));
                for id in unquote(ids.trim()).split(',').map(str::trim).filter(|n| !n.is_empty()) {
                    let i = self.class(id);
                    self.d.classes[i].classes.push(name.trim().to_string());
                }
            }
            "click" | "link" | "callback" => {}
            _ if t.starts_with("<<") => {
                let close = t.find(">>").ok_or_else(|| error("expected `>>` after the annotation", number))?;
                let (id, generic, _) = read_name(&t[close + 2..]).ok_or_else(|| error("expected a class after the annotation", number))?;
                let i = self.named(id, generic);
                self.d.classes[i].annotations.push(t[2..close].trim().to_string());
            }
            _ => self.relation_or_member(t, number)?,
        }
        Ok(())
    }

    /// `class Name~T~["label"]:::style { members }`.
    fn declaration(&mut self, text: &str, number: usize) -> Result<(), DiagramError> {
        let (id, generic, mut rest) = read_name(text).ok_or_else(|| error("expected a class name after `class`", number))?;
        let i = self.named(id, generic);
        if let Some(&namespace) = self.namespaces.last() {
            self.d.classes[i].namespace = Some(namespace);
        }
        rest = rest.trim_start();
        if let Some(after) = rest.strip_prefix('[') {
            let close = after.find(']').ok_or_else(|| error("expected `]` after the label", number))?;
            self.d.classes[i].label = Some(unquote(after[..close].trim()).to_string());
            rest = after[close + 1..].trim_start();
        }
        if let Some(after) = rest.strip_prefix(":::") {
            let end = after.find(|c: char| c.is_whitespace() || c == '{').unwrap_or(after.len());
            self.d.classes[i].classes.push(after[..end].to_string());
            rest = after[end..].trim_start();
        }
        if let Some(after) = rest.strip_prefix('{') {
            match after.find('}') {
                Some(close) => self.member(i, &after[..close]),
                None => {
                    self.member(i, after);
                    self.body = Some((i, number));
                }
            }
        } else if !rest.is_empty() {
            return Err(error(format!("unexpected `{rest}` after the class"), number));
        }
        Ok(())
    }

    /// A line of a class's body: an annotation, a method or an attribute.
    fn member(&mut self, class: usize, text: &str) {
        let t = text.trim();
        if t.is_empty() {
            return;
        }
        let c = &mut self.d.classes[class];
        if let Some(inner) = t.strip_prefix("<<").and_then(|r| r.strip_suffix(">>")) {
            c.annotations.push(inner.trim().to_string());
        } else if t.find(')').is_some_and(|i| i > 0) {
            c.methods.push(method(t));
        } else {
            c.attributes.push(attribute(t));
        }
    }

    fn relation_or_member(&mut self, t: &str, number: usize) -> Result<(), DiagramError> {
        let (head, label) = match colon(t) {
            Some(i) => (&t[..i], Some(t[i + 1..].trim())),
            None => (t, None),
        };
        let Some((at, dashed)) = line_token(head) else {
            // `Class : member`, or a class on its own.
            let (id, generic, rest) = read_name(head).ok_or_else(|| error(format!("unknown statement `{t}`"), number))?;
            if !rest.trim().is_empty() {
                return Err(error(format!("unknown statement `{t}`"), number));
            }
            let i = self.named(id, generic);
            match label {
                // `Class:::style`.
                Some(member) if member.starts_with("::") => self.d.classes[i].classes.push(member[2..].trim().to_string()),
                Some(member) => self.member(i, member),
                None => {}
            }
            return Ok(());
        };
        let (left, right) = (head[..at].trim_end(), head[at + 2..].trim_start());
        let (left, start) = left_head(left);
        let (right, end) = right_head(right);
        let (left, from_card) = card_after(left.trim_end());
        let (right, to_card) = card_before(right.trim_start());
        let side = |text: &str| -> Result<(String, Option<String>), DiagramError> {
            match read_name(text) {
                Some((id, generic, rest)) if rest.trim().is_empty() => Ok((id, generic)),
                _ => Err(error(format!("expected a class, found `{}`", text.trim()), number)),
            }
        };
        let (from, from_generic) = side(left)?;
        let (to, to_generic) = side(right)?;
        self.named(from.clone(), from_generic);
        self.named(to.clone(), to_generic);
        let label = label.map(|l| unquote(l).to_string()).unwrap_or_default();
        self.d.relations.push(Relation { from, to, start, end, dashed, label, from_card, to_card });
        Ok(())
    }
}

/// The head written just before the line (`<|`, `*`, `o`, `<`, `()`), and what comes before it.
fn left_head(text: &str) -> (&str, Head) {
    for (token, head) in [("<|", Head::Triangle), ("()", Head::Lollipop), ("*", Head::Diamond), ("<", Head::Arrow)] {
        if let Some(rest) = text.strip_suffix(token) {
            return (rest, head);
        }
    }
    // `o` only on its own, so that a name may end in it.
    if let Some(rest) = text.strip_suffix('o') {
        if rest.is_empty() || rest.ends_with(|c: char| c.is_whitespace() || c == '"') {
            return (rest, Head::HollowDiamond);
        }
    }
    (text, Head::None)
}

/// The head written just after the line (`|>`, `*`, `o`, `>`, `()`), and what comes after it.
fn right_head(text: &str) -> (&str, Head) {
    for (token, head) in [("|>", Head::Triangle), ("()", Head::Lollipop), ("*", Head::Diamond), (">", Head::Arrow)] {
        if let Some(rest) = text.strip_prefix(token) {
            return (rest, head);
        }
    }
    if let Some(rest) = text.strip_prefix('o') {
        if rest.is_empty() || rest.starts_with(|c: char| c.is_whitespace() || c == '"') {
            return (rest, Head::HollowDiamond);
        }
    }
    (text, Head::None)
}

/// A quoted cardinality at the end of `text`, and what comes before it.
fn card_after(text: &str) -> (&str, String) {
    if let Some(inner) = text.strip_suffix('"') {
        if let Some(open) = inner.rfind('"') {
            return (&inner[..open], inner[open + 1..].to_string());
        }
    }
    (text, String::new())
}

/// A quoted cardinality at the start of `text`, and what comes after it.
fn card_before(text: &str) -> (&str, String) {
    if let Some(inner) = text.strip_prefix('"') {
        if let Some(close) = inner.find('"') {
            return (&inner[close + 1..], inner[..close].to_string());
        }
    }
    (text, String::new())
}

/// `~` pairs as angle brackets, outermost first, in each piece between commas; two neighbouring pieces with one
/// `~` each are one type (`Map~K, V~`).
pub(crate) fn generics(text: &str) -> String {
    let mut sets: Vec<&str> = Vec::new();
    for (i, piece) in text.split(',').enumerate() {
        if i > 0 {
            sets.push(",");
        }
        sets.push(piece);
    }
    let mut out: Vec<String> = Vec::new();
    let mut i = 0;
    while i < sets.len() {
        let mut set = sets[i].to_string();
        if set == "," && i > 0 && i + 1 < sets.len() && sets[i - 1].matches('~').count() == 1 && sets[i + 1].matches('~').count() == 1 {
            set = format!("{},{}", sets[i - 1], sets[i + 1]);
            out.pop();
            i += 1;
        }
        out.push(pairs(&set));
        i += 1;
    }
    out.concat()
}

fn pairs(set: &str) -> String {
    let mut chars: Vec<char> = set.chars().collect();
    let count = chars.iter().filter(|c| **c == '~').count();
    if count <= 1 {
        return set.to_string();
    }
    // An odd count that starts with `~` keeps that one.
    let skip = usize::from(count % 2 == 1 && chars.first() == Some(&'~'));
    loop {
        let first = chars.iter().skip(skip).position(|c| *c == '~').map(|i| i + skip);
        let last = chars.iter().rposition(|c| *c == '~');
        match (first, last) {
            (Some(a), Some(b)) if a < b => {
                chars[a] = '<';
                chars[b] = '>';
            }
            _ => break,
        }
    }
    chars.into_iter().collect()
}

fn visibility(text: &str) -> (&str, &str) {
    match text.chars().next() {
        Some(c @ ('+' | '-' | '#' | '~')) => (&text[..c.len_utf8()], &text[c.len_utf8()..]),
        _ => ("", text),
    }
}

/// `+name(parameters) return` with `*` (abstract) or `$` (static) after the brackets or at the end.
fn method(text: &str) -> Member {
    let (vis, rest) = visibility(text);
    let mut member = Member { text: text.to_string(), abstract_: false, static_: false };
    let Some(close) = rest.rfind(')') else { return member };
    let Some(open) = rest[..close].rfind('(').filter(|&o| o > 0) else { return member };
    let name = &rest[..open];
    let parameters = rest[open + 1..close].trim();
    let mut after = &rest[close + 1..];
    let mut classifier = None;
    if let Some(c @ ('$' | '*')) = after.chars().next() {
        classifier = Some(c);
        after = &after[1..];
    }
    let mut returns = after.trim();
    if classifier.is_none() {
        if let Some(c @ ('$' | '*')) = returns.chars().last() {
            classifier = Some(c);
            returns = returns[..returns.len() - 1].trim_end();
        }
    }
    member.text = format!("{vis}{}({})", generics(name), generics(parameters));
    if !returns.is_empty() {
        member.text += &format!(" : {}", generics(returns));
    }
    member.abstract_ = classifier == Some('*');
    member.static_ = classifier == Some('$');
    member
}

/// `+Type name`, with `*` or `$` at the end.
fn attribute(text: &str) -> Member {
    let (vis, rest) = visibility(text);
    let (rest, classifier) = match rest.chars().last() {
        Some(c @ ('$' | '*')) => (&rest[..rest.len() - 1], Some(c)),
        _ => (rest, None),
    };
    Member { text: format!("{vis}{}", generics(rest)), abstract_: classifier == Some('*'), static_: classifier == Some('$') }
}

// MARK: - Drawing

/// A class's text, laid out, and the heights of its parts.
struct Boxed {
    header: Vec<Block>,
    attributes: Vec<(Block, bool)>,
    methods: Vec<(Block, bool)>,
    header_h: f32,
    attributes_h: f32,
    methods_h: f32,
    w: f32,
}

fn boxed(class: &Class, fonts: &mut Fonts, style: &Style) -> Boxed {
    let f = fonts.size;
    let mut header: Vec<Block> = class.annotations.iter().map(|a| fonts.lay(&Label::plain(&format!("«{a}»")), f * 0.85, false, None)).collect();
    let mut name = Label::plain(&class.name());
    if style.italic == Some(true) {
        name.lines.iter_mut().flatten().for_each(|s| s.italic = true);
    }
    header.push(fonts.lay(&name, f, style.bold.unwrap_or(true), None));
    let mut lay = |members: &[Member]| -> Vec<(Block, bool)> {
        members
            .iter()
            .map(|m| {
                let label = Label { lines: vec![vec![Span { text: m.text.clone(), bold: false, italic: m.abstract_ }]] };
                (fonts.lay(&label, f, false, None), m.static_)
            })
            .collect()
    };
    let attributes = lay(&class.attributes);
    let methods = lay(&class.methods);
    let pad_y = f * 0.45;
    let header_h = header.iter().map(|b| b.h).sum::<f32>() + pad_y * 2.0;
    let compartment = |blocks: &[(Block, bool)]| (blocks.iter().map(|b| b.0.h).sum::<f32>() + f * 0.7).max(f * 0.8);
    let shown = !attributes.is_empty() || !methods.is_empty();
    let (attributes_h, methods_h) = if shown { (compartment(&attributes), compartment(&methods)) } else { (0.0, 0.0) };
    let widest = header.iter().map(|b| b.w).chain(attributes.iter().chain(&methods).map(|b| b.0.w)).fold(0.0, f32::max);
    Boxed { header, attributes, methods, header_h, attributes_h, methods_h, w: (widest + f * 1.6).max(f * 5.0) }
}

fn draw(d: &ClassDiagram, title: Option<&str>, fonts: &mut Fonts) -> Diagram {
    let f = fonts.size;
    let m = Measures::new(f);
    let styles: Vec<Style> = d.classes.iter().map(|c| resolved(&c.classes, &c.style, &d.class_defs)).collect();
    let boxes: Vec<Boxed> = d.classes.iter().zip(&styles).map(|(c, s)| boxed(c, fonts, s)).collect();
    let notes: Vec<Block> = d.notes.iter().map(|n| fonts.lay(&Label::parse(&n.text.replace('\n', "<br>")), f * 0.92, false, Some(m.wrap * 1.2))).collect();
    let titles: Vec<Block> = d.namespaces.iter().map(|n| fonts.lay(&Label::plain(n), f, false, Some(m.wrap * 1.5))).collect();
    let labels: Vec<Block> = d.relations.iter().map(|r| fonts.lay(&Label::parse(&r.label), f * 0.92, false, Some(m.wrap))).collect();
    let label_pad = (f * 0.3, f * 0.12);
    let note_pad = (f * 0.7, f * 0.5);
    let n = d.classes.len();

    let mut graph = layered::Graph {
        dir: d.dir,
        node_sep: f * 2.5,
        rank_sep: f * 2.6,
        edge_sep: f * 1.2,
        loop_size: f * 1.2,
        nodes: Vec::new(),
        edges: Vec::new(),
        clusters: titles.iter().map(|t| layered::Cluster { parent: None, dir: None, title: (t.w, t.h), pad: f * 0.9 }).collect(),
    };
    for (c, b) in d.classes.iter().zip(&boxes) {
        graph.nodes.push(layered::Node { w: b.w, h: b.header_h + b.attributes_h + b.methods_h, cluster: c.namespace });
    }
    for block in &notes {
        graph.nodes.push(layered::Node { w: block.w + note_pad.0 * 2.0, h: block.h + note_pad.1 * 2.0, cluster: None });
    }
    let index: HashMap<&str, usize> = d.classes.iter().enumerate().map(|(i, c)| (c.id.as_str(), i)).collect();
    for (k, r) in d.relations.iter().enumerate() {
        let label = (!labels[k].is_empty()).then(|| (labels[k].w + 2.0 * label_pad.0, labels[k].h + 2.0 * label_pad.1));
        graph.edges.push(layered::Edge { from: End::Node(index[r.from.as_str()]), to: End::Node(index[r.to.as_str()]), minlen: 1, weight: 1, label });
    }
    let mut note_links = Vec::new();
    for (k, note) in d.notes.iter().enumerate() {
        if let Some(&c) = note.class.as_deref().and_then(|id| index.get(id)) {
            note_links.push(graph.edges.len());
            graph.edges.push(layered::Edge { from: End::Node(n + k), to: End::Node(c), minlen: 1, weight: 1, label: None });
        }
    }
    let placed = layered::layout(&graph);
    let mut out: Vec<Shape> = Vec::new();

    for (s, r) in placed.clusters.iter().enumerate() {
        out.push(shapes::rect(*r, m.radius, Paint::Role(Role::ClusterFill), Paint::Role(Role::ClusterStroke), m.stroke));
        let top = r.y + layered::title_top(f * 0.9);
        let routes: Vec<&[Point]> = placed.edges.iter().map(|e| e.points.as_slice()).collect();
        let x = shapes::title_x(*r, titles[s].w, titles[s].h, top, f * 0.9, &routes);
        titles[s].draw(x, top, Align::Middle, Paint::Role(Role::Text), &mut out);
    }

    let outline = |i: usize| shapes::rounded_outline(placed.nodes[i], m.radius);
    let mut texts: Vec<(Point, &Block)> = Vec::new();
    let mut cards: Vec<(Point, Point, Block)> = Vec::new();
    for (k, route) in placed.edges.iter().enumerate() {
        if route.points.len() < 2 {
            continue;
        }
        let e = &graph.edges[k];
        let (End::Node(a), End::Node(b)) = (e.from, e.to) else { continue };
        let mut points = route.points.clone();
        shapes::clip_start(&mut points, &outline(a));
        shapes::clip_end(&mut points, &outline(b));
        if note_links.contains(&k) {
            edge_shapes(&points, Marker::None, Marker::None, Paint::Role(Role::Edge), m.edge, &[4.0, 3.0], m.arrow, &mut out);
            continue;
        }
        let r = &d.relations[k];
        let dash: &[f32] = if r.dashed { &[5.0, 3.5] } else { &[] };
        edge_shapes(&points, r.start.marker(), r.end.marker(), Paint::Role(Role::Edge), m.edge, dash, m.arrow, &mut out);
        if let Some(at) = route.label.filter(|_| !labels[k].is_empty()) {
            texts.push((at, &labels[k]));
        }
        let last = points.len() - 1;
        for (card, tip, next) in [(&r.from_card, points[0], points[1]), (&r.to_card, points[last], points[last - 1])] {
            if !card.is_empty() {
                cards.push((tip, shapes::direction(tip, next), fonts.lay(&Label::plain(card), f * 0.85, false, None)));
            }
        }
    }

    for (i, b) in boxes.iter().enumerate() {
        let r = placed.nodes[i];
        let style = &styles[i];
        let fill = style.fill.unwrap_or(Paint::Role(Role::NodeFill));
        let stroke = style.stroke.unwrap_or(Paint::Role(Role::NodeStroke));
        let width = style.stroke_width.unwrap_or(m.stroke);
        let mut shape = shapes::rect(r, m.radius, fill, stroke, width);
        shape.dash = style.dash.clone().unwrap_or_default();
        out.push(shape);
        let color = style.color.or_else(|| shapes::text_on(fill)).unwrap_or(Paint::Role(Role::Text));
        let mut y = r.y + f * 0.45;
        for block in &b.header {
            block.draw(r.center().x, y, Align::Middle, color, &mut out);
            y += block.h;
        }
        if b.attributes_h > 0.0 {
            let mut y = r.y + b.header_h;
            for (members, h) in [(&b.attributes, b.attributes_h), (&b.methods, b.methods_h)] {
                out.push(shapes::line(Point::new(r.x, y), Point::new(r.right(), y), stroke, width));
                let mut line_y = y + f * 0.35;
                for (block, underline) in members.iter() {
                    block.draw_styled(r.x + f * 0.8, line_y, Align::Start, color, *underline, &mut out);
                    line_y += block.h;
                }
                y += h;
            }
        }
    }

    for (k, block) in notes.iter().enumerate() {
        let r = placed.nodes[n + k];
        out.push(shapes::rect(r, 2.0, Paint::Role(Role::NoteFill), Paint::Role(Role::NoteStroke), m.stroke));
        block.draw(r.center().x, r.center().y - block.h / 2.0, Align::Middle, Paint::Role(Role::NoteText), &mut out);
    }

    let mut taken: Vec<Rect> = placed.nodes.clone();
    for (at, block) in texts {
        let r = Rect::centered(at, block.w + 2.0 * label_pad.0, block.h + 2.0 * label_pad.1);
        out.push(shapes::rect(r, 2.0, Paint::Role(Role::EdgeLabelBackground), Paint::None, 0.0));
        block.draw(at.x, at.y - block.h / 2.0, Align::Middle, Paint::Role(Role::Text), &mut out);
        taken.push(r);
    }
    // Cardinalities beside the line near each end, clear of the marker there: on the first side, or the other, or a
    // little further along, wherever they run into nothing drawn before.
    for (tip, dir, block) in cards {
        let normal = Point::new(-dir.y, dir.x);
        let spot = |side: f32, further: f32| {
            let along = m.arrow * 2.0 + f * 0.3 + further + dir.x.abs() * block.w / 2.0 + dir.y.abs() * block.h / 2.0;
            let across = (f * 0.35 + normal.x.abs() * block.w / 2.0 + normal.y.abs() * block.h / 2.0) * side;
            Rect::centered(Point::new(tip.x + dir.x * along + normal.x * across, tip.y + dir.y * along + normal.y * across), block.w, block.h)
        };
        let apart = |a: &Rect, b: &Rect| a.right() <= b.x || b.right() <= a.x || a.bottom() <= b.y || b.bottom() <= a.y;
        let spots = [spot(1.0, 0.0), spot(-1.0, 0.0), spot(1.0, f), spot(-1.0, f)];
        let r = spots.iter().copied().find(|r| taken.iter().all(|t| apart(t, r))).unwrap_or(spots[0]);
        block.draw(r.center().x, r.y, Align::Middle, Paint::Role(Role::SecondaryText), &mut out);
        taken.push(r);
    }
    titled(&mut out, title, fonts);
    Diagram { width: placed.width, height: placed.height, shapes: out }
}
