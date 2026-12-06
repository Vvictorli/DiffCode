//! State diagrams: states with their descriptions, start and end points, labelled transitions, composite states
//! with concurrent regions, forks, joins and choices, notes, laid out in layers.

use std::collections::HashMap;

use super::flowchart::{edge_shapes, resolved, titled, Measures};
use super::layered::{self, Dir, End};
use super::shapes::{self, Marker, Outline};
use super::style::Style;
use super::text::{Block, Fonts, Label};
use super::{error, unquote, Align, Diagram, DiagramError, Paint, Point, Rect, Role, Shape, Source};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Kind {
    State,
    /// `[*]` that transitions leave.
    Start,
    /// `[*]` that transitions reach.
    End,
    Fork,
    Join,
    Choice,
    Note,
}

impl Kind {
    #[cfg(test)]
    pub fn name(self) -> &'static str {
        match self {
            Kind::State => "state",
            Kind::Start => "start",
            Kind::End => "end",
            Kind::Fork => "fork",
            Kind::Join => "join",
            Kind::Choice => "choice",
            Kind::Note => "note",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct State {
    pub id: String,
    /// What the state is called (`state "…" as id`), its id otherwise.
    pub label: String,
    /// Lines given with `id : …`.
    pub descriptions: Vec<String>,
    pub kind: Kind,
    /// The innermost composite state or region it is in.
    pub scope: Option<usize>,
    /// The composite state it is, drawn around what it holds.
    pub composite: Option<usize>,
    pub classes: Vec<String>,
    pub style: Style,
}

/// A composite state, or one of its concurrent regions.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Composite {
    pub id: String,
    pub parent: Option<usize>,
    pub dir: Option<Dir>,
    pub region: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Transition {
    pub from: String,
    pub to: String,
    pub label: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Side {
    Left,
    Right,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct StateDiagram {
    pub dir: Dir,
    pub states: Vec<State>,
    pub composites: Vec<Composite>,
    pub transitions: Vec<Transition>,
    /// Notes are states of their own kind; each is tied to a state on one side.
    pub notes: Vec<(String, String, Side)>,
    pub class_defs: Vec<(String, Style)>,
}

pub(crate) fn layout(source: &Source, fonts: &mut Fonts) -> Result<Diagram, DiagramError> {
    let diagram = parse(source)?;
    Ok(draw(&diagram, source.title.as_deref(), fonts))
}

// MARK: - Reading

/// A scope on the stack: a composite state, or a region of one (closed with it).
#[derive(Clone, Copy)]
struct Open {
    composite: usize,
    region: bool,
}

struct Reader {
    d: StateDiagram,
    index: HashMap<String, usize>,
    open: Vec<Open>,
    /// A note being written over several lines: the state, the side, the text so far, its first line.
    note: Option<(String, Side, Vec<String>, usize)>,
    notes: usize,
}

pub(crate) fn parse(source: &Source) -> Result<StateDiagram, DiagramError> {
    let (rest, lines) = source.body();
    let mut r = Reader {
        d: StateDiagram { dir: Dir::Down, states: Vec::new(), composites: Vec::new(), transitions: Vec::new(), notes: Vec::new(), class_defs: Vec::new() },
        index: HashMap::new(),
        open: Vec::new(),
        note: None,
        notes: 0,
    };
    if !rest.is_empty() {
        r.line(&rest, source.keyword().map_or(1, |k| k.0))?;
    }
    for (number, line) in lines {
        r.line(line, *number)?;
    }
    if let Some((_, _, _, line)) = r.note {
        return Err(error("this note has no `end note`", line));
    }
    Ok(r.d)
}

/// A state's id at the start of `text` (`[*]` included), the class after `:::`, and what follows.
fn state_ref(text: &str) -> (&str, Option<&str>, &str) {
    let text = text.trim_start();
    let end = if text.starts_with("[*]") { 3 } else { text.find(|c: char| c.is_whitespace() || c == ':' || c == '{').unwrap_or(text.len()) };
    let (id, mut rest) = text.split_at(end);
    let mut class = None;
    if let Some(after) = rest.strip_prefix(":::") {
        let end = after.find(|c: char| c.is_whitespace() || c == ':' || c == '{').unwrap_or(after.len());
        class = Some(&after[..end]);
        rest = &after[end..];
    }
    (id, class, rest)
}

impl Reader {
    fn scope(&self) -> Option<usize> {
        self.open.last().map(|o| o.composite)
    }

    /// The scope's name, for the ids of its start and end.
    fn scope_name(&self) -> String {
        self.scope().map_or_else(|| "root".to_string(), |c| self.d.composites[c].id.clone())
    }

    fn state(&mut self, id: &str, kind: Kind) -> usize {
        if let Some(&i) = self.index.get(id) {
            return i;
        }
        let i = self.d.states.len();
        self.d.states.push(State {
            id: id.to_string(),
            label: id.to_string(),
            descriptions: Vec::new(),
            kind,
            scope: self.scope(),
            composite: None,
            classes: Vec::new(),
            style: Style::default(),
        });
        self.index.insert(id.to_string(), i);
        i
    }

    /// The state a transition names: `[*]` is the scope's start when left and its end when reached.
    fn end_of(&mut self, id: &str, class: Option<&str>, leaving: bool) -> String {
        if id == "[*]" {
            let (suffix, kind) = if leaving { ("start", Kind::Start) } else { ("end", Kind::End) };
            let name = format!("{}_{suffix}", self.scope_name());
            self.state(&name, kind);
            return name;
        }
        let i = self.state(id, Kind::State);
        if let Some(class) = class {
            self.d.states[i].classes.push(class.to_string());
        }
        id.to_string()
    }

    fn line(&mut self, text: &str, number: usize) -> Result<(), DiagramError> {
        let t = text.trim();
        if let Some((state, side, lines, first)) = self.note.take() {
            if t == "end note" {
                self.add_note(&state, side, &lines.join("\n"));
            } else {
                let mut lines = lines;
                lines.push(t.to_string());
                self.note = Some((state, side, lines, first));
            }
            return Ok(());
        }
        if t.is_empty() {
            return Ok(());
        }
        if t == "}" {
            // A region closes with its composite state.
            while let Some(open) = self.open.pop() {
                if !open.region {
                    break;
                }
            }
            return Ok(());
        }
        if t == "--" {
            return self.region(number);
        }
        let (word, rest) = match t.find(char::is_whitespace) {
            Some(i) => (&t[..i], t[i..].trim()),
            None => (t, ""),
        };
        match word {
            "direction" => {
                let dir = Dir::parse(rest).ok_or_else(|| error(format!("unknown direction `{rest}`"), number))?;
                match self.scope() {
                    Some(c) => self.d.composites[c].dir = Some(dir),
                    None => self.d.dir = dir,
                }
            }
            "state" => self.declaration(rest, number)?,
            "note" => self.note_statement(rest, number)?,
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
                    let i = self.state(id, Kind::State);
                    self.d.states[i].classes.push(name.trim().to_string());
                }
            }
            "style" => {
                let (id, declarations) = rest.split_once(char::is_whitespace).unwrap_or((rest, ""));
                let i = self.state(id, Kind::State);
                self.d.states[i].style.merge(&Style::parse(declarations));
            }
            "hide" | "scale" => {}
            _ => self.transition_or_description(t, number)?,
        }
        Ok(())
    }

    /// `--` in a composite state: what came before is its first region, what follows its next.
    fn region(&mut self, number: usize) -> Result<(), DiagramError> {
        let Some(&top) = self.open.last() else { return Err(error("`--` outside a composite state", number)) };
        let owner = if top.region { self.d.composites[top.composite].parent.unwrap_or(top.composite) } else { top.composite };
        if !top.region {
            // The states so far move into a first region.
            let first = self.new_region(owner);
            for s in self.d.states.iter_mut().filter(|s| s.scope == Some(owner)) {
                s.scope = Some(first);
            }
            for c in 0..self.d.composites.len() {
                if c != first && self.d.composites[c].parent == Some(owner) {
                    self.d.composites[c].parent = Some(first);
                }
            }
        } else {
            self.open.pop();
        }
        let next = self.new_region(owner);
        self.open.push(Open { composite: next, region: true });
        Ok(())
    }

    fn new_region(&mut self, owner: usize) -> usize {
        let count = self.d.composites.iter().filter(|c| c.region && c.parent == Some(owner)).count();
        self.d.composites.push(Composite { id: format!("{}/{}", self.d.composites[owner].id, count + 1), parent: Some(owner), dir: None, region: true });
        self.d.composites.len() - 1
    }

    /// `state id`, `state "label" as id`, with `<<fork>>`, `<<join>>`, `<<choice>>`, `:::class` or `{`.
    fn declaration(&mut self, text: &str, number: usize) -> Result<(), DiagramError> {
        let (label, rest) = if let Some(quoted) = text.strip_prefix('"') {
            let close = quoted.find('"').ok_or_else(|| error("unclosed quote", number))?;
            let after = quoted[close + 1..].trim_start();
            let after = after.strip_prefix("as").filter(|a| a.starts_with(char::is_whitespace)).ok_or_else(|| error("expected `as` and an id after the label", number))?;
            (Some(quoted[..close].to_string()), after)
        } else {
            (None, text)
        };
        let (id, class, mut rest) = state_ref(rest);
        if id.is_empty() {
            return Err(error("expected a state after `state`", number));
        }
        // `state id as "label"` is read too.
        let mut label = label;
        if let Some(after) = rest.trim_start().strip_prefix("as ") {
            if let Some(quoted) = after.trim_start().strip_prefix('"') {
                let close = quoted.find('"').ok_or_else(|| error("unclosed quote", number))?;
                label = Some(quoted[..close].to_string());
                rest = &quoted[close + 1..];
            }
        }
        let i = self.state(id, Kind::State);
        if let Some(label) = label {
            self.d.states[i].label = label;
        }
        if let Some(class) = class {
            self.d.states[i].classes.push(class.to_string());
        }
        let mut rest = rest.trim();
        if let Some(after) = rest.strip_prefix("<<") {
            let close = after.find(">>").ok_or_else(|| error("expected `>>`", number))?;
            self.d.states[i].kind = match after[..close].trim() {
                "fork" => Kind::Fork,
                "join" => Kind::Join,
                "choice" => Kind::Choice,
                other => return Err(error(format!("unknown kind of state `<<{other}>>`"), number)),
            };
            rest = after[close + 2..].trim();
        }
        if let Some(after) = rest.strip_prefix(":::") {
            self.d.states[i].classes.push(after.trim_end_matches('{').trim().to_string());
            rest = if after.trim_end().ends_with('{') { "{" } else { "" };
        }
        if rest == "{" {
            let c = match self.d.states[i].composite {
                Some(c) => c,
                None => {
                    self.d.composites.push(Composite { id: id.to_string(), parent: self.scope(), dir: None, region: false });
                    let c = self.d.composites.len() - 1;
                    self.d.states[i].composite = Some(c);
                    c
                }
            };
            self.open.push(Open { composite: c, region: false });
        } else if !rest.is_empty() {
            return Err(error(format!("unexpected `{rest}` after the state"), number));
        }
        Ok(())
    }

    /// `note left of id : text`, or the same without `: text` up to `end note`.
    fn note_statement(&mut self, text: &str, number: usize) -> Result<(), DiagramError> {
        let (side, rest) = if let Some(rest) = text.strip_prefix("left of ") {
            (Side::Left, rest)
        } else if let Some(rest) = text.strip_prefix("right of ") {
            (Side::Right, rest)
        } else {
            return Err(error("expected `left of` or `right of` after `note`", number));
        };
        let (id, _, rest) = state_ref(rest);
        let rest = rest.trim();
        match rest.strip_prefix(':') {
            Some(text) => self.add_note(id, side, text.trim()),
            None if rest.is_empty() => self.note = Some((id.to_string(), side, Vec::new(), number)),
            None => return Err(error(format!("unexpected `{rest}` in the note"), number)),
        }
        Ok(())
    }

    fn add_note(&mut self, id: &str, side: Side, text: &str) {
        self.state(id, Kind::State);
        self.notes += 1;
        let note = format!("note{}", self.notes);
        let i = self.state(&note, Kind::Note);
        self.d.states[i].label = text.to_string();
        // A note stands with its state.
        self.d.states[i].scope = self.d.states[self.index[id]].scope;
        self.d.notes.push((note, id.to_string(), side));
    }

    fn transition_or_description(&mut self, t: &str, number: usize) -> Result<(), DiagramError> {
        // A description may hold an arrow of its own.
        let colon = t.match_indices(':').map(|(i, _)| i).find(|&i| !t[i..].starts_with(":::") && !t[..i].ends_with(':'));
        let arrow = t.find("-->").filter(|&a| colon.is_none_or(|c| a < c));
        let Some(arrow) = arrow else {
            let (id, class, rest) = state_ref(t);
            if id.is_empty() {
                return Err(error(format!("unknown statement `{t}`"), number));
            }
            let i = self.state(id, Kind::State);
            if let Some(class) = class {
                self.d.states[i].classes.push(class.to_string());
            }
            let rest = rest.trim();
            match rest.strip_prefix(':') {
                Some(description) => self.d.states[i].descriptions.push(description.trim().to_string()),
                None if rest.is_empty() => {}
                None => return Err(error(format!("unknown statement `{t}`"), number)),
            }
            return Ok(());
        };
        let (from, from_class, left_rest) = state_ref(&t[..arrow]);
        let (to, to_class, right_rest) = state_ref(&t[arrow + 3..]);
        if from.is_empty() || to.is_empty() || !left_rest.trim().is_empty() {
            return Err(error(format!("expected a state on each side of `-->` in `{t}`"), number));
        }
        let right_rest = right_rest.trim();
        let label = match right_rest.strip_prefix(':') {
            Some(label) => unquote(label.trim()).to_string(),
            None if right_rest.is_empty() => String::new(),
            None => return Err(error(format!("unexpected `{right_rest}` after the transition"), number)),
        };
        let from = self.end_of(from, from_class, true);
        let to = self.end_of(to, to_class, false);
        self.d.transitions.push(Transition { from, to, label });
        Ok(())
    }
}

// MARK: - Drawing

/// The size a state is drawn at, and its text.
struct Laid {
    title: Block,
    body: Vec<Block>,
    w: f32,
    h: f32,
}

fn draw(d: &StateDiagram, title: Option<&str>, fonts: &mut Fonts) -> Diagram {
    let f = fonts.size;
    let m = Measures::new(f);
    let radius = f * 0.45;
    let styles: Vec<Style> = d.states.iter().map(|s| resolved(&s.classes, &s.style, &d.class_defs)).collect();
    let dir_of = |s: &State| {
        let mut scope = s.scope;
        while let Some(c) = scope {
            if let Some(dir) = d.composites[c].dir {
                return dir;
            }
            scope = d.composites[c].parent;
        }
        d.dir
    };
    let mut laid: Vec<Laid> = Vec::new();
    for (s, style) in d.states.iter().zip(&styles) {
        let empty = fonts.lay(&Label::default(), f, false, None);
        let across = matches!(dir_of(s), Dir::Left | Dir::Right);
        let item = match s.kind {
            Kind::Start => Laid { title: empty, body: Vec::new(), w: f * 1.05, h: f * 1.05 },
            Kind::End => Laid { title: empty, body: Vec::new(), w: f * 1.2, h: f * 1.2 },
            Kind::Fork | Kind::Join if across => Laid { title: empty, body: Vec::new(), w: f * 0.5, h: f * 4.0 },
            Kind::Fork | Kind::Join => Laid { title: empty, body: Vec::new(), w: f * 4.0, h: f * 0.5 },
            Kind::Choice => Laid { title: empty, body: Vec::new(), w: f * 1.9, h: f * 1.9 },
            Kind::Note => {
                let block = fonts.lay(&Label::parse(&s.label.replace('\n', "<br>")), f * 0.92, false, Some(m.wrap * 1.2));
                let (w, h) = (block.w + f * 1.4, block.h + f * 1.0);
                Laid { title: block, body: Vec::new(), w, h }
            }
            Kind::State => {
                // One description stands for the name; with more, the first is the name and the rest go below a line.
                let (name, rest): (&str, &[String]) = match s.descriptions.split_first() {
                    Some((first, rest)) if s.label == s.id => (first.as_str(), rest),
                    _ => (s.label.as_str(), s.descriptions.as_slice()),
                };
                let title = fonts.lay(&Label::parse(name), f, style.bold.unwrap_or(false), Some(m.wrap));
                let body: Vec<Block> = rest.iter().map(|t| fonts.lay(&Label::parse(t), f * 0.92, false, Some(m.wrap))).collect();
                let body_h: f32 = body.iter().map(|b| b.h).sum();
                let widest = body.iter().map(|b| b.w).fold(title.w, f32::max);
                let h = title.h + f * 1.2 + if body.is_empty() { 0.0 } else { body_h + f * 0.7 };
                Laid { title, body, w: (widest + f * 2.0).max(f * 4.0), h }
            }
        };
        laid.push(item);
    }

    // Composite states and regions are clusters; their states are nodes.
    let titles: Vec<Block> = (0..d.composites.len())
        .map(|c| {
            if d.composites[c].region {
                return fonts.lay(&Label::default(), f, true, None);
            }
            let label = d.states.iter().find(|s| s.composite == Some(c)).map_or(d.composites[c].id.as_str(), |s| s.label.as_str());
            fonts.lay(&Label::parse(label), f, true, Some(m.wrap * 1.5))
        })
        .collect();
    let mut node_of: Vec<Option<usize>> = vec![None; d.states.len()];
    let mut state_of: Vec<usize> = Vec::new();
    let mut graph = layered::Graph {
        dir: d.dir,
        node_sep: f * 2.5,
        rank_sep: f * 2.6,
        edge_sep: f * 1.2,
        loop_size: f * 1.2,
        nodes: Vec::new(),
        edges: Vec::new(),
        clusters: d
            .composites
            .iter()
            .enumerate()
            .map(|(i, c)| layered::Cluster { parent: c.parent, dir: c.dir, title: (titles[i].w, titles[i].h), pad: if c.region { f * 0.7 } else { f * 0.9 } })
            .collect(),
    };
    for (i, s) in d.states.iter().enumerate() {
        if s.composite.is_none() {
            node_of[i] = Some(graph.nodes.len());
            state_of.push(i);
            graph.nodes.push(layered::Node { w: laid[i].w, h: laid[i].h, cluster: s.scope });
        }
    }
    let index: HashMap<&str, usize> = d.states.iter().enumerate().map(|(i, s)| (s.id.as_str(), i)).collect();
    let end = |id: &str| -> End {
        let s = index[id];
        match d.states[s].composite {
            Some(c) => End::Cluster(c),
            None => End::Node(node_of[s].unwrap_or(0)),
        }
    };
    let labels: Vec<Block> = d.transitions.iter().map(|t| fonts.lay(&Label::parse(&t.label), f * 0.92, false, Some(m.wrap))).collect();
    let label_pad = (f * 0.3, f * 0.12);
    for (k, t) in d.transitions.iter().enumerate() {
        let label = (!labels[k].is_empty()).then(|| (labels[k].w + 2.0 * label_pad.0, labels[k].h + 2.0 * label_pad.1));
        graph.edges.push(layered::Edge { from: end(&t.from), to: end(&t.to), minlen: 1, weight: 1, label });
    }
    // A note on the left comes before its state, one on the right after it.
    let first_note = graph.edges.len();
    for (note, state, side) in &d.notes {
        let (from, to) = match side {
            Side::Left => (end(note), end(state)),
            Side::Right => (end(state), end(note)),
        };
        graph.edges.push(layered::Edge { from, to, minlen: 1, weight: 2, label: None });
    }
    let placed = layered::layout(&graph);
    let mut out: Vec<Shape> = Vec::new();

    // Clusters, outermost first.
    let depth = |mut c: usize| {
        let mut n = 0;
        while let Some(p) = d.composites[c].parent {
            n += 1;
            c = p;
        }
        n
    };
    let mut order: Vec<usize> = (0..d.composites.len()).collect();
    order.sort_by_key(|&c| depth(c));
    for c in order {
        let r = placed.clusters[c];
        if d.composites[c].region {
            let mut shape = shapes::rect(r, radius, Paint::None, Paint::Role(Role::ClusterStroke), m.stroke);
            shape.dash = vec![4.0, 3.0];
            out.push(shape);
            continue;
        }
        let owner = d.states.iter().position(|s| s.composite == Some(c));
        let style = owner.map(|s| styles[s].clone()).unwrap_or_default();
        let fill = style.fill.unwrap_or(Paint::Role(Role::ClusterFill));
        let stroke = style.stroke.unwrap_or(Paint::Role(Role::ClusterStroke));
        out.push(shapes::rect(r, radius, fill, stroke, style.stroke_width.unwrap_or(m.stroke)));
        let top = r.y + layered::title_top(f * 0.9);
        titles[c].draw(r.center().x, top, Align::Middle, style.color.unwrap_or(Paint::Role(Role::Text)), &mut out);
        let line_y = top + titles[c].h + f * 0.35;
        out.push(shapes::line(Point::new(r.x, line_y), Point::new(r.right(), line_y), stroke, m.stroke));
    }

    let outline_of = |e: End| -> Outline {
        match e {
            End::Cluster(c) => shapes::rounded_outline(placed.clusters[c], radius),
            End::Node(n) => {
                let r = placed.nodes[n];
                match d.states[state_of[n]].kind {
                    Kind::Start | Kind::End => shapes::ellipse_outline(r.center(), r.w / 2.0, r.h / 2.0),
                    Kind::Choice => diamond(r),
                    Kind::Fork | Kind::Join | Kind::Note => shapes::rect_outline(r),
                    Kind::State => shapes::rounded_outline(r, radius),
                }
            }
        }
    };
    let mut texts: Vec<(Point, &Block)> = Vec::new();
    for (k, route) in placed.edges.iter().enumerate() {
        if route.points.len() < 2 {
            continue;
        }
        let e = &graph.edges[k];
        let mut points = route.points.clone();
        shapes::clip_start(&mut points, &outline_of(e.from));
        shapes::clip_end(&mut points, &outline_of(e.to));
        if k >= first_note {
            edge_shapes(&points, Marker::None, Marker::None, Paint::Role(Role::Edge), m.edge, &[4.0, 3.0], m.arrow, &mut out);
            continue;
        }
        edge_shapes(&points, Marker::None, Marker::Arrow, Paint::Role(Role::Edge), m.edge, &[], m.arrow, &mut out);
        if let Some(at) = route.label.filter(|_| !labels[k].is_empty()) {
            texts.push((at, &labels[k]));
        }
    }

    for (i, s) in d.states.iter().enumerate() {
        let Some(n) = node_of[i] else { continue };
        let r = placed.nodes[n];
        let style = &styles[i];
        let ink = Paint::Role(Role::Text);
        match s.kind {
            Kind::Start => out.push(shapes::ellipse(r.center(), r.w / 2.0, r.h / 2.0, ink, Paint::None, 0.0)),
            Kind::End => {
                out.push(shapes::ellipse(r.center(), r.w / 2.0 - 0.6, r.h / 2.0 - 0.6, Paint::Role(Role::Background), ink, 1.2));
                out.push(shapes::ellipse(r.center(), r.w * 0.3, r.h * 0.3, ink, Paint::None, 0.0));
            }
            Kind::Fork | Kind::Join => out.push(shapes::rect(r, f * 0.12, style.fill.unwrap_or(ink), Paint::None, 0.0)),
            Kind::Choice => {
                let fill = style.fill.unwrap_or(Paint::Role(Role::NodeFill));
                out.push(shapes::polygon(diamond(r), fill, style.stroke.unwrap_or(Paint::Role(Role::NodeStroke)), m.stroke));
            }
            Kind::Note => {
                out.push(shapes::rect(r, 2.0, Paint::Role(Role::NoteFill), Paint::Role(Role::NoteStroke), m.stroke));
                let block = &laid[i].title;
                block.draw(r.center().x, r.center().y - block.h / 2.0, Align::Middle, Paint::Role(Role::NoteText), &mut out);
            }
            Kind::State => {
                let fill = style.fill.unwrap_or(Paint::Role(Role::NodeFill));
                let stroke = style.stroke.unwrap_or(Paint::Role(Role::NodeStroke));
                let mut shape = shapes::rect(r, radius, fill, stroke, style.stroke_width.unwrap_or(m.stroke));
                shape.dash = style.dash.clone().unwrap_or_default();
                out.push(shape);
                let color = style.color.or_else(|| shapes::text_on(fill)).unwrap_or(Paint::Role(Role::Text));
                let l = &laid[i];
                if l.body.is_empty() {
                    l.title.draw(r.center().x, r.center().y - l.title.h / 2.0, Align::Middle, color, &mut out);
                } else {
                    let mut y = r.y + f * 0.6;
                    l.title.draw(r.center().x, y, Align::Middle, color, &mut out);
                    y += l.title.h + f * 0.6;
                    out.push(shapes::line(Point::new(r.x, y), Point::new(r.right(), y), stroke, m.stroke));
                    y += f * 0.35;
                    for block in &l.body {
                        block.draw(r.x + f * 0.8, y, Align::Start, color, &mut out);
                        y += block.h;
                    }
                }
            }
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

fn diamond(r: Rect) -> Vec<Point> {
    let c = r.center();
    vec![Point::new(c.x, r.y), Point::new(r.right(), c.y), Point::new(c.x, r.bottom()), Point::new(r.x, c.y)]
}
