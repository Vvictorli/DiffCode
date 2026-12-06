use super::parse::{parse, Class, Column, FracKind, Level, Limits, Node, Variant};
use super::*;

/// What the parser makes of `tex`, in the words of `Tests/Math/cases.txt`: it names text, never offsets, so the
/// Mac parser says the same of the same TeX.
fn describe(tex: &str, display: bool) -> String {
    match parse(tex, display) {
        Ok(nodes) => nodes.iter().map(node).collect::<Vec<_>>().join(" "),
        Err(error) => format!("error: {} @ {}", error.message, &tex[error.range]),
    }
}

/// A row: its one node, or its nodes in braces.
fn row(nodes: &[Node]) -> String {
    match nodes {
        [one] => node(one),
        _ => format!("{{{}}}", items(nodes)),
    }
}

fn items(nodes: &[Node]) -> String {
    nodes.iter().map(node).collect::<Vec<_>>().join(" ")
}

/// `head` and what follows it, in parentheses, with no space before nothing.
fn list(head: &str, rest: &str) -> String {
    if rest.is_empty() {
        format!("({head})")
    } else {
        format!("({head} {rest})")
    }
}

fn quoted(text: &str) -> String {
    format!("\"{}\"", text.replace('\\', "\\\\").replace('"', "\\\""))
}

fn class_name(class: Class) -> &'static str {
    match class {
        Class::Ord => "ord",
        Class::Op => "op",
        Class::Bin => "bin",
        Class::Rel => "rel",
        Class::Open => "open",
        Class::Close => "close",
        Class::Punct => "punct",
        Class::Inner => "inner",
    }
}

fn variant_name(variant: Variant) -> &'static str {
    match variant {
        Variant::Normal => "normal",
        Variant::Italic => "italic",
        Variant::Bold => "bold",
        Variant::BoldItalic => "bolditalic",
        Variant::Script => "script",
        Variant::Fraktur => "fraktur",
        Variant::DoubleStruck => "doublestruck",
        Variant::SansSerif => "sans",
        Variant::Monospace => "mono",
    }
}

fn node(n: &Node) -> String {
    match n {
        Node::Atom { class: Class::Ord, text } => text.clone(),
        Node::Atom { class, text } => format!("{}:{text}", class_name(*class)),
        Node::Group(body) => format!("{{{}}}", items(body)),
        Node::Font { variant, body } => list(variant_name(*variant), &row(body)),
        Node::Classed { class, body } => list(&format!("math{}", class_name(*class)), &row(body)),
        Node::Text { variant, text } => {
            let name = match variant {
                Variant::Bold => "textbf",
                Variant::Italic => "textit",
                Variant::SansSerif => "textsf",
                Variant::Monospace => "texttt",
                _ => "text",
            };
            list(name, &quoted(text))
        }
        Node::Scripts { base, sub, sup } => match (sub, sup) {
            (Some(b), Some(p)) => list("subsup", &format!("{} {} {}", node(base), row(b), row(p))),
            (Some(b), None) => list("sub", &format!("{} {}", node(base), row(b))),
            (None, Some(p)) => list("sup", &format!("{} {}", node(base), row(p))),
            (None, None) => node(base),
        },
        Node::Op { text, symbol, limits } => {
            let natural = if symbols::natural_limits(text, *symbol) { Limits::Display } else { Limits::Never };
            let name = if text.contains(' ') { quoted(text) } else { text.clone() };
            let suffix = match limits {
                _ if *limits == natural => "",
                Limits::Always => " limits",
                Limits::Never => " nolimits",
                Limits::Display => " displaylimits",
            };
            format!("({} {name}{suffix})", if *symbol { "op" } else { "fn" })
        }
        Node::Frac { kind, num, den } => {
            let name = match kind {
                FracKind::Frac => "frac",
                FracKind::DFrac => "dfrac",
                FracKind::TFrac => "tfrac",
                FracKind::CFrac => "cfrac",
                FracKind::Binom => "binom",
                FracKind::DBinom => "dbinom",
                FracKind::TBinom => "tbinom",
            };
            list(name, &format!("{} {}", row(num), row(den)))
        }
        Node::Sqrt { index: Some(index), body } => list("root", &format!("{} {}", row(index), row(body))),
        Node::Sqrt { index: None, body } => list("sqrt", &row(body)),
        Node::LeftRight { left, right, body } => {
            let inner = items(body);
            let inner = if inner.is_empty() { String::new() } else { format!("{inner} ") };
            format!("(left {} {inner}right {})", quoted(left), quoted(right))
        }
        Node::Middle(delim) => list("middle", &quoted(delim)),
        Node::Big { size, class, delim } => {
            let stem = ["big", "Big", "bigg", "Bigg"][(*size as usize).clamp(1, 4) - 1];
            let suffix = match class {
                Class::Open => "l",
                Class::Close => "r",
                Class::Rel => "m",
                _ => "",
            };
            list(&format!("{stem}{suffix}"), &quoted(delim))
        }
        Node::Accent { accent, base } => list(symbols::accent_name(*accent), &row(base)),
        Node::Stack { over, under, base, rel } => match (over, under) {
            (Some(o), _) if *rel => list("stackrel", &format!("{} {}", row(o), row(base))),
            (Some(o), None) => list("overset", &format!("{} {}", row(o), row(base))),
            (None, Some(u)) => list("underset", &format!("{} {}", row(u), row(base))),
            (Some(o), Some(u)) => list("overunderset", &format!("{} {} {}", row(o), row(u), row(base))),
            (None, None) => row(base),
        },
        Node::Space(mu) => {
            if mu.fract() == 0.0 {
                format!("(space {})", *mu as i32)
            } else {
                format!("(space {mu:.1})")
            }
        }
        Node::Style { level, body } => {
            let name = match level {
                Level::Display => "displaystyle",
                Level::Text => "textstyle",
                Level::Script => "scriptstyle",
                Level::ScriptScript => "scriptscriptstyle",
            };
            list(name, &items(body))
        }
        Node::Color { color, body } => {
            let color = color.map_or("none".to_string(), |rgb| format!("#{rgb:06x}"));
            list(&format!("color {color}"), &items(body))
        }
        Node::Array(array) => {
            let mut parts: Vec<String> = Vec::new();
            if array.env == "array" {
                let preamble: String = array
                    .columns
                    .iter()
                    .map(|c| match c {
                        Column::Left => 'l',
                        Column::Center => 'c',
                        Column::Right => 'r',
                        Column::Rule => '|',
                    })
                    .collect();
                parts.push(quoted(&preamble));
            }
            for (i, cells) in array.rows.iter().enumerate() {
                for _ in 0..array.lines.get(i).copied().unwrap_or(0) {
                    parts.push("hline".into());
                }
                parts.push(format!("({})", cells.iter().map(|c| row(c)).collect::<Vec<_>>().join(" & ")));
            }
            for _ in 0..array.lines.get(array.rows.len()).copied().unwrap_or(0) {
                parts.push("hline".into());
            }
            list(array.env, &parts.join(" "))
        }
        Node::Phantom(body) => list("phantom", &row(body)),
        Node::Boxed(body) => list("boxed", &row(body)),
        Node::Tag { body, parens } => list(if *parens { "tag" } else { "tag*" }, &row(body)),
        Node::Unknown(name) => list("unknown", name),
    }
}

struct Case {
    name: String,
    tex: String,
    expected: String,
}

/// The cases both parsers are held to: `=== name`, the TeX, `--->`, the tree. A name ending in `[inline]` is read
/// as a formula in a line, the others as displayed.
fn load_cases() -> Vec<Case> {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../Tests/Math/cases.txt");
    let whole = std::fs::read_to_string(path).expect("Tests/Math/cases.txt is read");
    let mut cases: Vec<Case> = Vec::new();
    let mut name: Option<&str> = None;
    let (mut tex, mut expected): (Vec<&str>, Vec<&str>) = (Vec::new(), Vec::new());
    let mut in_expected = false;
    let mut close = |name: Option<&str>, tex: &mut Vec<&str>, expected: &mut Vec<&str>| {
        if let Some(name) = name {
            let expected = expected.join("\n").trim_end_matches('\n').to_string();
            cases.push(Case { name: name.to_string(), tex: tex.join("\n"), expected });
        }
        tex.clear();
        expected.clear();
    };
    for line in whole.split('\n') {
        if let Some(title) = line.strip_prefix("=== ") {
            close(name, &mut tex, &mut expected);
            in_expected = false;
            name = Some(title);
        } else if line == "--->" {
            in_expected = true;
        } else if in_expected {
            expected.push(line);
        } else {
            tex.push(line);
        }
    }
    close(name, &mut tex, &mut expected);
    cases
}

#[test]
fn cases() {
    let cases = load_cases();
    assert!(cases.len() > 40, "only {} cases", cases.len());
    let mut failures = Vec::new();
    for case in &cases {
        let display = !case.name.ends_with("[inline]");
        let got = describe(&case.tex, display);
        if got != case.expected {
            failures.push(format!("case: {}\n  tex:      {}\n  expected: {}\n  got:      {got}", case.name, case.tex, case.expected));
        }
    }
    assert!(failures.is_empty(), "{} of {} cases differ:\n{}", failures.len(), cases.len(), failures.join("\n"));
}

#[test]
fn deep_nesting_is_refused_rather_than_overflowing() {
    let braces = format!("{}x{}", "{".repeat(150), "}".repeat(150));
    assert_eq!(parse(&braces, true).unwrap_err().message, "Formula nested too deeply");
    let roots = format!("{}x", "\\sqrt".repeat(5000));
    assert_eq!(parse(&roots, true).unwrap_err().message, "Formula nested too deeply");
    let fine = format!("{}x{}", "{".repeat(40), "}".repeat(40));
    assert!(parse(&fine, true).is_ok());
}

// MARK: - Layout

/// Measures as a face of fixed proportions would: every character half an em wide (math alphanumerics too).
struct Fixed {
    alphanumerics: bool,
}

impl MathMeasure for Fixed {
    fn measure(&mut self, text: &str, _font: MathFont, size: f32) -> MathMetrics {
        MathMetrics { width: text.chars().count() as f32 * size * 0.5, ascent: size * 0.9, descent: size * 0.25 }
    }

    fn has_math_alphanumerics(&self) -> bool {
        self.alphanumerics
    }
}

fn set(tex: &str, display: bool) -> MathLayout {
    layout(tex, display, 20.0, &mut Fixed { alphanumerics: true }).expect("the TeX is read")
}

/// The first glyphs drawn with `text`: their x, baseline and size.
fn glyph(layout: &MathLayout, text: &str) -> (f32, f32, f32) {
    layout
        .items
        .iter()
        .find_map(|item| match item {
            MathItem::Glyphs { text: t, x, y, size, .. } if t == text => Some((*x, *y, *size)),
            _ => None,
        })
        .unwrap_or_else(|| panic!("no glyphs {text:?} in {:?}", layout.items))
}

fn glyphs<'a>(layout: &'a MathLayout, text: &str) -> Vec<&'a MathItem> {
    layout.items.iter().filter(|item| matches!(item, MathItem::Glyphs { text: t, .. } if t == text)).collect()
}

/// The top and bottom of the ink of every path.
fn path_extent(layout: &MathLayout) -> Vec<(f32, f32)> {
    layout
        .items
        .iter()
        .filter_map(|item| match item {
            MathItem::Path { cmds, .. } => {
                let ys: Vec<f32> = cmds
                    .iter()
                    .flat_map(|cmd| match *cmd {
                        PathCmd::MoveTo(_, y) | PathCmd::LineTo(_, y) => vec![y],
                        PathCmd::QuadTo(_, y1, _, y) => vec![y1, y],
                        PathCmd::CubicTo(_, y1, _, y2, _, y) => vec![y1, y2, y],
                        PathCmd::Close => vec![],
                    })
                    .collect();
                Some((ys.iter().copied().fold(f32::MAX, f32::min), ys.iter().copied().fold(f32::MIN, f32::max)))
            }
            _ => None,
        })
        .collect()
}

#[test]
fn letters_are_italic_through_the_alphanumerics_or_the_italic_face() {
    let with = set("x + 2", false);
    glyph(&with, "𝑥");
    glyph(&with, "2");
    let without = layout("x", false, 20.0, &mut Fixed { alphanumerics: false }).unwrap();
    assert!(matches!(&without.items[0], MathItem::Glyphs { text, font: MathFont::Italic, .. } if text == "x"));
    // The letterlike symbols serve where the face has no alphanumerics.
    let r = layout("\\mathbb{R}", false, 20.0, &mut Fixed { alphanumerics: false }).unwrap();
    glyph(&r, "ℝ");
    glyph(&set("\\mathbf{x}\\mathcal{L}\\mathfrak{g}", false), "𝐱");
}

#[test]
fn classes_are_spaced_as_tex_spaces_them() {
    let em = 20.0;
    let plus = set("a+b", false);
    let (a, _, _) = glyph(&plus, "𝑎");
    let (p, _, _) = glyph(&plus, "+");
    assert!((p - (a + 0.5 * em + 4.0 * em / 18.0)).abs() < 0.01, "medium space around +");
    let equals = set("a=b", false);
    let (e, _, _) = glyph(&equals, "=");
    assert!((e - (0.5 * em + 5.0 * em / 18.0)).abs() < 0.01, "thick space around =");
    let unary = set("-a", false);
    let (m, _, _) = glyph(&unary, "𝑎");
    assert!((m - 0.5 * em).abs() < 0.01, "a leading minus is no binary operator");
    // Scripts leave out the medium and thick spaces.
    let script = set("x^{a+b}", false);
    let (sa, _, size) = glyph(&script, "𝑎");
    let (sp, _, _) = glyph(&script, "+");
    assert!((sp - (sa + 0.5 * size)).abs() < 0.01);
}

#[test]
fn scripts_are_smaller_and_shifted() {
    let up = set("x^2", false);
    let (_, y, size) = glyph(&up, "2");
    assert!(y < -4.0 && (size - 14.0).abs() < 0.01, "superscript raised and at 0.7: {y} {size}");
    let down = set("x_2", false);
    let (_, y, _) = glyph(&down, "2");
    assert!(y > 2.0, "subscript lowered: {y}");
    let both = set("x_2^3", false);
    let (x2, y2, _) = glyph(&both, "2");
    let (x3, y3, _) = glyph(&both, "3");
    assert!(y3 < 0.0 && y2 > 0.0 && (x2 - x3).abs() < 3.0);
    let (_, _, tiny) = glyph(&set("x^{y^2}", false), "2");
    assert!((tiny - 10.0).abs() < 0.01, "scripts of scripts at 0.5");
}

#[test]
fn numerator_is_above_the_bar_and_denominator_below() {
    let f = set("\\frac{a}{b}", false);
    let (_, ya, _) = glyph(&f, "𝑎");
    let (_, yb, _) = glyph(&f, "𝑏");
    let bar = f.items.iter().find_map(|item| match item {
        MathItem::Rule { y, h, .. } => Some((*y, *h)),
        _ => None,
    });
    let (bar_y, bar_h) = bar.expect("a fraction bar");
    assert!(ya < bar_y && yb > bar_y + bar_h, "{ya} {bar_y} {yb}");
    // On the axis.
    assert!(((bar_y + bar_h / 2.0) + 0.258 * 20.0).abs() < 0.01);
    let displayed = set("\\frac{a}{b}", true);
    let (_, da, dsize) = glyph(&displayed, "𝑎");
    let (_, _, tsize) = glyph(&f, "𝑎");
    assert!(da < ya && dsize > tsize, "displayed fractions are larger and taller");
}

#[test]
fn delimiters_grow_with_big() {
    let mut last = 0.0;
    for command in ["\\big(", "\\Big(", "\\bigg(", "\\Bigg("] {
        let l = set(command, false);
        let height = l.ascent + l.descent;
        assert!(height > last, "{command}: {height} after {last}");
        last = height;
    }
    let tall = set("\\left( \\frac{\\frac{a}{b}}{c} \\right)", true);
    let extents = path_extent(&tall);
    assert_eq!(extents.len(), 2, "both parentheses drawn");
    let inner = set("\\frac{\\frac{a}{b}}{c}", true);
    let (top, bottom) = extents[0];
    assert!(bottom - top >= (inner.ascent + inner.descent) * 0.85);
}

#[test]
fn displayed_operators_are_larger_with_limits_above_and_below() {
    let inline = set("\\sum_{i=0}^n x", false);
    let display = set("\\sum_{i=0}^n x", true);
    let (_, _, small) = glyph(&inline, "∑");
    let (sx, _, large) = glyph(&display, "∑");
    assert!(large > small);
    let (nx, ny, _) = glyph(&display, "𝑛");
    assert!(ny < -large * 0.5, "upper limit above: {ny}");
    assert!(((nx + 0.25 * 14.0) - (sx + 0.25 * large)).abs() < 0.01, "centred over the sign");
    let (ix, _, _) = glyph(&inline, "𝑛");
    let (isx, _, _) = glyph(&inline, "∑");
    assert!(ix >= isx + small * 0.5 - 0.01, "inline limits are scripts");
    // \limits and \nolimits
    let (lx, _, _) = glyph(&set("\\sum\\limits_{i} x", false), "𝑖");
    assert!(lx < small * 0.5);
    let (nlx, _, _) = glyph(&set("\\sum\\nolimits_{i} x", true), "𝑖");
    assert!(nlx >= large * 0.5 - 0.01);
}

#[test]
fn matrix_columns_are_aligned() {
    let m = set("\\begin{matrix} 1 & 22 \\\\ 333 & 4 \\end{matrix}", false);
    let center = |text: &str| {
        let (x, _, size) = glyph(&m, text);
        x + text.chars().count() as f32 * size * 0.25
    };
    assert!((center("1") - center("333")).abs() < 0.01);
    assert!((center("22") - center("4")).abs() < 0.01);
    let (_, y1, _) = glyph(&m, "1");
    let (_, y3, _) = glyph(&m, "333");
    assert!(y3 > y1);
}

#[test]
fn aligned_columns_meet_at_the_ampersand() {
    let a = set("\\begin{aligned} a &= b + c \\\\ ccc &= d \\end{aligned}", true);
    let equals = glyphs(&a, "=");
    assert_eq!(equals.len(), 2);
    let xs: Vec<f32> = equals.iter().map(|g| if let MathItem::Glyphs { x, .. } = g { *x } else { 0.0 }).collect();
    assert!((xs[0] - xs[1]).abs() < 0.01, "{xs:?}");
    let cases = set("f(x) = \\begin{cases} 1 & x > 3 \\\\ 22 & \\text{otherwise} \\end{cases}", true);
    let (one, _, _) = glyph(&cases, "1");
    let (two, _, _) = glyph(&cases, "22");
    assert!((one - two).abs() < 0.01, "cases are left aligned");
}

#[test]
fn radicals_cover_what_they_hold() {
    let r = set("\\sqrt{x}", false);
    let (top, bottom) = path_extent(&r)[0];
    let (x, y, _) = glyph(&r, "𝑥");
    assert!(x > 0.0 && top < y - 0.48 * 20.0 && bottom > y);
    let tall = set("\\sqrt{\\frac{a}{b}}", true);
    let (tall_top, tall_bottom) = path_extent(&tall)[0];
    assert!(tall_bottom - tall_top > bottom - top);
    let root = set("\\sqrt[3]{x}", false);
    let (_, _, size) = glyph(&root, "3");
    assert!((size - 10.0).abs() < 0.01, "the index in scriptscript style");
}

#[test]
fn accents_stand_over_their_letter() {
    let a = set("\\hat{x}", false);
    let (top, bottom) = path_extent(&a)[0];
    assert!(bottom < -0.4 * 20.0 && top < bottom);
    let wide = set("\\widehat{xyz}", false);
    let width = wide.items.iter().find_map(|item| match item {
        MathItem::Path { cmds, .. } => {
            let xs: Vec<f32> = cmds.iter().filter_map(|c| if let PathCmd::LineTo(x, _) | PathCmd::MoveTo(x, _) = c { Some(*x) } else { None }).collect();
            Some(xs.iter().copied().fold(f32::MIN, f32::max) - xs.iter().copied().fold(f32::MAX, f32::min))
        }
        _ => None,
    });
    assert!(width.unwrap() > 25.0, "a wide hat spans its base");
}

#[test]
fn colour_is_given_only_where_asked() {
    let c = set("a \\color{red} b \\textcolor{#00ff00}{c} d", false);
    let color_of = |text: &str| {
        c.items.iter().find_map(|item| match item {
            MathItem::Glyphs { text: t, color, .. } if t == text => Some(*color),
            _ => None,
        })
    };
    assert_eq!(color_of("𝑎"), Some(None));
    assert_eq!(color_of("𝑏"), Some(Some(0xFF0000)));
    assert_eq!(color_of("𝑐"), Some(Some(0x00FF00)));
    assert_eq!(color_of("𝑑"), Some(Some(0xFF0000)));
}

#[test]
fn unknown_commands_are_drawn_red_and_the_rest_is_set() {
    let u = set("\\foo + x", false);
    assert!(u.items.iter().any(|item| matches!(item, MathItem::Glyphs { text, color: Some(0xCC0000), .. } if text == "\\foo")));
    glyph(&u, "𝑥");
}

#[test]
fn tags_are_set_apart() {
    let t = set("E = mc^2 \\tag{1}", true);
    let tag = t.tag.as_ref().expect("a tag");
    assert!(tag.width > 0.0);
    assert!(glyphs(&t, "1").is_empty());
    assert!(layout("x \\tag{1}", false, 20.0, &mut Fixed { alphanumerics: true }).is_err());
}

#[test]
fn every_case_lays_out_finite_and_non_negative() {
    for case in load_cases() {
        let display = !case.name.ends_with("[inline]");
        for alphanumerics in [true, false] {
            let Ok(l) = layout(&case.tex, display, 16.0, &mut Fixed { alphanumerics }) else { continue };
            for v in [l.width, l.ascent, l.descent] {
                assert!(v.is_finite() && v >= 0.0, "case {}: {v}", case.name);
            }
            for item in &l.items {
                let values: Vec<f32> = match item {
                    MathItem::Glyphs { x, y, size, .. } => vec![*x, *y, *size],
                    MathItem::Rule { x, y, w, h, .. } => {
                        assert!(*w >= 0.0 && *h >= 0.0, "case {}: rule {w}×{h}", case.name);
                        vec![*x, *y, *w, *h]
                    }
                    MathItem::Path { cmds, stroke, .. } => {
                        let mut values = vec![*stroke];
                        for cmd in cmds {
                            match *cmd {
                                PathCmd::MoveTo(x, y) | PathCmd::LineTo(x, y) => values.extend([x, y]),
                                PathCmd::QuadTo(a, b, x, y) => values.extend([a, b, x, y]),
                                PathCmd::CubicTo(a, b, c, d, x, y) => values.extend([a, b, c, d, x, y]),
                                PathCmd::Close => {}
                            }
                        }
                        values
                    }
                };
                assert!(values.iter().all(|v| v.is_finite()), "case {}: {item:?}", case.name);
            }
        }
    }
}

#[test]
fn a_typical_formula_is_set_quickly() {
    let tex = "f(x) = \\sum_{n=0}^{\\infty} \\frac{f^{(n)}(a)}{n!} (x-a)^n + \\sqrt{\\frac{\\alpha}{\\beta}}";
    let start = std::time::Instant::now();
    let rounds = 200;
    for _ in 0..rounds {
        set(tex, true);
    }
    let each = start.elapsed().as_secs_f64() / rounds as f64;
    // Unoptimised, as tests are built; an optimised build is many times faster.
    assert!(each < 0.005, "{:.3} ms a formula", each * 1000.0);
}

// MARK: - MathML

#[test]
fn mathml_is_written_for_the_export() {
    let m = to_mathml("\\frac{a}{b} < c", true).unwrap();
    assert!(m.starts_with("<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"block\"><semantics><mrow>"));
    assert!(m.contains("<mfrac><mi>a</mi><mi>b</mi></mfrac><mo>&lt;</mo><mi>c</mi>"), "{m}");
    assert!(m.ends_with("<annotation encoding=\"application/x-tex\">\\frac{a}{b} &lt; c</annotation></semantics></math>"));
    let inline = to_mathml("\\sum_{i=1}^n \\sin x", false).unwrap();
    assert!(!inline.contains("display="));
    assert!(inline.contains("<msubsup><mo>∑</mo>"), "{inline}");
    assert!(inline.contains("<mi>sin</mi><mo>&#x2061;</mo><mi>x</mi>"), "{inline}");
    let display = to_mathml("\\sum_{i=1}^n", true).unwrap();
    assert!(display.contains("<munderover><mo movablelimits=\"false\">∑</mo>"), "{display}");
    let fonts = to_mathml("\\mathbb{R} \\mathbf{v} \\Gamma \\mathrm{d}", false).unwrap();
    assert!(fonts.contains("<mi>ℝ</mi><mi>𝐯</mi><mi mathvariant=\"normal\">Γ</mi><mi mathvariant=\"normal\">d</mi>"), "{fonts}");
    let unknown = to_mathml("\\foo", false).unwrap();
    assert!(unknown.contains("<mtext mathcolor=\"#cc0000\">\\foo</mtext>"));
    assert!(to_mathml("\\frac{a", false).is_err());
    // A tag beside the formula, in an element the page lays out: no table across the line.
    let tagged = to_mathml("E = mc^2 \\tag{1}", true).unwrap();
    assert!(tagged.starts_with("<span class=\"math-tagged\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"block\"><semantics><mrow><mi>E</mi>"), "{tagged}");
    assert!(tagged.ends_with("</semantics></math><span class=\"math-tag\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\"><mrow><mtext>(</mtext><mtext>1</mtext><mtext>)</mtext></mrow></math></span></span>"), "{tagged}");
    assert!(!tagged.contains("mtable") && balanced(&tagged), "{tagged}");
}

/// Whether every element that opens is closed, in order.
fn balanced(xml: &str) -> bool {
    let mut open: Vec<&str> = Vec::new();
    let mut rest = xml;
    while let Some(start) = rest.find('<') {
        let Some(end) = rest[start..].find('>') else { return false };
        let tag = &rest[start + 1..start + end];
        rest = &rest[start + end + 1..];
        if let Some(name) = tag.strip_prefix('/') {
            if open.pop() != Some(name) {
                return false;
            }
        } else if !tag.ends_with('/') {
            open.push(tag.split(' ').next().unwrap_or(""));
        }
    }
    open.is_empty()
}

#[test]
fn mathml_of_every_case_is_balanced() {
    for case in load_cases() {
        let display = !case.name.ends_with("[inline]");
        if let Ok(m) = to_mathml(&case.tex, display) {
            assert!(balanced(&m), "case {}: {m}", case.name);
        }
    }
}
