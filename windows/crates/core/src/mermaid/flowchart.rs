//! Flowcharts (`flowchart`, `graph`): nodes in fourteen shapes, edges of four strokes with arrows, circles or
//! crosses at either end, labels, subgraphs (nested, with their own direction), and the styles the source gives
//! (`classDef`, `class`, `:::`, `style`, `linkStyle`).

use std::collections::HashMap;

use super::layered::{self, Dir, End};
use super::shapes::{self, Marker, Outline};
use super::style::Style;
use super::text::{Block, Fonts, Label};
use super::{error, unquote, Align, Diagram, DiagramError, Paint, PathOp, Point, Rect, Role, Shape, Source};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum NodeShape {
    Rect,
    Round,
    Stadium,
    Subroutine,
    Cylinder,
    Circle,
    DoubleCircle,
    Asymmetric,
    Rhombus,
    Hexagon,
    LeanRight,
    LeanLeft,
    Trapezoid,
    InvTrapezoid,
}

impl NodeShape {
    #[cfg(test)]
    pub fn name(self) -> &'static str {
        match self {
            NodeShape::Rect => "rect",
            NodeShape::Round => "round",
            NodeShape::Stadium => "stadium",
            NodeShape::Subroutine => "subroutine",
            NodeShape::Cylinder => "cylinder",
            NodeShape::Circle => "circle",
            NodeShape::DoubleCircle => "double-circle",
            NodeShape::Asymmetric => "asymmetric",
            NodeShape::Rhombus => "rhombus",
            NodeShape::Hexagon => "hexagon",
            NodeShape::LeanRight => "lean-right",
            NodeShape::LeanLeft => "lean-left",
            NodeShape::Trapezoid => "trapezoid",
            NodeShape::InvTrapezoid => "inv-trapezoid",
        }
    }

    /// The shapes of the attribute syntax (`A@{ shape: … }`), by their names and aliases.
    fn named(name: &str) -> Option<NodeShape> {
        Some(match name {
            "rect" | "rectangle" | "proc" | "process" => NodeShape::Rect,
            "rounded" | "event" => NodeShape::Round,
            "stadium" | "pill" | "terminal" => NodeShape::Stadium,
            "subroutine" | "subproc" | "fr-rect" | "framed-rectangle" | "subprocess" => NodeShape::Subroutine,
            "cyl" | "cylinder" | "db" | "database" => NodeShape::Cylinder,
            "circle" | "circ" | "sm-circ" | "small-circle" | "start" => NodeShape::Circle,
            "dbl-circ" | "double-circle" | "fr-circ" | "framed-circle" | "stop" => NodeShape::DoubleCircle,
            "odd" | "asymmetric" => NodeShape::Asymmetric,
            "diam" | "diamond" | "decision" | "question" => NodeShape::Rhombus,
            "hex" | "hexagon" | "prepare" => NodeShape::Hexagon,
            "lean-r" | "lean-right" | "in-out" => NodeShape::LeanRight,
            "lean-l" | "lean-left" | "out-in" => NodeShape::LeanLeft,
            "trap-b" | "trapezoid" | "priority" | "trapezoid-bottom" => NodeShape::Trapezoid,
            "trap-t" | "inv-trapezoid" | "manual" | "trapezoid-top" => NodeShape::InvTrapezoid,
            _ => return None,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Stroke {
    Normal,
    Thick,
    Dotted,
    Invisible,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct FlowNode {
    pub id: String,
    pub label: Label,
    pub shape: NodeShape,
    pub classes: Vec<String>,
    pub style: Style,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct FlowEdge {
    pub from: String,
    pub to: String,
    pub label: Label,
    pub stroke: Stroke,
    pub start: Marker,
    pub end: Marker,
    /// Ranks between its ends, at least: 1, and one more for each extra dash.
    pub length: usize,
    pub style: Style,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Subgraph {
    pub id: String,
    pub title: Label,
    pub parent: Option<usize>,
    pub dir: Option<Dir>,
    /// The nodes directly in it.
    pub nodes: Vec<String>,
    pub classes: Vec<String>,
    pub style: Style,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Flowchart {
    pub dir: Dir,
    pub nodes: Vec<FlowNode>,
    pub edges: Vec<FlowEdge>,
    pub subgraphs: Vec<Subgraph>,
    pub class_defs: Vec<(String, Style)>,
}

/// An edge as Mermaid writes it, for the test cases: `-->`, `-.->`, `==>`, `<-->`, `---o`, `~~~`.
#[cfg(test)]
pub(crate) fn link_text(stroke: Stroke, start: Marker, end: Marker, length: usize) -> String {
    let head = |m: Marker, left: bool| match m {
        Marker::Arrow => if left { "<" } else { ">" },
        Marker::Circle => "o",
        Marker::Cross => "x",
        _ => "",
    };
    let (a, b) = (head(start, true), head(end, false));
    match stroke {
        Stroke::Normal => format!("{a}{}{}", "-".repeat(length + 1), if b.is_empty() { "-" } else { b }),
        Stroke::Thick => format!("{a}{}{}", "=".repeat(length + 1), if b.is_empty() { "=" } else { b }),
        Stroke::Dotted => format!("{a}-{}-{b}", ".".repeat(length)),
        Stroke::Invisible => "~".repeat(length + 2),
    }
}

pub(crate) fn layout(source: &Source, fonts: &mut Fonts) -> Result<Diagram, DiagramError> {
    let chart = parse(source)?;
    Ok(draw(&chart, source.title.as_deref(), fonts))
}

// MARK: - Reading

struct Link {
    stroke: Stroke,
    start: Marker,
    end: Marker,
    length: usize,
    label: Option<String>,
}

struct Reader<'a> {
    text: &'a str,
    i: usize,
    lines: &'a [usize],
    chart: Flowchart,
    index: HashMap<String, usize>,
    /// The subgraphs open where the reader is, innermost last, and what each has named so far.
    open: Vec<(usize, Vec<String>)>,
    closed: Vec<(usize, Vec<String>)>,
    link_styles: Vec<(Option<usize>, Style)>,
    class_assignments: Vec<(String, Vec<String>)>,
    styles: Vec<(String, Style)>,
    /// The names given to edges (`e1@-->`), whose attributes (`e1@{ animate: true }`) are not nodes.
    edge_names: Vec<String>,
}

pub(crate) fn parse(source: &Source) -> Result<Flowchart, DiagramError> {
    let (text, lines) = source.stream();
    let mut r = Reader {
        text: &text,
        i: 0,
        lines: &lines,
        chart: Flowchart { dir: Dir::Down, nodes: Vec::new(), edges: Vec::new(), subgraphs: Vec::new(), class_defs: Vec::new() },
        index: HashMap::new(),
        open: Vec::new(),
        closed: Vec::new(),
        link_styles: Vec::new(),
        class_assignments: Vec::new(),
        styles: Vec::new(),
        edge_names: Vec::new(),
    };
    // The direction after the keyword, if any.
    r.skip_spaces();
    let word = r.peek_word();
    if let Some(dir) = Dir::parse(&word).filter(|_| !word.is_empty()) {
        r.i += word.len();
        r.chart.dir = dir;
    }
    r.statements()?;
    r.finish()
}

impl Reader<'_> {
    fn line(&self) -> usize {
        self.lines.get(self.i).or(self.lines.last()).copied().unwrap_or(1)
    }

    fn rest(&self) -> &str {
        &self.text[self.i..]
    }

    fn peek(&self) -> Option<char> {
        self.rest().chars().next()
    }

    fn skip_spaces(&mut self) {
        while let Some(c) = self.peek() {
            if c == ' ' || c == '\t' {
                self.i += 1;
            } else {
                break;
            }
        }
    }

    /// Letters, digits and the like, as far as they go.
    fn peek_word(&self) -> String {
        self.rest().chars().take_while(|c| c.is_alphanumeric() || *c == '_' || *c == '-').collect()
    }

    /// The rest of the line, without a `;` at its end.
    fn take_line(&mut self) -> String {
        let rest = self.rest();
        let end = rest.find('\n').unwrap_or(rest.len());
        let line = rest[..end].trim().trim_end_matches(';').trim().to_string();
        self.i += end;
        line
    }

    fn statements(&mut self) -> Result<(), DiagramError> {
        loop {
            while let Some(c) = self.peek() {
                if c.is_whitespace() || c == ';' {
                    self.i += c.len_utf8();
                } else {
                    break;
                }
            }
            if self.i >= self.text.len() {
                break;
            }
            let word: String = self.rest().chars().take_while(|c| c.is_ascii_alphabetic()).collect();
            let after = self.rest()[word.len()..].chars().next();
            let boundary = after.is_none_or(|c| c.is_whitespace() || c == ';');
            match word.as_str() {
                "subgraph" if boundary => {
                    self.i += word.len();
                    let header = self.take_line();
                    self.open_subgraph(&header);
                }
                "end" if boundary => {
                    self.i += word.len();
                    let Some((index, named)) = self.open.pop() else {
                        return Err(error("`end` without a subgraph", self.line()));
                    };
                    let id = self.chart.subgraphs[index].id.clone();
                    if let Some(parent) = self.open.last_mut() {
                        parent.1.push(id);
                    }
                    self.closed.push((index, named));
                }
                "direction" if boundary => {
                    self.i += word.len();
                    let line = self.take_line();
                    let dir = Dir::parse(&line).ok_or_else(|| error(format!("unknown direction `{line}`"), self.line()))?;
                    match self.open.last() {
                        Some((index, _)) => self.chart.subgraphs[*index].dir = Some(dir),
                        None => self.chart.dir = dir,
                    }
                }
                "classDef" if boundary => {
                    self.i += word.len();
                    let line = self.take_line();
                    let (names, declarations) = line.split_once(char::is_whitespace).unwrap_or((&line, ""));
                    let style = Style::parse(declarations);
                    for name in names.split(',').map(str::trim).filter(|n| !n.is_empty()) {
                        self.chart.class_defs.push((name.to_string(), style.clone()));
                    }
                }
                "class" if boundary => {
                    self.i += word.len();
                    let line = self.take_line();
                    let mut parts = line.split_whitespace();
                    let ids: Vec<String> = parts.next().unwrap_or("").split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
                    let classes: Vec<String> = parts.flat_map(|p| p.split(',')).map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
                    for id in ids {
                        self.class_assignments.push((id, classes.clone()));
                    }
                }
                "style" if boundary => {
                    self.i += word.len();
                    let line = self.take_line();
                    let (id, declarations) = line.split_once(char::is_whitespace).unwrap_or((&line, ""));
                    self.styles.push((id.trim().to_string(), Style::parse(declarations)));
                }
                "linkStyle" if boundary => {
                    self.i += word.len();
                    let line = self.take_line();
                    let (which, mut declarations) = line.split_once(char::is_whitespace).unwrap_or((&line, ""));
                    if let Some(rest) = declarations.trim_start().strip_prefix("interpolate") {
                        declarations = rest.trim_start().split_once(char::is_whitespace).map_or("", |(_, d)| d);
                    }
                    let style = Style::parse(declarations);
                    if which == "default" {
                        self.link_styles.push((None, style));
                    } else {
                        for index in which.split(',').filter_map(|n| n.trim().parse::<usize>().ok()) {
                            self.link_styles.push((Some(index), style.clone()));
                        }
                    }
                }
                "click" | "callback" | "href" if boundary => {
                    self.take_line();
                }
                _ => self.statement()?,
            }
        }
        if !self.open.is_empty() {
            return Err(error("subgraph without `end`", self.line()));
        }
        Ok(())
    }

    fn open_subgraph(&mut self, header: &str) {
        let n = self.chart.subgraphs.len();
        let (id, title) = match header.find('[') {
            Some(open) if header.ends_with(']') => (header[..open].trim().to_string(), unquote(&header[open + 1..header.len() - 1]).to_string()),
            _ if header.starts_with('"') => (format!("subGraph{n}"), unquote(header).to_string()),
            _ if header.is_empty() => (format!("subGraph{n}"), String::new()),
            // A title with spaces in it is no name: the subgraph gets one of its own.
            _ if header.contains(char::is_whitespace) => (format!("subGraph{n}"), header.to_string()),
            _ => (header.to_string(), header.to_string()),
        };
        let id = if id.is_empty() { format!("subGraph{n}") } else { id };
        self.chart.subgraphs.push(Subgraph {
            id,
            title: Label::parse(&title),
            parent: None,
            dir: None,
            nodes: Vec::new(),
            classes: Vec::new(),
            style: Style::default(),
        });
        self.open.push((n, Vec::new()));
    }

    /// Nodes joined by edges: `A --> B & C -.-> D`.
    fn statement(&mut self) -> Result<(), DiagramError> {
        let save = self.i;
        let name = self.identifier();
        if self.rest().starts_with("@{") && self.edge_names.contains(&name) {
            let line = self.line();
            let end = self.rest().find('}').ok_or_else(|| error("unclosed `@{`", line))?;
            self.i += end + 1;
            return Ok(());
        }
        self.i = save;
        let mut left = self.group()?;
        while let Some(link) = self.link()? {
            let right = self.group()?;
            let label = link.label.as_deref().map(|t| Label::parse(unquote(t))).unwrap_or_default();
            for a in &left {
                for b in &right {
                    self.chart.edges.push(FlowEdge {
                        from: a.clone(),
                        to: b.clone(),
                        label: label.clone(),
                        stroke: link.stroke,
                        start: link.start,
                        end: link.end,
                        length: link.length,
                        style: Style::default(),
                    });
                }
            }
            left = right;
        }
        self.skip_spaces();
        match self.peek() {
            None | Some('\n') | Some(';') => Ok(()),
            Some(c) => Err(error(format!("unexpected `{c}`"), self.line())),
        }
    }

    fn group(&mut self) -> Result<Vec<String>, DiagramError> {
        let mut ids = vec![self.node()?];
        loop {
            self.skip_spaces();
            if self.peek() == Some('&') {
                self.i += 1;
                ids.push(self.node()?);
            } else {
                return Ok(ids);
            }
        }
    }

    fn node(&mut self) -> Result<String, DiagramError> {
        self.skip_spaces();
        let id = self.identifier();
        if id.is_empty() {
            let found = self.peek().map_or("the end".to_string(), |c| format!("`{c}`"));
            return Err(error(format!("expected a node, found {found}"), self.line()));
        }
        let index = self.mention(&id);
        if let Some((shape, text)) = self.shape()? {
            let node = &mut self.chart.nodes[index];
            node.shape = shape;
            node.label = Label::parse(&text);
        } else if self.rest().starts_with("@{") {
            self.attributes(index)?;
        }
        while self.rest().starts_with(":::") {
            self.i += 3;
            let class = self.identifier();
            if !class.is_empty() {
                self.chart.nodes[index].classes.push(class);
            }
        }
        Ok(id)
    }

    /// A node's name: letters, digits, `_`, `.`, and `-` between them.
    fn identifier(&mut self) -> String {
        let rest = self.rest();
        let mut end = 0;
        let mut chars = rest.char_indices().peekable();
        while let Some((i, c)) = chars.next() {
            let next = chars.peek().map(|(_, n)| *n);
            let ok = c.is_alphanumeric() || c == '_' || c == '$' || (c == '.' && i > 0 && next.is_some_and(|n| n.is_alphanumeric())) || (c == '-' && i > 0 && next.is_some_and(|n| n.is_alphanumeric() || n == '_'));
            if !ok {
                break;
            }
            end = i + c.len_utf8();
        }
        let id = rest[..end].to_string();
        self.i += end;
        id
    }

    fn mention(&mut self, id: &str) -> usize {
        if let Some((_, named)) = self.open.last_mut() {
            if !named.iter().any(|n| n == id) {
                named.push(id.to_string());
            }
        }
        if let Some(&i) = self.index.get(id) {
            return i;
        }
        self.chart.nodes.push(FlowNode { id: id.to_string(), label: Label::plain(id), shape: NodeShape::Rect, classes: Vec::new(), style: Style::default() });
        self.index.insert(id.to_string(), self.chart.nodes.len() - 1);
        self.chart.nodes.len() - 1
    }

    /// A shape and the text in it, right after a node's name: `[text]`, `(text)`, `{{text}}`, `[/text\]`…
    fn shape(&mut self) -> Result<Option<(NodeShape, String)>, DiagramError> {
        const OPENERS: [(&str, &[(&str, NodeShape)]); 12] = [
            ("(((", &[(")))", NodeShape::DoubleCircle)]),
            ("((", &[("))", NodeShape::Circle)]),
            ("([", &[("])", NodeShape::Stadium)]),
            ("(", &[(")", NodeShape::Round)]),
            ("[[", &[("]]", NodeShape::Subroutine)]),
            ("[(", &[(")]", NodeShape::Cylinder)]),
            ("[/", &[("/]", NodeShape::LeanRight), ("\\]", NodeShape::Trapezoid)]),
            ("[\\", &[("\\]", NodeShape::LeanLeft), ("/]", NodeShape::InvTrapezoid)]),
            ("[", &[("]", NodeShape::Rect)]),
            ("{{", &[("}}", NodeShape::Hexagon)]),
            ("{", &[("}", NodeShape::Rhombus)]),
            (">", &[("]", NodeShape::Asymmetric)]),
        ];
        let line = self.line();
        let Some((opener, closers)) = OPENERS.iter().find(|(o, _)| self.rest().starts_with(o)) else { return Ok(None) };
        let start = self.i + opener.len();
        let body = &self.text[start..];
        let trimmed = body.trim_start_matches([' ', '\t']);
        if trimmed.starts_with('"') {
            // A quoted label runs to the next quote; the closer follows it.
            let q = start + (body.len() - trimmed.len());
            let Some(end) = self.text[q + 1..].find('"') else { return Err(error("unclosed quote", line)) };
            let text = self.text[q + 1..q + 1 + end].to_string();
            let after = q + 1 + end + 1;
            let tail = &self.text[after..];
            let gap = tail.len() - tail.trim_start_matches([' ', '\t']).len();
            for (closer, shape) in closers.iter() {
                if tail[gap..].starts_with(closer) {
                    self.i = after + gap + closer.len();
                    return Ok(Some((*shape, text)));
                }
            }
            return Err(error(format!("expected `{}` after the label", closers[0].0), line));
        }
        let found = closers.iter().filter_map(|(closer, shape)| body.find(closer).map(|at| (at, closer.len(), *shape))).min_by_key(|f| f.0);
        let Some((at, length, shape)) = found else { return Err(error(format!("expected `{}`", closers[0].0), line)) };
        let text = body[..at].to_string();
        if text.contains('\n') {
            return Err(error(format!("expected `{}` before the end of the line", closers[0].0), line));
        }
        self.i = start + at + length;
        Ok(Some((shape, text)))
    }

    /// `@{ shape: diamond, label: "Text" }`.
    fn attributes(&mut self, index: usize) -> Result<(), DiagramError> {
        let line = self.line();
        let body_start = self.i + 2;
        let mut quoted = false;
        let mut end = None;
        for (k, c) in self.text[body_start..].char_indices() {
            match c {
                '"' => quoted = !quoted,
                '}' if !quoted => {
                    end = Some(body_start + k);
                    break;
                }
                _ => {}
            }
        }
        let Some(end) = end else { return Err(error("unclosed `@{`", line)) };
        let body = self.text[body_start..end].to_string();
        self.i = end + 1;
        for pair in split_outside_quotes(&body) {
            let Some((key, value)) = pair.split_once(':') else { continue };
            let value = unquote(value.trim());
            match key.trim() {
                "shape" => {
                    if let Some(shape) = NodeShape::named(value) {
                        self.chart.nodes[index].shape = shape;
                    }
                }
                "label" => self.chart.nodes[index].label = Label::parse(value),
                _ => {}
            }
        }
        Ok(())
    }

    /// An edge between two groups of nodes, with its label if it has one; None (and nothing read) when what
    /// follows is not one.
    fn link(&mut self) -> Result<Option<Link>, DiagramError> {
        let save = self.i;
        self.skip_spaces();
        // An edge's own name (`e1@-->`) is not shown.
        let rest = self.rest();
        let name: String = rest.chars().take_while(|c| c.is_alphanumeric() || *c == '_').collect();
        if !name.is_empty() && rest[name.len()..].starts_with('@') && rest[name.len() + 1..].starts_with(['-', '=', '~', '<', '.']) {
            self.i += name.len() + 1;
            self.edge_names.push(name);
        }
        let line = self.line();
        let rest = self.rest();
        let b = rest.as_bytes();
        let at = |k: usize| b.get(k).copied().unwrap_or(0);
        let marker = |c: u8| match c {
            b'>' => Some(Marker::Arrow),
            b'o' => Some(Marker::Circle),
            b'x' => Some(Marker::Cross),
            _ => None,
        };
        let body_char = |c: u8| c == b'-' || c == b'=' || c == b'.';
        let (start, mut k) = match at(0) {
            b'<' if body_char(at(1)) => (Marker::Arrow, 1),
            b'o' | b'x' if body_char(at(1)) && (at(2) == at(1) || at(1) == b'.' || at(2) == b'.') => (if at(0) == b'o' { Marker::Circle } else { Marker::Cross }, 1),
            _ => (Marker::None, 0),
        };
        let mut link = Link { stroke: Stroke::Normal, start, end: Marker::None, length: 1, label: None };
        if start == Marker::None && rest.starts_with("~~~") {
            k = rest.bytes().take_while(|c| *c == b'~').count();
            link.stroke = Stroke::Invisible;
            link.length = k - 2;
        } else if at(k) == b'-' && at(k + 1) == b'.' || at(k) == b'.' {
            // Dotted: `-.-`, `-.->`, `-..->`, or `-. text .->`.
            link.stroke = Stroke::Dotted;
            let mut j = if at(k) == b'-' { k + 1 } else { k };
            let dots_from = j;
            while at(j) == b'.' {
                j += 1;
            }
            let dots = j - dots_from;
            if at(j) == b'-' {
                j += 1;
                if let Some(m) = marker(at(j)) {
                    link.end = m;
                    j += 1;
                }
                link.length = dots.max(1);
                k = j;
            } else if dots == 1 && (at(j) == b' ' || at(j) == b'\t') {
                let close = find_close(rest, j, Stroke::Dotted).ok_or_else(|| error("unclosed dotted edge label", line))?;
                link.label = Some(rest[j..close.0].trim().to_string());
                link.end = close.2;
                link.length = close.3;
                k = close.1;
            } else {
                self.i = save;
                return Ok(None);
            }
        } else if at(k) == b'-' || at(k) == b'=' {
            let c = at(k);
            link.stroke = if c == b'=' { Stroke::Thick } else { Stroke::Normal };
            let mut j = k;
            while at(j) == c {
                j += 1;
            }
            let n = j - k;
            if n >= 2 && marker(at(j)).is_some() {
                link.end = marker(at(j)).unwrap_or(Marker::None);
                link.length = n - 1;
                k = j + 1;
            } else if n >= 3 {
                link.length = n - 2;
                k = j;
            } else if n == 2 && (at(j) == b' ' || at(j) == b'\t') {
                let close = find_close(rest, j, link.stroke).ok_or_else(|| error("unclosed edge label", line))?;
                link.label = Some(rest[j..close.0].trim().to_string());
                link.end = close.2;
                link.length = close.3;
                k = close.1;
            } else {
                self.i = save;
                return Ok(None);
            }
        } else {
            self.i = save;
            return Ok(None);
        }
        self.i += k;
        self.skip_spaces();
        if self.peek() == Some('|') {
            let rest = &self.text[self.i + 1..];
            let Some(end) = rest.find('|') else { return Err(error("unclosed `|` label", line)) };
            link.label = Some(rest[..end].trim().to_string());
            self.i += end + 2;
        }
        Ok(Some(link))
    }

    fn finish(mut self) -> Result<Flowchart, DiagramError> {
        let chart = &mut self.chart;
        // Subgraphs claim what they name, innermost (first closed) first; a subgraph named in another is in it.
        let ids: HashMap<String, usize> = chart.subgraphs.iter().enumerate().map(|(i, s)| (s.id.clone(), i)).collect();
        let mut owner: HashMap<String, usize> = HashMap::new();
        for (index, named) in &self.closed {
            for name in named {
                if let Some(&child) = ids.get(name) {
                    let mut k = Some(*index);
                    let mut cycle = false;
                    while let Some(x) = k {
                        if x == child {
                            cycle = true;
                            break;
                        }
                        k = chart.subgraphs[x].parent;
                    }
                    if !cycle && chart.subgraphs[child].parent.is_none() && child != *index {
                        chart.subgraphs[child].parent = Some(*index);
                    }
                } else if !owner.contains_key(name) {
                    owner.insert(name.clone(), *index);
                    chart.subgraphs[*index].nodes.push(name.clone());
                }
            }
        }
        // A name that is a subgraph's stands for the subgraph, not for a node.
        chart.nodes.retain(|n| !ids.contains_key(&n.id));
        // A style names a node into being.
        for (id, _) in &self.styles {
            if !ids.contains_key(id) && !chart.nodes.iter().any(|n| &n.id == id) {
                chart.nodes.push(FlowNode { id: id.clone(), label: Label::plain(id), shape: NodeShape::Rect, classes: Vec::new(), style: Style::default() });
            }
        }
        for (id, classes) in &self.class_assignments {
            if let Some(node) = chart.nodes.iter_mut().find(|n| &n.id == id) {
                node.classes.extend(classes.iter().cloned());
            } else if let Some(&s) = ids.get(id) {
                chart.subgraphs[s].classes.extend(classes.iter().cloned());
            }
        }
        for (id, style) in &self.styles {
            if let Some(node) = chart.nodes.iter_mut().find(|n| &n.id == id) {
                node.style.merge(style);
            } else if let Some(&s) = ids.get(id) {
                chart.subgraphs[s].style.merge(style);
            }
        }
        // An edge's own `linkStyle` replaces any before it, and `default` is for the edges without one.
        let mut own = vec![false; chart.edges.len()];
        let mut default = None;
        for (which, style) in &self.link_styles {
            match which {
                None => default = Some(style.clone()),
                Some(i) => {
                    if let Some(edge) = chart.edges.get_mut(*i) {
                        edge.style = style.clone();
                        own[*i] = true;
                    }
                }
            }
        }
        if let Some(default) = default {
            for (edge, own) in chart.edges.iter_mut().zip(own) {
                if !own {
                    edge.style = default.clone();
                }
            }
        }
        Ok(self.chart)
    }
}

/// Where the label of an edge written `-- text -->` ends: the start of the closing part, its end, the marker at
/// the end and the length.
fn find_close(rest: &str, from: usize, stroke: Stroke) -> Option<(usize, usize, Marker, usize)> {
    let b = rest.as_bytes();
    let at = |k: usize| b.get(k).copied().unwrap_or(0);
    let marker = |c: u8| match c {
        b'>' => Some(Marker::Arrow),
        b'o' => Some(Marker::Circle),
        b'x' => Some(Marker::Cross),
        _ => None,
    };
    let mut p = from;
    while p < b.len() {
        if b[p] == b'\n' {
            return None;
        }
        match stroke {
            Stroke::Dotted => {
                if at(p) == b'.' {
                    let mut j = p;
                    while at(j) == b'.' {
                        j += 1;
                    }
                    if at(j) == b'-' {
                        let begin = if p > from && at(p - 1) == b'-' { p - 1 } else { p };
                        let end = marker(at(j + 1));
                        return Some((begin, j + 1 + end.map_or(0, |_| 1), end.unwrap_or(Marker::None), j - p));
                    }
                }
            }
            _ => {
                let c = if stroke == Stroke::Thick { b'=' } else { b'-' };
                if at(p) == c && at(p + 1) == c {
                    let mut j = p;
                    while at(j) == c {
                        j += 1;
                    }
                    let n = j - p;
                    if let Some(m) = marker(at(j)) {
                        return Some((p, j + 1, m, n - 1));
                    }
                    if n >= 3 {
                        return Some((p, j, Marker::None, n - 2));
                    }
                    p = j;
                    continue;
                }
            }
        }
        p += 1;
    }
    None
}

/// Pieces between commas that stand outside quotes.
fn split_outside_quotes(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    let mut quoted = false;
    for c in text.chars() {
        match c {
            '"' => {
                quoted = !quoted;
                current.push(c);
            }
            ',' | '\n' if !quoted => out.push(std::mem::take(&mut current)),
            _ => current.push(c),
        }
    }
    out.push(current);
    out.into_iter().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect()
}

// MARK: - Drawing

/// The measures of a flowchart, from the size of its text.
pub(crate) struct Measures {
    pub pad_x: f32,
    pub pad_y: f32,
    pub wrap: f32,
    pub radius: f32,
    pub stroke: f32,
    pub edge: f32,
    pub arrow: f32,
}

impl Measures {
    pub fn new(f: f32) -> Measures {
        Measures { pad_x: f * 1.0, pad_y: f * 0.6, wrap: f * 12.5, radius: f * 0.3, stroke: 1.0, edge: 1.3, arrow: f * 0.6 }
    }
}

/// A node's size for its label, and where in it the label is centred.
fn node_size(shape: NodeShape, block: &Block, m: &Measures) -> (f32, f32) {
    let (bw, bh) = (block.w, block.h);
    let h = bh + 2.0 * m.pad_y;
    match shape {
        NodeShape::Rect | NodeShape::Round => (bw + 2.0 * m.pad_x, h),
        NodeShape::Stadium => (bw + 2.0 * m.pad_x + h * 0.5, h),
        NodeShape::Subroutine => (bw + 2.0 * m.pad_x + m.pad_x, h),
        NodeShape::Cylinder => {
            let w = bw + 2.0 * m.pad_x;
            (w, h + 2.0 * cylinder_ry(w))
        }
        NodeShape::Circle => {
            let d = bw.hypot(bh) + m.pad_y;
            (d, d)
        }
        NodeShape::DoubleCircle => {
            let d = bw.hypot(bh) + m.pad_y + m.pad_y;
            (d, d)
        }
        NodeShape::Rhombus => {
            let (w0, h0) = (bw + m.pad_x, bh + m.pad_y);
            let half_h = 1.15 * h0 + 0.12 * w0;
            let half_w = ((w0 / 2.0) / (1.0 - h0 / (2.0 * half_h))).max(half_h);
            (half_w * 2.0, half_h * 2.0)
        }
        NodeShape::Hexagon => (bw + 2.0 * m.pad_x + h / 4.0, h),
        NodeShape::LeanRight | NodeShape::LeanLeft => (bw + 2.0 * m.pad_x + h * 0.4, h),
        NodeShape::Trapezoid | NodeShape::InvTrapezoid => (bw + 2.0 * m.pad_x + h * 0.5, h),
        NodeShape::Asymmetric => (bw + 2.0 * m.pad_x + h / 4.0, h),
    }
}

fn cylinder_ry(w: f32) -> f32 {
    (w / 2.0) / (2.5 + w / 50.0)
}

/// The corners of a polygonal shape in its rectangle.
fn polygon_points(shape: NodeShape, r: Rect) -> Option<Vec<Point>> {
    let (x0, y0, x1, y1) = (r.x, r.y, r.right(), r.bottom());
    let (cx, cy, h) = (r.center().x, r.center().y, r.h);
    let p = Point::new;
    Some(match shape {
        NodeShape::Rhombus => vec![p(cx, y0), p(x1, cy), p(cx, y1), p(x0, cy)],
        NodeShape::Hexagon => {
            let m = h / 4.0;
            vec![p(x0 + m, y0), p(x1 - m, y0), p(x1, cy), p(x1 - m, y1), p(x0 + m, y1), p(x0, cy)]
        }
        NodeShape::LeanRight => {
            let s = h * 0.4;
            vec![p(x0 + s, y0), p(x1, y0), p(x1 - s, y1), p(x0, y1)]
        }
        NodeShape::LeanLeft => {
            let s = h * 0.4;
            vec![p(x0, y0), p(x1 - s, y0), p(x1, y1), p(x0 + s, y1)]
        }
        NodeShape::Trapezoid => {
            let s = h * 0.4;
            vec![p(x0 + s, y0), p(x1 - s, y0), p(x1, y1), p(x0, y1)]
        }
        NodeShape::InvTrapezoid => {
            let s = h * 0.4;
            vec![p(x0, y0), p(x1, y0), p(x1 - s, y1), p(x0 + s, y1)]
        }
        NodeShape::Asymmetric => {
            let s = h / 4.0;
            vec![p(x0, y0), p(x1, y0), p(x1, y1), p(x0, y1), p(x0 + s, cy)]
        }
        _ => return None,
    })
}

/// A node's outline, for cutting edges where they meet it.
pub(crate) fn outline(shape: NodeShape, r: Rect, m: &Measures) -> Outline {
    if let Some(points) = polygon_points(shape, r) {
        return points;
    }
    match shape {
        NodeShape::Round => shapes::rounded_outline(r, m.radius * 2.6),
        NodeShape::Stadium => shapes::rounded_outline(r, r.h / 2.0),
        NodeShape::Circle | NodeShape::DoubleCircle => shapes::ellipse_outline(r.center(), r.w / 2.0, r.h / 2.0),
        _ => shapes::rounded_outline(r, m.radius),
    }
}

/// The shapes of a node in its rectangle.
#[allow(clippy::too_many_arguments)]
pub(crate) fn node_shapes(shape: NodeShape, r: Rect, fill: Paint, stroke: Paint, width: f32, dash: &[f32], m: &Measures, out: &mut Vec<Shape>) {
    let start = out.len();
    if let Some(points) = polygon_points(shape, r) {
        out.push(shapes::polygon(points, fill, stroke, width));
    } else {
        match shape {
            NodeShape::Round => out.push(shapes::rect(r, m.radius * 2.6, fill, stroke, width)),
            NodeShape::Stadium => out.push(shapes::rect(r, r.h / 2.0, fill, stroke, width)),
            NodeShape::Subroutine => {
                out.push(shapes::rect(r, 0.0, fill, stroke, width));
                let inset = m.pad_x * 0.5;
                for x in [r.x + inset, r.right() - inset] {
                    out.push(shapes::line(Point::new(x, r.y), Point::new(x, r.bottom()), stroke, width));
                }
            }
            NodeShape::Cylinder => {
                let ry = cylinder_ry(r.w);
                let (x0, x1, top, bottom) = (r.x, r.right(), r.y + ry, r.bottom() - ry);
                let mut body = vec![PathOp::Move(Point::new(x0, top))];
                body.extend(half_ellipse(Point::new(x0, top), Point::new(x1, top), -ry));
                body.push(PathOp::Line(Point::new(x1, bottom)));
                body.extend(half_ellipse(Point::new(x1, bottom), Point::new(x0, bottom), ry));
                body.push(PathOp::Close);
                out.push(shapes::path(body, fill, stroke, width));
                let mut lip = vec![PathOp::Move(Point::new(x0, top))];
                lip.extend(half_ellipse(Point::new(x0, top), Point::new(x1, top), ry));
                out.push(shapes::path(lip, Paint::None, stroke, width));
            }
            NodeShape::Circle => out.push(shapes::ellipse(r.center(), r.w / 2.0, r.h / 2.0, fill, stroke, width)),
            NodeShape::DoubleCircle => {
                let gap = m.pad_y * 0.6;
                out.push(shapes::ellipse(r.center(), r.w / 2.0, r.h / 2.0, fill, stroke, width));
                out.push(shapes::ellipse(r.center(), r.w / 2.0 - gap, r.h / 2.0 - gap, Paint::None, stroke, width));
            }
            _ => out.push(shapes::rect(r, m.radius, fill, stroke, width)),
        }
    }
    for s in &mut out[start..] {
        s.dash = dash.to_vec();
    }
}

/// Half an ellipse from `a` to `b` (level with each other), bulging by `bulge` (down when positive), as two
/// quarter curves.
fn half_ellipse(a: Point, b: Point, bulge: f32) -> Vec<PathOp> {
    const K: f32 = 0.552_284_8;
    let (cx, rx) = ((a.x + b.x) / 2.0, (b.x - a.x) / 2.0);
    let mid = Point::new(cx, a.y + bulge);
    vec![
        PathOp::Cubic(Point::new(a.x, a.y + bulge * K), Point::new(cx - rx * K, mid.y), mid),
        PathOp::Cubic(Point::new(cx + rx * K, mid.y), Point::new(b.x, b.y + bulge * K), b),
    ]
}

/// Where a node's label is centred: lower in a cylinder, under its lid.
fn label_center(shape: NodeShape, r: Rect) -> Point {
    let c = r.center();
    match shape {
        NodeShape::Cylinder => Point::new(c.x, c.y + cylinder_ry(r.w) * 0.5),
        _ => c,
    }
}

/// The style of a node or subgraph: `default` (which subgraphs are not given), then its classes, then its own.
pub(crate) fn resolved(classes: &[String], own: &Style, defs: &[(String, Style)]) -> Style {
    let mut style = Style::default();
    for (name, def) in defs {
        if name == "default" {
            style.merge(def);
        }
    }
    for class in classes {
        for (name, def) in defs {
            if name == class {
                style.merge(def);
            }
        }
    }
    style.merge(own);
    style
}

fn draw(chart: &Flowchart, title: Option<&str>, fonts: &mut Fonts) -> Diagram {
    let f = fonts.size;
    let m = Measures::new(f);
    let node_index: HashMap<&str, usize> = chart.nodes.iter().enumerate().map(|(i, n)| (n.id.as_str(), i)).collect();
    let cluster_index: HashMap<&str, usize> = chart.subgraphs.iter().enumerate().map(|(i, s)| (s.id.as_str(), i)).collect();
    let mut membership: Vec<Option<usize>> = vec![None; chart.nodes.len()];
    for (s, sub) in chart.subgraphs.iter().enumerate() {
        for id in &sub.nodes {
            if let Some(&n) = node_index.get(id.as_str()) {
                membership[n] = Some(s);
            }
        }
    }

    let node_styles: Vec<Style> = chart.nodes.iter().map(|n| resolved(&n.classes, &n.style, &chart.class_defs)).collect();
    let blocks: Vec<Block> = chart
        .nodes
        .iter()
        .zip(&node_styles)
        .map(|(n, s)| fonts.lay(&styled(&n.label, s), f, s.bold.unwrap_or(false), Some(m.wrap)))
        .collect();
    let titles: Vec<Block> = chart.subgraphs.iter().map(|s| fonts.lay(&s.title, f, false, Some(m.wrap * 1.5))).collect();
    let edge_blocks: Vec<Block> = chart.edges.iter().map(|e| fonts.lay(&e.label, f * 0.92, false, Some(m.wrap))).collect();
    let label_pad = (f * 0.3, f * 0.12);

    let end_of = |id: &str| -> Option<End> {
        if let Some(&c) = cluster_index.get(id) {
            return Some(End::Cluster(c));
        }
        node_index.get(id).map(|&n| End::Node(n))
    };
    let mut graph = layered::Graph {
        dir: chart.dir,
        node_sep: f * 3.0,
        rank_sep: f * 3.0,
        edge_sep: f * 1.2,
        loop_size: f * 1.35,
        nodes: chart
            .nodes
            .iter()
            .enumerate()
            .map(|(i, n)| {
                let (w, h) = node_size(n.shape, &blocks[i], &m);
                layered::Node { w, h, cluster: membership[i] }
            })
            .collect(),
        edges: Vec::new(),
        clusters: chart
            .subgraphs
            .iter()
            .enumerate()
            .map(|(i, s)| layered::Cluster { parent: s.parent, dir: s.dir, title: (titles[i].w, titles[i].h), pad: f * 0.9 })
            .collect(),
    };
    let mut drawn_edges = Vec::new();
    for (i, e) in chart.edges.iter().enumerate() {
        let (Some(from), Some(to)) = (end_of(&e.from), end_of(&e.to)) else { continue };
        let label = (!edge_blocks[i].is_empty()).then(|| (edge_blocks[i].w + 2.0 * label_pad.0, edge_blocks[i].h + 2.0 * label_pad.1));
        graph.edges.push(layered::Edge { from, to, minlen: e.length, weight: 1, label });
        drawn_edges.push(i);
    }
    let placed = layered::layout(&graph);

    let mut out: Vec<Shape> = Vec::new();
    // Clusters, outermost first.
    let depth = |mut s: usize| {
        let mut d = 0;
        while let Some(p) = chart.subgraphs[s].parent {
            d += 1;
            s = p;
            if d > chart.subgraphs.len() {
                break;
            }
        }
        d
    };
    let mut order: Vec<usize> = (0..chart.subgraphs.len()).collect();
    order.sort_by_key(|&s| depth(s));
    for s in order {
        let r = placed.clusters[s];
        let defs: Vec<(String, Style)> = chart.class_defs.iter().filter(|(name, _)| name != "default").cloned().collect();
        let style = resolved(&chart.subgraphs[s].classes, &chart.subgraphs[s].style, &defs);
        let fill = style.fill.unwrap_or(Paint::Role(Role::ClusterFill));
        let mut shape = shapes::rect(r, m.radius, fill, style.stroke.unwrap_or(Paint::Role(Role::ClusterStroke)), style.stroke_width.unwrap_or(m.stroke));
        shape.dash = style.dash.clone().unwrap_or_default();
        out.push(shape);
        let color = style.color.or_else(|| shapes::text_on(fill)).unwrap_or(Paint::Role(Role::Text));
        let top = r.y + layered::title_top(f * 0.9);
        let routes: Vec<&[Point]> = placed.edges.iter().map(|e| e.points.as_slice()).collect();
        let x = shapes::title_x(r, titles[s].w, titles[s].h, top, f * 0.9, &routes);
        titles[s].draw(x, top, Align::Middle, color, &mut out);
    }

    // Edges, cut where they meet what they join.
    let outline_of = |end: End| -> Outline {
        match end {
            End::Node(n) => outline(chart.nodes[n].shape, placed.nodes[n], &m),
            End::Cluster(c) => shapes::rect_outline(placed.clusters[c]),
        }
    };
    let mut labels: Vec<(usize, Point)> = Vec::new();
    for (k, &i) in drawn_edges.iter().enumerate() {
        let e = &chart.edges[i];
        let route = &placed.edges[k];
        if route.points.len() < 2 || e.stroke == Stroke::Invisible {
            continue;
        }
        let ge = &graph.edges[k];
        let mut points = route.points.clone();
        shapes::clip_start(&mut points, &outline_of(ge.from));
        shapes::clip_end(&mut points, &outline_of(ge.to));
        let paint = e.style.stroke.unwrap_or(Paint::Role(Role::Edge));
        let width = e.style.stroke_width.unwrap_or(match e.stroke {
            Stroke::Thick => 3.0,
            _ => m.edge,
        });
        edge_shapes(&points, e.start, e.end, paint, width, &e.style.dash.clone().unwrap_or(if e.stroke == Stroke::Dotted { vec![3.0, 3.0] } else { Vec::new() }), m.arrow, &mut out);
        if let Some(at) = route.label.filter(|_| !edge_blocks[i].is_empty()) {
            labels.push((i, at));
        }
    }

    for (i, n) in chart.nodes.iter().enumerate() {
        let r = placed.nodes[i];
        let style = &node_styles[i];
        let fill = style.fill.unwrap_or(Paint::Role(Role::NodeFill));
        let stroke = style.stroke.unwrap_or(Paint::Role(Role::NodeStroke));
        node_shapes(n.shape, r, fill, stroke, style.stroke_width.unwrap_or(m.stroke), &style.dash.clone().unwrap_or_default(), &m, &mut out);
        let color = style.color.or_else(|| shapes::text_on(fill)).unwrap_or(Paint::Role(Role::Text));
        let c = label_center(n.shape, r);
        let block = &blocks[i];
        block.draw(c.x, c.y - block.h / 2.0, Align::Middle, color, &mut out);
    }

    for (i, at) in labels {
        let block = &edge_blocks[i];
        let r = Rect::centered(at, block.w + 2.0 * label_pad.0, block.h + 2.0 * label_pad.1);
        out.push(shapes::rect(r, 2.0, Paint::Role(Role::EdgeLabelBackground), Paint::None, 0.0));
        let color = chart.edges[i].style.color.unwrap_or(Paint::Role(Role::Text));
        block.draw(at.x, at.y - block.h / 2.0, Align::Middle, color, &mut out);
    }
    titled(&mut out, title, fonts);
    Diagram { width: placed.width, height: placed.height, shapes: out }
}

/// A label in italics where its style says so (`font-style:italic`).
fn styled(label: &Label, style: &Style) -> Label {
    let mut label = label.clone();
    if style.italic == Some(true) {
        for span in label.lines.iter_mut().flatten() {
            span.italic = true;
        }
    }
    label
}

/// An edge through `points` (already cut at its ends), with its markers.
#[allow(clippy::too_many_arguments)]
pub(crate) fn edge_shapes(points: &[Point], start: Marker, end: Marker, paint: Paint, width: f32, dash: &[f32], arrow: f32, out: &mut Vec<Shape>) {
    if points.len() < 2 {
        return;
    }
    let mut line = points.to_vec();
    let n = line.len();
    let end_dir = shapes::direction(points[n - 2], points[n - 1]);
    let start_dir = shapes::direction(points[1], points[0]);
    let size = arrow * (0.85 + width * 0.12).min(1.4);
    shapes::shorten_end(&mut line, end.inset(size));
    shapes::shorten_start(&mut line, start.inset(size));
    let mut shape = shapes::path(shapes::basis(&line), Paint::None, paint, width);
    shape.dash = dash.to_vec();
    out.push(shape);
    shapes::marker(end, points[n - 1], end_dir, size, paint, width, out);
    shapes::marker(start, points[0], start_dir, size, paint, width, out);
}

/// A title above everything drawn, when the diagram has one.
pub(crate) fn titled(out: &mut Vec<Shape>, title: Option<&str>, fonts: &mut Fonts) {
    let Some(title) = title.filter(|t| !t.trim().is_empty()) else { return };
    let size = (fonts.size * 1.2).round();
    let block = fonts.lay(&Label::parse(title), size, true, None);
    let bounds = shapes::bounds(out).unwrap_or_default();
    block.draw(bounds.center().x, bounds.y - block.h - fonts.size * 0.8, Align::Middle, Paint::Role(Role::Text), out);
}
