//! A Markdown file as a web page (#42): what Export as HTML writes. It is made from the same reading of the file
//! as the page shows, so what was seen is what is written: a single line break stays a line break, pictures go in
//! with the page, headings take the anchors their links use.
//!
//! The Mac version is `Sources/Dif/Core/MarkdownHTML.swift`; both are checked against the same cases.

use std::collections::HashMap;
use std::fmt::Write as _;
use std::ops::Range;

use crate::markdown::{Alignment, Flavor, LineKind, MarkdownDocument, Prefix, SpanKind};

/// What the page needs from outside Markdown: the pictures' files, formulas, diagrams, coloured code. Each gives
/// None where it has nothing better than the plain form.
pub trait HtmlParts {
    /// What a picture's address becomes (a `data:` address for a file, so the page holds its pictures).
    fn picture(&mut self, _url: &str) -> Option<String> {
        None
    }
    /// MathML for TeX, shown on a line of its own when `display`.
    fn math(&mut self, _tex: &str, _display: bool) -> Option<String> {
        None
    }
    /// SVG for the source of a diagram (a `mermaid` block).
    fn diagram(&mut self, _source: &str) -> Option<String> {
        None
    }
    /// Code as HTML, coloured, for a block in `language`: its text escaped, in spans.
    fn code(&mut self, _language: &str, _code: &str) -> Option<String> {
        None
    }
}

/// Parts that add nothing: the plain form everywhere.
pub struct PlainParts;

impl HtmlParts for PlainParts {}

/// The whole page: `title`, the look, and the document.
pub fn page(text: &str, doc: &MarkdownDocument, title: &str, language: &str, parts: &mut dyn HtmlParts) -> String {
    let body = body(text, doc, parts);
    let mut out = String::with_capacity(body.len() + STYLE.len() + 400);
    out.push_str("<!DOCTYPE html>\n<html lang=\"");
    out.push_str(&escaped(language));
    out.push_str("\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n");
    out.push_str("<meta name=\"generator\" content=\"DiffCode\">\n<title>");
    out.push_str(&escaped(title));
    out.push_str("</title>\n<style>\n");
    out.push_str(STYLE);
    out.push_str("</style>\n</head>\n<body>\n<article class=\"markdown-body\">\n");
    out.push_str(&body);
    out.push_str("</article>\n</body>\n</html>\n");
    out
}

/// The title a page of the file takes: its first heading's text, else `fallback` (the file's name).
pub fn title(text: &str, doc: &MarkdownDocument, fallback: &str) -> String {
    doc.headings.first().map(|h| doc.plain_text(h.text.clone(), text)).filter(|t| !t.is_empty()).unwrap_or_else(|| fallback.to_string())
}

/// What a box of the page is: a quote, or a list with an item open in it.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Container {
    Quote,
    List { ordered: bool },
}

struct Writer<'a> {
    text: &'a str,
    doc: &'a MarkdownDocument,
    parts: &'a mut dyn HtmlParts,
    out: String,
    stack: Vec<Container>,
    /// The paragraph being written: its first line, and its last so far.
    paragraph: Option<(usize, usize)>,
    anchors: HashMap<usize, String>,
    /// Footnotes by label, in the order they are first referred to.
    notes: Vec<String>,
    note_text: HashMap<String, Range<usize>>,
}

/// The document, as the inside of `<body>`.
pub fn body(text: &str, doc: &MarkdownDocument, parts: &mut dyn HtmlParts) -> String {
    let anchors = doc.headings.iter().zip(doc.heading_anchors(text)).map(|(h, a)| (h.line, a)).collect();
    let mut note_text = HashMap::new();
    for line in &doc.lines {
        if let LineKind::Footnote { marker } = &line.kind {
            if let Some(label) = footnote_label(&text[marker.clone()]) {
                note_text.entry(label).or_insert(marker.end.min(line.range.end)..line.range.end);
            }
        }
    }
    let mut w = Writer { text, doc, parts, out: String::new(), stack: Vec::new(), paragraph: None, anchors, notes: Vec::new(), note_text };
    w.blocks();
    w.footnotes();
    w.out
}

/// `[^label]:` → `label`, normalized as references are.
fn footnote_label(marker: &str) -> Option<String> {
    let inner = marker.trim().strip_prefix("[^")?.trim_end_matches(':').strip_suffix(']')?;
    Some(MarkdownDocument::normalized_label(inner))
}

impl Writer<'_> {
    fn blocks(&mut self) {
        let doc = self.doc;
        let mut index = 0;
        while index < doc.lines.len() {
            let line = &doc.lines[index];
            match &line.kind {
                LineKind::Blank => {
                    self.end_paragraph();
                    self.blank(index);
                    index += 1;
                    continue;
                }
                LineKind::Paragraph if self.continues_paragraph(index) => {
                    self.paragraph = self.paragraph.map(|(first, _)| (first, index));
                    index += 1;
                    continue;
                }
                _ => {}
            }
            self.end_paragraph();
            self.enter(index);
            match line.kind.clone() {
                LineKind::Paragraph => self.paragraph = Some((index, index)),
                LineKind::Heading { level, .. } => index = self.heading(index, level),
                LineKind::ThematicBreak => self.out.push_str("<hr>\n"),
                LineKind::FenceOpen(block) | LineKind::Code(block) => index = self.code_block(index, block),
                LineKind::TableHeader(table) => index = self.table(index, table),
                LineKind::Html(block) => index = self.html_block(index, block),
                // What a heading underlined has under it, what links refer to, the notes (written at the end).
                LineKind::SetextUnderline { .. } | LineKind::Definition | LineKind::Footnote { .. } => {}
                LineKind::FenceClose(_) | LineKind::TableDelimiter(_) | LineKind::TableRow { .. } | LineKind::Blank => {}
            }
            index += 1;
        }
        self.end_paragraph();
        self.close_to(0);
    }

    /// Whether a paragraph line goes on with the paragraph before it: nothing new opens on it (a lazy line, which
    /// has fewer markers before it than the paragraph's boxes, goes on with it too).
    fn continues_paragraph(&self, index: usize) -> bool {
        let Some((_, last)) = self.paragraph else { return false };
        if last + 1 != index {
            return false;
        }
        let prefixes = &self.doc.lines[index].prefixes;
        prefixes.len() <= self.stack.len()
            && prefixes.iter().zip(&self.stack).all(|(p, c)| matches!((p, c), (Prefix::Quote(_), Container::Quote) | (Prefix::Indent(_), Container::List { .. })))
    }

    /// Opens and closes quotes, lists and items so that the boxes are those line `index` is in.
    fn enter(&mut self, index: usize) {
        let prefixes = self.doc.lines[index].prefixes.clone();
        let mut depth = 0;
        for prefix in &prefixes {
            match prefix {
                Prefix::Quote(_) => {
                    if self.stack.get(depth) != Some(&Container::Quote) {
                        self.close_to(depth);
                        self.out.push_str("<blockquote>\n");
                        self.stack.push(Container::Quote);
                    }
                }
                Prefix::Indent(_) => {
                    if !matches!(self.stack.get(depth), Some(Container::List { .. })) {
                        // Indentation with no list to be in: it is only space.
                        continue;
                    }
                }
                Prefix::Item { ordered, number, task, .. } => {
                    let same = self.stack.get(depth) == Some(&Container::List { ordered: *ordered });
                    if same {
                        self.close_to(depth + 1);
                        self.out.push_str("</li>\n");
                    } else {
                        self.close_to(depth);
                        if *ordered {
                            if *number == 1 {
                                self.out.push_str("<ol>\n");
                            } else {
                                let _ = writeln!(self.out, "<ol start=\"{number}\">");
                            }
                        } else {
                            self.out.push_str("<ul>\n");
                        }
                        self.stack.push(Container::List { ordered: *ordered });
                    }
                    match task {
                        Some(task) => {
                            let checked = if task.checked { " checked" } else { "" };
                            let _ = write!(self.out, "<li class=\"task\"><input type=\"checkbox\" disabled{checked}> ");
                        }
                        None => self.out.push_str("<li>"),
                    }
                }
            }
            depth += 1;
        }
        // Blank lines and lazy lines aside, a line outside a box closes it.
        let kind = &self.doc.lines[index].kind;
        if !matches!(kind, LineKind::Blank) {
            self.close_to(depth);
        }
    }

    /// A blank line ends the quotes it is not inside (`>` alone keeps one going); lists go on past it.
    fn blank(&mut self, index: usize) {
        let prefixes = &self.doc.lines[index].prefixes;
        let mut kept = 0;
        while kept < prefixes.len().min(self.stack.len())
            && matches!((&prefixes[kept], self.stack[kept]), (Prefix::Quote(_), Container::Quote) | (Prefix::Indent(_), Container::List { .. }))
        {
            kept += 1;
        }
        if let Some(quote) = (kept..self.stack.len()).find(|&i| self.stack[i] == Container::Quote) {
            self.close_to(quote);
        }
    }

    fn close_to(&mut self, depth: usize) {
        while self.stack.len() > depth {
            match self.stack.pop() {
                Some(Container::Quote) => self.out.push_str("</blockquote>\n"),
                Some(Container::List { ordered }) => self.out.push_str(if ordered { "</li>\n</ol>\n" } else { "</li>\n</ul>\n" }),
                None => {}
            }
        }
    }

    fn end_paragraph(&mut self) {
        let Some((first, last)) = self.paragraph.take() else { return };
        let lines = &self.doc.lines;
        let range = lines[first].content_start.min(lines[first].range.end)..lines[last].range.end;
        // Inside an item the first paragraph is the item's own text, as the page shows it.
        let in_item = lines[first].prefixes.last().is_some_and(|p| matches!(p, Prefix::Item { .. }));
        if !in_item {
            self.out.push_str("<p>");
        }
        self.inline(range, Some(first..last + 1));
        self.out.push_str(if in_item { "\n" } else { "</p>\n" });
    }

    fn heading(&mut self, index: usize, level: usize) -> usize {
        let doc = self.doc;
        let Some(heading) = doc.headings.iter().find(|h| h.line == index) else {
            return index;
        };
        let last = doc.line_index(heading.text.end.saturating_sub(1).max(heading.text.start));
        let anchor = self.anchors.get(&index).cloned().unwrap_or_default();
        let _ = write!(self.out, "<h{level} id=\"{}\">", escaped(&anchor));
        self.inline(heading.text.clone(), Some(index..last + 1));
        let _ = writeln!(self.out, "</h{level}>");
        // A heading underlined: its lines, and the line under them.
        let mut end = last;
        if matches!(doc.lines.get(end + 1).map(|l| &l.kind), Some(LineKind::SetextUnderline { .. })) {
            end += 1;
        }
        end
    }

    fn code_block(&mut self, index: usize, block: usize) -> usize {
        let doc = self.doc;
        let info = &doc.code_blocks[block];
        // Its lines between the fences, blank ones included (they are lines of the block too).
        let end = info.lines.end.min(doc.lines.len()).max(index + 1);
        let code = doc.lines[index..end]
            .iter()
            .filter(|line| line.kind == LineKind::Code(block))
            .map(|line| &self.text[line.content_start.min(line.range.end)..line.range.end])
            .collect::<Vec<_>>()
            .join("\n");
        let last = end - 1;
        match info.flavor {
            // What the file says about itself is not part of the page.
            Flavor::FrontMatter => {}
            Flavor::Math => self.math_block(&code),
            Flavor::Fenced if info.language == "math" => self.math_block(&code),
            Flavor::Fenced if info.language == "mermaid" => match self.parts.diagram(&code) {
                Some(svg) => {
                    let _ = writeln!(self.out, "<figure class=\"diagram\">{svg}</figure>");
                }
                None => self.plain_code(&info.language, &code),
            },
            _ => {
                let language = info.language.clone();
                match self.parts.code(&language, &code) {
                    Some(coloured) => {
                        let class = if language.is_empty() { String::new() } else { format!(" class=\"language-{}\"", escaped(&language)) };
                        let _ = writeln!(self.out, "<pre><code{class}>{coloured}</code></pre>");
                    }
                    None => self.plain_code(&language, &code),
                }
            }
        }
        last
    }

    fn plain_code(&mut self, language: &str, code: &str) {
        let class = if language.is_empty() { String::new() } else { format!(" class=\"language-{}\"", escaped(language)) };
        let _ = writeln!(self.out, "<pre><code{class}>{}</code></pre>", escaped(code));
    }

    fn math_block(&mut self, tex: &str) {
        match self.parts.math(tex.trim(), true) {
            Some(mathml) => {
                let _ = writeln!(self.out, "<div class=\"math display\">{mathml}</div>");
            }
            None => {
                let _ = writeln!(self.out, "<pre class=\"math display\">{}</pre>", escaped(tex.trim()));
            }
        }
    }

    fn table(&mut self, index: usize, table: usize) -> usize {
        let doc = self.doc;
        let info = &doc.tables[table];
        self.out.push_str("<table>\n");
        for (row, cells) in info.rows.iter().enumerate() {
            let tag = if row == 0 { "th" } else { "td" };
            if row == 0 {
                self.out.push_str("<thead>\n");
            } else if row == 1 {
                self.out.push_str("<tbody>\n");
            }
            self.out.push_str("<tr>");
            // A row with fewer cells than the header has empty ones; one with more loses them, as GitHub does.
            for column in 0..info.alignments.len().max(1) {
                let align = match info.alignments.get(column) {
                    Some(Alignment::Left) => " style=\"text-align: left\"",
                    Some(Alignment::Center) => " style=\"text-align: center\"",
                    Some(Alignment::Right) => " style=\"text-align: right\"",
                    _ => "",
                };
                let _ = write!(self.out, "<{tag}{align}>");
                if let Some(cell) = cells.get(column) {
                    self.inline(cell.clone(), None);
                }
                let _ = write!(self.out, "</{tag}>");
            }
            self.out.push_str("</tr>\n");
            if row == 0 {
                self.out.push_str("</thead>\n");
            }
        }
        if info.rows.len() > 1 {
            self.out.push_str("</tbody>\n");
        }
        self.out.push_str("</table>\n");
        info.lines.end.max(index + 1) - 1
    }

    fn html_block(&mut self, index: usize, block: usize) -> usize {
        let doc = self.doc;
        let mut last = index;
        for (i, line) in doc.lines.iter().enumerate().skip(index) {
            if line.kind != LineKind::Html(block) {
                break;
            }
            self.out.push_str(&self.text[line.content_start.min(line.range.end)..line.range.end]);
            self.out.push('\n');
            last = i;
        }
        last
    }

    /// The text of `range` with its spans as HTML. `lines` are the lines it runs over, whose breaks are kept and
    /// whose markers (a quote's `>`, an item's indentation) are left out.
    fn inline(&mut self, range: Range<usize>, lines: Option<Range<usize>>) {
        let doc = self.doc;
        // The markers before every line but the first, with the line break before them.
        let mut breaks: Vec<Range<usize>> = Vec::new();
        if let Some(lines) = lines {
            for i in lines.start + 1..lines.end {
                let previous = &doc.lines[i - 1];
                let line = &doc.lines[i];
                breaks.push(previous.range.end..line.content_start.min(line.range.end).max(previous.range.end));
            }
        }
        let first = doc.spans.partition_point(|s| s.range.start < range.start);
        self.spans(range, first, &breaks);
    }

    /// The text of `range`, spans from index `from` on that lie inside it written as their HTML.
    fn spans(&mut self, range: Range<usize>, from: usize, breaks: &[Range<usize>]) {
        let doc = self.doc;
        let mut at = range.start;
        let mut i = from;
        while i < doc.spans.len() {
            let span = &doc.spans[i];
            if span.range.start >= range.end {
                break;
            }
            if span.range.start < at || span.range.end > range.end {
                i += 1;
                continue;
            }
            self.plain(at..span.range.start, breaks);
            // The spans inside this one follow it.
            let inner = i + 1;
            let mut next = inner;
            while next < doc.spans.len() && doc.spans[next].range.start < span.range.end {
                next += 1;
            }
            self.span(i, inner, breaks);
            at = span.range.end;
            i = next;
        }
        self.plain(at..range.end, breaks);
    }

    fn span(&mut self, index: usize, inner: usize, breaks: &[Range<usize>]) {
        let doc = self.doc;
        let span = &doc.spans[index];
        let content = span.content();
        let text = self.text;
        match span.kind {
            SpanKind::Emphasis => self.wrapped("em", content, inner, breaks),
            SpanKind::Strong => self.wrapped("strong", content, inner, breaks),
            SpanKind::Strike => self.wrapped("del", content, inner, breaks),
            SpanKind::Code => {
                let code = text[content].replace('\n', " ");
                let _ = write!(self.out, "<code>{}</code>", escaped(&code));
            }
            SpanKind::Link => {
                let _ = write!(self.out, "<a href=\"{}\"", escaped(&span.url));
                if !span.title.is_empty() {
                    let _ = write!(self.out, " title=\"{}\"", escaped(&span.title));
                }
                self.out.push('>');
                self.spans(content, inner, breaks);
                self.out.push_str("</a>");
            }
            SpanKind::Image => {
                let src = self.parts.picture(&span.url).unwrap_or_else(|| span.url.clone());
                let alt = doc.plain_text(content, text);
                let _ = write!(self.out, "<img src=\"{}\" alt=\"{}\"", escaped(&src), escaped(&alt));
                if !span.title.is_empty() {
                    let _ = write!(self.out, " title=\"{}\"", escaped(&span.title));
                }
                self.out.push('>');
            }
            SpanKind::Autolink => {
                let _ = write!(self.out, "<a href=\"{}\">{}</a>", escaped(&span.url), escaped(&text[content]));
            }
            // The file's own HTML, as it is.
            SpanKind::Html => self.out.push_str(&text[span.range.clone()]),
            SpanKind::Escape => self.out.push_str(&escaped(&text[content])),
            SpanKind::Footnote => {
                // The span is all of `[^label]`.
                let whole = &text[span.range.clone()];
                let label = MarkdownDocument::normalized_label(whole.strip_prefix("[^").and_then(|s| s.strip_suffix(']')).unwrap_or(whole));
                let id = escaped(&MarkdownDocument::anchor(&label));
                // The first reference is the one the note links back to.
                let (number, back) = match self.notes.iter().position(|n| *n == label) {
                    Some(at) => (at + 1, String::new()),
                    None => {
                        self.notes.push(label.clone());
                        (self.notes.len(), format!(" id=\"fnref-{id}\""))
                    }
                };
                let _ = write!(self.out, "<sup class=\"footnote-ref\"><a href=\"#fn-{id}\"{back}>{number}</a></sup>");
            }
            SpanKind::Math => {
                let tex = text[content].to_string();
                match self.parts.math(tex.trim(), false) {
                    Some(mathml) => {
                        let _ = write!(self.out, "<span class=\"math\">{mathml}</span>");
                    }
                    None => {
                        let _ = write!(self.out, "<code class=\"math\">{}</code>", escaped(&tex));
                    }
                }
            }
        }
    }

    fn wrapped(&mut self, tag: &str, content: Range<usize>, inner: usize, breaks: &[Range<usize>]) {
        let _ = write!(self.out, "<{tag}>");
        self.spans(content, inner, breaks);
        let _ = write!(self.out, "</{tag}>");
    }

    /// Text with no span in it: escaped, its line breaks kept as breaks and the markers after them left out.
    fn plain(&mut self, range: Range<usize>, breaks: &[Range<usize>]) {
        let mut at = range.start;
        let first = breaks.partition_point(|b| b.end <= range.start);
        for gap in &breaks[first..] {
            if gap.start >= range.end {
                break;
            }
            let before = at..gap.start.max(at);
            self.text_out(before, true);
            self.out.push_str("<br>\n");
            at = gap.end.min(range.end).max(at);
        }
        self.text_out(at..range.end, false);
    }

    /// Escaped text; a line's end loses the spaces or the backslash that mark a break there.
    fn text_out(&mut self, range: Range<usize>, before_break: bool) {
        if range.is_empty() {
            return;
        }
        let mut piece = &self.text[range];
        if before_break {
            piece = piece.trim_end_matches(' ');
            piece = piece.strip_suffix('\\').unwrap_or(piece);
        }
        self.out.push_str(&escaped(piece));
    }

    fn footnotes(&mut self) {
        if self.notes.is_empty() {
            return;
        }
        self.out.push_str("<section class=\"footnotes\">\n<ol>\n");
        for label in self.notes.clone() {
            let id = escaped(&MarkdownDocument::anchor(&label));
            let _ = write!(self.out, "<li id=\"fn-{id}\">");
            if let Some(range) = self.note_text.get(&label).cloned() {
                self.inline(range, None);
            }
            let _ = writeln!(self.out, " <a href=\"#fnref-{id}\" class=\"footnote-back\">↩</a></li>");
        }
        self.out.push_str("</ol>\n</section>\n");
    }
}

/// Text made safe to put in HTML, between tags or in an attribute.
pub fn escaped(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(c),
        }
    }
    out
}

/// The look of an exported page: like the page DiffCode shows, light, and dark where the reader's system is.
pub const STYLE: &str = r#":root { color-scheme: light dark; --text: #1f2328; --muted: #59636e; --line: #d1d9e0; --code: #f6f8fa; --link: #0969da; --mark: #fff8c5; }
@media screen and (prefers-color-scheme: dark) { :root { --text: #e6edf3; --muted: #9198a1; --line: #3d444d; --code: #151b23; --link: #4493f8; --mark: #bb800926; } body { background: #0d1117; } }
html { -webkit-text-size-adjust: 100%; }
body { margin: 0; color: var(--text); font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", "Noto Sans", Helvetica, Arial, "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC", sans-serif; }
.markdown-body { max-width: 860px; margin: 0 auto; padding: 32px 40px 64px; word-wrap: break-word; }
h1, h2, h3, h4, h5, h6 { margin: 1.4em 0 0.6em; font-weight: 600; line-height: 1.25; }
h1 { font-size: 2em; padding-bottom: 0.3em; border-bottom: 1px solid var(--line); }
h2 { font-size: 1.5em; padding-bottom: 0.3em; border-bottom: 1px solid var(--line); }
h3 { font-size: 1.25em; } h4 { font-size: 1em; } h5 { font-size: 0.875em; } h6 { font-size: 0.85em; color: var(--muted); }
.markdown-body > :first-child { margin-top: 0; }
p, blockquote, ul, ol, table, pre, figure, .math.display { margin: 0 0 1em; }
a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
blockquote { padding: 0 1em; color: var(--muted); border-left: 0.25em solid var(--line); }
ul, ol { padding-left: 2em; } li + li { margin-top: 0.25em; } li > p { margin: 0.5em 0; }
li > ul, li > ol { margin: 0.25em 0 0; }
li.task { list-style: none; } li.task > input { margin: 0 0.4em 0 -1.4em; vertical-align: middle; }
code, pre { font-family: ui-monospace, SFMono-Regular, "SF Mono", Menlo, Consolas, "Liberation Mono", monospace; font-size: 0.875em; }
code { padding: 0.15em 0.35em; border-radius: 6px; background: var(--code); }
pre { padding: 14px 16px; overflow: auto; line-height: 1.45; border-radius: 8px; background: var(--code); }
pre code { padding: 0; background: none; font-size: 1em; white-space: pre; }
hr { height: 2px; margin: 1.6em 0; border: 0; background: var(--line); }
table { border-collapse: collapse; display: block; width: max-content; max-width: 100%; overflow: auto; }
th, td { padding: 6px 13px; border: 1px solid var(--line); }
th { font-weight: 600; background: var(--code); }
img { max-width: 100%; }
del { color: var(--muted); }
figure.diagram { text-align: center; } figure.diagram svg { max-width: 100%; height: auto; } figure.diagram .diagram-dark { display: none; }
@media screen and (prefers-color-scheme: dark) { figure.diagram .diagram-light { display: none; } figure.diagram .diagram-dark { display: inline; } }
.math.display { overflow-x: auto; text-align: center; }
.math-tagged { display: grid; grid-template-columns: 1fr auto 1fr; align-items: baseline; } .math-tagged::before { content: ""; } .math-tag { justify-self: end; padding-left: 1em; }
.footnotes { margin-top: 2em; padding-top: 1em; font-size: 0.875em; color: var(--muted); border-top: 1px solid var(--line); }
.footnote-ref a, .footnote-back { text-decoration: none; }
.tok-keyword { color: #cf222e; } .tok-string { color: #0a3069; } .tok-comment { color: #59636e; font-style: italic; }
.tok-number, .tok-constant { color: #0550ae; } .tok-annotation { color: #953800; } .tok-function { color: #6639ba; }
.tok-tag { color: #116329; } .tok-attribute { color: #0550ae; }
@media screen and (prefers-color-scheme: dark) { .tok-keyword { color: #ff7b72; } .tok-string { color: #a5d6ff; } .tok-comment { color: #9198a1; }
  .tok-number, .tok-constant, .tok-attribute { color: #79c0ff; } .tok-annotation { color: #ffa657; } .tok-function { color: #d2a8ff; } .tok-tag { color: #7ee787; } }
@media print { * { -webkit-print-color-adjust: exact; print-color-adjust: exact; } .markdown-body { max-width: none; padding: 0; }
  pre, blockquote, table, figure, img { page-break-inside: avoid; } h1, h2, h3, h4 { page-break-after: avoid; } a { color: inherit; } }
"#;

#[cfg(test)]
mod tests {
    use super::*;

    fn html(text: &str) -> String {
        body(text, &MarkdownDocument::parse(text), &mut PlainParts)
    }

    #[test]
    fn blocks_become_their_elements() {
        assert_eq!(html("# Hello *world*\n\nOne\ntwo\n"), "<h1 id=\"hello-world\">Hello <em>world</em></h1>\n<p>One<br>\ntwo</p>\n");
        assert_eq!(html("Title\n===\n\n---\n"), "<h1 id=\"title\">Title</h1>\n<hr>\n");
        assert_eq!(
            html("```rust\nfn main() {\n\n    a < b\n}\n```\n"),
            "<pre><code class=\"language-rust\">fn main() {\n\n    a &lt; b\n}</code></pre>\n"
        );
        assert_eq!(html("    indented\n    code\n"), "<pre><code>indented\ncode</code></pre>\n");
        assert_eq!(html("---\ntitle: x\n---\n\nText\n"), "<p>Text</p>\n");
        assert_eq!(html("<div align=\"center\">\n  <b>hi</b>\n</div>\n"), "<div align=\"center\">\n<b>hi</b>\n</div>\n");
    }

    #[test]
    fn quotes_and_lists_nest_as_written() {
        assert_eq!(html("> a\n> b\n\n> c\n"), "<blockquote>\n<p>a<br>\nb</p>\n</blockquote>\n<blockquote>\n<p>c</p>\n</blockquote>\n");
        assert_eq!(html("> quote\nlazy\n"), "<blockquote>\n<p>quote<br>\nlazy</p>\n</blockquote>\n");
        assert_eq!(html("- a\n- b\n  more\n"), "<ul>\n<li>a\n</li>\n<li>b<br>\nmore\n</li>\n</ul>\n");
        assert_eq!(html("3. x\n4. y\n"), "<ol start=\"3\">\n<li>x\n</li>\n<li>y\n</li>\n</ol>\n");
        assert_eq!(
            html("- [ ] todo\n- [x] done\n"),
            "<ul>\n<li class=\"task\"><input type=\"checkbox\" disabled> todo\n</li>\n<li class=\"task\"><input type=\"checkbox\" disabled checked> done\n</li>\n</ul>\n"
        );
        assert_eq!(
            html("- a\n\n  second\n  - inner\n- b\n\nafter\n"),
            "<ul>\n<li>a\n<p>second</p>\n<ul>\n<li>inner\n</li>\n</ul>\n</li>\n<li>b\n</li>\n</ul>\n<p>after</p>\n"
        );
        assert_eq!(html("> - a\n>   ```\n>   x\n>   ```\n"), "<blockquote>\n<ul>\n<li>a\n<pre><code>x</code></pre>\n</li>\n</ul>\n</blockquote>\n");
    }

    #[test]
    fn spans_become_their_elements_and_text_is_escaped() {
        assert_eq!(
            html("**b** _i_ ~~s~~ `a<b` [l](https://x.y \"t\") <https://a.b> \\* & \"q\"\n"),
            "<p><strong>b</strong> <em>i</em> <del>s</del> <code>a&lt;b</code> <a href=\"https://x.y\" title=\"t\">l</a> \
             <a href=\"https://a.b\">https://a.b</a> * &amp; &quot;q&quot;</p>\n"
        );
        assert_eq!(html("![a *b*](p.png)\n"), "<p><img src=\"p.png\" alt=\"a b\"></p>\n");
        assert_eq!(html("a <kbd>K</kbd> b\n"), "<p>a <kbd>K</kbd> b</p>\n");
        assert_eq!(html("*one\ntwo*\n"), "<p><em>one<br>\ntwo</em></p>\n");
        assert_eq!(html("hard  \nbreak\\\nend\n"), "<p>hard<br>\nbreak<br>\nend</p>\n");
    }

    #[test]
    fn tables_keep_their_alignment() {
        assert_eq!(
            html("| a | b |\n|:--|--:|\n| 1 | **2** |\n| 3 |\n"),
            "<table>\n<thead>\n<tr><th style=\"text-align: left\">a</th><th style=\"text-align: right\">b</th></tr>\n</thead>\n<tbody>\n\
             <tr><td style=\"text-align: left\">1</td><td style=\"text-align: right\"><strong>2</strong></td></tr>\n\
             <tr><td style=\"text-align: left\">3</td><td style=\"text-align: right\"></td></tr>\n</tbody>\n</table>\n"
        );
    }

    #[test]
    fn footnotes_are_numbered_by_first_reference_and_listed_at_the_end() {
        assert_eq!(
            html("A[^z] B[^a] C[^z]\n\n[^a]: First *note*\n[^z]: Second\n"),
            "<p>A<sup class=\"footnote-ref\"><a href=\"#fn-z\" id=\"fnref-z\">1</a></sup> B<sup class=\"footnote-ref\"><a href=\"#fn-a\" id=\"fnref-a\">2</a></sup> \
             C<sup class=\"footnote-ref\"><a href=\"#fn-z\">1</a></sup></p>\n<section class=\"footnotes\">\n<ol>\n\
             <li id=\"fn-z\">Second <a href=\"#fnref-z\" class=\"footnote-back\">↩</a></li>\n\
             <li id=\"fn-a\">First <em>note</em> <a href=\"#fnref-a\" class=\"footnote-back\">↩</a></li>\n</ol>\n</section>\n"
        );
    }

    struct Parts;

    impl HtmlParts for Parts {
        fn picture(&mut self, url: &str) -> Option<String> {
            Some(format!("data:{url}"))
        }
        fn math(&mut self, tex: &str, display: bool) -> Option<String> {
            Some(format!("<math{}>{}</math>", if display { " display=\"block\"" } else { "" }, escaped(tex)))
        }
        fn diagram(&mut self, source: &str) -> Option<String> {
            Some(format!("<svg>{}</svg>", source.lines().count()))
        }
        fn code(&mut self, language: &str, code: &str) -> Option<String> {
            Some(format!("<span class=\"tok-keyword\">{language}</span>{}", escaped(code)))
        }
    }

    #[test]
    fn pictures_formulas_diagrams_and_code_come_from_the_parts() {
        let text = "![x](a.png) $a<b$\n\n$$\nx^2\n$$\n\n```mermaid\ngraph TD\nA-->B\n```\n\n```js\nlet\n```\n\n```math\ny\n```\n";
        let out = body(text, &MarkdownDocument::parse(text), &mut Parts);
        assert_eq!(
            out,
            "<p><img src=\"data:a.png\" alt=\"x\"> <span class=\"math\"><math>a&lt;b</math></span></p>\n\
             <div class=\"math display\"><math display=\"block\">x^2</math></div>\n\
             <figure class=\"diagram\"><svg>2</svg></figure>\n\
             <pre><code class=\"language-js\"><span class=\"tok-keyword\">js</span>let</code></pre>\n\
             <div class=\"math display\"><math display=\"block\">y</math></div>\n"
        );
        assert!(page(text, &MarkdownDocument::parse(text), "T & U", "en", &mut PlainParts).contains("<title>T &amp; U</title>"));
        assert_eq!(title("Intro\n\n## The *Name*\n", &MarkdownDocument::parse("Intro\n\n## The *Name*\n"), "f.md"), "The Name");
    }
}
