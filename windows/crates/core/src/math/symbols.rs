//! What TeX's commands stand for (symbols with their classes, operators, functions, accents, delimiters, fonts,
//! colours, environments), the alphabets of `\mathbf` and the like in Unicode, and how tall the symbols are.

use super::parse::Class::{self, *};
use super::parse::{Accent, FracKind, Level, Variant};

/// The space `~` and `\ ` make, in mu.
pub(crate) const NBSP_MU: f32 = 4.5;

/// Commands that stand for one symbol: the symbol and its class.
const SYMBOLS: &[(&str, &str, Class)] = &[
    // Greek
    ("alpha", "α", Ord),
    ("beta", "β", Ord),
    ("gamma", "γ", Ord),
    ("delta", "δ", Ord),
    ("epsilon", "ϵ", Ord),
    ("varepsilon", "ε", Ord),
    ("zeta", "ζ", Ord),
    ("eta", "η", Ord),
    ("theta", "θ", Ord),
    ("vartheta", "ϑ", Ord),
    ("iota", "ι", Ord),
    ("kappa", "κ", Ord),
    ("varkappa", "ϰ", Ord),
    ("lambda", "λ", Ord),
    ("mu", "μ", Ord),
    ("nu", "ν", Ord),
    ("xi", "ξ", Ord),
    ("omicron", "ο", Ord),
    ("pi", "π", Ord),
    ("varpi", "ϖ", Ord),
    ("rho", "ρ", Ord),
    ("varrho", "ϱ", Ord),
    ("sigma", "σ", Ord),
    ("varsigma", "ς", Ord),
    ("tau", "τ", Ord),
    ("upsilon", "υ", Ord),
    ("phi", "ϕ", Ord),
    ("varphi", "φ", Ord),
    ("chi", "χ", Ord),
    ("psi", "ψ", Ord),
    ("omega", "ω", Ord),
    ("digamma", "ϝ", Ord),
    ("Gamma", "Γ", Ord),
    ("Delta", "Δ", Ord),
    ("Theta", "Θ", Ord),
    ("Lambda", "Λ", Ord),
    ("Xi", "Ξ", Ord),
    ("Pi", "Π", Ord),
    ("Sigma", "Σ", Ord),
    ("Upsilon", "Υ", Ord),
    ("Phi", "Φ", Ord),
    ("Psi", "Ψ", Ord),
    ("Omega", "Ω", Ord),
    // Binary operators
    ("pm", "±", Bin),
    ("mp", "∓", Bin),
    ("times", "×", Bin),
    ("div", "÷", Bin),
    ("cdot", "⋅", Bin),
    ("ast", "∗", Bin),
    ("star", "⋆", Bin),
    ("circ", "∘", Bin),
    ("bullet", "∙", Bin),
    ("oplus", "⊕", Bin),
    ("ominus", "⊖", Bin),
    ("otimes", "⊗", Bin),
    ("oslash", "⊘", Bin),
    ("odot", "⊙", Bin),
    ("cup", "∪", Bin),
    ("cap", "∩", Bin),
    ("sqcup", "⊔", Bin),
    ("sqcap", "⊓", Bin),
    ("uplus", "⊎", Bin),
    ("vee", "∨", Bin),
    ("lor", "∨", Bin),
    ("wedge", "∧", Bin),
    ("land", "∧", Bin),
    ("setminus", "∖", Bin),
    ("smallsetminus", "∖", Bin),
    ("wr", "≀", Bin),
    ("diamond", "⋄", Bin),
    ("bigtriangleup", "△", Bin),
    ("bigtriangledown", "▽", Bin),
    ("triangleleft", "◃", Bin),
    ("triangleright", "▹", Bin),
    ("lhd", "⊲", Bin),
    ("rhd", "⊳", Bin),
    ("unlhd", "⊴", Bin),
    ("unrhd", "⊵", Bin),
    ("dagger", "†", Bin),
    ("ddagger", "‡", Bin),
    ("amalg", "⨿", Bin),
    ("bigcirc", "◯", Bin),
    ("ltimes", "⋉", Bin),
    ("rtimes", "⋊", Bin),
    ("boxplus", "⊞", Bin),
    ("boxminus", "⊟", Bin),
    ("boxtimes", "⊠", Bin),
    ("boxdot", "⊡", Bin),
    ("dotplus", "∔", Bin),
    ("divideontimes", "⋇", Bin),
    ("intercal", "⊺", Bin),
    ("barwedge", "⊼", Bin),
    ("veebar", "⊻", Bin),
    // Relations
    ("leq", "≤", Rel),
    ("le", "≤", Rel),
    ("geq", "≥", Rel),
    ("ge", "≥", Rel),
    ("neq", "≠", Rel),
    ("ne", "≠", Rel),
    ("equiv", "≡", Rel),
    ("approx", "≈", Rel),
    ("approxeq", "≊", Rel),
    ("sim", "∼", Rel),
    ("simeq", "≃", Rel),
    ("cong", "≅", Rel),
    ("propto", "∝", Rel),
    ("ll", "≪", Rel),
    ("gg", "≫", Rel),
    ("prec", "≺", Rel),
    ("succ", "≻", Rel),
    ("preceq", "⪯", Rel),
    ("succeq", "⪰", Rel),
    ("subset", "⊂", Rel),
    ("supset", "⊃", Rel),
    ("subseteq", "⊆", Rel),
    ("supseteq", "⊇", Rel),
    ("subsetneq", "⊊", Rel),
    ("supsetneq", "⊋", Rel),
    ("sqsubset", "⊏", Rel),
    ("sqsupset", "⊐", Rel),
    ("sqsubseteq", "⊑", Rel),
    ("sqsupseteq", "⊒", Rel),
    ("in", "∈", Rel),
    ("ni", "∋", Rel),
    ("owns", "∋", Rel),
    ("notin", "∉", Rel),
    ("mid", "∣", Rel),
    ("nmid", "∤", Rel),
    ("parallel", "∥", Rel),
    ("nparallel", "∦", Rel),
    ("perp", "⊥", Rel),
    ("vdash", "⊢", Rel),
    ("dashv", "⊣", Rel),
    ("models", "⊨", Rel),
    ("vDash", "⊨", Rel),
    ("Vdash", "⊩", Rel),
    ("smile", "⌣", Rel),
    ("frown", "⌢", Rel),
    ("asymp", "≍", Rel),
    ("doteq", "≐", Rel),
    ("bowtie", "⋈", Rel),
    ("Join", "⋈", Rel),
    ("coloneqq", "≔", Rel),
    ("eqqcolon", "≕", Rel),
    ("leqslant", "⩽", Rel),
    ("geqslant", "⩾", Rel),
    ("lesssim", "≲", Rel),
    ("gtrsim", "≳", Rel),
    ("triangleq", "≜", Rel),
    ("nleq", "≰", Rel),
    ("ngeq", "≱", Rel),
    ("nless", "≮", Rel),
    ("ngtr", "≯", Rel),
    ("nsim", "≁", Rel),
    ("ncong", "≇", Rel),
    ("nsubseteq", "⊈", Rel),
    ("nsupseteq", "⊉", Rel),
    ("lt", "<", Rel),
    ("gt", ">", Rel),
    // Arrows
    ("to", "→", Rel),
    ("rightarrow", "→", Rel),
    ("leftarrow", "←", Rel),
    ("gets", "←", Rel),
    ("leftrightarrow", "↔", Rel),
    ("Rightarrow", "⇒", Rel),
    ("Leftarrow", "⇐", Rel),
    ("Leftrightarrow", "⇔", Rel),
    ("longrightarrow", "⟶", Rel),
    ("longleftarrow", "⟵", Rel),
    ("longleftrightarrow", "⟷", Rel),
    ("Longrightarrow", "⟹", Rel),
    ("Longleftarrow", "⟸", Rel),
    ("Longleftrightarrow", "⟺", Rel),
    ("implies", "⟹", Rel),
    ("impliedby", "⟸", Rel),
    ("iff", "⟺", Rel),
    ("mapsto", "↦", Rel),
    ("longmapsto", "⟼", Rel),
    ("hookrightarrow", "↪", Rel),
    ("hookleftarrow", "↩", Rel),
    ("uparrow", "↑", Rel),
    ("downarrow", "↓", Rel),
    ("updownarrow", "↕", Rel),
    ("Uparrow", "⇑", Rel),
    ("Downarrow", "⇓", Rel),
    ("Updownarrow", "⇕", Rel),
    ("nearrow", "↗", Rel),
    ("searrow", "↘", Rel),
    ("swarrow", "↙", Rel),
    ("nwarrow", "↖", Rel),
    ("rightharpoonup", "⇀", Rel),
    ("rightharpoondown", "⇁", Rel),
    ("leftharpoonup", "↼", Rel),
    ("leftharpoondown", "↽", Rel),
    ("rightleftharpoons", "⇌", Rel),
    ("leftrightharpoons", "⇋", Rel),
    ("leadsto", "⇝", Rel),
    ("rightsquigarrow", "⇝", Rel),
    ("twoheadrightarrow", "↠", Rel),
    ("twoheadleftarrow", "↞", Rel),
    ("rightrightarrows", "⇉", Rel),
    ("leftleftarrows", "⇇", Rel),
    ("circlearrowleft", "↺", Rel),
    ("circlearrowright", "↻", Rel),
    ("nrightarrow", "↛", Rel),
    ("nleftarrow", "↚", Rel),
    ("nRightarrow", "⇏", Rel),
    ("nLeftarrow", "⇍", Rel),
    ("nleftrightarrow", "↮", Rel),
    ("nLeftrightarrow", "⇎", Rel),
    // Ordinary symbols
    ("infty", "∞", Ord),
    ("partial", "∂", Ord),
    ("nabla", "∇", Ord),
    ("forall", "∀", Ord),
    ("exists", "∃", Ord),
    ("nexists", "∄", Ord),
    ("neg", "¬", Ord),
    ("lnot", "¬", Ord),
    ("emptyset", "∅", Ord),
    ("varnothing", "⌀", Ord),
    ("hbar", "ℏ", Ord),
    ("hslash", "ℏ", Ord),
    ("ell", "ℓ", Ord),
    ("Re", "ℜ", Ord),
    ("Im", "ℑ", Ord),
    ("wp", "℘", Ord),
    ("aleph", "ℵ", Ord),
    ("beth", "ℶ", Ord),
    ("gimel", "ℷ", Ord),
    ("prime", "′", Ord),
    ("backprime", "‵", Ord),
    ("angle", "∠", Ord),
    ("measuredangle", "∡", Ord),
    ("triangle", "△", Ord),
    ("triangledown", "▿", Ord),
    ("top", "⊤", Ord),
    ("bot", "⊥", Ord),
    ("therefore", "∴", Rel),
    ("because", "∵", Rel),
    ("ldots", "…", Inner),
    ("dots", "…", Inner),
    ("dotsc", "…", Inner),
    ("dotso", "…", Inner),
    ("cdots", "⋯", Inner),
    ("dotsb", "⋯", Inner),
    ("dotsm", "⋯", Inner),
    ("vdots", "⋮", Ord),
    ("ddots", "⋱", Inner),
    ("surd", "√", Ord),
    ("flat", "♭", Ord),
    ("natural", "♮", Ord),
    ("sharp", "♯", Ord),
    ("clubsuit", "♣", Ord),
    ("diamondsuit", "♢", Ord),
    ("heartsuit", "♡", Ord),
    ("spadesuit", "♠", Ord),
    ("checkmark", "✓", Ord),
    ("square", "□", Ord),
    ("Box", "□", Ord),
    ("blacksquare", "■", Ord),
    ("lozenge", "◊", Ord),
    ("blacklozenge", "⧫", Ord),
    ("bigstar", "★", Ord),
    ("complement", "∁", Ord),
    ("Finv", "Ⅎ", Ord),
    ("mho", "℧", Ord),
    ("eth", "ð", Ord),
    ("imath", "ı", Ord),
    ("jmath", "ȷ", Ord),
    ("S", "§", Ord),
    ("P", "¶", Ord),
    ("copyright", "©", Ord),
    ("pounds", "£", Ord),
    ("degree", "°", Ord),
    // Delimiters as atoms
    ("langle", "⟨", Open),
    ("rangle", "⟩", Close),
    ("lbrace", "{", Open),
    ("rbrace", "}", Close),
    ("{", "{", Open),
    ("}", "}", Close),
    ("lbrack", "[", Open),
    ("rbrack", "]", Close),
    ("lfloor", "⌊", Open),
    ("rfloor", "⌋", Close),
    ("lceil", "⌈", Open),
    ("rceil", "⌉", Close),
    ("lgroup", "⟮", Open),
    ("rgroup", "⟯", Close),
    ("vert", "|", Ord),
    ("lvert", "|", Open),
    ("rvert", "|", Close),
    ("Vert", "‖", Ord),
    ("|", "‖", Ord),
    ("lVert", "‖", Open),
    ("rVert", "‖", Close),
    ("backslash", "\\", Ord),
    // Punctuation and escapes
    ("colon", ":", Punct),
    ("cdotp", "⋅", Punct),
    ("ldotp", ".", Punct),
    ("#", "#", Ord),
    ("$", "$", Ord),
    ("%", "%", Ord),
    ("&", "&", Ord),
    ("_", "_", Ord),
];

pub(crate) fn symbol(name: &str) -> Option<(&'static str, Class)> {
    SYMBOLS.iter().find(|s| s.0 == name).map(|s| (s.1, s.2))
}

/// A character typed as itself: the symbol it stands for in mathematics and its class.
pub(crate) fn character(c: char) -> (String, Class) {
    let class = match c {
        '+' | '-' | '*' => Bin,
        '=' | '<' | '>' | ':' => Rel,
        ',' | ';' => Punct,
        '(' | '[' => Open,
        ')' | ']' | '!' | '?' => Close,
        c if c.is_ascii() => Ord,
        c => {
            let mut buffer = [0u8; 4];
            let text: &str = c.encode_utf8(&mut buffer);
            SYMBOLS.iter().find(|s| s.1 == text).map_or(Ord, |s| s.2)
        }
    };
    let shown = match c {
        '-' => '−',
        '*' => '∗',
        c => c,
    };
    (shown.to_string(), class)
}

/// A relation struck through by `\not`.
pub(crate) fn negated(text: &str) -> String {
    const PAIRS: &[(&str, &str)] = &[
        ("=", "≠"),
        ("<", "≮"),
        (">", "≯"),
        ("≤", "≰"),
        ("≥", "≱"),
        ("∈", "∉"),
        ("∋", "∌"),
        ("⊂", "⊄"),
        ("⊃", "⊅"),
        ("⊆", "⊈"),
        ("⊇", "⊉"),
        ("≡", "≢"),
        ("∼", "≁"),
        ("≃", "≄"),
        ("≅", "≇"),
        ("≈", "≉"),
        ("∣", "∤"),
        ("∥", "∦"),
        ("≺", "⊀"),
        ("≻", "⊁"),
        ("⊢", "⊬"),
        ("⊨", "⊭"),
        ("→", "↛"),
        ("←", "↚"),
        ("↔", "↮"),
        ("⇒", "⇏"),
        ("⇐", "⇍"),
        ("⇔", "⇎"),
        ("∃", "∄"),
    ];
    PAIRS.iter().find(|p| p.0 == text).map_or_else(|| format!("{text}\u{338}"), |p| p.1.to_string())
}

/// Big operators: the symbol, and whether its limits go above and below it in display style.
const OPERATORS: &[(&str, &str, bool)] = &[
    ("sum", "∑", true),
    ("prod", "∏", true),
    ("coprod", "∐", true),
    ("bigcup", "⋃", true),
    ("bigcap", "⋂", true),
    ("bigoplus", "⨁", true),
    ("bigotimes", "⨂", true),
    ("bigodot", "⨀", true),
    ("biguplus", "⨄", true),
    ("bigsqcup", "⨆", true),
    ("bigvee", "⋁", true),
    ("bigwedge", "⋀", true),
    ("int", "∫", false),
    ("iint", "∬", false),
    ("iiint", "∭", false),
    ("oint", "∮", false),
    ("oiint", "∯", false),
    ("oiiint", "∰", false),
    ("intop", "∫", true),
];

pub(crate) fn operator(name: &str) -> Option<(&'static str, bool)> {
    OPERATORS.iter().find(|o| o.0 == name).map(|o| (o.1, o.2))
}

/// A big operator typed as itself (`∑` for `\sum`).
pub(crate) fn operator_char(c: char) -> Option<(&'static str, bool)> {
    OPERATORS.iter().find(|o| o.1.chars().eq(std::iter::once(c))).map(|o| (o.1, o.2))
}

/// Function names set upright: the name as shown, and whether its limits go below it in display style.
const FUNCTIONS: &[(&str, &str, bool)] = &[
    ("sin", "sin", false),
    ("cos", "cos", false),
    ("tan", "tan", false),
    ("cot", "cot", false),
    ("sec", "sec", false),
    ("csc", "csc", false),
    ("arcsin", "arcsin", false),
    ("arccos", "arccos", false),
    ("arctan", "arctan", false),
    ("sinh", "sinh", false),
    ("cosh", "cosh", false),
    ("tanh", "tanh", false),
    ("coth", "coth", false),
    ("log", "log", false),
    ("ln", "ln", false),
    ("lg", "lg", false),
    ("exp", "exp", false),
    ("arg", "arg", false),
    ("deg", "deg", false),
    ("dim", "dim", false),
    ("hom", "hom", false),
    ("ker", "ker", false),
    ("lim", "lim", true),
    ("liminf", "lim inf", true),
    ("limsup", "lim sup", true),
    ("max", "max", true),
    ("min", "min", true),
    ("sup", "sup", true),
    ("inf", "inf", true),
    ("det", "det", true),
    ("gcd", "gcd", true),
    ("Pr", "Pr", true),
];

pub(crate) fn function(name: &str) -> Option<(&'static str, bool)> {
    FUNCTIONS.iter().find(|f| f.0 == name).map(|f| (f.1, f.2))
}

/// Where an operator's limits go when nothing says otherwise.
#[cfg(test)]
pub(crate) fn natural_limits(text: &str, symbol: bool) -> bool {
    if symbol {
        OPERATORS.iter().any(|o| o.1 == text && o.2 && o.0 != "intop")
    } else {
        FUNCTIONS.iter().any(|f| f.1 == text && f.2)
    }
}

/// Spaces, in mu.
pub(crate) fn space(name: &str) -> Option<f32> {
    Some(match name {
        "," | "thinspace" => 3.0,
        ":" | ">" | "medspace" => 4.0,
        ";" | "thickspace" => 5.0,
        "!" | "negthinspace" => -3.0,
        "negmedspace" => -4.0,
        "negthickspace" => -5.0,
        " " | "space" | "nobreakspace" => NBSP_MU,
        "enspace" | "enskip" => 9.0,
        "quad" => 18.0,
        "qquad" => 36.0,
        _ => return None,
    })
}

pub(crate) fn accent(name: &str) -> Option<Accent> {
    Some(match name {
        "hat" => Accent::Hat,
        "check" => Accent::Check,
        "tilde" => Accent::Tilde,
        "acute" => Accent::Acute,
        "grave" => Accent::Grave,
        "dot" => Accent::Dot,
        "ddot" => Accent::Ddot,
        "breve" => Accent::Breve,
        "bar" => Accent::Bar,
        "vec" => Accent::Vec,
        "mathring" => Accent::Ring,
        "widehat" => Accent::WideHat,
        "widetilde" => Accent::WideTilde,
        "overline" => Accent::Overline,
        "underline" => Accent::Underline,
        "overrightarrow" => Accent::OverRightArrow,
        "overleftarrow" => Accent::OverLeftArrow,
        "overbrace" => Accent::OverBrace,
        "underbrace" => Accent::UnderBrace,
        _ => return None,
    })
}

/// The command an accent is written with.
pub(crate) fn accent_name(accent: Accent) -> &'static str {
    match accent {
        Accent::Hat => "hat",
        Accent::Check => "check",
        Accent::Tilde => "tilde",
        Accent::Acute => "acute",
        Accent::Grave => "grave",
        Accent::Dot => "dot",
        Accent::Ddot => "ddot",
        Accent::Breve => "breve",
        Accent::Bar => "bar",
        Accent::Vec => "vec",
        Accent::Ring => "mathring",
        Accent::WideHat => "widehat",
        Accent::WideTilde => "widetilde",
        Accent::Overline => "overline",
        Accent::Underline => "underline",
        Accent::OverRightArrow => "overrightarrow",
        Accent::OverLeftArrow => "overleftarrow",
        Accent::OverBrace => "overbrace",
        Accent::UnderBrace => "underbrace",
    }
}

/// `\mathbf{…}` and the like.
pub(crate) fn font(name: &str) -> Option<Variant> {
    Some(match name {
        "mathrm" | "mathup" => Variant::Normal,
        "mathit" | "mathnormal" => Variant::Italic,
        "mathbf" => Variant::Bold,
        "boldsymbol" | "bm" => Variant::BoldItalic,
        "mathsf" => Variant::SansSerif,
        "mathtt" => Variant::Monospace,
        "mathcal" | "mathscr" => Variant::Script,
        "mathfrak" => Variant::Fraktur,
        "mathbb" => Variant::DoubleStruck,
        _ => return None,
    })
}

/// The old switches (`\rm`), over what follows in the group.
pub(crate) fn font_switch(name: &str) -> Option<Variant> {
    Some(match name {
        "rm" => Variant::Normal,
        "it" => Variant::Italic,
        "bf" => Variant::Bold,
        "sf" => Variant::SansSerif,
        "tt" => Variant::Monospace,
        "cal" => Variant::Script,
        _ => return None,
    })
}

/// `\text{…}` and the like.
pub(crate) fn text_font(name: &str) -> Option<Variant> {
    Some(match name {
        "text" | "textrm" | "textnormal" | "textup" | "mbox" | "hbox" => Variant::Normal,
        "textbf" => Variant::Bold,
        "textit" | "textsl" | "emph" => Variant::Italic,
        "textsf" => Variant::SansSerif,
        "texttt" => Variant::Monospace,
        _ => return None,
    })
}

pub(crate) fn class_command(name: &str) -> Option<Class> {
    Some(match name {
        "mathord" => Ord,
        "mathop" => Op,
        "mathbin" => Bin,
        "mathrel" => Rel,
        "mathopen" => Open,
        "mathclose" => Close,
        "mathpunct" => Punct,
        "mathinner" => Inner,
        _ => return None,
    })
}

pub(crate) fn style(name: &str) -> Option<Level> {
    Some(match name {
        "displaystyle" => Level::Display,
        "textstyle" => Level::Text,
        "scriptstyle" => Level::Script,
        "scriptscriptstyle" => Level::ScriptScript,
        _ => return None,
    })
}

/// `\big` and the like: the size (1 to 4), and the class the `l`, `r` and `m` forms give.
pub(crate) fn big(name: &str) -> Option<(u8, Class)> {
    let (stem, class) = match name.as_bytes().last()? {
        b'l' => (&name[..name.len() - 1], Open),
        b'r' => (&name[..name.len() - 1], Close),
        b'm' => (&name[..name.len() - 1], Rel),
        _ => (name, Ord),
    };
    let size = match stem {
        "big" => 1,
        "Big" => 2,
        "bigg" => 3,
        "Bigg" => 4,
        _ => return None,
    };
    Some((size, class))
}

pub(crate) fn fraction(name: &str) -> Option<FracKind> {
    Some(match name {
        "frac" => FracKind::Frac,
        "dfrac" => FracKind::DFrac,
        "tfrac" => FracKind::TFrac,
        "cfrac" => FracKind::CFrac,
        "binom" => FracKind::Binom,
        "dbinom" => FracKind::DBinom,
        "tbinom" => FracKind::TBinom,
        _ => return None,
    })
}

/// What may follow `\left` and the like, as a character.
pub(crate) fn delimiter_char(c: char) -> Option<&'static str> {
    Some(match c {
        '(' => "(",
        ')' => ")",
        '[' => "[",
        ']' => "]",
        '|' => "|",
        '/' => "/",
        '.' => ".",
        '<' | '⟨' => "⟨",
        '>' | '⟩' => "⟩",
        '‖' => "‖",
        '⌊' => "⌊",
        '⌋' => "⌋",
        '⌈' => "⌈",
        '⌉' => "⌉",
        '↑' => "↑",
        '↓' => "↓",
        '↕' => "↕",
        '⇑' => "⇑",
        '⇓' => "⇓",
        '⇕' => "⇕",
        _ => return None,
    })
}

/// What may follow `\left` and the like, as a command.
pub(crate) fn delimiter_command(name: &str) -> Option<&'static str> {
    Some(match name {
        "{" | "lbrace" => "{",
        "}" | "rbrace" => "}",
        "lbrack" => "[",
        "rbrack" => "]",
        "langle" => "⟨",
        "rangle" => "⟩",
        "vert" | "lvert" | "rvert" => "|",
        "|" | "Vert" | "lVert" | "rVert" => "‖",
        "lfloor" => "⌊",
        "rfloor" => "⌋",
        "lceil" => "⌈",
        "rceil" => "⌉",
        "backslash" => "\\",
        "uparrow" => "↑",
        "downarrow" => "↓",
        "updownarrow" => "↕",
        "Uparrow" => "⇑",
        "Downarrow" => "⇓",
        "Updownarrow" => "⇕",
        _ => return None,
    })
}

/// The environments there are, by name.
pub(crate) fn environment(name: &str) -> Option<&'static str> {
    const NAMES: &[&str] = &[
        "matrix",
        "pmatrix",
        "bmatrix",
        "Bmatrix",
        "vmatrix",
        "Vmatrix",
        "smallmatrix",
        "cases",
        "rcases",
        "array",
        "aligned",
        "align",
        "align*",
        "split",
        "gathered",
        "gather",
        "gather*",
        "equation",
        "equation*",
    ];
    NAMES.iter().find(|n| **n == name).copied()
}

/// A colour by name (those of CSS that TeX users write) or as `#RRGGBB`, `#RGB` or `RRGGBB`.
pub(crate) fn color(text: &str) -> Option<u32> {
    const NAMES: &[(&str, u32)] = &[
        ("black", 0x000000),
        ("white", 0xFFFFFF),
        ("red", 0xFF0000),
        ("green", 0x008000),
        ("blue", 0x0000FF),
        ("cyan", 0x00FFFF),
        ("magenta", 0xFF00FF),
        ("yellow", 0xFFFF00),
        ("gray", 0x808080),
        ("grey", 0x808080),
        ("darkgray", 0xA9A9A9),
        ("lightgray", 0xD3D3D3),
        ("orange", 0xFFA500),
        ("purple", 0x800080),
        ("brown", 0xA52A2A),
        ("pink", 0xFFC0CB),
        ("lime", 0x00FF00),
        ("olive", 0x808000),
        ("teal", 0x008080),
        ("navy", 0x000080),
        ("maroon", 0x800000),
        ("violet", 0xEE82EE),
        ("silver", 0xC0C0C0),
        ("gold", 0xFFD700),
        ("indigo", 0x4B0082),
        ("aqua", 0x00FFFF),
        ("fuchsia", 0xFF00FF),
        ("crimson", 0xDC143C),
        ("coral", 0xFF7F50),
        ("salmon", 0xFA8072),
        ("tomato", 0xFF6347),
        ("turquoise", 0x40E0D0),
        ("skyblue", 0x87CEEB),
        ("royalblue", 0x4169E1),
        ("steelblue", 0x4682B4),
        ("darkblue", 0x00008B),
        ("darkred", 0x8B0000),
        ("darkgreen", 0x006400),
        ("forestgreen", 0x228B22),
        ("seagreen", 0x2E8B57),
        ("orangered", 0xFF4500),
        ("goldenrod", 0xDAA520),
        ("chocolate", 0xD2691E),
        ("plum", 0xDDA0DD),
        ("orchid", 0xDA70D6),
        ("tan", 0xD2B48C),
    ];
    let hex = text.strip_prefix('#').unwrap_or(text);
    let digits = hex.len() == 6 || (hex.len() == 3 && text.starts_with('#'));
    if digits && hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        let value = u32::from_str_radix(hex, 16).ok()?;
        if hex.len() == 6 {
            return Some(value);
        }
        let (r, g, b) = ((value >> 8) & 0xF, (value >> 4) & 0xF, value & 0xF);
        return Some(((r * 0x11) << 16) | ((g * 0x11) << 8) | (b * 0x11));
    }
    NAMES.iter().find(|n| n.0.eq_ignore_ascii_case(text)).map(|n| n.1)
}

// MARK: - Alphabets

/// Letters TeX sets in italic when no font is asked for: Latin, lowercase Greek, dotless i and j.
pub(crate) fn is_italic_by_default(c: char) -> bool {
    c.is_ascii_alphabetic() || ('α'..='ω').contains(&c) || "ϵϑϰϕϱϖıȷ".contains(c)
}

/// Where a Greek letter stands in each Greek alphabet of the Mathematical Alphanumeric Symbols.
fn greek_index(c: char) -> Option<u32> {
    let code = c as u32;
    Some(match c {
        'Α'..='Ω' if code != 0x3A2 => code - 0x391,
        'ϴ' => 17,
        '∇' => 25,
        'α'..='ω' => 26 + code - 0x3B1,
        '∂' => 51,
        'ϵ' => 52,
        'ϑ' => 53,
        'ϰ' => 54,
        'ϕ' => 55,
        'ϱ' => 56,
        'ϖ' => 57,
        _ => return None,
    })
}

/// `c` in the alphabet `variant` of the Mathematical Alphanumeric Symbols, with the letterlike symbols that stand in
/// for its gaps (ℎ, ℬ, ℝ…); None where the alphabet has no such letter.
pub(crate) fn alphanumeric(c: char, variant: Variant) -> Option<char> {
    let latin = |upper: u32, lower: u32| match c {
        'A'..='Z' => char::from_u32(upper + c as u32 - 'A' as u32),
        'a'..='z' => char::from_u32(lower + c as u32 - 'a' as u32),
        _ => None,
    };
    let digit = |zero: u32| c.to_digit(10).and_then(|d| char::from_u32(zero + d));
    let greek = |alpha: u32| greek_index(c).and_then(|i| char::from_u32(alpha + i));
    match variant {
        Variant::Normal => None,
        Variant::Italic => match c {
            'h' => Some('ℎ'),
            'ı' => Some('𝚤'),
            'ȷ' => Some('𝚥'),
            _ => latin(0x1D434, 0x1D44E).or_else(|| greek(0x1D6E2)),
        },
        Variant::Bold => latin(0x1D400, 0x1D41A).or_else(|| digit(0x1D7CE)).or_else(|| greek(0x1D6A8)),
        Variant::BoldItalic => latin(0x1D468, 0x1D482).or_else(|| greek(0x1D71C)),
        Variant::Script | Variant::Fraktur | Variant::DoubleStruck => letterlike(c, variant).or_else(|| match variant {
            Variant::Script => latin(0x1D49C, 0x1D4B6),
            Variant::Fraktur => latin(0x1D504, 0x1D51E),
            _ => latin(0x1D538, 0x1D552).or_else(|| digit(0x1D7D8)),
        }),
        Variant::SansSerif => latin(0x1D5A0, 0x1D5BA).or_else(|| digit(0x1D7E2)),
        Variant::Monospace => latin(0x1D670, 0x1D68A).or_else(|| digit(0x1D7F6)),
    }
}

/// The letterlike symbols that fill the gaps of the script, Fraktur and double-struck alphabets: they are in most
/// faces, so they serve even where the math face has no alphanumerics.
pub(crate) fn letterlike(c: char, variant: Variant) -> Option<char> {
    let table: &[(char, char)] = match variant {
        Variant::Script => &[
            ('B', 'ℬ'),
            ('E', 'ℰ'),
            ('F', 'ℱ'),
            ('H', 'ℋ'),
            ('I', 'ℐ'),
            ('L', 'ℒ'),
            ('M', 'ℳ'),
            ('R', 'ℛ'),
            ('e', 'ℯ'),
            ('g', 'ℊ'),
            ('o', 'ℴ'),
        ],
        Variant::Fraktur => &[('C', 'ℭ'), ('H', 'ℌ'), ('I', 'ℑ'), ('R', 'ℜ'), ('Z', 'ℨ')],
        Variant::DoubleStruck => &[('C', 'ℂ'), ('H', 'ℍ'), ('N', 'ℕ'), ('P', 'ℙ'), ('Q', 'ℚ'), ('R', 'ℝ'), ('Z', 'ℤ')],
        _ => &[],
    };
    table.iter().find(|p| p.0 == c).map(|p| p.1)
}

// MARK: - Metrics

/// How far a symbol reaches above and below the baseline, in ems: its ink, near enough, in STIX Two Math, by
/// the shape it has. None for what this does not know.
pub(crate) fn extent(c: char, slanted: bool) -> Option<(f32, f32)> {
    Some(match c {
        ' ' | '\u{a0}' => (0.0, 0.0),
        'f' if slanted => (0.711, 0.225),
        'b' | 'd' | 'f' | 'h' | 'k' | 'l' => (0.706, 0.01),
        't' => (0.61, 0.01),
        'i' => (0.673, 0.01),
        'j' => (0.673, 0.225),
        'g' | 'p' | 'q' | 'y' => (0.485, 0.225),
        'a'..='z' | 'ı' => (0.485, 0.01),
        'ȷ' => (0.482, 0.235),
        'Q' => (0.669, 0.173),
        'A'..='Z' => (0.662, 0.01),
        '0'..='9' => (0.647, 0.012),
        'δ' | 'θ' | 'λ' | 'ϑ' | '∂' | 'ð' => (0.715, 0.014),
        'β' | 'ζ' | 'ξ' | 'ψ' | 'ϕ' => (0.74, 0.225),
        'γ' | 'η' | 'μ' | 'ρ' | 'φ' | 'χ' | 'ϱ' | 'ς' | 'ϝ' => (0.487, 0.225),
        'α'..='ω' | 'ϵ' | 'ϰ' | 'ϖ' => (0.485, 0.014),
        'Α'..='Ω' => (0.669, 0.0),
        '(' | ')' | '[' | ']' | '{' | '}' | '⟨' | '⟩' | '⌊' | '⌋' | '⌈' | '⌉' | '⟮' | '⟯' => (0.736, 0.196),
        '|' | '‖' | '∣' | '∥' | '∤' | '∦' => (0.706, 0.22),
        '/' | '\\' | '∖' => (0.709, 0.089),
        '+' | '−' | '±' | '∓' | '×' | '÷' | '∔' => (0.576, 0.09),
        '=' | '≡' | '∼' | '≃' | '≈' | '≍' | '∝' | '∞' => (0.49, 0.0),
        '<' | '>' | '⊂' | '⊃' | '∈' | '∋' | '≺' | '≻' | '⊏' | '⊐' | '⊲' | '⊳' | '≅' | '≪' | '≫' => (0.547, 0.027),
        '≤' | '≥' | '⊆' | '⊇' | '⪯' | '⪰' | '⊑' | '⊒' | '⩽' | '⩾' | '⊴' | '⊵' | '⊊' | '⊋' | '≲' | '≳' => (0.64, 0.14),
        '≠' | '∉' | '∌' | '≮' | '≯' | '⊄' | '⊅' | '≢' | '⊀' | '⊁' | '≰' | '≱' | '⊈' | '⊉' | '≇' => (0.678, 0.16),
        '→' | '←' | '↔' | '↦' | '⟶' | '⟵' | '⟷' | '⟼' | '↪' | '↩' | '↠' | '↞' | '⇝' | '↛' | '↚' | '↮' => (0.46, 0.0),
        '⇒' | '⇐' | '⇔' | '⟹' | '⟸' | '⟺' | '⇏' | '⇍' | '⇎' | '⇌' | '⇋' | '⇉' | '⇇' => (0.564, 0.046),
        '↑' | '↓' | '⇑' | '⇓' | '↗' | '↘' | '↙' | '↖' => (0.678, 0.16),
        '↕' | '⇕' => (0.747, 0.23),
        '∑' | '∏' | '∐' => (0.782, 0.248),
        '∫' | '∬' | '∭' | '∮' | '∯' | '∰' => (0.727, 0.226),
        '⋃' | '⋂' | '⨁' | '⨂' | '⨀' | '⨄' | '⨆' | '⋁' | '⋀' => (0.786, 0.27),
        '∪' | '∩' | '∧' | '∨' | '⊔' | '⊓' | '⊎' => (0.549, 0.032),
        '⊕' | '⊖' | '⊗' | '⊘' | '⊙' => (0.638, 0.122),
        '⋅' | '∘' | '∙' | '∗' | '⋆' | '⋄' => (0.5, 0.0),
        '∀' | '∃' | '∇' | '⊤' | '⊥' | '⊢' | '⊣' | '⊨' | '⊩' => (0.678, 0.0),
        '△' | '▽' => (0.83, 0.13),
        '∄' => (0.793, 0.125),
        '¬' => (0.416, 0.0),
        '∅' => (0.597, 0.081),
        'ℏ' | 'ℓ' | 'ℜ' | 'ℑ' | 'ℵ' | 'ℶ' | 'ℷ' => (0.706, 0.022),
        '′' | '‵' => (0.703, 0.0),
        '…' | '.' => (0.114, 0.008),
        ',' => (0.121, 0.132),
        ';' => (0.478, 0.132),
        ':' => (0.478, 0.008),
        '!' | '?' => (0.669, 0.008),
        '⋯' => (0.32, 0.0),
        '⋮' => (0.626, 0.107),
        '⋱' => (0.536, 0.017),
        '√' => (0.922, 0.265),
        _ => return None,
    })
}

/// How far an italic letter leans out past its advance, in ems (STIX Two Math's italic corrections).
pub(crate) fn italic_correction(c: char) -> f32 {
    const UPPER: [u8; 26] = [0, 30, 50, 20, 30, 65, 25, 45, 45, 60, 65, 0, 45, 65, 20, 35, 20, 15, 30, 65, 75, 100, 100, 80, 110, 35];
    const LOWER: [u8; 26] = [0, 5, 0, 20, 0, 20, 0, 10, 20, 20, 5, 20, 0, 0, 0, 0, 0, 0, 0, 15, 0, 15, 15, 10, 15, 10];
    let thousandths = match c {
        'A'..='Z' => UPPER[c as usize - 'A' as usize],
        'a'..='z' => LOWER[c as usize - 'a' as usize],
        'β' => 30,
        'δ' | 'ζ' => 20,
        'θ' | 'ξ' | 'ϑ' => 25,
        'κ' => 10,
        _ => 0,
    };
    thousandths as f32 / 1000.0
}

/// How far right of the middle of an italic letter an accent over it is centred, in ems (after STIX Two Math's
/// top accent attachments): the top of a slanted letter is right of its middle.
pub(crate) fn skew(c: char) -> f32 {
    const UPPER: [u8; 26] = [139, 83, 152, 69, 103, 118, 131, 101, 98, 136, 122, 5, 85, 103, 96, 95, 96, 70, 108, 100, 114, 120, 93, 111, 116, 97];
    const LOWER: [u8; 26] = [62, 91, 83, 102, 88, 181, 48, 105, 83, 144, 83, 81, 65, 57, 57, 111, 81, 59, 72, 61, 52, 68, 76, 65, 75, 63];
    let thousandths = match c {
        'A'..='Z' => UPPER[c as usize - 'A' as usize],
        'a'..='z' => LOWER[c as usize - 'a' as usize],
        c if greek_index(c).is_some() => 70,
        _ => 0,
    };
    thousandths as f32 / 1000.0
}

/// Whether a big operator is an integral, whose display form is taller and whose scripts lean with it.
pub(crate) fn is_integral(c: char) -> bool {
    ('∫'..='∳').contains(&c)
}
