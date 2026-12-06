//! TeX's mathematics read into a tree: atoms with the class TeX gives them, and what is built of them (scripts,
//! fractions, radicals, delimiters, accents, arrays). Spaces count only inside text; `%` starts a comment.

use std::ops::Range;

use super::symbols;
use super::MathError;

/// What an atom is to the space around it: TeX's classes, in the order of its spacing table.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Class {
    Ord,
    Op,
    Bin,
    Rel,
    Open,
    Close,
    Punct,
    Inner,
}

/// An alphabet letters and digits are drawn from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Variant {
    Normal,
    Italic,
    Bold,
    /// `\boldsymbol`: bold, italic where the letter is italic anyway.
    BoldItalic,
    Script,
    Fraktur,
    DoubleStruck,
    SansSerif,
    Monospace,
}

/// Where the limits of an operator go: above and below it in display style only (`\sum`), always (`\limits`), or
/// never (`\int`, `\nolimits`), where they are scripts.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Limits {
    Display,
    Always,
    Never,
}

/// TeX's styles, each with a cramped twin the layout keeps apart.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Level {
    Display,
    Text,
    Script,
    ScriptScript,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum FracKind {
    Frac,
    DFrac,
    TFrac,
    CFrac,
    Binom,
    DBinom,
    TBinom,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Accent {
    Hat,
    Check,
    Tilde,
    Acute,
    Grave,
    Dot,
    Ddot,
    Breve,
    Bar,
    Vec,
    Ring,
    WideHat,
    WideTilde,
    Overline,
    Underline,
    OverRightArrow,
    OverLeftArrow,
    OverBrace,
    UnderBrace,
}

/// A column of `array{…}`'s preamble.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Column {
    Left,
    Center,
    Right,
    /// `|`: a vertical rule.
    Rule,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Array {
    /// The environment's name; `lines` for a formula broken with `\\` outside any environment.
    pub env: &'static str,
    /// `array`'s preamble; empty for the others.
    pub columns: Vec<Column>,
    /// Rows of cells.
    pub rows: Vec<Vec<Vec<Node>>>,
    /// How many `\hline`s stand above each row, and below the last: one more than there are rows.
    pub lines: Vec<u8>,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Node {
    /// A symbol, or a run of digits.
    Atom { class: Class, text: String },
    /// `{…}`: a sub-formula that is one ordinary atom to what is around it.
    Group(Vec<Node>),
    /// `\mathbf{…}` and the like.
    Font { variant: Variant, body: Vec<Node> },
    /// `\mathbin{…}` and the like: a sub-formula with the class it is given.
    Classed { class: Class, body: Vec<Node> },
    /// Text with its spaces, as `\text{…}` holds it.
    Text { variant: Variant, text: String },
    Scripts { base: Box<Node>, sub: Option<Vec<Node>>, sup: Option<Vec<Node>> },
    /// A big operator (`symbol`) or a function name.
    Op { text: String, symbol: bool, limits: Limits },
    Frac { kind: FracKind, num: Vec<Node>, den: Vec<Node> },
    Sqrt { index: Option<Vec<Node>>, body: Vec<Node> },
    /// `\left … \right`, with any `\middle` among what they enclose. `.` is no delimiter.
    LeftRight { left: &'static str, right: &'static str, body: Vec<Node> },
    Middle(&'static str),
    /// `\big(` and the like: a delimiter of size 1 to 4, with the class `\bigl`, `\bigr`, `\bigm` give it.
    Big { size: u8, class: Class, delim: &'static str },
    Accent { accent: Accent, base: Vec<Node> },
    /// `\overset`, `\underset`, `\stackrel` (`rel`: a relation whatever its base).
    Stack { over: Option<Vec<Node>>, under: Option<Vec<Node>>, base: Vec<Node>, rel: bool },
    /// A space, in mu (eighteenths of an em).
    Space(f32),
    /// `\displaystyle` and the like, over what follows in the group.
    Style { level: Level, body: Vec<Node> },
    /// `\color` over what follows in the group, or `\textcolor` over its argument. None: a colour not known.
    Color { color: Option<u32>, body: Vec<Node> },
    Array(Box<Array>),
    Phantom(Vec<Node>),
    Boxed(Vec<Node>),
    /// `\tag{…}` (`\tag*` without parentheses), always the last node of a formula.
    Tag { body: Vec<Node>, parens: bool },
    /// A command this engine does not know, as written: drawn in red.
    Unknown(String),
}

/// How deeply groups may nest: past this a formula is refused rather than read at the risk of the stack.
const MAX_DEPTH: usize = 100;

/// Reads `tex`; `display` says whether it is a displayed formula, the only kind that may have a `\tag`.
pub(crate) fn parse(tex: &str, display: bool) -> Result<Vec<Node>, MathError> {
    let mut parser = Parser { tex, at: 0, depth: 0, bracket: false, tag: None };
    let mut lines = vec![parser.row()?];
    loop {
        let (token, range) = parser.next();
        match token {
            Token::End => break,
            Token::Cmd("\\" | "newline" | "cr") => {
                parser.skip_dimension();
                lines.push(parser.row()?);
            }
            Token::Char('}') => return Err(error("Unmatched }", range)),
            Token::Char('&') => return Err(error("& outside an array", range)),
            Token::Char('$') => return Err(error("$ inside mathematics", range)),
            Token::Char(_) => return Err(error("Unexpected ]", range)),
            Token::Cmd("right") => return Err(error("\\right without \\left", range)),
            Token::Cmd("middle") => return Err(error("\\middle outside \\left…\\right", range)),
            Token::Cmd("end") => return Err(error("\\end without \\begin", range)),
            Token::Cmd(_) => return Err(error("\\hline outside an array", range)),
        }
    }
    let mut nodes = if lines.len() == 1 {
        lines.pop().unwrap_or_default()
    } else {
        let count = lines.len();
        let rows = lines.into_iter().map(|line| vec![line]).collect();
        vec![Node::Array(Box::new(Array { env: "lines", columns: Vec::new(), rows, lines: vec![0; count + 1] }))]
    };
    if let Some((body, parens, range)) = parser.tag {
        if !display {
            return Err(error("\\tag works only in displayed formulas", range));
        }
        nodes.push(Node::Tag { body, parens });
    }
    Ok(nodes)
}

fn error(message: impl Into<String>, range: Range<usize>) -> MathError {
    MathError { message: message.into(), range }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Token<'a> {
    End,
    Char(char),
    /// A command's name without its backslash: letters, or the one character after it.
    Cmd(&'a str),
}

struct Parser<'a> {
    tex: &'a str,
    at: usize,
    depth: usize,
    /// Inside `\sqrt[…]`: a `]` ends the row.
    bracket: bool,
    tag: Option<(Vec<Node>, bool, Range<usize>)>,
}

impl<'a> Parser<'a> {
    // MARK: Tokens

    /// Skips spaces and comments.
    fn skip(&mut self) {
        let bytes = self.tex.as_bytes();
        while let Some(&byte) = bytes.get(self.at) {
            match byte {
                b' ' | b'\t' | b'\n' | b'\r' => self.at += 1,
                b'%' => {
                    while self.at < bytes.len() && bytes[self.at] != b'\n' {
                        self.at += 1;
                    }
                }
                _ => break,
            }
        }
    }

    fn token_at(&self, at: usize) -> (Token<'a>, Range<usize>) {
        let rest = &self.tex[at..];
        let Some(c) = rest.chars().next() else { return (Token::End, at..at) };
        if c != '\\' {
            return (Token::Char(c), at..at + c.len_utf8());
        }
        let letters = rest[1..].bytes().take_while(u8::is_ascii_alphabetic).count();
        if letters > 0 {
            return (Token::Cmd(&rest[1..1 + letters]), at..at + 1 + letters);
        }
        match rest[1..].chars().next() {
            Some(n) => (Token::Cmd(&rest[1..1 + n.len_utf8()]), at..at + 1 + n.len_utf8()),
            None => (Token::Cmd(""), at..at + 1),
        }
    }

    /// The next token past spaces and comments, without taking it.
    fn peek(&mut self) -> (Token<'a>, Range<usize>) {
        self.skip();
        self.token_at(self.at)
    }

    fn next(&mut self) -> (Token<'a>, Range<usize>) {
        let (token, range) = self.peek();
        self.at = range.end;
        (token, range)
    }

    /// One level deeper; refused past `MAX_DEPTH`.
    fn enter(&mut self) -> Result<(), MathError> {
        self.depth += 1;
        if self.depth > MAX_DEPTH {
            return Err(error("Formula nested too deeply", self.at..self.at));
        }
        Ok(())
    }

    // MARK: Rows

    /// Atoms up to the end of the group they are in: a closing brace, `&`, `\\`, `\end`, `\right`, `\middle`,
    /// `\hline`, a `$`, the end, or the `]` that closes `\sqrt[…]`. What ends them is left for the caller.
    fn row(&mut self) -> Result<Vec<Node>, MathError> {
        self.enter()?;
        let mut nodes = Vec::new();
        loop {
            let (token, range) = self.peek();
            match token {
                Token::End | Token::Char('}' | '&' | '$') => break,
                Token::Char(']') if self.bracket => break,
                Token::Cmd("\\" | "newline" | "cr" | "end" | "right" | "middle" | "hline") => break,
                Token::Char(c @ ('^' | '_')) => {
                    self.at = range.end;
                    self.script(&mut nodes, c == '^', range)?;
                }
                Token::Char('\'') => self.primes(&mut nodes, range)?,
                _ => {
                    if let Some(node) = self.atom(&mut nodes)? {
                        nodes.push(node);
                    }
                }
            }
        }
        self.depth -= 1;
        Ok(nodes)
    }

    /// The rest of a group whose `{` stood at `open`, with its `}`.
    fn group_rest(&mut self, open: Range<usize>) -> Result<Vec<Node>, MathError> {
        let bracket = std::mem::replace(&mut self.bracket, false);
        let body = self.row()?;
        self.bracket = bracket;
        match self.next() {
            (Token::Char('}'), _) => Ok(body),
            _ => Err(error("Missing } for this {", open)),
        }
    }

    /// A command's argument: a group, or the one token that follows (which may be a command with arguments of
    /// its own, so this counts as a level of nesting).
    fn argument(&mut self, of: &Range<usize>) -> Result<Vec<Node>, MathError> {
        self.enter()?;
        let argument = self.argument_inside(of);
        self.depth -= 1;
        argument
    }

    fn argument_inside(&mut self, of: &Range<usize>) -> Result<Vec<Node>, MathError> {
        let (token, range) = self.peek();
        match token {
            Token::Char('{') => {
                self.at = range.end;
                self.group_rest(range)
            }
            Token::End
            | Token::Char('}' | '&' | '$' | '^' | '_')
            | Token::Cmd("\\" | "newline" | "cr" | "end" | "right" | "middle" | "hline") => Err(self.missing(of)),
            Token::Char(']') if self.bracket => Err(self.missing(of)),
            Token::Char(c) if c.is_ascii_digit() => {
                self.at = range.end;
                Ok(vec![Node::Atom { class: Class::Ord, text: c.to_string() }])
            }
            _ => {
                let mut nodes = Vec::new();
                if let Some(node) = self.atom(&mut nodes)? {
                    nodes.push(node);
                }
                Ok(nodes)
            }
        }
    }

    fn missing(&self, of: &Range<usize>) -> MathError {
        error(format!("Missing argument for {}", &self.tex[of.clone()]), of.clone())
    }

    /// A `^` or `_` and its argument, put on the last atom.
    fn script(&mut self, nodes: &mut Vec<Node>, sup: bool, at: Range<usize>) -> Result<(), MathError> {
        let argument = self.argument(&at)?;
        let (base, mut sub_nodes, mut sup_nodes) = match nodes.pop() {
            Some(Node::Scripts { base, sub, sup }) => (base, sub, sup),
            Some(other) => (Box::new(other), None, None),
            None => (Box::new(Node::Group(Vec::new())), None, None),
        };
        let slot = if sup { &mut sup_nodes } else { &mut sub_nodes };
        if slot.is_some() {
            return Err(error(if sup { "Double superscript" } else { "Double subscript" }, at));
        }
        *slot = Some(argument);
        nodes.push(Node::Scripts { base, sub: sub_nodes, sup: sup_nodes });
        Ok(())
    }

    /// `'`s: primes in the superscript of the last atom, with what a `^` right after them adds.
    fn primes(&mut self, nodes: &mut Vec<Node>, at: Range<usize>) -> Result<(), MathError> {
        let mut primes = Vec::new();
        while let (Token::Char('\''), range) = self.peek() {
            self.at = range.end;
            primes.push(Node::Atom { class: Class::Ord, text: "′".into() });
        }
        if let (Token::Char('^'), range) = self.peek() {
            self.at = range.end;
            primes.extend(self.argument(&range)?);
        }
        let (base, sub) = match nodes.pop() {
            Some(Node::Scripts { sup: Some(_), .. }) => return Err(error("Double superscript", at)),
            Some(Node::Scripts { base, sub, sup: None }) => (base, sub),
            Some(other) => (Box::new(other), None),
            None => (Box::new(Node::Group(Vec::new())), None),
        };
        nodes.push(Node::Scripts { base, sub, sup: Some(primes) });
        Ok(())
    }

    /// The next atom, or None for what only changes the atoms before it (`\limits`, `\tag`).
    fn atom(&mut self, nodes: &mut [Node]) -> Result<Option<Node>, MathError> {
        let (token, range) = self.next();
        match token {
            Token::Char('{') => Ok(Some(Node::Group(self.group_rest(range)?))),
            Token::Char('~') => Ok(Some(Node::Space(symbols::NBSP_MU))),
            Token::Char(c) if c.is_ascii_digit() => {
                // A number is one atom: digits, and a point between them.
                let bytes = self.tex.as_bytes();
                let mut end = range.end;
                while end < bytes.len() {
                    if bytes[end].is_ascii_digit() || (bytes[end] == b'.' && bytes.get(end + 1).is_some_and(u8::is_ascii_digit)) {
                        end += 1;
                    } else {
                        break;
                    }
                }
                self.at = end;
                Ok(Some(Node::Atom { class: Class::Ord, text: self.tex[range.start..end].to_string() }))
            }
            Token::Char(c) => {
                if let Some((text, limits)) = symbols::operator_char(c) {
                    let limits = if limits { Limits::Display } else { Limits::Never };
                    return Ok(Some(Node::Op { text: text.to_string(), symbol: true, limits }));
                }
                let (text, class) = symbols::character(c);
                Ok(Some(Node::Atom { class, text }))
            }
            Token::Cmd(name) => self.command(name, range, nodes),
            Token::End => Ok(None),
        }
    }

    // MARK: Commands

    fn command(&mut self, name: &'a str, at: Range<usize>, nodes: &mut [Node]) -> Result<Option<Node>, MathError> {
        if let Some((text, class)) = symbols::symbol(name) {
            return Ok(Some(Node::Atom { class, text: text.to_string() }));
        }
        if let Some((text, limits)) = symbols::operator(name) {
            let limits = if limits { Limits::Display } else { Limits::Never };
            return Ok(Some(Node::Op { text: text.to_string(), symbol: true, limits }));
        }
        if let Some((text, limits)) = symbols::function(name) {
            let limits = if limits { Limits::Display } else { Limits::Never };
            return Ok(Some(Node::Op { text: text.to_string(), symbol: false, limits }));
        }
        if let Some(mu) = symbols::space(name) {
            return Ok(Some(Node::Space(mu)));
        }
        if let Some(accent) = symbols::accent(name) {
            return Ok(Some(Node::Accent { accent, base: self.argument(&at)? }));
        }
        if let Some(variant) = symbols::font(name) {
            return Ok(Some(Node::Font { variant, body: self.argument(&at)? }));
        }
        if let Some(variant) = symbols::font_switch(name) {
            return Ok(Some(Node::Font { variant, body: self.row()? }));
        }
        if let Some(variant) = symbols::text_font(name) {
            let mut pieces = Vec::new();
            self.text_argument(variant, &at, &mut pieces)?;
            return Ok(Some(if pieces.len() == 1 { pieces.remove(0) } else { Node::Group(pieces) }));
        }
        if let Some(class) = symbols::class_command(name) {
            return Ok(Some(Node::Classed { class, body: self.argument(&at)? }));
        }
        if let Some(level) = symbols::style(name) {
            return Ok(Some(Node::Style { level, body: self.row()? }));
        }
        if let Some((size, class)) = symbols::big(name) {
            let delim = self.delimiter(&at)?;
            return Ok(Some(Node::Big { size, class, delim }));
        }
        if let Some(kind) = symbols::fraction(name) {
            let num = self.argument(&at)?;
            let den = self.argument(&at)?;
            return Ok(Some(Node::Frac { kind, num, den }));
        }
        match name {
            "sqrt" => {
                let index = match self.peek() {
                    (Token::Char('['), open) => {
                        self.at = open.end;
                        let bracket = std::mem::replace(&mut self.bracket, true);
                        let index = self.row()?;
                        self.bracket = bracket;
                        match self.next() {
                            (Token::Char(']'), _) => Some(index),
                            _ => return Err(error("Missing ] for this [", open)),
                        }
                    }
                    _ => None,
                };
                Ok(Some(Node::Sqrt { index, body: self.argument(&at)? }))
            }
            "left" => self.left_right(at).map(Some),
            "begin" => self.environment(at).map(Some),
            "operatorname" => {
                let limits = if self.star() { Limits::Display } else { Limits::Never };
                let body = self.argument(&at)?;
                let mut text = String::new();
                plain_text(&body, &mut text);
                Ok(Some(Node::Op { text, symbol: false, limits }))
            }
            "limits" | "nolimits" | "displaylimits" => {
                if let Some(Node::Op { limits, .. }) = nodes.last_mut() {
                    *limits = match name {
                        "limits" => Limits::Always,
                        "nolimits" => Limits::Never,
                        _ => Limits::Display,
                    };
                }
                Ok(None)
            }
            "not" => Ok(Some(self.negation())),
            "overset" | "underset" | "stackrel" => {
                let first = self.argument(&at)?;
                let base = self.argument(&at)?;
                let (over, under) = if name == "underset" { (None, Some(first)) } else { (Some(first), None) };
                Ok(Some(Node::Stack { over, under, base, rel: name == "stackrel" }))
            }
            "color" => {
                let color = self.color(&at)?;
                Ok(Some(Node::Color { color, body: self.row()? }))
            }
            "textcolor" => {
                let color = self.color(&at)?;
                Ok(Some(Node::Color { color, body: self.argument(&at)? }))
            }
            "boxed" => Ok(Some(Node::Boxed(self.argument(&at)?))),
            "phantom" => Ok(Some(Node::Phantom(self.argument(&at)?))),
            "tag" => {
                let parens = !self.star();
                let mut body = Vec::new();
                self.text_argument(Variant::Normal, &at, &mut body)?;
                if self.tag.is_some() {
                    return Err(error("Only one \\tag in a formula", at));
                }
                self.tag = Some((body, parens, at));
                Ok(None)
            }
            _ => Ok(Some(Node::Unknown(format!("\\{name}")))),
        }
    }

    /// Takes a `*` right after a command.
    fn star(&mut self) -> bool {
        match self.peek() {
            (Token::Char('*'), range) => {
                self.at = range.end;
                true
            }
            _ => false,
        }
    }

    /// What follows `\left`, `\right`, `\middle` or `\big` (the command at `of`).
    fn delimiter(&mut self, of: &Range<usize>) -> Result<&'static str, MathError> {
        let (token, range) = self.peek();
        let found = match token {
            Token::Char(c) => symbols::delimiter_char(c),
            Token::Cmd(name) => symbols::delimiter_command(name),
            Token::End => None,
        };
        match found {
            Some(delim) => {
                self.at = range.end;
                Ok(delim)
            }
            None => Err(error(format!("Missing delimiter after {}", &self.tex[of.clone()]), of.clone())),
        }
    }

    /// `\left` (at `at`) to its `\right`, with the `\middle`s between.
    fn left_right(&mut self, at: Range<usize>) -> Result<Node, MathError> {
        let left = self.delimiter(&at)?;
        let bracket = std::mem::replace(&mut self.bracket, false);
        let mut body = self.row()?;
        loop {
            match self.next() {
                (Token::Cmd("middle"), range) => {
                    body.push(Node::Middle(self.delimiter(&range)?));
                    body.extend(self.row()?);
                }
                (Token::Cmd("right"), range) => {
                    let right = self.delimiter(&range)?;
                    self.bracket = bracket;
                    return Ok(Node::LeftRight { left, right, body });
                }
                _ => return Err(error("Missing \\right for this \\left", at)),
            }
        }
    }

    /// `\not` and the relation it negates: the negated symbol where there is one, else the symbol struck through.
    fn negation(&mut self) -> Node {
        let (token, range) = self.peek();
        let found = match token {
            Token::Char(c) if !"{}&$^_\\".contains(c) => Some(symbols::character(c)),
            Token::Cmd(name) => symbols::symbol(name).map(|(text, class)| (text.to_string(), class)),
            _ => None,
        };
        match found {
            Some((text, class)) => {
                self.at = range.end;
                Node::Atom { class, text: symbols::negated(&text) }
            }
            None => Node::Atom { class: Class::Rel, text: "\u{338}".into() },
        }
    }

    /// The text of a `{…}` argument as written, for names (`\begin{…}`) and colours.
    fn word(&mut self, of: &Range<usize>) -> Result<&'a str, MathError> {
        match self.peek() {
            (Token::Char('{'), open) => {
                let start = open.end;
                match self.tex[start..].find('}') {
                    Some(length) => {
                        self.at = start + length + 1;
                        Ok(self.tex[start..start + length].trim())
                    }
                    None => Err(error("Missing } for this {", open)),
                }
            }
            _ => Err(self.missing(of)),
        }
    }

    fn color(&mut self, of: &Range<usize>) -> Result<Option<u32>, MathError> {
        Ok(symbols::color(self.word(of)?))
    }

    /// Skips the `[…]` a `\\` may have, a gap this layout leaves out.
    fn skip_dimension(&mut self) {
        if let (Token::Char('['), open) = self.peek() {
            if let Some(length) = self.tex[open.end..].find(']') {
                self.at = open.end + length + 1;
            }
        }
    }

    // MARK: Environments

    fn environment(&mut self, at: Range<usize>) -> Result<Node, MathError> {
        let name = self.word(&at)?;
        let Some(env) = symbols::environment(name) else {
            return Err(error(format!("Unknown environment {name}"), at.start..self.at));
        };
        let columns = if env == "array" {
            self.word(&at)?
                .chars()
                .filter_map(|c| match c {
                    'l' => Some(Column::Left),
                    'c' => Some(Column::Center),
                    'r' => Some(Column::Right),
                    '|' | ':' => Some(Column::Rule),
                    _ => None,
                })
                .collect()
        } else {
            Vec::new()
        };
        let bracket = std::mem::replace(&mut self.bracket, false);
        let mut rows: Vec<Vec<Vec<Node>>> = Vec::new();
        let mut lines: Vec<u8> = vec![0];
        let mut row: Vec<Vec<Node>> = Vec::new();
        loop {
            if row.is_empty() {
                while let (Token::Cmd("hline"), range) = self.peek() {
                    self.at = range.end;
                    if let Some(count) = lines.last_mut() {
                        *count = count.saturating_add(1);
                    }
                }
            }
            row.push(self.row()?);
            match self.next() {
                (Token::Char('&'), _) => {}
                (Token::Cmd("\\" | "newline" | "cr"), _) => {
                    self.skip_dimension();
                    rows.push(std::mem::take(&mut row));
                    lines.push(0);
                }
                (Token::Cmd("end"), range) => {
                    let end = self.word(&range)?;
                    if end != name {
                        return Err(error(format!("\\begin{{{name}}} ended by \\end{{{end}}}"), range.start..self.at));
                    }
                    // A `\\` before `\end` makes no row of its own.
                    let empty = row.len() == 1 && row[0].is_empty();
                    if !(empty && !rows.is_empty()) {
                        rows.push(row);
                        lines.push(0);
                    }
                    break;
                }
                (Token::Cmd("hline"), range) => return Err(error("\\hline must start a row", range)),
                _ => return Err(error(format!("Missing \\end{{{name}}}"), at)),
            }
        }
        self.bracket = bracket;
        Ok(Node::Array(Box::new(Array { env, columns, rows, lines })))
    }

    // MARK: Text

    /// The argument of `\text` and the like: a group read as text, or one character.
    fn text_argument(&mut self, variant: Variant, of: &Range<usize>, out: &mut Vec<Node>) -> Result<(), MathError> {
        match self.peek() {
            (Token::Char('{'), open) => {
                self.at = open.end;
                self.text_group(variant, open, out)
            }
            (Token::Char(c), range) if !"}&$^_".contains(c) => {
                self.at = range.end;
                out.push(Node::Text { variant, text: c.to_string() });
                Ok(())
            }
            _ => Err(self.missing(of)),
        }
    }

    /// Text up to the `}` that closes the `{` at `open`: runs of text with their spaces (each run of them one
    /// space), and the mathematics between `$`s.
    fn text_group(&mut self, variant: Variant, open: Range<usize>, out: &mut Vec<Node>) -> Result<(), MathError> {
        self.enter()?;
        let mut text = String::new();
        let flush = |text: &mut String, out: &mut Vec<Node>| {
            if !text.is_empty() {
                out.push(Node::Text { variant, text: std::mem::take(text) });
            }
        };
        loop {
            let Some(c) = self.tex[self.at..].chars().next() else { return Err(error("Missing } for this {", open)) };
            match c {
                '}' => {
                    self.at += 1;
                    flush(&mut text, out);
                    self.depth -= 1;
                    return Ok(());
                }
                '{' => {
                    flush(&mut text, out);
                    let inner = self.at..self.at + 1;
                    self.at += 1;
                    self.text_group(variant, inner, out)?;
                }
                '$' => {
                    flush(&mut text, out);
                    let dollar = self.at..self.at + 1;
                    self.at += 1;
                    let bracket = std::mem::replace(&mut self.bracket, false);
                    out.extend(self.row()?);
                    self.bracket = bracket;
                    match self.next() {
                        (Token::Char('$'), _) => {}
                        _ => return Err(error("Missing $ for this $", dollar)),
                    }
                }
                '%' => {
                    while self.at < self.tex.len() && self.tex.as_bytes()[self.at] != b'\n' {
                        self.at += 1;
                    }
                }
                '\\' => {
                    let (token, range) = self.token_at(self.at);
                    self.at = range.end;
                    let Token::Cmd(name) = token else { continue };
                    if let Some(inner) = symbols::text_font(name) {
                        flush(&mut text, out);
                        self.text_argument(inner, &range, out)?;
                        continue;
                    }
                    match name {
                        "$" | "%" | "&" | "#" | "_" | "{" | "}" => text.push_str(name),
                        " " => text.push(' '),
                        "textbackslash" => text.push('\\'),
                        "ldots" | "dots" | "textellipsis" => text.push('…'),
                        "\\" | "newline" => {}
                        _ => match symbols::space(name) {
                            Some(mu) => {
                                flush(&mut text, out);
                                out.push(Node::Space(mu));
                            }
                            None => {
                                flush(&mut text, out);
                                out.push(Node::Unknown(format!("\\{name}")));
                            }
                        },
                    }
                    // Spaces after a command's name are not text.
                    if name.bytes().all(|b| b.is_ascii_alphabetic()) {
                        while self.tex.as_bytes().get(self.at).is_some_and(|b| b.is_ascii_whitespace()) {
                            self.at += 1;
                        }
                    }
                }
                '~' => {
                    self.at += 1;
                    text.push('\u{a0}');
                }
                '-' => {
                    let dashes = self.tex[self.at..].bytes().take(3).take_while(|&b| b == b'-').count();
                    self.at += dashes;
                    text.push(match dashes {
                        3 => '—',
                        2 => '–',
                        _ => '-',
                    });
                }
                c if c.is_whitespace() => {
                    self.at += c.len_utf8();
                    if !text.ends_with(' ') {
                        text.push(' ');
                    }
                }
                c => {
                    self.at += c.len_utf8();
                    text.push(c);
                }
            }
        }
    }
}

/// The text of what `\operatorname{…}` holds.
fn plain_text(nodes: &[Node], out: &mut String) {
    for node in nodes {
        match node {
            Node::Atom { text, .. } | Node::Text { text, .. } => out.push_str(match text.as_str() {
                "−" => "-",
                "∗" => "*",
                text => text,
            }),
            Node::Group(body) | Node::Font { body, .. } | Node::Classed { body, .. } => plain_text(body, out),
            Node::Space(_) => out.push(' '),
            _ => {}
        }
    }
}
