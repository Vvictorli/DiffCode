//! Pie charts: slices from the largest clockwise from the top, each with its share, a legend beside the pie (with
//! the values when `showData` asks for them) and a title.

use std::f32::consts::{FRAC_PI_2, TAU};

use super::flowchart::titled;
use super::shapes;
use super::text::{Fonts, Label};
use super::{error, unquote, Align, Diagram, DiagramError, Paint, PathOp, Point, Rect, Role, Shape, Source};

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Pie {
    pub title: Option<String>,
    pub show_data: bool,
    /// The slices as written; a label written twice keeps its first value.
    pub slices: Vec<(String, f64)>,
}

pub(crate) fn layout(source: &Source, fonts: &mut Fonts) -> Result<Diagram, DiagramError> {
    let pie = parse(source)?;
    let title = pie.title.clone().or_else(|| source.title.clone());
    Ok(draw(&pie, title.as_deref(), fonts))
}

pub(crate) fn parse(source: &Source) -> Result<Pie, DiagramError> {
    let (rest, lines) = source.body();
    let first = source.keyword().map_or(1, |k| k.0);
    let mut pie = Pie { title: None, show_data: false, slices: Vec::new() };
    // The keyword's line may carry `showData` and a title.
    let mut head = rest.trim();
    if let Some(after) = head.strip_prefix("showData") {
        pie.show_data = true;
        head = after.trim();
    }
    if !head.is_empty() {
        statement(&mut pie, head, first)?;
    }
    for (number, line) in lines {
        let line = line.trim();
        if !line.is_empty() {
            statement(&mut pie, line, *number)?;
        }
    }
    Ok(pie)
}

fn statement(pie: &mut Pie, line: &str, number: usize) -> Result<(), DiagramError> {
    if line == "showData" {
        pie.show_data = true;
        return Ok(());
    }
    if let Some(title) = line.strip_prefix("title") {
        if title.is_empty() || title.starts_with(char::is_whitespace) || title.starts_with(':') {
            pie.title = Some(title.trim_start_matches(':').trim().to_string()).filter(|t| !t.is_empty());
            return Ok(());
        }
    }
    let quote = line.chars().next().filter(|c| *c == '"' || *c == '\'');
    let Some(quote) = quote else { return Err(error(format!("expected a quoted label, found `{line}`"), number)) };
    let Some(close) = line[1..].find(quote).map(|i| i + 1) else { return Err(error("unclosed quote", number)) };
    let label = unquote(&line[..=close]).to_string();
    let Some(value) = line[close + 1..].trim().strip_prefix(':') else { return Err(error("expected `:` and a value after the label", number)) };
    let value: f64 = value.trim().parse().map_err(|_| error(format!("`{}` is not a number", value.trim()), number))?;
    if !value.is_finite() || value < 0.0 {
        return Err(error("a slice cannot be negative", number));
    }
    if !pie.slices.iter().any(|(l, _)| *l == label) {
        pie.slices.push((label, value));
    }
    Ok(())
}

fn draw(pie: &Pie, title: Option<&str>, fonts: &mut Fonts) -> Diagram {
    let f = fonts.size;
    let r = f * 7.5;
    let center = Point::new(r, r);
    let mut out: Vec<Shape> = Vec::new();
    let total: f64 = pie.slices.iter().map(|s| s.1).sum();
    // Largest first, the order written among equals.
    let mut order: Vec<usize> = (0..pie.slices.len()).collect();
    order.sort_by(|&a, &b| pie.slices[b].1.total_cmp(&pie.slices[a].1));

    if total <= 0.0 {
        out.push(shapes::ellipse(center, r, r, Paint::None, Paint::Role(Role::Grid), 1.0));
    } else {
        let mut angle = -FRAC_PI_2;
        let mut labels = Vec::new();
        for (k, &i) in order.iter().enumerate() {
            let share = (pie.slices[i].1 / total) as f32;
            if share <= 0.0 {
                continue;
            }
            let paint = Paint::Role(Role::Series((k % 12) as u8));
            let end = angle + share * TAU;
            if share >= 0.9999 {
                out.push(shapes::ellipse(center, r, r, paint, Paint::None, 0.0));
            } else {
                let mut ops = vec![PathOp::Move(center), PathOp::Line(Point::new(center.x + r * angle.cos(), center.y + r * angle.sin()))];
                shapes::arc(center, r, angle, end, &mut ops);
                ops.push(PathOp::Close);
                out.push(shapes::path(ops, paint, Paint::Role(Role::Background), 1.5));
            }
            if share >= 0.03 {
                let mid = (angle + end) / 2.0;
                let at = Point::new(center.x + r * 0.7 * mid.cos(), center.y + r * 0.7 * mid.sin());
                labels.push((at, format!("{:.0}%", share * 100.0)));
            }
            angle = end;
        }
        // A label that would run into one before it is left out; the legend still names its slice.
        let mut placed: Vec<Rect> = Vec::new();
        for (at, text) in labels {
            let block = fonts.lay(&Label::plain(&text), f * 0.9, false, None);
            let room = Rect::centered(at, block.w + f * 0.3, block.h);
            let clear = |p: &Rect| p.right() <= room.x || room.right() <= p.x || p.bottom() <= room.y || room.bottom() <= p.y;
            if !placed.iter().all(clear) {
                continue;
            }
            placed.push(room);
            block.draw(at.x, at.y - block.h / 2.0, Align::Middle, Paint::Role(Role::Text), &mut out);
        }
    }

    // The legend, in the order of the slices.
    let entries: Vec<String> = order
        .iter()
        .map(|&i| {
            let (label, value) = &pie.slices[i];
            if pie.show_data {
                format!("{label} [{value}]")
            } else {
                label.clone()
            }
        })
        .collect();
    let blocks: Vec<_> = entries.iter().map(|e| fonts.lay(&Label::parse(e), f, false, Some(f * 18.0))).collect();
    let row = blocks.iter().map(|b| b.h).fold(f * 1.6, f32::max) + f * 0.25;
    let mut y = center.y - row * blocks.len() as f32 / 2.0;
    let x = 2.0 * r + f * 2.2;
    let square = f * 0.95;
    for (k, block) in blocks.iter().enumerate() {
        let paint = Paint::Role(Role::Series((k % 12) as u8));
        out.push(shapes::rect(Rect::new(x, y + (row - square) / 2.0, square, square), 2.0, paint, Paint::None, 0.0));
        block.draw(x + square + f * 0.5, y + (row - block.h) / 2.0, Align::Start, Paint::Role(Role::Text), &mut out);
        y += row;
    }
    titled(&mut out, title, fonts);
    Diagram { width: 0.0, height: 0.0, shapes: out }
}
