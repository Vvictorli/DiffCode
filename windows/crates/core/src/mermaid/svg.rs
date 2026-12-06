//! A diagram written out as a standalone SVG document, for exporting a page to HTML: every colour resolved by the
//! theme, text in the system's interface face.

use std::fmt::Write;

use super::{Align, Diagram, DiagramTheme, Geometry, PathOp, Shape};

/// A standalone `<svg>` element of the diagram at its natural size.
pub fn to_svg(diagram: &Diagram, theme: &DiagramTheme) -> String {
    let mut out = String::new();
    let (w, h) = (number(diagram.width), number(diagram.height));
    let _ = write!(
        out,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" font-family="system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif">"#
    );
    for shape in &diagram.shapes {
        write_shape(&mut out, shape, theme);
    }
    out.push_str("</svg>");
    out
}

fn write_shape(out: &mut String, shape: &Shape, theme: &DiagramTheme) {
    let paint = paint_attributes(shape, theme);
    match &shape.geometry {
        Geometry::Rect { rect, radius } => {
            let r = radius.min(rect.w / 2.0).min(rect.h / 2.0).max(0.0);
            let corner = if r > 0.0 { format!(r#" rx="{}""#, number(r)) } else { String::new() };
            let _ = write!(
                out,
                r#"<rect x="{}" y="{}" width="{}" height="{}"{corner}{paint}/>"#,
                number(rect.x),
                number(rect.y),
                number(rect.w.max(0.0)),
                number(rect.h.max(0.0))
            );
        }
        Geometry::Ellipse { center, rx, ry } => {
            let _ = write!(out, r#"<ellipse cx="{}" cy="{}" rx="{}" ry="{}"{paint}/>"#, number(center.x), number(center.y), number(*rx), number(*ry));
        }
        Geometry::Polygon(points) => {
            let list: Vec<String> = points.iter().map(|p| format!("{},{}", number(p.x), number(p.y))).collect();
            let _ = write!(out, r#"<polygon points="{}"{paint}/>"#, list.join(" "));
        }
        Geometry::Path(ops) => {
            let mut d = String::new();
            for op in ops {
                let _ = match *op {
                    PathOp::Move(p) => write!(d, "M{} {}", number(p.x), number(p.y)),
                    PathOp::Line(p) => write!(d, "L{} {}", number(p.x), number(p.y)),
                    PathOp::Quad(c, p) => write!(d, "Q{} {} {} {}", number(c.x), number(c.y), number(p.x), number(p.y)),
                    PathOp::Cubic(a, b, p) => {
                        write!(d, "C{} {} {} {} {} {}", number(a.x), number(a.y), number(b.x), number(b.y), number(p.x), number(p.y))
                    }
                    PathOp::Close => write!(d, "Z"),
                };
            }
            let _ = write!(out, r#"<path d="{d}"{paint}/>"#);
        }
        Geometry::Text(t) => {
            let Some(color) = theme.paint(shape.fill) else { return };
            let anchor = match t.align {
                Align::Start => "start",
                Align::Middle => "middle",
                Align::End => "end",
            };
            let mut attributes = format!(r#" font-size="{}" text-anchor="{anchor}" dominant-baseline="central"{}"#, number(t.size), color_attributes("fill", color));
            if t.bold {
                attributes.push_str(r#" font-weight="bold""#);
            }
            if t.italic {
                attributes.push_str(r#" font-style="italic""#);
            }
            if t.underline {
                attributes.push_str(r#" text-decoration="underline""#);
            }
            let _ = write!(out, "<text{attributes}>");
            for (i, line) in t.lines.iter().enumerate() {
                let y = t.y + t.line_height * (i as f32 + 0.5);
                // The baseline said again on each line: WebKit does not hand it down from the text.
                let _ = write!(out, r#"<tspan x="{}" y="{}" dominant-baseline="central">{}</tspan>"#, number(t.x), number(y), escape(line));
            }
            out.push_str("</text>");
        }
    }
}

fn paint_attributes(shape: &Shape, theme: &DiagramTheme) -> String {
    if matches!(shape.geometry, Geometry::Text(_)) {
        return String::new();
    }
    let mut out = String::new();
    match theme.paint(shape.fill) {
        Some(color) => out.push_str(&color_attributes("fill", color)),
        None => out.push_str(r#" fill="none""#),
    }
    match theme.paint(shape.stroke).filter(|_| shape.stroke_width > 0.0) {
        Some(color) => {
            out.push_str(&color_attributes("stroke", color));
            let _ = write!(out, r#" stroke-width="{}""#, number(shape.stroke_width));
            if !shape.dash.is_empty() {
                let dash: Vec<String> = shape.dash.iter().map(|d| number(*d)).collect();
                let _ = write!(out, r#" stroke-dasharray="{}""#, dash.join(" "));
            }
        }
        None => out.push_str(r#" stroke="none""#),
    }
    out
}

/// `fill="#rrggbb"`, with its opacity when the colour is not opaque.
fn color_attributes(name: &str, rgba: u32) -> String {
    let alpha = rgba & 0xFF;
    let mut out = format!(r##" {name}="#{:06x}""##, rgba >> 8);
    if alpha < 0xFF {
        let _ = write!(out, r#" {name}-opacity="{}""#, number(alpha as f32 / 255.0));
    }
    out
}

/// A number as short as it can be written to a hundredth.
fn number(value: f32) -> String {
    let rounded = (value * 100.0).round() / 100.0;
    if rounded == rounded.trunc() {
        format!("{}", rounded as i64)
    } else {
        let text = format!("{rounded:.2}");
        text.trim_end_matches('0').to_string()
    }
}

fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            c if (c as u32) < 0x20 => {}
            c => out.push(c),
        }
    }
    out
}
