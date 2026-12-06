//! The tree as MathML Core, for the HTML export: what browsers draw by themselves, with the TeX kept in an
//! annotation. Alphabets are written as the Mathematical Alphanumeric Symbols, since MathML Core has no
//! `mathvariant` but `normal`; alignment, rules and frames are CSS.

use super::parse::{Accent, Array, Class, Column, FracKind, Level, Limits, Node, Variant};
use super::symbols;

/// The style a piece is in, which says where limits go, and the alphabet its letters are in.
#[derive(Clone, Copy)]
struct Ctx {
    level: Level,
    variant: Option<Variant>,
}

impl Ctx {
    fn script(self) -> Ctx {
        let level = if self.level <= Level::Text { Level::Script } else { Level::ScriptScript };
        Ctx { level, ..self }
    }

    fn fraction(self) -> Ctx {
        let level = match self.level {
            Level::Display => Level::Text,
            Level::Text => Level::Script,
            _ => Level::ScriptScript,
        };
        Ctx { level, ..self }
    }

    fn with_level(self, level: Level) -> Ctx {
        Ctx { level, ..self }
    }
}

pub(crate) fn mathml(nodes: &[Node], tex: &str, display: bool) -> String {
    let mut w = Writer { out: String::with_capacity(tex.len() * 8 + 128) };
    let ctx = Ctx { level: if display { Level::Display } else { Level::Text }, variant: None };
    // A tag stands at the right margin with the formula in the middle: the two side by side in an element the page's
    // style lays out (`.math-tagged`, a grid). A table across the line inside the formula is drawn by no two browsers
    // alike, and not at all by WebKit when the formula's semantics hold it.
    let (formula, tag) = match nodes.split_last() {
        Some((Node::Tag { body, parens }, rest)) => (rest, Some((body, *parens))),
        _ => (nodes, None),
    };
    if tag.is_some() {
        w.out.push_str("<span class=\"math-tagged\">");
    }
    w.out.push_str("<math xmlns=\"http://www.w3.org/1998/Math/MathML\"");
    if display {
        w.out.push_str(" display=\"block\"");
    }
    w.out.push_str("><semantics><mrow>");
    w.row(formula, ctx);
    w.out.push_str("</mrow><annotation encoding=\"application/x-tex\">");
    w.text(tex);
    w.out.push_str("</annotation></semantics></math>");
    if let Some((body, parens)) = tag {
        w.out.push_str("<span class=\"math-tag\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\"><mrow>");
        if parens {
            w.out.push_str("<mtext>(</mtext>");
        }
        w.row(body, ctx.with_level(Level::Text));
        if parens {
            w.out.push_str("<mtext>)</mtext>");
        }
        w.out.push_str("</mrow></math></span></span>");
    }
    w.out
}

struct Writer {
    out: String,
}

impl Writer {
    /// Text with `&`, `<`, `>` and `"` escaped.
    fn text(&mut self, text: &str) {
        for c in text.chars() {
            match c {
                '&' => self.out.push_str("&amp;"),
                '<' => self.out.push_str("&lt;"),
                '>' => self.out.push_str("&gt;"),
                '"' => self.out.push_str("&quot;"),
                c => self.out.push(c),
            }
        }
    }

    /// An element holding text.
    fn token(&mut self, tag: &str, attributes: &str, text: &str) {
        self.out.push('<');
        self.out.push_str(tag);
        self.out.push_str(attributes);
        self.out.push('>');
        self.text(text);
        self.out.push_str("</");
        self.out.push_str(tag);
        self.out.push('>');
    }

    /// Nodes one after another, with an invisible function application after each function name.
    fn row(&mut self, nodes: &[Node], ctx: Ctx) {
        for (i, node) in nodes.iter().enumerate() {
            self.node(node, ctx);
            let function = match node {
                Node::Op { symbol: false, .. } => true,
                Node::Scripts { base, .. } => matches!(**base, Node::Op { symbol: false, .. }),
                _ => false,
            };
            if function && i + 1 < nodes.len() {
                self.out.push_str("<mo>&#x2061;</mo>");
            }
        }
    }

    /// Nodes as one element: the node itself, or an `mrow` of them.
    fn one(&mut self, nodes: &[Node], ctx: Ctx) {
        if let [node] = nodes {
            self.node(node, ctx);
        } else {
            self.out.push_str("<mrow>");
            self.row(nodes, ctx);
            self.out.push_str("</mrow>");
        }
    }

    /// Writes one element for `node`.
    fn node(&mut self, node: &Node, ctx: Ctx) {
        match node {
            Node::Atom { class, text } => self.atom(*class, text, ctx),
            Node::Group(body) => {
                self.out.push_str("<mrow>");
                self.row(body, ctx);
                self.out.push_str("</mrow>");
            }
            Node::Font { variant, body } => self.one(body, Ctx { variant: Some(*variant), ..ctx }),
            Node::Classed { body, .. } => {
                self.out.push_str("<mrow>");
                self.row(body, ctx);
                self.out.push_str("</mrow>");
            }
            Node::Text { variant, text } => self.mtext(*variant, text),
            Node::Scripts { base, sub, sup } => self.scripts(base, sub.as_deref(), sup.as_deref(), ctx),
            Node::Op { text, symbol, .. } => self.operator(text, *symbol, false),
            Node::Frac { kind, num, den } => self.fraction(*kind, num, den, ctx),
            Node::Sqrt { index, body } => match index {
                Some(index) => {
                    self.out.push_str("<mroot>");
                    self.one(body, ctx);
                    self.one(index, ctx.with_level(Level::ScriptScript));
                    self.out.push_str("</mroot>");
                }
                None => {
                    self.out.push_str("<msqrt>");
                    self.row(body, ctx);
                    self.out.push_str("</msqrt>");
                }
            },
            Node::LeftRight { left, right, body } => {
                self.out.push_str("<mrow>");
                self.fence(left, "prefix");
                self.row(body, ctx);
                self.fence(right, "postfix");
                self.out.push_str("</mrow>");
            }
            Node::Middle(delim) => self.token("mo", " stretchy=\"true\" lspace=\"0.05em\" rspace=\"0.05em\"", delim),
            Node::Big { size, class, delim } => {
                let em = [1.2, 1.8, 2.4, 3.0][(*size as usize).clamp(1, 4) - 1];
                let form = match class {
                    Class::Open => " form=\"prefix\"",
                    Class::Close => " form=\"postfix\"",
                    Class::Rel => " form=\"infix\"",
                    _ => "",
                };
                let attributes = format!("{form} stretchy=\"true\" minsize=\"{em}em\" maxsize=\"{em}em\"");
                self.token("mo", &attributes, delim);
            }
            Node::Accent { accent, base } => self.accent(*accent, base, ctx),
            Node::Stack { over, under, base, .. } => {
                let tag = match (over, under) {
                    (Some(_), Some(_)) => "munderover",
                    (Some(_), None) => "mover",
                    _ => "munder",
                };
                self.out.push_str(&format!("<{tag}>"));
                self.one(base, ctx);
                if let Some(under) = under {
                    self.one(under, ctx.script());
                }
                if let Some(over) = over {
                    self.one(over, ctx.script());
                }
                self.out.push_str(&format!("</{tag}>"));
            }
            Node::Space(mu) => self.out.push_str(&format!("<mspace width=\"{}em\"/>", number(mu / 18.0))),
            Node::Style { level, body } => {
                let (display, script) = match level {
                    Level::Display => ("true", 0),
                    Level::Text => ("false", 0),
                    Level::Script => ("false", 1),
                    Level::ScriptScript => ("false", 2),
                };
                self.out.push_str(&format!("<mstyle displaystyle=\"{display}\" scriptlevel=\"{script}\">"));
                self.row(body, ctx.with_level(*level));
                self.out.push_str("</mstyle>");
            }
            Node::Color { color, body } => {
                match color {
                    Some(rgb) => self.out.push_str(&format!("<mstyle mathcolor=\"#{rgb:06x}\">")),
                    None => self.out.push_str("<mstyle>"),
                }
                self.row(body, ctx);
                self.out.push_str("</mstyle>");
            }
            Node::Array(array) => self.array(array, ctx),
            Node::Phantom(body) => {
                self.out.push_str("<mphantom>");
                self.row(body, ctx);
                self.out.push_str("</mphantom>");
            }
            Node::Boxed(body) => {
                self.out.push_str("<mrow style=\"border:0.05em solid;padding:0.3em\">");
                self.out.push_str("<mstyle displaystyle=\"true\" scriptlevel=\"0\">");
                self.row(body, ctx.with_level(Level::Display));
                self.out.push_str("</mstyle></mrow>");
            }
            Node::Tag { body, .. } => self.one(body, ctx),
            Node::Unknown(name) => self.token("mtext", " mathcolor=\"#cc0000\"", name),
        }
    }

    fn atom(&mut self, class: Class, text: &str, ctx: Ctx) {
        if class != Class::Ord {
            let attributes = match class {
                Class::Open | Class::Close => " stretchy=\"false\"",
                _ => "",
            };
            return self.token("mo", attributes, text);
        }
        if text == "′" {
            return self.token("mo", " lspace=\"0\" rspace=\"0\"", text);
        }
        let number = text.chars().all(|c| c.is_ascii_digit() || c == '.');
        let variant = ctx.variant;
        let mapped: String = text
            .chars()
            .map(|c| match variant {
                Some(Variant::Normal | Variant::Italic) | None => c,
                Some(variant) => symbols::alphanumeric(c, variant).unwrap_or(c),
            })
            .collect();
        if number {
            return self.token("mn", "", &mapped);
        }
        // A single letter is italic in MathML unless it says otherwise; TeX's are italic only if it says so.
        let first = text.chars().next().unwrap_or(' ');
        let upright = match variant {
            None => !symbols::is_italic_by_default(first),
            Some(Variant::Normal) => true,
            Some(Variant::Italic) => !first.is_alphabetic(),
            Some(_) => mapped == text,
        };
        let attributes = if upright && text.chars().count() == 1 { " mathvariant=\"normal\"" } else { "" };
        self.token("mi", attributes, &mapped);
    }

    /// A big operator or a function name; `limits`: under scripts that stand below and above it.
    fn operator(&mut self, text: &str, symbol: bool, limits: bool) {
        if symbol {
            self.token("mo", if limits { " movablelimits=\"false\"" } else { "" }, text);
        } else {
            let attributes = if text.chars().count() == 1 { " mathvariant=\"normal\"" } else { "" };
            self.token("mi", attributes, text);
        }
    }

    fn mtext(&mut self, variant: Variant, text: &str) {
        let style = match variant {
            Variant::Bold => " style=\"font-weight:bold\"",
            Variant::Italic => " style=\"font-style:italic\"",
            Variant::SansSerif => " style=\"font-family:sans-serif\"",
            Variant::Monospace => " style=\"font-family:monospace\"",
            _ => "",
        };
        // Spaces at the ends of a token are dropped; no-break spaces are kept.
        let trimmed = text.trim_matches(' ');
        let lead = text.len() - text.trim_start_matches(' ').len();
        let trail = if trimmed.is_empty() { 0 } else { text.len() - text.trim_end_matches(' ').len() };
        let kept = format!("{}{trimmed}{}", "\u{a0}".repeat(lead), "\u{a0}".repeat(trail));
        self.token("mtext", style, &kept);
    }

    fn fence(&mut self, delim: &str, form: &str) {
        if delim != "." {
            self.token("mo", &format!(" fence=\"true\" form=\"{form}\" stretchy=\"true\""), delim);
        }
    }

    fn scripts(&mut self, base: &Node, sub: Option<&[Node]>, sup: Option<&[Node]>, ctx: Ctx) {
        let limits = match base {
            Node::Op { limits, .. } => *limits == Limits::Always || (*limits == Limits::Display && ctx.level == Level::Display),
            Node::Accent { accent: Accent::OverBrace, .. } => sub.is_none(),
            Node::Accent { accent: Accent::UnderBrace, .. } => sup.is_none(),
            _ => false,
        };
        let tag = match (sub.is_some(), sup.is_some(), limits) {
            (true, true, true) => "munderover",
            (true, false, true) => "munder",
            (false, _, true) => "mover",
            (true, true, false) => "msubsup",
            (true, false, false) => "msub",
            (false, _, false) => "msup",
        };
        self.out.push_str(&format!("<{tag}>"));
        match base {
            Node::Op { text, symbol, .. } => self.operator(text, *symbol, limits),
            base => self.node(base, ctx),
        }
        if let Some(sub) = sub {
            self.one(sub, ctx.script());
        }
        if let Some(sup) = sup {
            self.one(sup, ctx.script());
        }
        self.out.push_str(&format!("</{tag}>"));
    }

    fn fraction(&mut self, kind: FracKind, num: &[Node], den: &[Node], ctx: Ctx) {
        let level = match kind {
            FracKind::DFrac | FracKind::DBinom | FracKind::CFrac => Some(Level::Display),
            FracKind::TFrac | FracKind::TBinom => Some(Level::Text),
            _ => None,
        };
        if let Some(level) = level {
            let display = if level == Level::Display { "true" } else { "false" };
            self.out.push_str(&format!("<mstyle displaystyle=\"{display}\" scriptlevel=\"0\">"));
        }
        let ctx = level.map_or(ctx, |level| ctx.with_level(level));
        let binom = matches!(kind, FracKind::Binom | FracKind::DBinom | FracKind::TBinom);
        if binom {
            self.out.push_str("<mrow>");
            self.fence("(", "prefix");
            self.out.push_str("<mfrac linethickness=\"0\">");
        } else {
            self.out.push_str("<mfrac>");
        }
        let inner = if kind == FracKind::CFrac { ctx } else { ctx.fraction() };
        self.one(num, inner);
        self.one(den, inner);
        self.out.push_str("</mfrac>");
        if binom {
            self.fence(")", "postfix");
            self.out.push_str("</mrow>");
        }
        if level.is_some() {
            self.out.push_str("</mstyle>");
        }
    }

    fn accent(&mut self, accent: Accent, base: &[Node], ctx: Ctx) {
        let (mark, stretchy) = match accent {
            Accent::Hat => ("^", false),
            Accent::Check => ("ˇ", false),
            Accent::Tilde => ("~", false),
            Accent::Acute => ("ˊ", false),
            Accent::Grave => ("ˋ", false),
            Accent::Dot => ("˙", false),
            Accent::Ddot => ("¨", false),
            Accent::Breve => ("˘", false),
            Accent::Bar => ("ˉ", false),
            Accent::Vec => ("→", false),
            Accent::Ring => ("˚", false),
            Accent::WideHat => ("^", true),
            Accent::WideTilde => ("~", true),
            Accent::Overline | Accent::Underline => ("‾", true),
            Accent::OverRightArrow => ("→", true),
            Accent::OverLeftArrow => ("←", true),
            Accent::OverBrace => ("⏞", true),
            Accent::UnderBrace => ("⏟", true),
        };
        let (open, close) = match accent {
            Accent::Underline => ("<munder accentunder=\"true\">", "</munder>"),
            Accent::UnderBrace => ("<munder>", "</munder>"),
            Accent::OverBrace => ("<mover>", "</mover>"),
            _ => ("<mover accent=\"true\">", "</mover>"),
        };
        self.out.push_str(open);
        self.one(base, ctx);
        let attributes = if stretchy { " stretchy=\"true\"" } else { " stretchy=\"false\"" };
        self.token("mo", attributes, mark);
        self.out.push_str(close);
    }

    fn array(&mut self, array: &Array, ctx: Ctx) {
        let name = array.env;
        let aligned = matches!(name, "aligned" | "align" | "align*" | "split");
        let display = aligned || matches!(name, "gathered" | "gather" | "gather*" | "equation" | "equation*") || (name == "lines" && ctx.level == Level::Display);
        let (left, right) = match name {
            "pmatrix" => ("(", ")"),
            "bmatrix" => ("[", "]"),
            "Bmatrix" => ("{", "}"),
            "vmatrix" => ("|", "|"),
            "Vmatrix" => ("‖", "‖"),
            "cases" => ("{", "."),
            "rcases" => (".", "}"),
            _ => (".", "."),
        };
        let fenced = left != "." || right != ".";
        if fenced {
            self.out.push_str("<mrow>");
            self.fence(left, "prefix");
        }
        if name == "smallmatrix" {
            self.out.push_str("<mstyle scriptlevel=\"1\">");
        }
        // The preamble of `array`: how each column aligns and how many rules stand left of it, and the rules
        // right of the last.
        let mut columns: Vec<(Column, usize)> = Vec::new();
        let mut rules = 0;
        for column in &array.columns {
            if *column == Column::Rule {
                rules += 1;
            } else {
                columns.push((*column, rules));
                rules = 0;
            }
        }
        let trailing = rules;
        let border = |count: usize| if count > 1 { "0.18em double" } else { "0.06em solid" };
        self.out.push_str("<mtable>");
        let last_row = array.rows.len().saturating_sub(1);
        for (i, row) in array.rows.iter().enumerate() {
            self.out.push_str("<mtr>");
            for (j, cell) in row.iter().enumerate() {
                let mut style: Vec<String> = Vec::new();
                let align = match name {
                    "array" => columns.get(j).map_or(Column::Center, |c| c.0),
                    "cases" | "rcases" => Column::Left,
                    _ if aligned => {
                        if j % 2 == 0 {
                            Column::Right
                        } else {
                            Column::Left
                        }
                    }
                    _ => Column::Center,
                };
                match align {
                    Column::Left => style.push("text-align:left".into()),
                    Column::Right => style.push("text-align:right".into()),
                    _ => {}
                }
                if aligned {
                    style.push(if j % 2 == 0 { "padding-right:0" } else { "padding-left:0" }.into());
                }
                if let Some(&(_, before)) = columns.get(j).filter(|c| c.1 > 0) {
                    style.push(format!("border-left:{}", border(before)));
                }
                if trailing > 0 && name == "array" && j + 1 == columns.len() {
                    style.push(format!("border-right:{}", border(trailing)));
                }
                let above = array.lines.get(i).copied().unwrap_or(0) as usize;
                if above > 0 {
                    style.push(format!("border-top:{}", border(above)));
                }
                let below = array.lines.get(i + 1).copied().unwrap_or(0) as usize;
                if i == last_row && below > 0 {
                    style.push(format!("border-bottom:{}", border(below)));
                }
                if style.is_empty() {
                    self.out.push_str("<mtd>");
                } else {
                    self.out.push_str(&format!("<mtd style=\"{}\">", style.join(";")));
                }
                let cell_ctx = if display { ctx.with_level(Level::Display) } else { ctx.with_level(ctx.level.max(Level::Text)) };
                if display {
                    self.out.push_str("<mstyle displaystyle=\"true\" scriptlevel=\"0\">");
                }
                if aligned && j % 2 == 1 {
                    // So a relation that starts the cell is spaced as one between two atoms.
                    self.out.push_str("<mi></mi>");
                }
                self.row(cell, cell_ctx);
                if display {
                    self.out.push_str("</mstyle>");
                }
                self.out.push_str("</mtd>");
            }
            self.out.push_str("</mtr>");
        }
        self.out.push_str("</mtable>");
        if name == "smallmatrix" {
            self.out.push_str("</mstyle>");
        }
        if fenced {
            self.fence(right, "postfix");
            self.out.push_str("</mrow>");
        }
    }
}

/// A length in ems with at most four decimals and no trailing zeros.
fn number(value: f32) -> String {
    let text = format!("{value:.4}");
    let text = text.trim_end_matches('0').trim_end_matches('.');
    if text == "-0" {
        "0".to_string()
    } else {
        text.to_string()
    }
}
