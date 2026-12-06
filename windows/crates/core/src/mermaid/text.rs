//! Labels: the text a diagram shows, read from the source (entities, line breaks, Markdown strings, the few HTML
//! tags labels use), measured and wrapped, and turned into text shapes.

use std::collections::HashMap;

use super::{Align, Geometry, Paint, Shape, Text, TextMeasure};

/// A piece of a line drawn in one face.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Span {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
}

/// Text as it reads: lines of spans.
#[derive(Clone, Debug, Default, PartialEq)]
pub(crate) struct Label {
    pub lines: Vec<Vec<Span>>,
}

impl Label {
    /// Lines of plain text, as they are.
    pub fn plain(text: &str) -> Label {
        let lines = text.split('\n').map(|l| vec![Span { text: l.to_string(), bold: false, italic: false }]).collect();
        Label { lines }.trimmed()
    }

    /// A label as a diagram writes it (quotes already taken off): a Markdown string between backticks, or text with
    /// `<br>` line breaks, `<b>` and `<i>`, and entities (`#quot;`, `&amp;`, `#9829;`).
    pub fn parse(raw: &str) -> Label {
        let t = raw.trim();
        if t.len() >= 2 && t.starts_with('`') && t.ends_with('`') {
            return Label::markdown(&t[1..t.len() - 1]);
        }
        let mut lines = Vec::new();
        let (mut bold, mut italic) = (0, 0);
        for piece in split_breaks(t) {
            let mut spans: Vec<Span> = Vec::new();
            let mut rest = piece.as_str();
            while !rest.is_empty() {
                let Some(open) = rest.find('<') else {
                    push_span(&mut spans, &decode_entities(rest), bold > 0, italic > 0);
                    break;
                };
                push_span(&mut spans, &decode_entities(&rest[..open]), bold > 0, italic > 0);
                let Some(close) = rest[open..].find('>') else {
                    push_span(&mut spans, &decode_entities(&rest[open..]), bold > 0, italic > 0);
                    break;
                };
                let tag = rest[open + 1..open + close].trim().to_ascii_lowercase();
                let (closing, name) = match tag.strip_prefix('/') {
                    Some(name) => (true, name.split_whitespace().next().unwrap_or("").to_string()),
                    None => (false, tag.split(|c: char| c.is_whitespace() || c == '/').next().unwrap_or("").to_string()),
                };
                let delta = if closing { -1 } else { 1 };
                match name.as_str() {
                    "b" | "strong" => bold = (bold + delta).max(0),
                    "i" | "em" => italic = (italic + delta).max(0),
                    _ => {}
                }
                rest = &rest[open + close + 1..];
            }
            for span in &mut spans {
                span.text = without_icons(&span.text);
            }
            lines.push(spans);
        }
        Label { lines }.trimmed()
    }

    /// A Markdown string: its own line breaks, `**bold**`, `*italic*` (and the underscore forms).
    fn markdown(text: &str) -> Label {
        let mut lines = Vec::new();
        for line in text.split('\n').flat_map(split_breaks) {
            let mut spans: Vec<Span> = Vec::new();
            let chars: Vec<char> = line.trim().chars().collect();
            let (mut bold, mut italic) = (false, false);
            let mut current = String::new();
            let mut i = 0;
            while i < chars.len() {
                let c = chars[i];
                if (c == '*' || c == '_') && chars.get(i + 1) == Some(&c) {
                    push_span(&mut spans, &decode_entities(&current), bold, italic);
                    current.clear();
                    bold = !bold;
                    i += 2;
                    continue;
                }
                if c == '*' || (c == '_' && (i == 0 || !chars[i - 1].is_alphanumeric() || italic)) {
                    push_span(&mut spans, &decode_entities(&current), bold, italic);
                    current.clear();
                    italic = !italic;
                    i += 1;
                    continue;
                }
                current.push(c);
                i += 1;
            }
            push_span(&mut spans, &decode_entities(&current), bold, italic);
            lines.push(spans);
        }
        Label { lines }.trimmed()
    }

    /// Without empty spans, and without empty lines at the start and the end.
    fn trimmed(mut self) -> Label {
        for line in &mut self.lines {
            line.retain(|s| !s.text.is_empty());
            if let Some(first) = line.first_mut() {
                first.text = first.text.trim_start().to_string();
            }
            if let Some(last) = line.last_mut() {
                last.text = last.text.trim_end().to_string();
            }
            line.retain(|s| !s.text.is_empty());
        }
        while self.lines.last().is_some_and(|l| l.is_empty()) {
            self.lines.pop();
        }
        while self.lines.first().is_some_and(|l| l.is_empty()) {
            self.lines.remove(0);
        }
        self
    }

    #[cfg(test)]
    pub fn is_empty(&self) -> bool {
        self.lines.is_empty()
    }

    /// The text as the test cases print it: lines joined with `\n` (written as such), bold in `**`, italic in `*`.
    #[cfg(test)]
    pub fn describe(&self) -> String {
        let line = |spans: &Vec<Span>| -> String {
            spans
                .iter()
                .map(|s| match (s.bold, s.italic) {
                    (true, true) => format!("***{}***", s.text),
                    (true, false) => format!("**{}**", s.text),
                    (false, true) => format!("*{}*", s.text),
                    (false, false) => s.text.clone(),
                })
                .collect()
        };
        self.lines.iter().map(line).collect::<Vec<_>>().join("\\n")
    }
}

fn push_span(spans: &mut Vec<Span>, text: &str, bold: bool, italic: bool) {
    if text.is_empty() {
        return;
    }
    match spans.last_mut() {
        Some(last) if last.bold == bold && last.italic == italic => last.text.push_str(text),
        _ => spans.push(Span { text: text.to_string(), bold, italic }),
    }
}

/// Text cut at its `<br>` tags (any case, `<br/>`, `<br />`) and line breaks.
fn split_breaks(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut current = String::new();
    let mut rest = text;
    while let Some(i) = rest.find(['<', '\n']) {
        current.push_str(&rest[..i]);
        if rest[i..].starts_with('\n') {
            out.push(std::mem::take(&mut current));
            rest = &rest[i + 1..];
            continue;
        }
        let tag_end = rest[i..].find('>').map(|e| i + e);
        let is_break = tag_end.is_some_and(|e| {
            let inner = rest[i + 1..e].trim().trim_end_matches('/').trim().to_ascii_lowercase();
            inner == "br"
        });
        match (is_break, tag_end) {
            (true, Some(e)) => {
                out.push(std::mem::take(&mut current));
                rest = &rest[e + 1..];
            }
            _ => {
                current.push('<');
                rest = &rest[i + 1..];
            }
        }
    }
    current.push_str(rest);
    out.push(current);
    out
}

/// Text with Font Awesome references (`fa:fa-car`) taken out.
fn without_icons(text: &str) -> String {
    if !text.contains("fa:") && !text.contains("fab:") {
        return text.to_string();
    }
    let words: Vec<&str> = text.split(' ').filter(|w| !(w.starts_with("fa:fa-") || w.starts_with("fab:fa-"))).collect();
    words.join(" ")
}

/// Entities replaced by the characters they stand for: Mermaid's `#quot;` and `#9829;`, HTML's `&amp;` and `&#39;`.
pub(crate) fn decode_entities(text: &str) -> String {
    if !text.contains(';') {
        return text.to_string();
    }
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(i) = rest.find(['#', '&']) {
        out.push_str(&rest[..i]);
        let after = &rest[i + 1..];
        let body = after.strip_prefix('#').filter(|_| rest.as_bytes()[i] == b'&').unwrap_or(after);
        let numeric_html = body.len() != after.len();
        let end = body.find(';').filter(|&e| e > 0 && e <= 10 && body[..e].chars().all(|c| c.is_ascii_alphanumeric()));
        let decoded = end.and_then(|e| {
            let name = &body[..e];
            let numeric = numeric_html || name.chars().all(|c| c.is_ascii_digit());
            if numeric {
                let value = match name.strip_prefix(['x', 'X']) {
                    Some(hex) => u32::from_str_radix(hex, 16).ok(),
                    None => name.parse::<u32>().ok(),
                };
                value.and_then(char::from_u32).map(|c| (c.to_string(), e))
            } else {
                named_entity(name).map(|c| (c.to_string(), e))
            }
        });
        match decoded {
            Some((value, e)) => {
                out.push_str(&value);
                rest = &body[e + 1..];
            }
            None => {
                out.push_str(&rest[i..i + 1]);
                rest = after;
            }
        }
    }
    out.push_str(rest);
    out
}

fn named_entity(name: &str) -> Option<char> {
    Some(match name {
        "quot" => '"',
        "amp" => '&',
        "lt" => '<',
        "gt" => '>',
        "apos" => '\'',
        "nbsp" => '\u{a0}',
        "copy" => '©',
        "reg" => '®',
        "trade" => '™',
        "hellip" => '…',
        "mdash" => '—',
        "ndash" => '–',
        "laquo" => '«',
        "raquo" => '»',
        "larr" => '←',
        "rarr" => '→',
        "uarr" => '↑',
        "darr" => '↓',
        "harr" => '↔',
        "deg" => '°',
        "plusmn" => '±',
        "times" => '×',
        "divide" => '÷',
        "middot" => '·',
        "bull" => '•',
        "hearts" => '♥',
        "sect" => '§',
        "para" => '¶',
        "euro" => '€',
        "pound" => '£',
        "yen" => '¥',
        "cent" => '¢',
        "check" => '✓',
        "infin" => '∞',
        "ne" => '≠',
        "le" => '≤',
        "ge" => '≥',
        _ => return None,
    })
}

/// Measures text through the page's measure, at the sizes of one diagram.
pub(crate) struct Fonts<'a> {
    /// The size of ordinary text in the diagram.
    pub size: f32,
    measure: &'a mut dyn TextMeasure,
    widths: HashMap<(String, u32, bool), f32>,
    heights: HashMap<u32, f32>,
}

impl<'a> Fonts<'a> {
    pub fn new(size: f32, measure: &'a mut dyn TextMeasure) -> Fonts<'a> {
        Fonts { size, measure, widths: HashMap::new(), heights: HashMap::new() }
    }

    pub fn width(&mut self, text: &str, size: f32, bold: bool) -> f32 {
        if text.is_empty() {
            return 0.0;
        }
        let key = (text.to_string(), size.to_bits(), bold);
        if let Some(w) = self.widths.get(&key) {
            return *w;
        }
        let (w, h) = self.measure.measure(text, size, bold);
        let w = if w.is_finite() { w.max(0.0) } else { 0.0 };
        self.widths.insert(key, w);
        if h.is_finite() {
            let known = self.heights.entry(size.to_bits()).or_insert(0.0);
            *known = known.max(h);
        }
        w
    }

    /// The height of a line of text at `size`: what the face needs, and never tighter than 1.3 times the size.
    pub fn line_height(&mut self, size: f32) -> f32 {
        if !self.heights.contains_key(&size.to_bits()) {
            self.width("Ag", size, false);
        }
        let measured = self.heights.get(&size.to_bits()).copied().unwrap_or(0.0);
        measured.max(size * 1.3).ceil()
    }

    /// A label laid out at `size` (all of it bold when `bold`), its lines wrapped at spaces (or between characters
    /// of scripts written without them) where they are wider than `max_width`.
    pub fn lay(&mut self, label: &Label, size: f32, bold: bool, max_width: Option<f32>) -> Block {
        let line_height = self.line_height(size);
        let mut lines = Vec::new();
        for spans in &label.lines {
            let spans: Vec<Span> = spans.iter().map(|s| Span { bold: s.bold || bold, ..s.clone() }).collect();
            let line = self.measured(spans, size);
            match max_width {
                Some(max) if line.w > max + 0.5 => {
                    let mut best = self.wrapped(&line.spans, size, max);
                    // The narrowest width that needs no more lines, so that the lines come out even.
                    let count = best.len();
                    let (mut lo, mut hi) = (line.w / count as f32, max);
                    for _ in 0..8 {
                        let mid = (lo + hi) / 2.0;
                        let attempt = self.wrapped(&line.spans, size, mid);
                        if attempt.len() <= count {
                            hi = mid;
                            best = attempt;
                        } else {
                            lo = mid;
                        }
                    }
                    for wrapped in best {
                        lines.push(self.measured(wrapped, size));
                    }
                }
                _ => lines.push(line),
            }
        }
        let w = lines.iter().map(|l| l.w).fold(0.0, f32::max);
        let h = line_height * lines.len() as f32;
        Block { lines, w, h, size, line_height }
    }

    fn measured(&mut self, spans: Vec<Span>, size: f32) -> BlockLine {
        let widths: Vec<f32> = spans.iter().map(|s| self.width(&s.text, size, s.bold)).collect();
        let w = widths.iter().sum();
        BlockLine { spans, widths, w }
    }

    fn wrapped(&mut self, spans: &[Span], size: f32, max: f32) -> Vec<Vec<Span>> {
        // Words, each with the style of its span and whether a space stands before it.
        let mut words: Vec<(String, bool, bool, bool)> = Vec::new();
        for span in spans {
            let mut word = String::new();
            let mut space = words.is_empty() || span.text.starts_with(' ');
            for c in span.text.chars() {
                if c.is_whitespace() {
                    if !word.is_empty() {
                        words.push((std::mem::take(&mut word), span.bold, span.italic, space));
                    }
                    space = true;
                } else if is_wide(c) {
                    if !word.is_empty() {
                        words.push((std::mem::take(&mut word), span.bold, span.italic, space));
                        space = false;
                    }
                    words.push((c.to_string(), span.bold, span.italic, space));
                    space = false;
                } else {
                    word.push(c);
                }
            }
            if !word.is_empty() {
                words.push((word, span.bold, span.italic, space));
            }
        }
        let mut lines: Vec<Vec<Span>> = Vec::new();
        let mut line: Vec<Span> = Vec::new();
        let mut width = 0.0;
        for (word, bold, italic, space) in words {
            let gap = if space && !line.is_empty() { self.width(" ", size, bold) } else { 0.0 };
            let w = self.width(&word, size, bold);
            if !line.is_empty() && width + gap + w > max {
                lines.push(std::mem::take(&mut line));
                width = 0.0;
            }
            if line.is_empty() && w > max {
                // A word wider than the line is cut between its characters.
                let mut piece = String::new();
                for c in word.chars() {
                    piece.push(c);
                    if self.width(&piece, size, bold) > max && piece.chars().count() > 1 {
                        piece.pop();
                        lines.push(vec![Span { text: std::mem::take(&mut piece), bold, italic }]);
                        piece.push(c);
                    }
                }
                width = self.width(&piece, size, bold);
                push_span(&mut line, &piece, bold, italic);
                continue;
            }
            let text = if space && !line.is_empty() { format!(" {word}") } else { word };
            push_span(&mut line, &text, bold, italic);
            width += gap + w;
        }
        if !line.is_empty() {
            lines.push(line);
        }
        lines
    }
}

/// Characters of scripts written without spaces, where a line may break anywhere.
fn is_wide(c: char) -> bool {
    matches!(c as u32, 0x2E80..=0x9FFF | 0xAC00..=0xD7AF | 0xF900..=0xFAFF | 0xFF00..=0xFFEF | 0x20000..=0x2FFFF)
}

/// A label laid out: the lines it is shown in, and its size.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Block {
    pub lines: Vec<BlockLine>,
    pub w: f32,
    pub h: f32,
    pub size: f32,
    pub line_height: f32,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct BlockLine {
    pub spans: Vec<Span>,
    pub widths: Vec<f32>,
    pub w: f32,
}

impl Block {
    pub fn is_empty(&self) -> bool {
        self.lines.is_empty()
    }

    /// Text shapes for the block, its lines aligned on `x` as `align` says, the first line's top at `y`.
    pub fn draw(&self, x: f32, y: f32, align: Align, paint: Paint, out: &mut Vec<Shape>) {
        self.draw_styled(x, y, align, paint, false, out)
    }

    /// The same, the text underlined when `underline` (a static member of a class).
    pub fn draw_styled(&self, x: f32, y: f32, align: Align, paint: Paint, underline: bool, out: &mut Vec<Shape>) {
        let Some(first) = self.lines.first().and_then(|l| l.spans.first()) else { return };
        let uniform = self.lines.iter().all(|l| l.spans.len() == 1 && l.spans[0].bold == first.bold && l.spans[0].italic == first.italic);
        let text = |lines: Vec<String>, x: f32, y: f32, width: f32, align: Align, span: &Span| Shape {
            geometry: Geometry::Text(Text {
                lines,
                x,
                y,
                width,
                align,
                size: self.size,
                line_height: self.line_height,
                bold: span.bold,
                italic: span.italic,
                underline,
            }),
            fill: paint,
            stroke: Paint::None,
            stroke_width: 0.0,
            dash: Vec::new(),
        };
        if uniform {
            let lines = self.lines.iter().map(|l| l.spans[0].text.clone()).collect();
            out.push(text(lines, x, y, self.w, align, first));
            return;
        }
        for (i, line) in self.lines.iter().enumerate() {
            let top = y + i as f32 * self.line_height;
            let mut left = match align {
                Align::Start => x,
                Align::Middle => x - line.w / 2.0,
                Align::End => x - line.w,
            };
            for (span, w) in line.spans.iter().zip(&line.widths) {
                out.push(text(vec![span.text.clone()], left, top, *w, Align::Start, span));
                left += w;
            }
        }
    }
}
