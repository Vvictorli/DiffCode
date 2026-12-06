//! What the keys do in rendered Markdown beyond typing: lists and quotes carry on, markers are taken away as a
//! whole, items move in and out. Every one of them changes the source the way a careful hand would.
//!
//! Nothing here touches a view: each function looks at the text, at what it was read as and at the selection, and
//! answers with the change to make. This follows `Sources/Dif/UI/MarkdownEditing.swift` function by function, in
//! UTF-8 bytes where the Mac version counts UTF-16 units.

use std::ops::{Range, RangeInclusive};

use crate::core::markdown::{Flavor, Line, LineKind, MarkdownDocument, Prefix, SpanKind};

/// What the functions here look at.
#[derive(Clone, Copy)]
pub struct EditContext<'a> {
    pub text: &'a str,
    /// `text` as it was read.
    pub doc: &'a MarkdownDocument,
    /// The selection, lower end first (empty: a caret). UTF-8 bytes on character boundaries.
    pub selection: &'a Range<usize>,
}

/// One replacement of the text, and the selection once it is made (in the new text).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MdEdit {
    pub range: Range<usize>,
    pub text: String,
    pub selection: Range<usize>,
}

/// What a key comes to in Markdown.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Smart {
    /// Not something for Markdown: the key does what it does in plain text.
    Pass,
    /// Handled, with nothing to change.
    Nothing,
    Edit(MdEdit),
}

fn replace(range: Range<usize>, text: String, selection: Range<usize>) -> Smart {
    Smart::Edit(MdEdit { range, text, selection })
}

/// `string` typed at `caret`, which ends up after it.
fn insert(caret: usize, string: String) -> Smart {
    let after = caret + string.len();
    replace(caret..caret, string, after..after)
}

/// The start of `text` whose every character is a `wanted` one.
fn leading(text: &str, wanted: impl Fn(char) -> bool) -> &str {
    &text[..text.find(|c| !wanted(c)).unwrap_or(text.len())]
}

/// The prefixes that count as list levels: all but the quote marks.
fn levels(line: &Line) -> impl Iterator<Item = &Prefix> {
    line.prefixes.iter().filter(|prefix| !matches!(prefix, Prefix::Quote(_)))
}

fn list_level(line: &Line) -> usize {
    levels(line).count()
}

/// The marker of the innermost item a line starts.
fn last_item(line: &Line) -> Option<&Prefix> {
    line.prefixes.iter().rfind(|prefix| matches!(prefix, Prefix::Item { .. }))
}

impl<'a> EditContext<'a> {
    fn sub(self, range: Range<usize>) -> &'a str {
        self.text.get(range).unwrap_or("")
    }

    /// The caret, with the line it is on and that line's index, when nothing is selected.
    fn caret_line(self) -> Option<(usize, usize, &'a Line)> {
        if !self.selection.is_empty() || self.doc.lines.is_empty() {
            return None;
        }
        let index = self.doc.line_index(self.selection.start);
        Some((self.selection.start, index, &self.doc.lines[index]))
    }

    /// The markers of a line that carries on `line`: the same quote marks and indentation, the next number,
    /// an empty tick box.
    fn continuation(self, line: &Line) -> String {
        let mut result = String::new();
        for prefix in &line.prefixes {
            match prefix {
                Prefix::Quote(range) | Prefix::Indent(range) => result += self.sub(range.clone()),
                Prefix::Item { range, marker, .. } => {
                    result += self.sub(range.start..marker.start);
                    result += &self.next_marker(prefix);
                }
            }
        }
        result
    }

    /// The marker of the item after one: the same bullet, or the next number, with the room after it and an
    /// empty tick box if the item had one.
    fn next_marker(self, prefix: &Prefix) -> String {
        let Prefix::Item { range, marker, ordered, number, task } = prefix else { return String::new() };
        let mut result = self.sub(marker.clone()).to_string();
        if *ordered {
            if let Some(delimiter) = result.chars().last() {
                result = format!("{}{delimiter}", number + 1);
            }
        }
        let spaces = self.sub(marker.end..task.as_ref().map_or(range.end, |task| task.r#box.start));
        result += if spaces.is_empty() { " " } else { spaces };
        if task.is_some() {
            result += "[ ] ";
        }
        result
    }

    /// The first line of the item that the line at `index` is inside at list level `level` (0 the outermost).
    fn item_line(self, index: usize, level: usize) -> Option<&'a Line> {
        for line in self.doc.lines[..index].iter().rev() {
            if line.kind == LineKind::Blank && line.prefixes.is_empty() {
                continue;
            }
            let count = list_level(line);
            if count <= level {
                return None;
            }
            if count == level + 1 && matches!(levels(line).last(), Some(Prefix::Item { .. })) {
                return Some(line);
            }
        }
        None
    }
}

// MARK: Return

/// Return. Gives `Pass` when a plain line break is all that is wanted.
/// `staying`: the line carries on what it is in even when it is empty (Shift+Return).
pub fn break_line(cx: EditContext, staying: bool) -> Smart {
    let Some((caret, index, line)) = cx.caret_line() else { return Smart::Pass };
    let (start, end, text_start) = (line.range.start, line.range.end, line.text_start());
    if caret < text_start {
        return Smart::Pass;
    }
    let zone = cx.sub(start..text_start);

    match &line.kind {
        LineKind::FenceOpen(block) => {
            let open = cx.doc.code_blocks.get(*block).is_some_and(|info| !info.closed && info.flavor == Flavor::Fenced);
            if caret == end && open {
                // The fence is closed at once, and the caret waits between the two.
                let written = cx.sub(text_start..end);
                let first = written.chars().next();
                let fence = leading(written, |c| Some(c) == first);
                let between = caret + 1 + zone.len();
                return replace(caret..caret, format!("\n{zone}\n{zone}{fence}"), between..between);
            }
            return insert(caret, format!("\n{zone}"));
        }
        LineKind::Code(_) => {
            // The next line of code starts under this one.
            let before = cx.sub(text_start..caret.min(end));
            return insert(caret, format!("\n{zone}{}", leading(before, |c| c == ' ' || c == '\t')));
        }
        LineKind::FenceClose(_)
        | LineKind::TableHeader(_)
        | LineKind::TableDelimiter(_)
        | LineKind::TableRow { .. }
        | LineKind::Html(_) => {
            if zone.is_empty() {
                return Smart::Pass;
            }
            return insert(caret, format!("\n{zone}"));
        }
        _ => {}
    }

    if line.prefixes.is_empty() {
        return Smart::Pass;
    }
    if text_start == end && !staying {
        return leave_container(cx, index, line);
    }
    insert(caret, format!("\n{}", cx.continuation(line)))
}

/// Return in an empty item or an empty quoted line steps out of it by one level.
fn leave_container(cx: EditContext, index: usize, line: &Line) -> Smart {
    let Some(last) = line.prefixes.last() else { return Smart::Pass };
    let text_start = line.text_start();
    let mut from = last.range().start;
    let mut replacement = String::new();
    match last {
        Prefix::Quote(_) => {}
        Prefix::Item { .. } => {
            // An item inside another becomes the next item of the list around it.
            let level = list_level(line) - 1;
            if level > 0 && line.prefixes.len() >= 2 {
                if let Prefix::Indent(outer) = &line.prefixes[line.prefixes.len() - 2] {
                    if let Some(marker) = cx.item_line(index, level - 1).and_then(last_item) {
                        from = outer.start;
                        replacement = cx.next_marker(marker);
                    }
                }
            }
        }
        Prefix::Indent(range) => {
            // An empty line inside an item starts the next item.
            let level = list_level(line) - 1;
            let above = cx.item_line(index, level).and_then(last_item);
            if let Some(marker @ Prefix::Item { range: item, marker: bullet, .. }) = above {
                from = range.start;
                replacement = cx.sub(item.start..bullet.start).to_string() + &cx.next_marker(marker);
            }
        }
    }
    // Out of the list or the quote, what is typed next is a paragraph of its own only with an empty line above
    // it: right under a paragraph it would be read as that paragraph going on.
    if replacement.is_empty() && index > 0 && matches!(cx.doc.lines[index - 1].kind, LineKind::Paragraph) {
        let kept = cx.sub(line.range.start..from);
        from = line.range.start + kept.trim_end().len();
        replacement = format!("\n{kept}");
    }
    let caret = from + replacement.len();
    replace(from..text_start, replacement, caret..caret)
}

// MARK: Delete

/// Delete at the start of a line's text takes away the marker before it, which is not shown as written:
/// first a tick box, then the bullet or number or quote mark; a line that carries on an item joins the
/// line above. Gives `Pass` when the caret is anywhere else.
pub fn delete_marker(cx: EditContext) -> Smart {
    let Some((caret, _, line)) = cx.caret_line() else { return Smart::Pass };
    let text_start = line.text_start();
    if caret != text_start || text_start <= line.range.start {
        return Smart::Pass;
    }
    let from = match line.prefixes.last() {
        Some(Prefix::Item { range, task, .. }) => match task {
            Some(task) if task.r#box.start > range.start && task.r#box.end <= text_start => task.r#box.start,
            _ => range.start,
        },
        Some(Prefix::Quote(range)) => range.start,
        // With the line break before it.
        Some(Prefix::Indent(_)) => line.range.start.saturating_sub(1),
        None => line.range.start,
    };
    replace(from..text_start, String::new(), from..from)
}

// MARK: Tab

/// One of several changes made as one: `remove` bytes at `at` give way to `insert`.
struct Change<'a> {
    at: usize,
    remove: usize,
    insert: &'a str,
}

/// Tab and Shift+Tab move the items the selection is in one level in or out, with everything inside them; in
/// code they indent. Gives `Pass` when the key is not for a list or for code.
pub fn shift_lines(cx: EditContext, outwards: bool) -> Smart {
    let lines = &cx.doc.lines;
    if lines.is_empty() {
        return Smart::Pass;
    }
    let first = cx.doc.line_index(cx.selection.start);
    let mut last = cx.doc.line_index(cx.selection.end);
    let line = &lines[first];

    if matches!(line.kind, LineKind::Code(_)) {
        return shift_code(cx, first..=last, outwards);
    }
    if !matches!(line.prefixes.last(), Some(Prefix::Item { .. })) {
        return Smart::Pass;
    }
    let position = line.prefixes.len() - 1;
    let level = list_level(line) - 1;

    // Everything inside the last item moves with it.
    let mut next = last + 1;
    while next < lines.len() {
        let below = &lines[next];
        if below.kind == LineKind::Blank && below.prefixes.len() <= position {
            next += 1;
            continue;
        }
        if !matches!(below.prefixes.get(position), Some(Prefix::Indent(_))) {
            break;
        }
        last = next;
        next += 1;
    }
    let moving = lines.get(first..=last).unwrap_or_default();

    if outwards {
        if level == 0 || position == 0 || !matches!(line.prefixes[position - 1], Prefix::Indent(_)) {
            return Smart::Nothing;
        }
        let changes: Vec<Change> = moving
            .iter()
            .filter_map(|moved| match moved.prefixes.get(position - 1) {
                Some(Prefix::Indent(range)) => Some(Change { at: range.start, remove: range.len(), insert: "" }),
                _ => None,
            })
            .collect();
        return apply(cx, &changes);
    }
    // It goes inside the item above it, if there is one at its level. (Where there is none the Mac beeps.)
    let above = cx.item_line(first, level).filter(|above| list_level(above) == level + 1);
    let Some(Prefix::Item { range, marker, .. }) = above.and_then(|above| above.prefixes.last()) else {
        return Smart::Nothing;
    };
    let spaces = " ".repeat(marker.end - range.start + 1);
    let changes: Vec<Change> = moving
        .iter()
        .filter_map(|moved| moved.prefixes.get(position))
        .map(|prefix| Change { at: prefix.range().start, remove: 0, insert: &spaces })
        .collect();
    apply(cx, &changes)
}

fn shift_code(cx: EditContext, lines: RangeInclusive<usize>, outwards: bool) -> Smart {
    if !outwards && cx.selection.is_empty() {
        return insert(cx.selection.start, "    ".to_string());
    }
    let mut changes = Vec::new();
    for line in cx.doc.lines.get(lines).unwrap_or_default() {
        if !matches!(line.kind, LineKind::Code(_)) {
            continue;
        }
        let start = line.text_start();
        let written = cx.sub(start..line.range.end);
        if outwards {
            // Up to four spaces go, or else one tab.
            let spaces = written.bytes().take(4).take_while(|&byte| byte == b' ').count();
            let count = if spaces == 0 && written.starts_with('\t') { 1 } else { spaces };
            if count > 0 {
                changes.push(Change { at: start, remove: count, insert: "" });
            }
        } else if !written.is_empty() {
            changes.push(Change { at: start, remove: 0, insert: "    " });
        }
    }
    apply(cx, &changes)
}

/// Makes several changes as one, the selection moving with the text it is in.
fn apply(cx: EditContext, changes: &[Change]) -> Smart {
    let first = changes.iter().map(|change| change.at).min();
    let last = changes.iter().map(|change| change.at + change.remove).max();
    let (Some(first), Some(last)) = (first, last) else { return Smart::Nothing };
    let Some(old) = cx.text.get(first..last) else { return Smart::Nothing };
    let mut result = old.to_string();
    let (mut start, mut end) = (cx.selection.start, cx.selection.end);
    // From the last to the first, so that the places of those still to make stay what they were.
    let mut ordered: Vec<&Change> = changes.iter().collect();
    ordered.sort_by_key(|change| std::cmp::Reverse(change.at));
    for change in ordered {
        let Change { at, remove, insert } = *change;
        result.replace_range(at - first..at - first + remove, insert);
        let moved = |offset: usize| {
            if remove == 0 && offset == at {
                // An insertion at the caret pushes it along.
                offset + insert.len()
            } else if offset <= at {
                offset
            } else if offset >= at + remove {
                offset + insert.len() - remove
            } else {
                at
            }
        };
        start = moved(start);
        end = moved(end);
    }
    replace(first..last, result, start..start.max(end))
}

// MARK: Emphasis

/// Puts `marker` around the selection, or takes it away when the selection is inside such a span already.
pub fn toggle(cx: EditContext, kind: SpanKind, marker: &str) -> Smart {
    let selection = cx.selection;
    let around = cx.doc.spans.iter().rfind(|span| {
        span.kind == kind && !span.open.is_empty() && span.range.start <= selection.start && selection.end <= span.range.end
    });
    if let Some(span) = around {
        // The caret at the end of what the span holds steps out of it: the key that began bold ends it, and
        // what is typed next is plain, as in a word processor.
        let held = span.content();
        if selection.is_empty() && !held.is_empty() && selection.start == held.end {
            let after = span.range.end;
            return replace(after..after, String::new(), after..after);
        }
        let content = cx.sub(span.content());
        let content_end = span.range.start + content.len();
        let location = selection.start.saturating_sub(span.open.len()).max(span.range.start).min(content_end);
        // As much stays selected as was, as far as what is left goes. The Mac version counts that in UTF-16
        // units, which shows when the selection starts inside the opening marker; it never ends inside a
        // character here.
        let mut units = cx.sub(selection.clone()).encode_utf16().count();
        let mut end = location;
        for c in content.get(location - span.range.start..).unwrap_or("").chars() {
            if c.len_utf16() > units {
                break;
            }
            units -= c.len_utf16();
            end += c.len_utf8();
        }
        return replace(span.range.clone(), content.to_string(), location..end);
    }
    // A pair just put in, with nothing in it yet, comes out again.
    if let (true, Some(sign)) = (selection.is_empty(), marker.chars().next()) {
        let caret = selection.start;
        let in_marker = cx.doc.spans.iter().any(|span| [&span.open, &span.close].iter().any(|m| m.start < caret && caret < m.end));
        let (before, after) = (cx.text.get(..caret).unwrap_or(""), cx.text.get(caret..).unwrap_or(""));
        if let (false, Some(left), Some(right)) = (in_marker, before.strip_suffix(marker), after.strip_prefix(marker)) {
            if !left.ends_with(sign) && !right.starts_with(sign) {
                return replace(left.len()..selection.start + marker.len(), String::new(), left.len()..left.len());
            }
        }
    }
    let inner = cx.sub(selection.clone());
    let start = selection.start + marker.len();
    replace(selection.clone(), format!("{marker}{inner}{marker}"), start..start + inner.len())
}

/// A marker typed over a selection goes around it.
pub fn wrap_selection(cx: EditContext, typed: &str) -> Smart {
    let selection = cx.selection;
    if !["*", "_", "`", "~"].contains(&typed) || selection.is_empty() {
        return Smart::Pass;
    }
    let inner = cx.sub(selection.clone());
    if inner.contains('\n') {
        return Smart::Pass;
    }
    let start = selection.start + typed.len();
    replace(selection.clone(), format!("{typed}{inner}{typed}"), start..start + inner.len())
}

/// An address pasted over selected words makes them a link to it. `pasted`: the text on the clipboard.
pub fn paste_link(cx: EditContext, pasted: &str) -> Smart {
    let selection = cx.selection;
    let pasted = pasted.trim();
    if selection.is_empty() || !is_address(pasted) {
        return Smart::Pass;
    }
    let inner = cx.sub(selection.clone());
    if inner.contains('\n') || is_address(inner.trim_matches(is_space)) {
        return Smart::Pass;
    }
    // Not inside code, where it would be text.
    let in_code_span = cx.doc.spans.iter().any(|span| {
        span.kind == SpanKind::Code && span.range.start <= selection.start && selection.end <= span.range.end
    });
    let line = cx.doc.lines.get(cx.doc.line_index(selection.start));
    if in_code_span || line.is_some_and(|line| matches!(line.kind, LineKind::Code(_))) {
        return Smart::Pass;
    }
    let link = format!("[{inner}]({pasted})");
    let after = selection.start + link.len();
    replace(selection.clone(), link, after..after)
}

/// A space or a tab: what the Mac version takes off the ends of the selection (Unicode's space separators).
fn is_space(c: char) -> bool {
    matches!(c, '\t' | ' ' | '\u{a0}' | '\u{1680}' | '\u{2000}'..='\u{200a}' | '\u{202f}' | '\u{205f}' | '\u{3000}')
}

fn is_address(string: &str) -> bool {
    let lower = string.to_lowercase();
    (lower.starts_with("http://") || lower.starts_with("https://"))
        && string.chars().count() > 10
        && !string.contains([' ', '\n', '\t'])
}

// MARK: Tasks

/// Ticks the task on a line or takes its tick away. The selection stays what it is.
pub fn toggle_task(cx: EditContext, line: usize) -> Smart {
    let Some(line) = cx.doc.lines.get(line) else { return Smart::Nothing };
    let changes: Vec<Change> = line
        .prefixes
        .iter()
        .filter_map(|prefix| match prefix {
            Prefix::Item { task: Some(task), .. } if task.r#box.len() == 3 => {
                Some(Change { at: task.r#box.start + 1, remove: 1, insert: if task.checked { " " } else { "x" } })
            }
            _ => None,
        })
        .collect();
    apply(cx, &changes)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The text and the selection that `marked` stands for: `|` is the caret, two of them the ends of what is
    /// selected.
    fn unmarked(marked: &str) -> (String, Range<usize>) {
        let bars: Vec<usize> = marked.match_indices('|').map(|(at, _)| at).collect();
        let selection = match bars[..] {
            [caret] => caret..caret,
            [start, end] => start..end - 1,
            _ => panic!("one `|` for the caret or two around the selection: {marked:?}"),
        };
        (marked.replace('|', ""), selection)
    }

    /// The text with `|` where the caret is (or around what is selected).
    fn marked(text: &str, selection: &Range<usize>) -> String {
        let mut result = text.to_string();
        if !selection.is_empty() {
            result.insert(selection.end, '|');
        }
        result.insert(selection.start, '|');
        result
    }

    /// What `key` answers on the text of `marked`.
    fn answer(marked: &str, key: impl Fn(EditContext) -> Smart) -> Smart {
        let (text, selection) = unmarked(marked);
        let doc = MarkdownDocument::parse(&text);
        key(EditContext { text: &text, doc: &doc, selection: &selection })
    }

    /// The text of `before` once `key` has changed it, with its selection.
    fn after(before: &str, key: impl Fn(EditContext) -> Smart) -> String {
        let (mut text, _) = unmarked(before);
        match answer(before, key) {
            Smart::Edit(edit) => {
                text.replace_range(edit.range, &edit.text);
                marked(&text, &edit.selection)
            }
            other => panic!("{before:?} gave {other:?}"),
        }
    }

    fn enter(cx: EditContext) -> Smart {
        break_line(cx, false)
    }

    fn shift_enter(cx: EditContext) -> Smart {
        break_line(cx, true)
    }

    fn tab(cx: EditContext) -> Smart {
        shift_lines(cx, false)
    }

    fn backtab(cx: EditContext) -> Smart {
        shift_lines(cx, true)
    }

    fn strong(cx: EditContext) -> Smart {
        toggle(cx, SpanKind::Strong, "**")
    }

    fn emphasis(cx: EditContext) -> Smart {
        toggle(cx, SpanKind::Emphasis, "*")
    }

    // MARK: The cases of the Mac version (MarkdownViewTests.swift)

    #[test]
    fn return_carries_on_lists_and_quotes() {
        assert_eq!(after("- one|", enter), "- one\n- |");
        assert_eq!(after("3. three|", enter), "3. three\n4. |");
        assert_eq!(after("- [x] done|", enter), "- [x] done\n- [ ] |");
        assert_eq!(after("> quoted|", enter), "> quoted\n> |");
        assert_eq!(after("- one\n  - two|", enter), "- one\n  - two\n  - |");
        assert_eq!(after("- be|fore", enter), "- be\n- |fore");
        assert_eq!(answer("Plain|", enter), Smart::Pass);
    }

    #[test]
    fn return_in_an_empty_item_steps_out() {
        // An empty line stays above: right under the item, what is typed next would be read as the item going on.
        assert_eq!(after("- one\n- |", enter), "- one\n\n|");
        assert_eq!(after("- one\n\n- |", enter), "- one\n\n|");
        assert_eq!(after("# Title\n- |", enter), "# Title\n|");
        // An item inside another becomes the next item of the list around it.
        assert_eq!(after("1. one\n   - two\n   - |", enter), "1. one\n   - two\n2. |");
        assert_eq!(after("> quoted\n> |", enter), "> quoted\n\n|");
        // With shift the list goes on.
        assert_eq!(after("- one\n- |", shift_enter), "- one\n- \n- |");
    }

    #[test]
    fn return_after_a_fence_closes_it() {
        assert_eq!(after("```swift|", enter), "```swift\n|\n```");
        // Code keeps its indentation.
        assert_eq!(after("```swift\n    let x = 1|\n```", enter), "```swift\n    let x = 1\n    |\n```");
        assert_eq!(after("- item\n  ```|", enter), "- item\n  ```\n  |\n  ```");
    }

    #[test]
    fn delete_at_the_start_of_the_text_takes_the_marker_away() {
        // First the tick box, then the bullet.
        let state = after("- [ ] |task", delete_marker);
        assert_eq!(state, "- |task");
        assert_eq!(after(&state, delete_marker), "|task");
        assert_eq!(after("> |quoted", delete_marker), "|quoted");
        // A line that carries on an item joins the line above.
        assert_eq!(after("- one\n  |more", delete_marker), "- one|more");
        assert_eq!(after("- one\n  - |two", delete_marker), "- one\n  |two");
        assert_eq!(answer("- on|e", delete_marker), Smart::Pass);
    }

    #[test]
    fn tab_moves_items_in_and_out() {
        // What is inside the item moves with it.
        let state = after("- one\n- tw|o\n  more\n- three", tab);
        assert_eq!(state, "- one\n  - tw|o\n    more\n- three");
        assert_eq!(after(&state, backtab), "- one\n- tw|o\n  more\n- three");
        // Under the text of the item above.
        assert_eq!(after("1. one\n2. tw|o", tab), "1. one\n   2. tw|o");
        // The first item has nothing to go inside.
        assert_eq!(answer("- on|e\n- two", tab), Smart::Nothing);
        assert_eq!(after("```\nco|de\n```", tab), "```\nco    |de\n```");
    }

    #[test]
    fn emphasis_goes_around_the_selection_and_comes_off_again() {
        let state = after("Some |words| here.", strong);
        assert_eq!(state, "Some **|words|** here.");
        let state = after(&state, strong);
        assert_eq!(state, "Some |words| here.");
        let state = after(&state, emphasis);
        assert_eq!(state, "Some *|words|* here.");
        // A marker typed over a selection goes around it.
        assert_eq!(after(&state, |cx| wrap_selection(cx, "`")), "Some *`|words|`* here.");
        assert_eq!(after("|Some *`words`* here.", strong), "**|**Some *`words`* here.");
        // A pair with nothing in it yet comes out again.
        assert_eq!(after("**|**Some *`words`* here.", strong), "|Some *`words`* here.");
    }

    #[test]
    fn the_key_that_began_bold_ends_it() {
        assert_eq!(after("A |", strong), "A **|**");
        // The caret steps out; what is typed next is plain.
        assert_eq!(after("A **bold|**", strong), "A **bold**|");
        assert_eq!(after("A *斜体😀|* 字", emphasis), "A *斜体😀*| 字");
        // Anywhere else in it, the key takes the bold away.
        assert_eq!(after("A **bo|ld** word", strong), "A bo|ld word");
        // Inside a marker the pair is not one that was just put in.
        assert_eq!(after("*|*bold**", emphasis), "**|**bold**");
    }

    #[test]
    fn ticking_a_task() {
        let state = after("- [ ] one\n- [x] two|", |cx| toggle_task(cx, 0));
        assert_eq!(state, "- [x] one\n- [x] two|");
        assert_eq!(after(&state, |cx| toggle_task(cx, 1)), "- [x] one\n- [ ] two|");
    }

    // MARK: Past ASCII, where a byte is not a character

    #[test]
    fn return_counts_in_bytes_past_ascii() {
        assert_eq!(after("- 中文😀|", enter), "- 中文😀\n- |");
        assert_eq!(after("- 中|文", enter), "- 中\n- |文");
        assert_eq!(after("9. 第九😀|", enter), "9. 第九😀\n10. |");
        assert_eq!(after("> 引用😀|", enter), "> 引用😀\n> |");
        assert_eq!(after("- [x] 完成😀|", enter), "- [x] 完成😀\n- [ ] |");
        assert_eq!(after("1. 一😀\n   - 二\n   - |", enter), "1. 一😀\n   - 二\n2. |");
        assert_eq!(after("- 项目😀\n  ```|", enter), "- 项目😀\n  ```\n  |\n  ```");
        assert_eq!(after("```\n    let 名 = \"😀\"|\n```", enter), "```\n    let 名 = \"😀\"\n    |\n```");
        assert_eq!(answer("中文😀|", enter), Smart::Pass);
    }

    #[test]
    fn delete_counts_in_bytes_past_ascii() {
        assert_eq!(after("中文😀\n\n- [ ] |任务", delete_marker), "中文😀\n\n- |任务");
        assert_eq!(after("中文😀\n\n> |引用", delete_marker), "中文😀\n\n|引用");
        assert_eq!(after("- 中文😀\n  |更多", delete_marker), "- 中文😀|更多");
        assert_eq!(after("- 一😀\n  - |二", delete_marker), "- 一😀\n  |二");
        assert_eq!(answer("- 中😀|文", delete_marker), Smart::Pass);
    }

    #[test]
    fn a_marker_goes_around_a_selection_past_ascii() {
        assert_eq!(after("你好|世界😀|吗", |cx| wrap_selection(cx, "*")), "你好*|世界😀|*吗");
        assert_eq!(after("😀 |words| 字", |cx| wrap_selection(cx, "~")), "😀 ~|words|~ 字");
    }

    #[test]
    fn emphasis_past_ascii() {
        let state = after("中文 |粗体😀| 字", strong);
        assert_eq!(state, "中文 **|粗体😀|** 字");
        assert_eq!(after(&state, strong), "中文 |粗体😀| 字");
        // The caret keeps its place in the text.
        assert_eq!(after("😀 **粗|体** 字", strong), "😀 粗|体 字");
        // A selection that starts inside the opening marker keeps its length as the Mac version counts it (in
        // UTF-16 units: three here), and stops before a character that count would end inside.
        assert_eq!(after("*|*中文|字**", strong), "|中文字|");
        assert_eq!(after("*|*😀|😀**", strong), "|😀|😀");
    }

    #[test]
    fn tab_past_ascii() {
        let state = after("- 一😀\n- 二|😀\n  更多\n- 三", tab);
        assert_eq!(state, "- 一😀\n  - 二|😀\n    更多\n- 三");
        assert_eq!(after(&state, backtab), "- 一😀\n- 二|😀\n  更多\n- 三");
    }

    /// Whatever the text and wherever the selection is, a change stays inside the text and leaves the selection
    /// on whole characters.
    #[test]
    fn changes_stay_on_whole_characters() {
        let text = "标题 😀\n\n- 一 **粗体** 和 `码`\n  - [ ] 任务 *斜体😀*\n    更多\n1. 第一\n\n> 引用 ~~删~~\n> - 项\n\n\
                    ```rust\n    let 名 = \"😀\";\n\tx\n```\n";
        let doc = MarkdownDocument::parse(text);
        let bounds: Vec<usize> = (0..=text.len()).filter(|&at| text.is_char_boundary(at)).collect();
        for (index, &start) in bounds.iter().enumerate() {
            for &end in &bounds[index..] {
                let selection = start..end;
                let cx = EditContext { text, doc: &doc, selection: &selection };
                let answers = [
                    break_line(cx, false),
                    break_line(cx, true),
                    delete_marker(cx),
                    shift_lines(cx, false),
                    shift_lines(cx, true),
                    wrap_selection(cx, "`"),
                    paste_link(cx, "https://example.com/页"),
                    strong(cx),
                    emphasis(cx),
                    toggle_task(cx, doc.line_index(start)),
                ];
                for answer in answers {
                    let Smart::Edit(edit) = answer else { continue };
                    let mut changed = text.to_string();
                    // This panics for a range that is not one of the text.
                    changed.replace_range(edit.range.clone(), &edit.text);
                    let whole = changed.is_char_boundary(edit.selection.start) && changed.is_char_boundary(edit.selection.end);
                    assert!(whole && edit.selection.start <= edit.selection.end, "{selection:?}: {edit:?}");
                }
            }
        }
    }

    // MARK: What the Mac version has no case for

    #[test]
    fn return_in_the_middle_of_a_list_adds_one_item() {
        assert_eq!(after("- one|\n- two\n", enter), "- one\n- |\n- two\n");
    }

    #[test]
    fn return_keeps_the_markers_before_other_lines() {
        assert_eq!(after("> ```\n> code\n> ```|", enter), "> ```\n> code\n> ```\n> |");
        assert_eq!(answer("```\ncode\n```|", enter), Smart::Pass);
        // A table has `|` of its own: the caret is after its last row.
        let text = "> | a |\n> |---|\n> | 1 |";
        let (doc, caret) = (MarkdownDocument::parse(text), text.len()..text.len());
        let row = break_line(EditContext { text, doc: &doc, selection: &caret }, false);
        let below = text.len() + 3;
        assert_eq!(row, Smart::Edit(MdEdit { range: caret.clone(), text: "\n> ".to_string(), selection: below..below }));
        // A fence that is closed already is not closed again.
        assert_eq!(after("```swift|\ncode\n```", enter), "```swift\n|\ncode\n```");
        assert_eq!(after("- item\n  ~~~~|", enter), "- item\n  ~~~~\n  |\n  ~~~~");
    }

    #[test]
    fn return_steps_out_inside_a_quote_too() {
        assert_eq!(after("> 1. one\n>    - two\n>    - |", enter), "> 1. one\n>    - two\n> 2. |");
        assert_eq!(after("> - one\n> - |", enter), "> - one\n>\n> |");
        assert_eq!(after("> > |", enter), "> |");
    }

    /// The reader gives an empty line no indentation of its own, so this one is put together by hand.
    #[test]
    fn return_in_an_empty_line_inside_an_item_starts_the_next_item() {
        let text = " 7) one\n    ";
        let line = |range: Range<usize>, kind, prefixes, content_start| {
            Line { range, kind, prefixes, content_start, quote_depth: 0, list_depth: 1 }
        };
        let item = Prefix::Item { range: 0..4, marker: 1..3, ordered: true, number: 7, task: None };
        let empty = Prefix::Indent(8..12);
        let doc = MarkdownDocument {
            lines: vec![line(0..7, LineKind::Paragraph, vec![item], 4), line(8..12, LineKind::Blank, vec![empty], 12)],
            ..MarkdownDocument::default()
        };
        let made = break_line(EditContext { text, doc: &doc, selection: &(12..12) }, false);
        assert_eq!(made, Smart::Edit(MdEdit { range: 8..12, text: " 8) ".to_string(), selection: 12..12 }));
    }

    #[test]
    fn return_and_delete_are_for_a_caret_at_the_text() {
        assert_eq!(answer("- |one|", enter), Smart::Pass);
        assert_eq!(answer("- |one|", delete_marker), Smart::Pass);
        assert_eq!(answer("|one", delete_marker), Smart::Pass);
        assert_eq!(answer("|", enter), Smart::Pass);
        assert_eq!(answer("|", delete_marker), Smart::Pass);
    }

    #[test]
    fn tab_moves_every_item_of_the_selection() {
        let state = after("- one\n- |two\n- thr|ee", tab);
        assert_eq!(state, "- one\n  - |two\n  - thr|ee");
        assert_eq!(after(&state, backtab), "- one\n- |two\n- thr|ee");
        // An item of the outermost list has nowhere to go.
        assert_eq!(answer("- on|e", backtab), Smart::Nothing);
        assert_eq!(answer("Pla|in", tab), Smart::Pass);
        assert_eq!(answer("Pla|in", backtab), Smart::Pass);
    }

    #[test]
    fn tab_indents_code() {
        assert_eq!(after("```\n|a\n\nb|\n```", tab), "```\n    |a\n\n    b|\n```");
        assert_eq!(after("```\n|    a\n\tb\n  c|\n```", backtab), "```\n|a\nb\nc|\n```");
        assert_eq!(after("```\n      a|\n```", backtab), "```\n  a|\n```");
        assert_eq!(answer("```\na|\n```", backtab), Smart::Nothing);
    }

    #[test]
    fn a_marker_is_for_a_selection_on_one_line() {
        assert_eq!(answer("wor|ds", |cx| wrap_selection(cx, "*")), Smart::Pass);
        assert_eq!(answer("|words|", |cx| wrap_selection(cx, "a")), Smart::Pass);
        assert_eq!(answer("|one\ntwo|", |cx| wrap_selection(cx, "*")), Smart::Pass);
        assert_eq!(after("|words|", |cx| wrap_selection(cx, "_")), "_|words|_");
    }

    #[test]
    fn an_address_pasted_over_words_makes_them_a_link() {
        let paste = |cx: EditContext| paste_link(cx, "  https://example.com/docs\n");
        assert_eq!(after("See |the docs| here", paste), "See [the docs](https://example.com/docs)| here");
        assert_eq!(after("看|这里😀|吧", |cx| paste_link(cx, "HTTPS://example.com/页")), "看[这里😀](HTTPS://example.com/页)|吧");
        assert_eq!(answer("See the docs| here", paste), Smart::Pass);
        assert_eq!(answer("See |the\ndocs| here", paste), Smart::Pass);
        // An address over an address replaces it.
        assert_eq!(answer("See | https://example.org/old | here", paste), Smart::Pass);
        // Not inside code, where it would be text.
        assert_eq!(answer("See `|the docs|` here", paste), Smart::Pass);
        assert_eq!(answer("```\n|the docs|\n```", paste), Smart::Pass);
        // What is not one address: other text, too short a one, two lines (with either kind of line break).
        let others = ["the docs", "https://example.com/a b", "http://a.b", "ftp://example.com/docs"];
        let lines = ["https://example.com/a\nhttps://example.com/b", "https://example.com/a\r\nhttps://example.com/b"];
        for other in others.into_iter().chain(lines) {
            assert_eq!(answer("See |the docs| here", |cx| paste_link(cx, other)), Smart::Pass, "{other:?}");
        }
        assert_eq!(after("|a|", |cx| paste_link(cx, "http://a.bc")), "[a](http://a.bc)|");
    }

    #[test]
    fn ticking_is_for_a_line_with_a_box() {
        assert_eq!(answer("- one|\n- [ ] two", |cx| toggle_task(cx, 0)), Smart::Nothing);
        assert_eq!(answer("- one|\n- [ ] two", |cx| toggle_task(cx, 7)), Smart::Nothing);
        assert_eq!(after("- 一😀\n  - [X] |二|", |cx| toggle_task(cx, 1)), "- 一😀\n  - [ ] |二|");
        // Two boxes on a line are two changes, made as one.
        let text = "- [ ] - [x] two";
        let (doc, caret) = (MarkdownDocument::parse(text), 15..15);
        let both = toggle_task(EditContext { text, doc: &doc, selection: &caret }, 0);
        assert_eq!(both, Smart::Edit(MdEdit { range: 3..10, text: "x] - [ ".to_string(), selection: 15..15 }));
    }
}
