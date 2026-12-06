//! The tree set as TeX sets it: atoms in four styles with TeX's spaces between their classes, scripts shifted by
//! TeX's rules, fractions on the math axis, radicals and delimiters drawn to the size of what they hold, big
//! operators with limits, accents, and arrays with aligned columns. Dimensions are points, y grows downwards from
//! the baseline, and a box reaches from `-height` to `depth`.

use std::collections::HashMap;

use super::parse::{Accent, Array, Class, Column, FracKind, Level, Limits, Node, Variant};
use super::{shapes, symbols};
use super::{MathFont, MathItem, MathLayout, MathMeasure, MathMetrics};

// MARK: - Dimensions
// In ems of the style they are used in; STIX Two Math's MATH table where it has the value, TeX's otherwise.

/// Scripts, and scripts of scripts, as a fraction of the size of the text they are on.
const SCRIPT_SCALE: f32 = 0.7;
const SCRIPT_SCRIPT_SCALE: f32 = 0.5;
/// The math axis: the middle of `+` and `−`, where fraction bars and delimiters are centred.
const AXIS_HEIGHT: f32 = 0.258;
/// The height accents are made to sit over: an accent over anything taller moves up by the difference.
const ACCENT_BASE_HEIGHT: f32 = 0.48;
/// Between an accent and what it stands over.
const ACCENT_GAP: f32 = 0.05;

const SUP_SHIFT_UP: f32 = 0.36;
const SUP_SHIFT_UP_CRAMPED: f32 = 0.252;
const SUP_BOTTOM_MIN: f32 = 0.12;
const SUP_DROP_MAX: f32 = 0.23;
const SUB_SHIFT_DOWN: f32 = 0.21;
const SUB_TOP_MAX: f32 = 0.368;
const SUB_DROP_MIN: f32 = 0.16;
const SUB_SUP_GAP_MIN: f32 = 0.15;
const SUP_BOTTOM_MAX_WITH_SUB: f32 = 0.38;
const SPACE_AFTER_SCRIPT: f32 = 0.04;
/// How far a prime sinks in its superscript: the character is drawn high, for use on the baseline.
const PRIME_DROP: f32 = 0.18;

/// TeX's `\big` to `\Bigg`.
const BIG_SIZES: [f32; 4] = [1.2, 1.8, 2.4, 3.0];
/// TeX's rule for `\left` and `\right`: they cover 0.901 of what they enclose, and fall short by at most 0.5 em.
const DELIMITER_FACTOR: f32 = 0.901;
const DELIMITER_SHORTFALL: f32 = 0.5;
/// The space a fraction keeps on each side where there is no delimiter.
const NULL_DELIMITER: f32 = 0.12;

/// Fractions in text style follow TeX's proportions (the font's own would set them as high as displayed ones).
const FRAC_NUM_SHIFT: f32 = 0.42;
const FRAC_DEN_SHIFT: f32 = 0.36;
const FRAC_NUM_SHIFT_DISPLAY: f32 = 0.64;
const FRAC_DEN_SHIFT_DISPLAY: f32 = 0.64;
const FRAC_GAP: f32 = 0.068;
const FRAC_GAP_DISPLAY: f32 = 0.15;
const RULE: f32 = 0.068;
/// `\binom` and the like: a fraction without a bar.
const STACK_TOP_SHIFT: f32 = 0.47;
const STACK_BOTTOM_SHIFT: f32 = 0.385;
const STACK_TOP_SHIFT_DISPLAY: f32 = 0.78;
const STACK_BOTTOM_SHIFT_DISPLAY: f32 = 0.69;
const STACK_GAP: f32 = 0.15;
const STACK_GAP_DISPLAY: f32 = 0.3;
/// The strut `\cfrac` puts in its numerators.
const CFRAC_STRUT_HEIGHT: f32 = 0.85;
const CFRAC_STRUT_DEPTH: f32 = 0.35;

const RADICAL_GAP: f32 = 0.085;
const RADICAL_GAP_DISPLAY: f32 = 0.17;
const RADICAL_RULE: f32 = 0.068;
const RADICAL_EXTRA_ASCENDER: f32 = 0.078;
const RADICAL_KERN_BEFORE_DEGREE: f32 = 0.065;
const RADICAL_KERN_AFTER_DEGREE: f32 = -0.335;
const RADICAL_DEGREE_RAISE: f32 = 0.55;
/// The smallest radical sign, foot to bar.
const SURD_MIN_HEIGHT: f32 = 1.08;

const OVERBAR_GAP: f32 = 0.13;
const OVERBAR_EXTRA: f32 = 0.068;
/// Between a wide brace or arrow and what it stands over, and between a brace and its label.
const WIDE_GAP: f32 = 0.1;

/// Big operators in display style, as a multiple of their size in text.
const DISPLAY_OPERATOR_SCALE: f32 = 1.4;
/// Displayed integrals are drawn this tall, twice the face's own, as TeX's are.
const DISPLAY_INTEGRAL_HEIGHT: f32 = 2.22;
/// How far an integral in text leans: its superscript sits that much right of its subscript.
const INTEGRAL_ITALIC: f32 = 0.23;
const UPPER_LIMIT_GAP_MIN: f32 = 0.135;
const UPPER_LIMIT_RISE_MIN: f32 = 0.3;
const LOWER_LIMIT_GAP_MIN: f32 = 0.135;
const LOWER_LIMIT_DROP_MIN: f32 = 0.67;
/// TeX's space above upper and below lower limits.
const LIMIT_EXTRA: f32 = 0.1;

/// Rows of an array are this far apart, baseline to baseline at the least, and as tall and deep as 0.7 and 0.3 of it.
const ARRAY_SKIP: f32 = 1.2;
/// Half the space between columns of an array.
const COLUMN_SEP: f32 = 0.5;
const SMALL_COLUMN_SEP: f32 = 0.2778;
/// The extra depth rows of `aligned` and `gathered` have.
const JOT: f32 = 0.3;
/// Between the column pairs of `aligned`, and the columns of `cases`.
const ALIGN_SEP: f32 = 1.0;
const ARRAY_RULE: f32 = 0.05;
const DOUBLE_RULE_SEP: f32 = 0.2;

/// `\boxed`: the space inside the frame and the frame's thickness.
const BOX_SEP: f32 = 0.3;
const BOX_RULE: f32 = 0.05;

/// TeX's thin, medium and thick spaces, in mu.
const THIN_MU: f32 = 3.0;
const MEDIUM_MU: f32 = 4.0;
const THICK_MU: f32 = 5.0;
/// TeX's spaces between classes (rows: the left atom's, columns: the right's, both in `Class` order): 1 thin,
/// 2 medium, 3 thick; negative where TeX leaves the space out in scripts.
const SPACING: [[i8; 8]; 8] = [
    [0, 1, -2, -3, 0, 0, 0, -1],
    [1, 1, 0, -3, 0, 0, 0, -1],
    [-2, -2, 0, 0, -2, 0, 0, -2],
    [-3, -3, 0, 0, -3, 0, 0, -3],
    [0, 0, 0, 0, 0, 0, 0, 0],
    [0, 1, -2, -3, 0, 0, 0, -1],
    [-1, -1, 0, -1, -1, -1, -1, -1],
    [-1, 1, -2, -3, -1, 0, -1, -1],
];

/// What an unknown command is drawn in, as KaTeX draws one.
const ERROR_COLOR: u32 = 0xCC0000;

// MARK: - Boxes

/// A laid-out piece: its size about its baseline, what it draws (placed from its baseline's left end), and what
/// the pieces around it need to know of it.
#[derive(Clone, Debug, Default)]
struct Bx {
    width: f32,
    height: f32,
    depth: f32,
    items: Vec<MathItem>,
    /// How far the last glyph leans out past its advance: a superscript after it moves right by as much.
    italic: f32,
    /// How far right of its middle an accent over it is centred (the top of a slanted letter is right of its middle).
    skew: f32,
    /// One glyph: scripts on it keep TeX's default shifts.
    glyph: bool,
}

impl Bx {
    fn sized(width: f32, height: f32, depth: f32) -> Bx {
        Bx { width, height, depth, ..Bx::default() }
    }

    /// Adds what `other` draws, moved by `dx`, `dy`.
    fn put(&mut self, other: Bx, dx: f32, dy: f32) {
        let mut items = other.items;
        if dx != 0.0 || dy != 0.0 {
            items.iter_mut().for_each(|item| item.shift(dx, dy));
        }
        self.items.extend(items);
    }

    fn rule(&mut self, x: f32, y: f32, w: f32, h: f32, color: Option<u32>) {
        self.items.push(MathItem::Rule { x, y, w, h, color });
    }
}

/// Where a piece is set and what of the formula around it carries over.
#[derive(Clone, Copy, Debug)]
struct Env {
    level: Level,
    cramped: bool,
    variant: Option<Variant>,
    color: Option<u32>,
    /// How tall `\middle` delimiters are in the `\left…\right` being set, once that is known.
    middle: f32,
}

impl Env {
    fn scale(self) -> f32 {
        match self.level {
            Level::Display | Level::Text => 1.0,
            Level::Script => SCRIPT_SCALE,
            Level::ScriptScript => SCRIPT_SCRIPT_SCALE,
        }
    }

    fn with_level(self, level: Level) -> Env {
        Env { level, cramped: false, ..self }
    }

    fn sup(self) -> Env {
        let level = if self.level <= Level::Text { Level::Script } else { Level::ScriptScript };
        Env { level, ..self }
    }

    fn sub(self) -> Env {
        Env { cramped: true, ..self.sup() }
    }

    fn num(self) -> Env {
        let level = match self.level {
            Level::Display => Level::Text,
            Level::Text => Level::Script,
            _ => Level::ScriptScript,
        };
        Env { level, ..self }
    }

    fn den(self) -> Env {
        Env { cramped: true, ..self.num() }
    }

    fn cramp(self) -> Env {
        Env { cramped: true, ..self }
    }
}

/// A piece of a row before the spaces between atoms are known.
enum Piece {
    Atom(Bx, Class, Env),
    Kern(f32),
}

struct Setter<'m> {
    measure: &'m mut dyn MathMeasure,
    /// Points per em in display and text style.
    size: f32,
    alphanumerics: bool,
    measured: HashMap<(String, MathFont, u32), MathMetrics>,
}

pub(crate) fn layout(nodes: &[Node], display: bool, size: f32, measure: &mut dyn MathMeasure) -> MathLayout {
    let size = if size.is_finite() && size > 0.0 { size } else { 1.0 };
    let alphanumerics = measure.has_math_alphanumerics();
    let mut setter = Setter { measure, size, alphanumerics, measured: HashMap::new() };
    let env = Env { level: if display { Level::Display } else { Level::Text }, cramped: false, variant: None, color: None, middle: 0.0 };
    let (body, tag) = match nodes.split_last() {
        Some((Node::Tag { body, parens }, rest)) => (rest, Some((body, *parens))),
        _ => (nodes, None),
    };
    let formula = setter.row(body, env);
    let tag = tag.map(|(body, parens)| Box::new(finish(setter.tag(body, parens, env.with_level(Level::Text)))));
    MathLayout { tag, ..finish(formula) }
}

fn finish(b: Bx) -> MathLayout {
    let sane = |v: f32| if v.is_finite() { v.max(0.0) } else { 0.0 };
    MathLayout { width: sane(b.width), ascent: sane(b.height), descent: sane(b.depth), items: b.items, tag: None }
}

impl Setter<'_> {
    fn em(&self, env: Env) -> f32 {
        self.size * env.scale()
    }

    fn metrics(&mut self, text: &str, font: MathFont, size: f32) -> MathMetrics {
        let key = (text.to_string(), font, size.to_bits());
        if let Some(found) = self.measured.get(&key) {
            return *found;
        }
        let m = self.measure.measure(text, font, size);
        let sane = |v: f32| if v.is_finite() { v.max(0.0) } else { 0.0 };
        let m = MathMetrics { width: sane(m.width), ascent: sane(m.ascent), descent: sane(m.descent) };
        self.measured.insert(key, m);
        m
    }

    // MARK: Rows

    fn row(&mut self, nodes: &[Node], env: Env) -> Bx {
        let mut pieces = Vec::new();
        self.collect(nodes, env, &mut pieces);
        self.join(pieces)
    }

    /// The pieces of `nodes`, with colour and style changes opened up: they are no atoms of their own.
    fn collect(&mut self, nodes: &[Node], env: Env, out: &mut Vec<Piece>) {
        for node in nodes {
            match node {
                Node::Color { color, body } => self.collect(body, Env { color: color.or(env.color), ..env }, out),
                Node::Style { level, body } => self.collect(body, env.with_level(*level), out),
                Node::Space(mu) => out.push(Piece::Kern(mu * self.em(env) / 18.0)),
                Node::Tag { .. } => {}
                _ => {
                    let (b, class) = self.node(node, env);
                    out.push(Piece::Atom(b, class, env));
                }
            }
        }
    }

    /// Pieces set side by side, with TeX's spaces between their classes.
    fn join(&mut self, mut pieces: Vec<Piece>) -> Bx {
        // A binary operator with nothing to work on is an ordinary atom (TeX's rules 5 and 6).
        let atoms: Vec<usize> = (0..pieces.len()).filter(|&i| matches!(pieces[i], Piece::Atom(..))).collect();
        let class_at = |pieces: &[Piece], i: usize| match &pieces[i] {
            Piece::Atom(_, class, _) => *class,
            Piece::Kern(_) => Class::Ord,
        };
        for k in 0..atoms.len() {
            if class_at(&pieces, atoms[k]) != Class::Bin {
                continue;
            }
            let before = k.checked_sub(1).map(|j| class_at(&pieces, atoms[j]));
            let after = atoms.get(k + 1).map(|&j| class_at(&pieces, j));
            let lone = matches!(before, None | Some(Class::Bin | Class::Op | Class::Rel | Class::Open | Class::Punct))
                || matches!(after, None | Some(Class::Rel | Class::Close | Class::Punct));
            if lone {
                if let Piece::Atom(_, class, _) = &mut pieces[atoms[k]] {
                    *class = Class::Ord;
                }
            }
        }
        let single = atoms.len() == 1 && pieces.len() == 1;
        let mut out = Bx::default();
        let mut x = 0.0;
        let mut previous: Option<Class> = None;
        let mut italic = 0.0;
        for piece in pieces {
            match piece {
                Piece::Kern(w) => {
                    x += w;
                    italic = 0.0;
                }
                Piece::Atom(b, class, env) => {
                    if let Some(left) = previous {
                        x += self.space(left, class, env);
                    }
                    out.height = out.height.max(b.height);
                    out.depth = out.depth.max(b.depth);
                    italic = b.italic;
                    if single {
                        out.skew = b.skew;
                        out.glyph = b.glyph;
                    }
                    let width = b.width;
                    out.put(b, x, 0.0);
                    x += width;
                    previous = Some(class);
                }
            }
        }
        out.width = x;
        out.italic = italic;
        out
    }

    fn space(&self, left: Class, right: Class, env: Env) -> f32 {
        let code = SPACING[left as usize][right as usize];
        if code == 0 || (code < 0 && env.level >= Level::Script) {
            return 0.0;
        }
        let mu = [0.0, THIN_MU, MEDIUM_MU, THICK_MU][code.unsigned_abs() as usize];
        mu * self.em(env) / 18.0
    }

    fn node(&mut self, node: &Node, env: Env) -> (Bx, Class) {
        match node {
            Node::Atom { class, text } => (self.atom(text, env), *class),
            Node::Group(body) => (self.row(body, env), Class::Ord),
            Node::Font { variant, body } => (self.row(body, Env { variant: Some(*variant), ..env }), Class::Ord),
            Node::Classed { class, body } => (self.row(body, env), *class),
            Node::Text { variant, text } => (self.text(text, *variant, env), Class::Ord),
            Node::Scripts { base, sub, sup } => self.scripts(base, sub.as_deref(), sup.as_deref(), env),
            Node::Op { text, symbol: true, .. } => (self.big_operator(text, env), Class::Op),
            Node::Op { text, .. } => {
                let mut b = self.glyphs(text, text, MathFont::Math, false, self.em(env), env.color);
                b.glyph = false;
                (b, Class::Op)
            }
            Node::Frac { kind, num, den } => (self.fraction(*kind, num, den, env), Class::Ord),
            Node::Sqrt { index, body } => (self.radical(index.as_deref(), body, env), Class::Ord),
            Node::LeftRight { left, right, body } => (self.left_right(left, right, body, env), Class::Inner),
            Node::Middle(delim) => {
                let b = if env.middle > 0.0 { self.delimiter(delim, env.middle, env) } else { Bx::default() };
                (b, Class::Ord)
            }
            Node::Big { size, class, delim } => {
                let height = BIG_SIZES[(*size as usize).clamp(1, 4) - 1] * self.em(env);
                (self.delimiter(delim, height, env), *class)
            }
            Node::Accent { accent, base } => (self.accent(*accent, base, env), Class::Ord),
            Node::Stack { over, under, base, rel } => self.stack(over.as_deref(), under.as_deref(), base, *rel, env),
            Node::Array(array) => {
                let fenced = matches!(array.env, "pmatrix" | "bmatrix" | "Bmatrix" | "vmatrix" | "Vmatrix" | "cases" | "rcases");
                (self.array(array, env), if fenced { Class::Inner } else { Class::Ord })
            }
            Node::Phantom(body) => {
                let b = self.row(body, env);
                (Bx::sized(b.width, b.height, b.depth), Class::Ord)
            }
            Node::Boxed(body) => (self.boxed(body, env), Class::Ord),
            Node::Unknown(name) => {
                let mut b = self.glyphs(name, name, MathFont::Math, false, self.em(env), Some(ERROR_COLOR));
                b.glyph = false;
                (b, Class::Ord)
            }
            Node::Space(_) | Node::Style { .. } | Node::Color { .. } | Node::Tag { .. } => {
                (self.row(std::slice::from_ref(node), env), Class::Ord)
            }
        }
    }

    // MARK: Glyphs

    /// A symbol or a run of digits, in the alphabet the formula is in at that point.
    fn atom(&mut self, text: &str, env: Env) -> Bx {
        let (shown, font, slanted) = self.styled(text, env.variant, false);
        self.glyphs(&shown, text, font, slanted, self.em(env), env.color)
    }

    /// Text in one face: its advance, and its height and depth from what its characters are (`source`, the
    /// characters before they were put in another alphabet).
    fn glyphs(&mut self, shown: &str, source: &str, font: MathFont, slanted: bool, size: f32, color: Option<u32>) -> Bx {
        let m = self.metrics(shown, font, size);
        let (mut height, mut depth) = (0.0f32, 0.0f32);
        for c in source.chars() {
            let (h, d) = match symbols::extent(c, slanted) {
                Some((h, d)) => (h * size, d * size),
                None => (m.ascent.min(size), m.descent.min(size * 0.5)),
            };
            height = height.max(h);
            depth = depth.max(d);
        }
        let last = source.chars().last().unwrap_or(' ');
        let alone = source.chars().count() == 1;
        let italic = if slanted { symbols::italic_correction(last) * size } else { 0.0 };
        let skew = if slanted && alone { symbols::skew(last) * size } else { 0.0 };
        let items = if shown.is_empty() {
            Vec::new()
        } else {
            vec![MathItem::Glyphs { text: shown.to_string(), font, size, x: 0.0, y: 0.0, color }]
        };
        Bx { width: m.width, height, depth, items, italic, skew, glyph: alone }
    }

    /// `text` in an alphabet: what to draw, in which face, and whether it came out slanted. Mathematics puts
    /// letters in the Mathematical Alphanumeric Symbols where the face has them; text keeps its letters and takes
    /// the face's bold and italic.
    fn styled(&self, text: &str, variant: Option<Variant>, in_text: bool) -> (String, MathFont, bool) {
        let mut shown = String::with_capacity(text.len());
        let mut font = MathFont::Math;
        let mut slanted = false;
        for c in text.chars() {
            let variant = variant.unwrap_or(if symbols::is_italic_by_default(c) { Variant::Italic } else { Variant::Normal });
            let letter = c.is_alphanumeric();
            let (out, face) = match variant {
                Variant::Normal => (c, MathFont::Math),
                Variant::Italic | Variant::Bold | Variant::BoldItalic if in_text => (c, text_face(variant)),
                Variant::BoldItalic => {
                    let italic = symbols::is_italic_by_default(c);
                    let variant = if italic { Variant::BoldItalic } else { Variant::Bold };
                    match symbols::alphanumeric(c, variant).filter(|_| self.alphanumerics) {
                        Some(mapped) => (mapped, MathFont::Math),
                        None if italic => (c, MathFont::BoldItalic),
                        None => (c, MathFont::Bold),
                    }
                }
                Variant::Italic | Variant::Bold => match symbols::alphanumeric(c, variant).filter(|_| self.alphanumerics) {
                    Some(mapped) => (mapped, MathFont::Math),
                    None if letter && (variant == Variant::Bold || c.is_alphabetic()) => (c, text_face(variant)),
                    None => (c, MathFont::Math),
                },
                _ => match symbols::alphanumeric(c, variant).filter(|_| self.alphanumerics).or_else(|| symbols::letterlike(c, variant)) {
                    Some(mapped) => (mapped, MathFont::Math),
                    None => (c, MathFont::Math),
                },
            };
            if matches!(variant, Variant::Italic | Variant::BoldItalic) && c.is_alphabetic() && !in_text {
                slanted = true;
            }
            font = face;
            shown.push(out);
        }
        (shown, font, slanted)
    }

    fn text(&mut self, text: &str, variant: Variant, env: Env) -> Bx {
        let (shown, font, _) = self.styled(text, Some(variant), true);
        let mut b = self.glyphs(&shown, text, font, false, self.em(env), env.color);
        b.glyph = false;
        b
    }

    // MARK: Operators and scripts

    fn big_operator(&mut self, text: &str, env: Env) -> Bx {
        let em = self.em(env);
        let first = text.chars().next().unwrap_or(' ');
        let integral = symbols::is_integral(first);
        if integral && env.level == Level::Display {
            return self.displayed_integral(first, env);
        }
        let size = if env.level == Level::Display { em * DISPLAY_OPERATOR_SCALE } else { em };
        let mut b = self.glyphs(text, text, MathFont::Math, false, size, env.color);
        // Centred on the axis.
        let shift = (b.height - b.depth) / 2.0 - AXIS_HEIGHT * em;
        b.height -= shift;
        b.depth += shift;
        b.items.iter_mut().for_each(|item| item.shift(0.0, shift));
        b.italic = if integral { INTEGRAL_ITALIC * size } else { 0.0 };
        b.glyph = false;
        b
    }

    /// An integral in display style, drawn: the face's own is too short, and scaled up it is too heavy.
    fn displayed_integral(&mut self, sign: char, env: Env) -> Bx {
        let em = self.em(env);
        let count = match sign {
            '∬' | '∯' => 2,
            '∭' | '∰' => 3,
            _ => 1,
        };
        let height = DISPLAY_INTEGRAL_HEIGHT * em;
        let shape = shapes::integral(count, matches!(sign, '∮' | '∯' | '∰' | '∲' | '∳'), height, em);
        let top = -(AXIS_HEIGHT * em + height / 2.0);
        let mut signs = MathItem::Path { cmds: shape.signs, fill: true, stroke: 0.0, color: env.color };
        signs.shift(0.0, top);
        let mut items = vec![signs];
        if let Some((cmds, stroke)) = shape.ring {
            let mut ring = MathItem::Path { cmds, fill: false, stroke, color: env.color };
            ring.shift(0.0, top);
            items.push(ring);
        }
        Bx { width: shape.width, height: -top, depth: height + top, items, italic: shape.lean, ..Bx::default() }
    }

    fn scripts(&mut self, base: &Node, sub: Option<&[Node]>, sup: Option<&[Node]>, env: Env) -> (Bx, Class) {
        let limits = match base {
            Node::Op { limits, .. } => *limits == Limits::Always || (*limits == Limits::Display && env.level == Level::Display),
            Node::Accent { accent: Accent::OverBrace, .. } => sub.is_none(),
            Node::Accent { accent: Accent::UnderBrace, .. } => sup.is_none(),
            _ => false,
        };
        let (b, class) = self.node(base, env);
        if limits {
            let italic = b.italic;
            let gaps = matches!(base, Node::Op { .. });
            let over = sup.map(|s| self.row(s, env.sup()));
            let under = sub.map(|s| self.row(s, env.sub()));
            return (self.limits(b, over, under, italic, gaps, env), class);
        }
        let em = self.em(env);
        let operator = matches!(base, Node::Op { symbol: true, .. });
        let sup_box = sup.map(|s| {
            let primes = s.iter().take_while(|n| matches!(n, Node::Atom { text, .. } if text == "′")).count();
            if primes == 0 {
                return self.row(s, env.sup());
            }
            let drop = PRIME_DROP * self.em(env.sup());
            let mut b = self.row(&s[..primes], env.sup());
            b.items.iter_mut().for_each(|item| item.shift(0.0, drop));
            b.height -= drop;
            if primes < s.len() {
                let rest = self.row(&s[primes..], env.sup());
                b.height = b.height.max(rest.height);
                b.depth = b.depth.max(rest.depth);
                let x = b.width;
                b.width += rest.width;
                b.put(rest, x, 0.0);
            }
            b
        });
        let sub_box = sub.map(|s| self.row(s, env.sub()));
        let (mut up, mut down) = if b.glyph { (0.0, 0.0) } else { (b.height - SUP_DROP_MAX * em, b.depth + SUB_DROP_MIN * em) };
        let shift_up = if env.cramped { SUP_SHIFT_UP_CRAMPED } else { SUP_SHIFT_UP } * em;
        match (&sup_box, &sub_box) {
            (Some(p), None) => up = up.max(shift_up).max(p.depth + SUP_BOTTOM_MIN * em),
            (None, Some(q)) => down = down.max(SUB_SHIFT_DOWN * em).max(q.height - SUB_TOP_MAX * em),
            (Some(p), Some(q)) => {
                up = up.max(shift_up).max(p.depth + SUP_BOTTOM_MIN * em);
                down = down.max(SUB_SHIFT_DOWN * em);
                let gap = (up - p.depth) - (q.height - down);
                if gap < SUB_SUP_GAP_MIN * em {
                    down += SUB_SUP_GAP_MIN * em - gap;
                    let lift = SUP_BOTTOM_MAX_WITH_SUB * em - (up - p.depth);
                    if lift > 0.0 {
                        up += lift;
                        down -= lift;
                    }
                }
            }
            (None, None) => return (b, class),
        }
        let (sup_x, sub_x) = if operator { (b.width, b.width - b.italic) } else { (b.width + b.italic, b.width) };
        let mut out = Bx::sized(b.width, b.height, b.depth);
        out.put(b, 0.0, 0.0);
        let mut right = out.width;
        if let Some(p) = sup_box {
            out.height = out.height.max(up + p.height);
            right = right.max(sup_x + p.width);
            out.put(p, sup_x, -up);
        }
        if let Some(q) = sub_box {
            out.depth = out.depth.max(down + q.depth);
            right = right.max(sub_x + q.width);
            out.put(q, sub_x, down);
        }
        out.width = right + SPACE_AFTER_SCRIPT * em;
        (out, class)
    }

    /// `op` with `over` above and `under` below it, centred, the upper leaning right and the lower left by half of
    /// `italic`. `gaps`: an operator's limits, with TeX's room around them; else the tighter room of `\overset`.
    fn limits(&mut self, op: Bx, over: Option<Bx>, under: Option<Bx>, italic: f32, gaps: bool, env: Env) -> Bx {
        let em = self.em(env);
        let width = op.width.max(over.as_ref().map_or(0.0, |b| b.width)).max(under.as_ref().map_or(0.0, |b| b.width));
        let mut parts: Vec<(Bx, f32, f32)> = Vec::new();
        let (mut height, mut depth) = (op.height, op.depth);
        if let Some(p) = over {
            let gap = if gaps { (UPPER_LIMIT_GAP_MIN * em).max(UPPER_LIMIT_RISE_MIN * em - p.depth) } else { WIDE_GAP * em };
            let y = -(op.height + gap + p.depth);
            height = op.height + gap + p.depth + p.height + if gaps { LIMIT_EXTRA * em } else { 0.0 };
            let x = (width - p.width) / 2.0 + italic / 2.0;
            parts.push((p, x, y));
        }
        if let Some(q) = under {
            let gap = if gaps { (LOWER_LIMIT_GAP_MIN * em).max(LOWER_LIMIT_DROP_MIN * em - q.height) } else { WIDE_GAP * em };
            let y = op.depth + gap + q.height;
            depth = op.depth + gap + q.height + q.depth + if gaps { LIMIT_EXTRA * em } else { 0.0 };
            let x = (width - q.width) / 2.0 - italic / 2.0;
            parts.push((q, x, y));
        }
        let x = (width - op.width) / 2.0;
        parts.push((op, x, 0.0));
        let left = parts.iter().map(|(_, x, _)| *x).fold(0.0f32, f32::min);
        let right = parts.iter().map(|(b, x, _)| x + b.width).fold(width, f32::max);
        let mut out = Bx::sized(right - left, height, depth);
        for (b, x, y) in parts {
            out.put(b, x - left, y);
        }
        out
    }

    fn stack(&mut self, over: Option<&[Node]>, under: Option<&[Node]>, base: &[Node], rel: bool, env: Env) -> (Bx, Class) {
        let class = match base {
            _ if rel => Class::Rel,
            [Node::Atom { class: class @ (Class::Bin | Class::Rel), .. }] => *class,
            _ => Class::Ord,
        };
        let b = self.row(base, env);
        let over = over.map(|o| self.row(o, env.sup()));
        let under = under.map(|u| self.row(u, env.sub()));
        (self.limits(b, over, under, 0.0, false, env), class)
    }

    // MARK: Fractions and radicals

    fn fraction(&mut self, kind: FracKind, num: &[Node], den: &[Node], env: Env) -> Bx {
        let env = match kind {
            FracKind::DFrac | FracKind::DBinom | FracKind::CFrac => env.with_level(Level::Display),
            FracKind::TFrac | FracKind::TBinom => env.with_level(Level::Text),
            _ => env,
        };
        let bar = !matches!(kind, FracKind::Binom | FracKind::DBinom | FracKind::TBinom);
        let em = self.em(env);
        let display = env.level == Level::Display;
        let (num_env, den_env) = if kind == FracKind::CFrac { (env, env.cramp()) } else { (env.num(), env.den()) };
        let mut n = self.row(num, num_env);
        let d = self.row(den, den_env);
        if kind == FracKind::CFrac {
            n.height = n.height.max(CFRAC_STRUT_HEIGHT * em);
            n.depth = n.depth.max(CFRAC_STRUT_DEPTH * em);
        }
        let axis = AXIS_HEIGHT * em;
        let thick = if bar { RULE * em } else { 0.0 };
        let (mut up, mut down) = match (bar, display) {
            (true, true) => (FRAC_NUM_SHIFT_DISPLAY, FRAC_DEN_SHIFT_DISPLAY),
            (true, false) => (FRAC_NUM_SHIFT, FRAC_DEN_SHIFT),
            (false, true) => (STACK_TOP_SHIFT_DISPLAY, STACK_BOTTOM_SHIFT_DISPLAY),
            (false, false) => (STACK_TOP_SHIFT, STACK_BOTTOM_SHIFT),
        };
        up *= em;
        down *= em;
        if bar {
            let gap = if display { FRAC_GAP_DISPLAY } else { FRAC_GAP } * em;
            let above = (up - n.depth) - (axis + thick / 2.0);
            if above < gap {
                up += gap - above;
            }
            let below = (axis - thick / 2.0) - (d.height - down);
            if below < gap {
                down += gap - below;
            }
        } else {
            let gap = if display { STACK_GAP_DISPLAY } else { STACK_GAP } * em;
            let clear = (up - n.depth) - (d.height - down);
            if clear < gap {
                up += (gap - clear) / 2.0;
                down += (gap - clear) / 2.0;
            }
        }
        let width = n.width.max(d.width);
        let pad = if bar { NULL_DELIMITER * em } else { 0.0 };
        let mut out = Bx::sized(width + 2.0 * pad, up + n.height, down + d.depth);
        let (nx, dx) = (pad + (width - n.width) / 2.0, pad + (width - d.width) / 2.0);
        out.put(n, nx, -up);
        out.put(d, dx, down);
        if bar {
            out.rule(pad, -(axis + thick / 2.0), width, thick, env.color);
            out
        } else {
            self.delimited("(", out, ")", env)
        }
    }

    fn radical(&mut self, index: Option<&[Node]>, body: &[Node], env: Env) -> Bx {
        let em = self.em(env);
        let b = self.row(body, env.cramp());
        let thick = RADICAL_RULE * em;
        let gap = if env.level == Level::Display { RADICAL_GAP_DISPLAY } else { RADICAL_GAP } * em;
        let inner = b.height + b.depth;
        let total = (inner + gap + thick).max(SURD_MIN_HEIGHT * em);
        let clearance = if total - thick > inner + gap { (gap + total - thick - inner) / 2.0 } else { gap };
        let top = -(b.height + clearance + thick);
        let bottom = top + total;
        let (surd_width, cmds) = shapes::surd(total, em);
        let mut out = Bx::default();
        let mut x = 0.0;
        let mut height = b.height + clearance + thick + RADICAL_EXTRA_ASCENDER * em;
        if let Some(index) = index {
            let i = self.row(index, env.with_level(Level::ScriptScript));
            let y = bottom - RADICAL_DEGREE_RAISE * total - i.depth;
            height = height.max(i.height - y);
            let before = RADICAL_KERN_BEFORE_DEGREE * em;
            x = (before + i.width + RADICAL_KERN_AFTER_DEGREE * em).max(0.0);
            out.put(i, before, y);
        }
        let mut surd = MathItem::Path { cmds, fill: true, stroke: 0.0, color: env.color };
        surd.shift(x, top);
        out.items.push(surd);
        let start = x + surd_width;
        out.rule(start - 0.01 * em, top, b.width + 0.01 * em, thick, env.color);
        out.width = start + b.width;
        out.height = height;
        out.depth = b.depth.max(bottom);
        out.put(b, start, 0.0);
        out
    }

    // MARK: Delimiters

    /// How tall the delimiters around something this high and deep are (TeX's rule for `\left` and `\right`).
    fn delimiter_size(&self, height: f32, depth: f32, env: Env) -> f32 {
        let em = self.em(env);
        let axis = AXIS_HEIGHT * em;
        let reach = (height - axis).max(depth + axis);
        (reach * 2.0 * DELIMITER_FACTOR).max(2.0 * reach - DELIMITER_SHORTFALL * em)
    }

    /// A delimiter about `height` tall, centred on the axis: the face's own where that is tall enough, else drawn.
    fn delimiter(&mut self, delim: &str, height: f32, env: Env) -> Bx {
        let em = self.em(env);
        if delim == "." {
            return Bx::sized(NULL_DELIMITER * em, 0.0, 0.0);
        }
        let natural = delim.chars().next().and_then(|c| symbols::extent(c, false)).map_or(0.0, |(h, d)| (h + d) * em);
        if height <= natural * 1.01 {
            let mut b = self.glyphs(delim, delim, MathFont::Math, false, em, env.color);
            b.glyph = false;
            return b;
        }
        let Some((width, cmds)) = shapes::delimiter(delim, height, em) else {
            return self.glyphs(delim, delim, MathFont::Math, false, em, env.color);
        };
        let top = -(AXIS_HEIGHT * em + height / 2.0);
        let mut path = MathItem::Path { cmds, fill: true, stroke: 0.0, color: env.color };
        path.shift(0.0, top);
        Bx { width, height: -top, depth: height + top, items: vec![path], ..Bx::default() }
    }

    /// `inner` between delimiters sized to it.
    fn delimited(&mut self, left: &str, inner: Bx, right: &str, env: Env) -> Bx {
        let height = self.delimiter_size(inner.height, inner.depth, env);
        let l = self.delimiter(left, height, env);
        let r = self.delimiter(right, height, env);
        let mut out = Bx::sized(0.0, inner.height.max(l.height).max(r.height), inner.depth.max(l.depth).max(r.depth));
        let mut x = 0.0;
        for b in [l, inner, r] {
            let width = b.width;
            out.put(b, x, 0.0);
            x += width;
        }
        out.width = x;
        out
    }

    fn left_right(&mut self, left: &str, right: &str, body: &[Node], env: Env) -> Bx {
        let mut inner = self.row(body, Env { middle: 0.0, ..env });
        let height = self.delimiter_size(inner.height, inner.depth, env);
        if body.iter().any(|n| matches!(n, Node::Middle(_))) {
            inner = self.row(body, Env { middle: height, ..env });
        }
        self.delimited(left, inner, right, env)
    }

    // MARK: Accents

    fn accent(&mut self, accent: Accent, base: &[Node], env: Env) -> Bx {
        let em = self.em(env);
        let b = self.row(base, env.cramp());
        let color = env.color;
        let mut out = Bx::sized(b.width, b.height, b.depth);
        match accent {
            Accent::Overline | Accent::Underline => {
                let thick = RULE * em;
                if accent == Accent::Overline {
                    let y = -(b.height + OVERBAR_GAP * em + thick);
                    out.rule(0.0, y, b.width, thick, color);
                    out.height = -y + OVERBAR_EXTRA * em;
                } else {
                    let y = b.depth + OVERBAR_GAP * em;
                    out.rule(0.0, y, b.width, thick, color);
                    out.depth = y + thick + OVERBAR_EXTRA * em;
                }
            }
            Accent::OverBrace | Accent::UnderBrace => {
                let over = accent == Accent::OverBrace;
                let (height, cmds) = shapes::wide_brace(b.width, em, over);
                let y = if over { -(b.height + WIDE_GAP * em + height) } else { b.depth + WIDE_GAP * em };
                let mut path = MathItem::Path { cmds, fill: true, stroke: 0.0, color };
                path.shift(0.0, y);
                out.items.push(path);
                if over {
                    out.height = -y;
                } else {
                    out.depth = y + height;
                }
            }
            Accent::OverRightArrow | Accent::OverLeftArrow => {
                let (height, cmds) = shapes::wide_arrow(b.width, em, accent == Accent::OverRightArrow);
                let bottom = b.height.max(ACCENT_BASE_HEIGHT * em) + WIDE_GAP * em;
                let mut path = MathItem::Path { cmds, fill: true, stroke: 0.0, color };
                path.shift(0.0, -bottom);
                out.items.push(path);
                out.width = out.width.max(0.5 * em);
                out.height = bottom + height;
            }
            _ => {
                let name = symbols::accent_name(accent);
                let shape = shapes::accent(name, b.width, em);
                let bottom = b.height.max(ACCENT_BASE_HEIGHT * em) + ACCENT_GAP * em;
                let center = b.width / 2.0 + b.skew;
                let (fill, stroke) = match shape.stroke {
                    Some(width) => (false, width),
                    None => (true, 0.0),
                };
                let mut path = MathItem::Path { cmds: shape.cmds, fill, stroke, color };
                path.shift(center - shape.width / 2.0, -bottom);
                out.items.push(path);
                out.height = out.height.max(bottom + shape.height);
            }
        }
        out.put(b, 0.0, 0.0);
        out
    }

    // MARK: Arrays

    fn array(&mut self, array: &Array, env: Env) -> Bx {
        let name = array.env;
        let in_text = if env.level <= Level::Text { Level::Text } else { env.level };
        let aligned = matches!(name, "aligned" | "align" | "align*" | "split");
        let (level, stretch, jot) = match name {
            "smallmatrix" => (Level::Script, 0.5, false),
            "cases" | "rcases" => (in_text, 1.2, false),
            "lines" => (env.level, 1.0, false),
            "gathered" | "gather" | "gather*" | "equation" | "equation*" => (Level::Display, 1.0, true),
            _ if aligned => (Level::Display, 1.0, true),
            _ => (in_text, 1.0, false),
        };
        let cell_env = Env { level, cramped: false, middle: 0.0, ..env };
        let em = self.em(cell_env);
        let columns = array.rows.iter().map(Vec::len).max().unwrap_or(0).max(array.columns.iter().filter(|c| **c != Column::Rule).count());
        // The cells: in `aligned`, every second column starts after an empty atom, so a relation there is spaced
        // as it is after what stands left of the `&`.
        let cells: Vec<Vec<Bx>> = array
            .rows
            .iter()
            .map(|row| {
                row.iter()
                    .enumerate()
                    .map(|(j, cell)| {
                        let mut pieces = Vec::new();
                        if aligned && j % 2 == 1 {
                            pieces.push(Piece::Atom(Bx::default(), Class::Ord, cell_env));
                        }
                        self.collect(cell, cell_env, &mut pieces);
                        self.join(pieces)
                    })
                    .collect()
            })
            .collect();
        let skip = ARRAY_SKIP * stretch * em;
        let heights: Vec<f32> = cells.iter().map(|row| row.iter().map(|c| c.height).fold(0.7 * skip, f32::max)).collect();
        let depths: Vec<f32> = cells
            .iter()
            .map(|row| row.iter().map(|c| c.depth).fold(0.3 * skip, f32::max) + if jot { JOT * em } else { 0.0 })
            .collect();
        let mut widths = vec![0.0f32; columns];
        for row in &cells {
            for (j, cell) in row.iter().enumerate() {
                widths[j] = widths[j].max(cell.width);
            }
        }
        // Where each column starts, how its cells align, and where vertical rules stand.
        let mut starts = vec![0.0f32; columns];
        let mut aligns = vec![Column::Center; columns];
        let mut rules: Vec<f32> = Vec::new();
        let mut x = 0.0;
        if name == "array" {
            let mut j = 0;
            let mut last_rule = false;
            let missing = columns.saturating_sub(array.columns.iter().filter(|c| **c != Column::Rule).count());
            for column in array.columns.iter().copied().chain(std::iter::repeat_n(Column::Center, missing)) {
                if column == Column::Rule {
                    if last_rule {
                        x += DOUBLE_RULE_SEP * em;
                    }
                    rules.push(x);
                    x += ARRAY_RULE * em;
                    last_rule = true;
                    continue;
                }
                last_rule = false;
                if j < columns {
                    x += COLUMN_SEP * em;
                    starts[j] = x;
                    aligns[j] = column;
                    x += widths[j] + COLUMN_SEP * em;
                    j += 1;
                }
            }
        } else {
            for j in 0..columns {
                let gap = match name {
                    _ if j == 0 => 0.0,
                    "smallmatrix" => 2.0 * SMALL_COLUMN_SEP * em,
                    "cases" | "rcases" => ALIGN_SEP * em,
                    _ if aligned => {
                        if j % 2 == 0 {
                            ALIGN_SEP * em
                        } else {
                            0.0
                        }
                    }
                    "lines" | "gathered" | "gather" | "gather*" | "equation" | "equation*" => ALIGN_SEP * em,
                    _ => 2.0 * COLUMN_SEP * em,
                };
                x += gap;
                starts[j] = x;
                aligns[j] = match name {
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
                x += widths[j];
            }
        }
        let width = x;
        let total: f32 = heights.iter().zip(&depths).map(|(h, d)| h + d).sum();
        let axis = AXIS_HEIGHT * self.em(env);
        let top = -(axis + total / 2.0);
        let mut out = Bx::sized(width, -top, total + top);
        let mut y = top;
        let rule = ARRAY_RULE * em;
        let hline = |out: &mut Bx, y: f32, count: u8| {
            for k in 0..count {
                let offset = k as f32 * (DOUBLE_RULE_SEP * em * 0.5 + rule) - (count as f32 - 1.0) * (DOUBLE_RULE_SEP * em * 0.5 + rule) / 2.0;
                out.rule(0.0, y + offset - rule / 2.0, width, rule, env.color);
            }
        };
        for (i, row) in cells.into_iter().enumerate() {
            hline(&mut out, y, array.lines.get(i).copied().unwrap_or(0));
            let baseline = y + heights[i];
            for (j, cell) in row.into_iter().enumerate() {
                let cx = match aligns[j] {
                    Column::Left => starts[j],
                    Column::Right => starts[j] + widths[j] - cell.width,
                    _ => starts[j] + (widths[j] - cell.width) / 2.0,
                };
                out.put(cell, cx, baseline);
            }
            y = baseline + depths[i];
        }
        hline(&mut out, y, array.lines.get(array.rows.len()).copied().unwrap_or(0));
        for x in rules {
            out.rule(x, top, rule, total, env.color);
        }
        let (left, right) = match name {
            "pmatrix" => ("(", ")"),
            "bmatrix" => ("[", "]"),
            "Bmatrix" => ("{", "}"),
            "vmatrix" => ("|", "|"),
            "Vmatrix" => ("‖", "‖"),
            "cases" => ("{", "."),
            "rcases" => (".", "}"),
            _ => return out,
        };
        self.delimited(left, out, right, env)
    }

    // MARK: Boxes and tags

    fn boxed(&mut self, body: &[Node], env: Env) -> Bx {
        let em = self.em(env);
        let b = self.row(body, env.with_level(Level::Display));
        let (pad, thick) = (BOX_SEP * em, BOX_RULE * em);
        let (w, h, d) = (b.width + 2.0 * (pad + thick), b.height + pad + thick, b.depth + pad + thick);
        let mut out = Bx::sized(w, h, d);
        out.rule(0.0, -h, w, thick, env.color);
        out.rule(0.0, d - thick, w, thick, env.color);
        out.rule(0.0, -h, thick, h + d, env.color);
        out.rule(w - thick, -h, thick, h + d, env.color);
        out.put(b, pad + thick, 0.0);
        out
    }

    fn tag(&mut self, body: &[Node], parens: bool, env: Env) -> Bx {
        let mut pieces = Vec::new();
        if parens {
            pieces.push(Piece::Atom(self.text("(", Variant::Normal, env), Class::Ord, env));
        }
        self.collect(body, env, &mut pieces);
        if parens {
            pieces.push(Piece::Atom(self.text(")", Variant::Normal, env), Class::Ord, env));
        }
        self.join(pieces)
    }
}

/// The text face for bold and italic.
fn text_face(variant: Variant) -> MathFont {
    match variant {
        Variant::Italic => MathFont::Italic,
        Variant::Bold => MathFont::Bold,
        Variant::BoldItalic => MathFont::BoldItalic,
        _ => MathFont::Math,
    }
}
