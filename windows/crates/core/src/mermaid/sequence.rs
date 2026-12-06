//! Sequence diagrams: participants and actors (in boxes where the source groups them), messages of every kind
//! between them or to themselves, activations, notes, the blocks Mermaid has (loop, alt, opt, par, critical, break
//! and coloured rects), numbered messages and a title.

use super::flowchart::titled;
use super::shapes::{self, Marker};
use super::style::parse_paint;
use super::text::{Block, Fonts, Label};
use super::{error, unquote, Align, Diagram, DiagramError, Paint, PathOp, Point, Rect, Role, Shape, Source};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Figure {
    Participant,
    Actor,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Participant {
    pub id: String,
    pub label: Label,
    pub figure: Figure,
}

/// What a message's line ends in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Head {
    None,
    Arrow,
    Open,
    Cross,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Message {
    pub from: usize,
    pub to: usize,
    pub text: Label,
    pub dotted: bool,
    pub head: Head,
    /// An arrowhead at the start as well (`<<->>`).
    pub both: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Side {
    Left,
    Right,
    Over,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum BlockKind {
    Loop,
    Alt,
    Opt,
    Par,
    Critical,
    Break,
    /// A coloured area behind what it holds.
    Rect(Paint),
}

impl BlockKind {
    pub fn name(self) -> &'static str {
        match self {
            BlockKind::Loop => "loop",
            BlockKind::Alt => "alt",
            BlockKind::Opt => "opt",
            BlockKind::Par => "par",
            BlockKind::Critical => "critical",
            BlockKind::Break => "break",
            BlockKind::Rect(_) => "rect",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Event {
    Message(Message),
    Note { side: Side, first: usize, last: usize, text: Label },
    Activate(usize),
    Deactivate(usize),
    Start { kind: BlockKind, label: Label },
    /// `else`, `and` or `option`: the next part of the block that is open.
    Section(Label),
    End,
    /// `autonumber` from a number by a step, or `autonumber off`.
    Numbering(Option<(u32, u32)>),
}

/// A box around participants (`box Aqua Team … end`).
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Group {
    pub label: Label,
    pub fill: Option<Paint>,
    pub members: Vec<usize>,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Sequence {
    pub title: Option<String>,
    pub participants: Vec<Participant>,
    pub groups: Vec<Group>,
    pub events: Vec<Event>,
}

/// A message's arrow as Mermaid writes it, for the test cases.
#[cfg(test)]
pub(crate) fn arrow_text(m: &Message) -> String {
    let dash = if m.dotted { "--" } else { "-" };
    match (m.head, m.both) {
        (Head::Arrow, true) => format!("<<{dash}>>"),
        (Head::Arrow, false) => format!("{dash}>>"),
        (Head::None, _) => format!("{dash}>"),
        (Head::Open, _) => format!("{dash})"),
        (Head::Cross, _) => format!("{dash}x"),
    }
}

pub(crate) fn layout(source: &Source, fonts: &mut Fonts) -> Result<Diagram, DiagramError> {
    let seq = parse(source)?;
    let title = seq.title.clone().or_else(|| source.title.clone());
    Ok(draw(&seq, title.as_deref(), fonts))
}

// MARK: - Reading

/// The arrows, longest first so that `-->>` is not read as `-->`.
const ARROWS: [(&str, bool, Head, bool); 10] = [
    ("<<-->>", true, Head::Arrow, true),
    ("<<->>", false, Head::Arrow, true),
    ("-->>", true, Head::Arrow, false),
    ("->>", false, Head::Arrow, false),
    ("-->", true, Head::None, false),
    ("->", false, Head::None, false),
    ("--x", true, Head::Cross, false),
    ("-x", false, Head::Cross, false),
    ("--)", true, Head::Open, false),
    ("-)", false, Head::Open, false),
];

struct Reader {
    seq: Sequence,
    /// What is open, innermost last: a box (with its group) or a block, and the line it opened on.
    open: Vec<(Option<usize>, usize)>,
}

pub(crate) fn parse(source: &Source) -> Result<Sequence, DiagramError> {
    let (rest, lines) = source.body();
    let first = source.keyword().map_or(1, |k| k.0);
    let mut r = Reader { seq: Sequence { title: None, participants: Vec::new(), groups: Vec::new(), events: Vec::new() }, open: Vec::new() };
    let all = std::iter::once((first, rest.as_str())).chain(lines.iter().map(|(n, l)| (*n, l.as_str())));
    for (number, line) in all {
        for statement in statements(line) {
            let statement = statement.trim();
            if !statement.is_empty() {
                r.statement(statement, number)?;
            }
        }
    }
    if let Some(&(_, line)) = r.open.last() {
        return Err(error("block without `end`", line));
    }
    Ok(r.seq)
}

/// A line cut at its semicolons, except those that end an entity (`#59;`).
fn statements(line: &str) -> Vec<&str> {
    let mut out = Vec::new();
    let mut start = 0;
    let bytes = line.as_bytes();
    for (i, &b) in bytes.iter().enumerate() {
        if b != b';' {
            continue;
        }
        let name_start = line[start..i].rfind(|c: char| !c.is_ascii_alphanumeric()).map(|k| start + k);
        let entity = name_start.is_some_and(|k| (bytes[k] == b'#' || bytes[k] == b'&') && k + 1 < i);
        if !entity {
            out.push(&line[start..i]);
            start = i + 1;
        }
    }
    out.push(&line[start..]);
    out
}

/// The first word and what follows it.
fn split_word(text: &str) -> (&str, &str) {
    match text.find(char::is_whitespace) {
        Some(i) => (&text[..i], text[i..].trim()),
        None => (text, ""),
    }
}

impl Reader {
    fn participant(&mut self, id: &str) -> usize {
        if let Some(i) = self.seq.participants.iter().position(|p| p.id == id) {
            return i;
        }
        self.seq.participants.push(Participant { id: id.to_string(), label: Label::parse(id), figure: Figure::Participant });
        self.seq.participants.len() - 1
    }

    fn statement(&mut self, s: &str, line: usize) -> Result<(), DiagramError> {
        let (word, rest) = split_word(s);
        let keyword = word.to_ascii_lowercase();
        if keyword.starts_with("title") && (keyword == "title" || keyword.starts_with("title:")) {
            let text = s[5..].trim_start().trim_start_matches(':').trim();
            self.seq.title = Some(text.to_string());
            return Ok(());
        }
        match keyword.as_str() {
            "participant" | "actor" => self.declare(keyword == "actor", rest, line),
            "create" => {
                let (kind, rest) = split_word(rest);
                match kind.to_ascii_lowercase().as_str() {
                    "participant" | "actor" => self.declare(kind.eq_ignore_ascii_case("actor"), rest, line),
                    _ => Err(error("expected `participant` or `actor` after `create`", line)),
                }
            }
            "destroy" | "links" | "link" | "properties" | "details" => Ok(()),
            "box" => {
                let (fill, label) = box_header(rest);
                self.seq.groups.push(Group { label: Label::parse(label), fill, members: Vec::new() });
                self.open.push((Some(self.seq.groups.len() - 1), line));
                Ok(())
            }
            "end" => match self.open.pop() {
                Some((Some(_), _)) => Ok(()),
                Some((None, _)) => {
                    self.seq.events.push(Event::End);
                    Ok(())
                }
                None => Err(error("`end` without a block", line)),
            },
            "loop" | "alt" | "opt" | "par" | "par_over" | "critical" | "break" | "rect" => {
                let kind = match keyword.as_str() {
                    "loop" => BlockKind::Loop,
                    "alt" => BlockKind::Alt,
                    "opt" => BlockKind::Opt,
                    "par" | "par_over" => BlockKind::Par,
                    "critical" => BlockKind::Critical,
                    "break" => BlockKind::Break,
                    _ => BlockKind::Rect(parse_paint(rest).unwrap_or(Paint::Role(Role::Stripe))),
                };
                let label = if matches!(kind, BlockKind::Rect(_)) { Label::default() } else { Label::parse(rest) };
                self.seq.events.push(Event::Start { kind, label });
                self.open.push((None, line));
                Ok(())
            }
            "else" | "and" | "option" => {
                if !matches!(self.open.last(), Some((None, _))) {
                    return Err(error(format!("`{keyword}` outside a block"), line));
                }
                self.seq.events.push(Event::Section(Label::parse(rest)));
                Ok(())
            }
            "note" => self.note(rest, line),
            "activate" | "deactivate" => {
                let id = unquote(rest);
                if id.is_empty() {
                    return Err(error(format!("`{keyword}` needs a participant"), line));
                }
                let p = self.participant(id);
                self.seq.events.push(if keyword == "activate" { Event::Activate(p) } else { Event::Deactivate(p) });
                Ok(())
            }
            "autonumber" => {
                let numbering = if rest.eq_ignore_ascii_case("off") {
                    None
                } else {
                    let mut numbers = rest.split_whitespace().map(|n| n.parse::<u32>().ok());
                    let start = numbers.next().flatten().unwrap_or(1);
                    let step = numbers.next().flatten().unwrap_or(1);
                    Some((start, step))
                };
                self.seq.events.push(Event::Numbering(numbering));
                Ok(())
            }
            _ => self.message(s, line),
        }
    }

    /// `participant A`, `participant A as Alice`, `actor B as Bob`.
    fn declare(&mut self, actor: bool, rest: &str, line: usize) -> Result<(), DiagramError> {
        // Attributes (`A@{ "type": "database" }`) are not drawn.
        let rest = match rest.find("@{") {
            Some(i) => rest[..i].trim(),
            None => rest,
        };
        let (id, label) = match find_as(rest) {
            Some((id, label)) => (unquote(id), Some(label)),
            None => (unquote(rest), None),
        };
        if id.is_empty() {
            return Err(error("a participant needs a name", line));
        }
        let p = self.participant(id);
        self.seq.participants[p].figure = if actor { Figure::Actor } else { Figure::Participant };
        if let Some(label) = label {
            self.seq.participants[p].label = Label::parse(unquote(label));
        }
        if let Some(group) = self.open.iter().rev().find_map(|(g, _)| *g) {
            let members = &mut self.seq.groups[group].members;
            if !members.contains(&p) {
                members.push(p);
            }
        }
        Ok(())
    }

    /// `Note left of A: text`, `note right of A: text`, `Note over A: text`, `Note over A,B: text`.
    fn note(&mut self, rest: &str, line: usize) -> Result<(), DiagramError> {
        let (place, text) = rest.split_once(':').unwrap_or((rest, ""));
        let lower = place.trim().to_ascii_lowercase();
        let (side, names) = if lower.starts_with("left of") {
            (Side::Left, &place.trim()[7..])
        } else if lower.starts_with("right of") {
            (Side::Right, &place.trim()[8..])
        } else if lower.starts_with("over") {
            (Side::Over, &place.trim()[4..])
        } else {
            return Err(error("expected `left of`, `right of` or `over` after `note`", line));
        };
        let ids: Vec<&str> = names.split(',').map(unquote).filter(|n| !n.is_empty()).collect();
        if ids.is_empty() || ids.len() > 2 || (side != Side::Over && ids.len() > 1) {
            return Err(error("a note stands by one participant, or over one or two", line));
        }
        let first = self.participant(ids[0]);
        let last = ids.get(1).map_or(first, |id| self.participant(id));
        self.seq.events.push(Event::Note { side, first, last, text: Label::parse(text) });
        Ok(())
    }

    /// `A->>B: text`, with `+` or `-` before the second participant to activate it or deactivate the first.
    fn message(&mut self, s: &str, line: usize) -> Result<(), DiagramError> {
        let head = s.find(':').map_or(s, |i| &s[..i]);
        let found = head.char_indices().filter(|(i, _)| *i > 0).find_map(|(i, _)| ARROWS.iter().find(|a| head[i..].starts_with(a.0)).map(|a| (i, *a)));
        let Some((at, (token, dotted, kind, both))) = found else {
            return Err(error(format!("unknown statement `{s}`"), line));
        };
        let from = unquote(&s[..at]);
        let mut rest = s[at + token.len()..].trim_start();
        let mut activate = false;
        let mut deactivate = false;
        if let Some(r) = rest.strip_prefix('+') {
            activate = true;
            rest = r;
        } else if let Some(r) = rest.strip_prefix('-') {
            deactivate = true;
            rest = r;
        }
        let (to, text) = rest.split_once(':').unwrap_or((rest, ""));
        let to = unquote(to);
        if from.is_empty() || to.is_empty() {
            return Err(error("a message goes from one participant to another", line));
        }
        let (from, to) = (self.participant(from), self.participant(to));
        self.seq.events.push(Event::Message(Message { from, to, text: Label::parse(text), dotted, head: kind, both }));
        if activate {
            self.seq.events.push(Event::Activate(to));
        }
        if deactivate {
            self.seq.events.push(Event::Deactivate(from));
        }
        Ok(())
    }
}

/// `A as Alice` cut at its `as`.
fn find_as(text: &str) -> Option<(&str, &str)> {
    let lower = text.to_ascii_lowercase();
    let mut from = 0;
    while let Some(i) = lower[from..].find("as") {
        let at = from + i;
        let before = text[..at].chars().next_back().is_some_and(char::is_whitespace);
        let after = text[at + 2..].chars().next().is_some_and(char::is_whitespace);
        if before && after && !text[..at].trim().is_empty() {
            return Some((text[..at].trim(), text[at + 2..].trim()));
        }
        from = at + 2;
    }
    None
}

/// A box's colour (when its first word is one) and its label.
fn box_header(text: &str) -> (Option<Paint>, &str) {
    let lower = text.to_ascii_lowercase();
    let end = if lower.starts_with("rgb") || lower.starts_with("hsl") {
        text.find(')').map_or(text.len(), |i| i + 1)
    } else {
        text.find(char::is_whitespace).unwrap_or(text.len())
    };
    match parse_paint(&text[..end]) {
        Some(Paint::None) => (None, text[end..].trim()),
        Some(paint) => (Some(paint), text[end..].trim()),
        None => (None, text),
    }
}

// MARK: - Drawing

/// The measures of a sequence diagram, from the size of its text.
struct Measures {
    pad_x: f32,
    pad_y: f32,
    min_width: f32,
    gap: f32,
    group_pad: f32,
    before: f32,
    text_gap: f32,
    loop_w: f32,
    loop_h: f32,
    note_pad_x: f32,
    note_pad_y: f32,
    note_gap: f32,
    activation: f32,
    margin: f32,
    arrow: f32,
}

impl Measures {
    fn new(f: f32) -> Measures {
        Measures {
            pad_x: f * 1.1,
            pad_y: f * 0.7,
            min_width: f * 5.5,
            gap: f * 2.6,
            group_pad: f * 0.7,
            before: f * 0.8,
            text_gap: f * 0.3,
            loop_w: f * 2.2,
            loop_h: f * 1.4,
            note_pad_x: f * 0.6,
            note_pad_y: f * 0.45,
            note_gap: f * 0.5,
            activation: f * 0.75,
            margin: f * 0.75,
            arrow: f * 0.6,
        }
    }
}

/// A block being placed: where it starts, what it holds so far across, and the parts it is cut into.
struct Frame {
    event: usize,
    top: f32,
    lo: f32,
    hi: f32,
    sections: Vec<(f32, usize)>,
}

/// A block placed.
struct Placed {
    event: usize,
    rect: Rect,
    sections: Vec<(f32, usize)>,
}

fn draw(seq: &Sequence, title: Option<&str>, fonts: &mut Fonts) -> Diagram {
    let f = fonts.size;
    let m = Measures::new(f);
    let n = seq.participants.len();
    let mut out: Vec<Shape> = Vec::new();
    if n == 0 {
        titled(&mut out, title, fonts);
        return Diagram { width: 0.0, height: 0.0, shapes: out };
    }

    let names: Vec<Block> = seq.participants.iter().map(|p| fonts.lay(&p.label, f, false, Some(f * 14.0))).collect();
    let texts: Vec<Option<Block>> = seq
        .events
        .iter()
        .map(|e| match e {
            Event::Message(msg) => Some(fonts.lay(&msg.text, f, false, Some(f * 22.0))),
            Event::Note { text, .. } => Some(fonts.lay(text, f, false, Some(f * 16.0))),
            Event::Start { label, .. } | Event::Section(label) if !label.lines.is_empty() => {
                let mut bracketed = label.clone();
                if let Some(first) = bracketed.lines.first_mut().and_then(|l| l.first_mut()) {
                    first.text.insert(0, '[');
                }
                if let Some(last) = bracketed.lines.last_mut().and_then(|l| l.last_mut()) {
                    last.text.push(']');
                }
                Some(fonts.lay(&bracketed, f, false, Some(f * 24.0)))
            }
            _ => None,
        })
        .collect();
    let tabs: Vec<Option<Block>> = seq
        .events
        .iter()
        .map(|e| match e {
            Event::Start { kind, .. } if !matches!(kind, BlockKind::Rect(_)) => Some(fonts.lay(&Label::plain(kind.name()), f * 0.9, true, None)),
            _ => None,
        })
        .collect();
    let widths: Vec<f32> = names.iter().map(|b| (b.w + 2.0 * m.pad_x).max(m.min_width)).collect();
    let figure_h = f * 2.3;
    let any_actor = seq.participants.iter().any(|p| p.figure == Figure::Actor);
    let box_h = names.iter().map(|b| b.h).fold(0.0, f32::max) + 2.0 * m.pad_y;
    let head_h = if any_actor { box_h.max(figure_h + f * 0.3 + names.iter().map(|b| b.h).fold(0.0, f32::max)) } else { box_h };
    let group_of: Vec<Option<usize>> = (0..n).map(|p| seq.groups.iter().position(|g| g.members.contains(&p))).collect();

    // Across: each participant as far from the one before as its box, its messages and its notes need.
    let mut need: Vec<(usize, usize, f32)> = Vec::new();
    for i in 0..n.saturating_sub(1) {
        let mut d = widths[i] / 2.0 + widths[i + 1] / 2.0 + m.gap;
        if group_of[i] != group_of[i + 1] {
            d += m.group_pad * (group_of[i].is_some() as u8 + group_of[i + 1].is_some() as u8) as f32;
        }
        need.push((i, i + 1, d));
    }
    for (k, e) in seq.events.iter().enumerate() {
        let w = texts[k].as_ref().map_or(0.0, |b| b.w);
        match e {
            Event::Message(msg) if msg.from != msg.to => {
                need.push((msg.from.min(msg.to), msg.from.max(msg.to), w + 2.0 * f * 0.8 + m.activation));
            }
            Event::Message(msg) if msg.from + 1 < n => need.push((msg.from, msg.from + 1, w.max(m.loop_w) + f * 1.6 + m.activation)),
            Event::Note { side, first, last, .. } => {
                let nw = w + 2.0 * m.note_pad_x;
                match side {
                    Side::Right if first + 1 < n => need.push((*first, first + 1, nw + 2.0 * m.note_gap + m.activation)),
                    Side::Left if *first > 0 => need.push((first - 1, *first, nw + 2.0 * m.note_gap + m.activation)),
                    Side::Over if first == last => {
                        if *first > 0 {
                            need.push((first - 1, *first, nw / 2.0 + m.note_gap));
                        }
                        if first + 1 < n {
                            need.push((*first, first + 1, nw / 2.0 + m.note_gap));
                        }
                    }
                    Side::Over => need.push(((*first).min(*last), (*first).max(*last), nw - 2.0 * f)),
                    _ => {}
                }
            }
            _ => {}
        }
    }
    need.sort_by_key(|c| c.1);
    let mut xs = vec![widths[0] / 2.0; n];
    for (i, j, d) in need {
        let short = d - (xs[j] - xs[i]);
        if short > 0.0 {
            for x in &mut xs[j..] {
                *x += short;
            }
        }
    }

    // Down: everything in the order written, each taking the room it needs.
    let titled_groups = seq.groups.iter().any(|g| !g.label.lines.is_empty());
    let group_titles: Vec<Block> = seq.groups.iter().map(|g| fonts.lay(&g.label, f, true, Some(f * 20.0))).collect();
    let head_top = if seq.groups.is_empty() {
        0.0
    } else if titled_groups {
        group_titles.iter().map(|b| b.h).fold(0.0, f32::max) + m.group_pad * 1.4
    } else {
        m.group_pad
    };
    let head_bottom = head_top + head_h;
    let mut y = head_bottom + f * 0.4;
    let mut anchor = y;
    let mut lines = vec![0.0f32; seq.events.len()];
    let mut open_acts: Vec<Vec<(f32, usize)>> = vec![Vec::new(); n];
    let mut acts: Vec<(usize, f32, f32, usize)> = Vec::new();
    let mut frames: Vec<Frame> = Vec::new();
    let mut placed: Vec<Placed> = Vec::new();
    let mut notes: Vec<(usize, Rect)> = Vec::new();
    let reach = |frames: &mut Vec<Frame>, lo: f32, hi: f32| {
        for frame in frames.iter_mut() {
            frame.lo = frame.lo.min(lo);
            frame.hi = frame.hi.max(hi);
        }
    };
    for (k, e) in seq.events.iter().enumerate() {
        let text_h = texts[k].as_ref().map_or(0.0, |b| b.h);
        match e {
            Event::Message(msg) => {
                y += m.before + text_h + if text_h > 0.0 { m.text_gap } else { 0.0 };
                lines[k] = y;
                anchor = y;
                let (a, b) = (xs[msg.from], xs[msg.to]);
                if msg.from == msg.to {
                    y += m.loop_h;
                    let w = texts[k].as_ref().map_or(0.0, |t| t.w);
                    reach(&mut frames, a - m.activation, a + m.activation + w.max(m.loop_w) + f * 0.6);
                } else {
                    reach(&mut frames, a.min(b) - m.activation, a.max(b) + m.activation);
                }
            }
            Event::Note { side, first, last, .. } => {
                y += m.before;
                let w = texts[k].as_ref().map_or(0.0, |b| b.w) + 2.0 * m.note_pad_x;
                let h = text_h + 2.0 * m.note_pad_y;
                let (a, b) = (xs[*first].min(xs[*last]), xs[*first].max(xs[*last]));
                let r = match side {
                    Side::Left => Rect::new(a - m.note_gap - m.activation / 2.0 - w, y, w, h),
                    Side::Right => Rect::new(a + m.note_gap + m.activation / 2.0, y, w, h),
                    Side::Over if first == last => Rect::new(a - w.max(f * 4.0) / 2.0, y, w.max(f * 4.0), h),
                    Side::Over => {
                        let span = (b - a) + 2.0 * f;
                        let w = w.max(span);
                        Rect::new((a + b) / 2.0 - w / 2.0, y, w, h)
                    }
                };
                notes.push((k, r));
                reach(&mut frames, r.x, r.right());
                y += h;
                anchor = y;
            }
            Event::Activate(p) => {
                let level = open_acts[*p].len();
                open_acts[*p].push((anchor, level));
            }
            Event::Deactivate(p) => {
                if let Some((start, level)) = open_acts[*p].pop() {
                    acts.push((*p, start, anchor.max(start + f * 0.8), level));
                }
            }
            Event::Start { kind, .. } => {
                y += m.before;
                frames.push(Frame { event: k, top: y, lo: f32::INFINITY, hi: f32::NEG_INFINITY, sections: Vec::new() });
                if !matches!(kind, BlockKind::Rect(_)) {
                    let tab_h = tabs[k].as_ref().map_or(0.0, |b| b.h) + f * 0.5;
                    y += tab_h.max(text_h + f * 0.4);
                }
                anchor = y;
            }
            Event::Section(_) => {
                y += m.before;
                if let Some(frame) = frames.last_mut() {
                    frame.sections.push((y, k));
                }
                y += text_h + f * 0.3;
                anchor = y;
            }
            Event::End => {
                y += m.before * 0.75;
                if let Some(frame) = frames.pop() {
                    let (mut lo, mut hi) = (frame.lo - m.margin, frame.hi + m.margin);
                    if lo > hi {
                        lo = xs[0] - widths[0] / 2.0;
                        hi = xs[n - 1] + widths[n - 1] / 2.0;
                    }
                    let start = frame.event;
                    let label_w = tabs[start].as_ref().map_or(0.0, |b| b.w + f) + texts[start].as_ref().map_or(0.0, |b| b.w + f * 1.5);
                    let section_w = frame.sections.iter().map(|(_, s)| texts[*s].as_ref().map_or(0.0, |b| b.w + f)).fold(0.0, f32::max);
                    hi = hi.max(lo + label_w.max(section_w));
                    let rect = Rect::new(lo, frame.top, hi - lo, y - frame.top);
                    reach(&mut frames, rect.x, rect.right());
                    placed.push(Placed { event: start, rect, sections: frame.sections });
                }
                anchor = y;
            }
            Event::Numbering(_) => {}
        }
    }
    y += f * 1.2;
    let foot_top = y;
    for (p, open) in open_acts.iter().enumerate() {
        for &(start, level) in open {
            acts.push((p, start, (foot_top - f * 0.6).max(start + f * 0.8), level));
        }
    }

    // Groups, then coloured blocks, behind everything else.
    for (g, group) in seq.groups.iter().enumerate() {
        if group.members.is_empty() {
            continue;
        }
        let lo = group.members.iter().map(|&p| xs[p] - widths[p] / 2.0).fold(f32::INFINITY, f32::min) - m.group_pad;
        let hi = group.members.iter().map(|&p| xs[p] + widths[p] / 2.0).fold(f32::NEG_INFINITY, f32::max) + m.group_pad;
        let r = Rect::new(lo, 0.0, hi - lo, foot_top + head_h + m.group_pad);
        let fill = group.fill.unwrap_or(Paint::Role(Role::ClusterFill));
        out.push(shapes::rect(r, 4.0, fill, Paint::Role(Role::ClusterStroke), 1.0));
        let color = shapes::text_on(fill).unwrap_or(Paint::Role(Role::Text));
        group_titles[g].draw(r.center().x, m.group_pad * 0.6, Align::Middle, color, &mut out);
    }
    for frame in &placed {
        if let Event::Start { kind: BlockKind::Rect(paint), .. } = seq.events[frame.event] {
            out.push(shapes::rect(frame.rect, 0.0, paint, Paint::None, 0.0));
        }
    }

    // Lifelines and activations.
    for &x in &xs {
        out.push(shapes::line(Point::new(x, head_bottom), Point::new(x, foot_top), Paint::Role(Role::ActorStroke), 0.8));
    }
    acts.sort_by_key(|a| a.3);
    for &(p, start, end, level) in &acts {
        let r = Rect::new(xs[p] - m.activation / 2.0 + level as f32 * m.activation / 2.0, start, m.activation, end - start);
        out.push(shapes::rect(r, 0.0, Paint::Role(Role::ActivationFill), Paint::Role(Role::ActivationStroke), 1.0));
    }

    // Blocks: their frames, labels and parts.
    for frame in &placed {
        let Event::Start { kind, .. } = seq.events[frame.event] else { continue };
        if matches!(kind, BlockKind::Rect(_)) {
            continue;
        }
        let r = frame.rect;
        let stroke = Paint::Role(Role::NodeStroke);
        out.push(shapes::rect(r, 0.0, Paint::None, stroke, 1.0));
        if let Some(tab) = &tabs[frame.event] {
            let (w, h) = (tab.w + f * 1.0, tab.h + f * 0.5);
            let cut = h * 0.35;
            let points = vec![
                Point::new(r.x, r.y),
                Point::new(r.x + w, r.y),
                Point::new(r.x + w, r.y + h - cut),
                Point::new(r.x + w - cut, r.y + h),
                Point::new(r.x, r.y + h),
            ];
            out.push(shapes::polygon(points, Paint::Role(Role::NodeFill), stroke, 1.0));
            tab.draw(r.x + w / 2.0 - cut * 0.3, r.y + f * 0.25, Align::Middle, Paint::Role(Role::Text), &mut out);
            if let Some(text) = &texts[frame.event] {
                let x = (r.center().x).max(r.x + w + f * 0.5 + text.w / 2.0);
                text.draw(x, r.y + (h - text.h).max(f * 0.2) / 2.0, Align::Middle, Paint::Role(Role::Text), &mut out);
            }
        }
        for &(at, s) in &frame.sections {
            let mut divider = shapes::line(Point::new(r.x, at), Point::new(r.right(), at), stroke, 1.0);
            divider.dash = vec![4.0, 3.0];
            out.push(divider);
            if let Some(text) = &texts[s] {
                text.draw(r.center().x, at + f * 0.15, Align::Middle, Paint::Role(Role::Text), &mut out);
            }
        }
    }

    // Messages, cut at the activations they meet.
    let edge = |p: usize, at: f32, right: bool| -> f32 {
        let depth = acts.iter().filter(|a| a.0 == p && a.1 <= at + 0.01 && a.2 >= at - 0.01).map(|a| a.3 + 1).max().unwrap_or(0);
        if depth == 0 {
            return xs[p];
        }
        let left = xs[p] - m.activation / 2.0 + (depth - 1) as f32 * m.activation / 2.0;
        if right {
            left + m.activation
        } else {
            left
        }
    };
    let mut number: Option<(u32, u32)> = None;
    let mut numbers: Vec<(Point, u32)> = Vec::new();
    for (k, e) in seq.events.iter().enumerate() {
        let msg = match e {
            Event::Numbering(n) => {
                number = *n;
                continue;
            }
            Event::Message(msg) => msg,
            _ => continue,
        };
        let at = lines[k];
        let paint = Paint::Role(Role::Edge);
        let width = 1.3;
        let dash = if msg.dotted { vec![3.0, 3.0] } else { Vec::new() };
        let end = match msg.head {
            Head::None => Marker::None,
            Head::Arrow => Marker::Arrow,
            Head::Open => Marker::OpenArrow,
            Head::Cross => Marker::Cross,
        };
        let start_marker = if msg.both { end } else { Marker::None };
        let size = m.arrow;
        let start = if msg.from == msg.to {
            let a = Point::new(edge(msg.from, at, true), at);
            let b = Point::new(edge(msg.from, at + m.loop_h, true), at + m.loop_h);
            let reach_x = a.x.max(b.x) + m.loop_w;
            let ops = vec![
                PathOp::Move(a),
                PathOp::Cubic(Point::new(reach_x, a.y - m.loop_h * 0.1), Point::new(reach_x, b.y + m.loop_h * 0.1), Point::new(b.x + end.inset(size) * 0.9, b.y)),
            ];
            let mut line = shapes::path(ops, Paint::None, paint, width);
            line.dash = dash;
            out.push(line);
            shapes::marker(end, b, Point::new(-1.0, 0.0), size, paint, width, &mut out);
            if let Some(text) = &texts[k] {
                text.draw(a.x + f * 0.5, at - m.text_gap - text.h, Align::Start, Paint::Role(Role::Text), &mut out);
            }
            a
        } else {
            let right = msg.to > msg.from || xs[msg.to] > xs[msg.from];
            let a = Point::new(edge(msg.from, at, right), at);
            let b = Point::new(edge(msg.to, at, !right), at);
            let mut points = vec![a, b];
            shapes::shorten_end(&mut points, end.inset(size));
            shapes::shorten_start(&mut points, start_marker.inset(size));
            let mut line = shapes::line(points[0], points[1], paint, width);
            line.dash = dash;
            out.push(line);
            let dir = shapes::direction(a, b);
            shapes::marker(end, b, dir, size, paint, width, &mut out);
            shapes::marker(start_marker, a, Point::new(-dir.x, -dir.y), size, paint, width, &mut out);
            if let Some(text) = &texts[k] {
                text.draw((a.x + b.x) / 2.0, at - m.text_gap - text.h, Align::Middle, Paint::Role(Role::Text), &mut out);
            }
            a
        };
        if let Some((value, step)) = number {
            numbers.push((start, value));
            number = Some((value.saturating_add(step), step));
        }
    }

    for (k, r) in &notes {
        out.push(shapes::rect(*r, 0.0, Paint::Role(Role::NoteFill), Paint::Role(Role::NoteStroke), 1.0));
        if let Some(text) = &texts[*k] {
            text.draw(r.center().x, r.y + m.note_pad_y, Align::Middle, Paint::Role(Role::NoteText), &mut out);
        }
    }

    // Participants, at the top and again at the foot.
    for (p, participant) in seq.participants.iter().enumerate() {
        for top in [head_top, foot_top] {
            figure(participant.figure, xs[p], top, widths[p], head_h, &names[p], f, &mut out);
        }
    }

    for (at, value) in numbers {
        let label = fonts.lay(&Label::plain(&value.to_string()), f * 0.75, true, None);
        let r = (label.w / 2.0 + f * 0.25).max(f * 0.6);
        out.push(shapes::ellipse(at, r, r, Paint::Role(Role::SecondaryText), Paint::None, 0.0));
        label.draw(at.x, at.y - label.h / 2.0, Align::Middle, Paint::Role(Role::Background), &mut out);
    }

    titled(&mut out, title, fonts);
    Diagram { width: 0.0, height: 0.0, shapes: out }
}

/// A participant's box, or an actor's figure with its name under it, `h` high from `top`.
#[allow(clippy::too_many_arguments)]
fn figure(kind: Figure, x: f32, top: f32, w: f32, h: f32, name: &Block, f: f32, out: &mut Vec<Shape>) {
    let fill = Paint::Role(Role::ActorFill);
    let stroke = Paint::Role(Role::ActorStroke);
    match kind {
        Figure::Participant => {
            out.push(shapes::rect(Rect::new(x - w / 2.0, top, w, h), 3.0, fill, stroke, 1.0));
            name.draw(x, top + (h - name.h) / 2.0, Align::Middle, Paint::Role(Role::Text), out);
        }
        Figure::Actor => {
            let r = f * 0.42;
            let head = Point::new(x, top + r + 1.0);
            out.push(shapes::ellipse(head, r, r, fill, stroke, 1.2));
            let neck = head.y + r;
            let hip = neck + f * 0.95;
            let foot = top + f * 2.3;
            out.push(shapes::line(Point::new(x, neck), Point::new(x, hip), stroke, 1.2));
            out.push(shapes::line(Point::new(x - f * 0.65, neck + f * 0.35), Point::new(x + f * 0.65, neck + f * 0.35), stroke, 1.2));
            out.push(shapes::line(Point::new(x, hip), Point::new(x - f * 0.55, foot), stroke, 1.2));
            out.push(shapes::line(Point::new(x, hip), Point::new(x + f * 0.55, foot), stroke, 1.2));
            name.draw(x, top + h - name.h, Align::Middle, Paint::Role(Role::Text), out);
        }
    }
}
