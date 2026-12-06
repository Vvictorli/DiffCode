import Foundation

/// What TeX's commands stand for (symbols with their classes, operators, functions, accents, delimiters, fonts,
/// colours, environments), the alphabets of `\mathbf` and the like in Unicode, and how tall the symbols are.
/// The Rust port is `windows/crates/core/src/math/symbols.rs`, table for table.
enum MathSymbols {
    /// The space `~` and `\ ` make, in mu.
    static let nbspMu = 4.5

    /// Commands that stand for one symbol: the command, the symbol and its class.
    static let symbols: [(String, String, MathClass)] = [
        ("alpha", "α", .ord),
        ("beta", "β", .ord),
        ("gamma", "γ", .ord),
        ("delta", "δ", .ord),
        ("epsilon", "ϵ", .ord),
        ("varepsilon", "ε", .ord),
        ("zeta", "ζ", .ord),
        ("eta", "η", .ord),
        ("theta", "θ", .ord),
        ("vartheta", "ϑ", .ord),
        ("iota", "ι", .ord),
        ("kappa", "κ", .ord),
        ("varkappa", "ϰ", .ord),
        ("lambda", "λ", .ord),
        ("mu", "μ", .ord),
        ("nu", "ν", .ord),
        ("xi", "ξ", .ord),
        ("omicron", "ο", .ord),
        ("pi", "π", .ord),
        ("varpi", "ϖ", .ord),
        ("rho", "ρ", .ord),
        ("varrho", "ϱ", .ord),
        ("sigma", "σ", .ord),
        ("varsigma", "ς", .ord),
        ("tau", "τ", .ord),
        ("upsilon", "υ", .ord),
        ("phi", "ϕ", .ord),
        ("varphi", "φ", .ord),
        ("chi", "χ", .ord),
        ("psi", "ψ", .ord),
        ("omega", "ω", .ord),
        ("digamma", "ϝ", .ord),
        ("Gamma", "Γ", .ord),
        ("Delta", "Δ", .ord),
        ("Theta", "Θ", .ord),
        ("Lambda", "Λ", .ord),
        ("Xi", "Ξ", .ord),
        ("Pi", "Π", .ord),
        ("Sigma", "Σ", .ord),
        ("Upsilon", "Υ", .ord),
        ("Phi", "Φ", .ord),
        ("Psi", "Ψ", .ord),
        ("Omega", "Ω", .ord),
        ("pm", "±", .bin),
        ("mp", "∓", .bin),
        ("times", "×", .bin),
        ("div", "÷", .bin),
        ("cdot", "⋅", .bin),
        ("ast", "∗", .bin),
        ("star", "⋆", .bin),
        ("circ", "∘", .bin),
        ("bullet", "∙", .bin),
        ("oplus", "⊕", .bin),
        ("ominus", "⊖", .bin),
        ("otimes", "⊗", .bin),
        ("oslash", "⊘", .bin),
        ("odot", "⊙", .bin),
        ("cup", "∪", .bin),
        ("cap", "∩", .bin),
        ("sqcup", "⊔", .bin),
        ("sqcap", "⊓", .bin),
        ("uplus", "⊎", .bin),
        ("vee", "∨", .bin),
        ("lor", "∨", .bin),
        ("wedge", "∧", .bin),
        ("land", "∧", .bin),
        ("setminus", "∖", .bin),
        ("smallsetminus", "∖", .bin),
        ("wr", "≀", .bin),
        ("diamond", "⋄", .bin),
        ("bigtriangleup", "△", .bin),
        ("bigtriangledown", "▽", .bin),
        ("triangleleft", "◃", .bin),
        ("triangleright", "▹", .bin),
        ("lhd", "⊲", .bin),
        ("rhd", "⊳", .bin),
        ("unlhd", "⊴", .bin),
        ("unrhd", "⊵", .bin),
        ("dagger", "†", .bin),
        ("ddagger", "‡", .bin),
        ("amalg", "⨿", .bin),
        ("bigcirc", "◯", .bin),
        ("ltimes", "⋉", .bin),
        ("rtimes", "⋊", .bin),
        ("boxplus", "⊞", .bin),
        ("boxminus", "⊟", .bin),
        ("boxtimes", "⊠", .bin),
        ("boxdot", "⊡", .bin),
        ("dotplus", "∔", .bin),
        ("divideontimes", "⋇", .bin),
        ("intercal", "⊺", .bin),
        ("barwedge", "⊼", .bin),
        ("veebar", "⊻", .bin),
        ("leq", "≤", .rel),
        ("le", "≤", .rel),
        ("geq", "≥", .rel),
        ("ge", "≥", .rel),
        ("neq", "≠", .rel),
        ("ne", "≠", .rel),
        ("equiv", "≡", .rel),
        ("approx", "≈", .rel),
        ("approxeq", "≊", .rel),
        ("sim", "∼", .rel),
        ("simeq", "≃", .rel),
        ("cong", "≅", .rel),
        ("propto", "∝", .rel),
        ("ll", "≪", .rel),
        ("gg", "≫", .rel),
        ("prec", "≺", .rel),
        ("succ", "≻", .rel),
        ("preceq", "⪯", .rel),
        ("succeq", "⪰", .rel),
        ("subset", "⊂", .rel),
        ("supset", "⊃", .rel),
        ("subseteq", "⊆", .rel),
        ("supseteq", "⊇", .rel),
        ("subsetneq", "⊊", .rel),
        ("supsetneq", "⊋", .rel),
        ("sqsubset", "⊏", .rel),
        ("sqsupset", "⊐", .rel),
        ("sqsubseteq", "⊑", .rel),
        ("sqsupseteq", "⊒", .rel),
        ("in", "∈", .rel),
        ("ni", "∋", .rel),
        ("owns", "∋", .rel),
        ("notin", "∉", .rel),
        ("mid", "∣", .rel),
        ("nmid", "∤", .rel),
        ("parallel", "∥", .rel),
        ("nparallel", "∦", .rel),
        ("perp", "⊥", .rel),
        ("vdash", "⊢", .rel),
        ("dashv", "⊣", .rel),
        ("models", "⊨", .rel),
        ("vDash", "⊨", .rel),
        ("Vdash", "⊩", .rel),
        ("smile", "⌣", .rel),
        ("frown", "⌢", .rel),
        ("asymp", "≍", .rel),
        ("doteq", "≐", .rel),
        ("bowtie", "⋈", .rel),
        ("Join", "⋈", .rel),
        ("coloneqq", "≔", .rel),
        ("eqqcolon", "≕", .rel),
        ("leqslant", "⩽", .rel),
        ("geqslant", "⩾", .rel),
        ("lesssim", "≲", .rel),
        ("gtrsim", "≳", .rel),
        ("triangleq", "≜", .rel),
        ("nleq", "≰", .rel),
        ("ngeq", "≱", .rel),
        ("nless", "≮", .rel),
        ("ngtr", "≯", .rel),
        ("nsim", "≁", .rel),
        ("ncong", "≇", .rel),
        ("nsubseteq", "⊈", .rel),
        ("nsupseteq", "⊉", .rel),
        ("lt", "<", .rel),
        ("gt", ">", .rel),
        ("to", "→", .rel),
        ("rightarrow", "→", .rel),
        ("leftarrow", "←", .rel),
        ("gets", "←", .rel),
        ("leftrightarrow", "↔", .rel),
        ("Rightarrow", "⇒", .rel),
        ("Leftarrow", "⇐", .rel),
        ("Leftrightarrow", "⇔", .rel),
        ("longrightarrow", "⟶", .rel),
        ("longleftarrow", "⟵", .rel),
        ("longleftrightarrow", "⟷", .rel),
        ("Longrightarrow", "⟹", .rel),
        ("Longleftarrow", "⟸", .rel),
        ("Longleftrightarrow", "⟺", .rel),
        ("implies", "⟹", .rel),
        ("impliedby", "⟸", .rel),
        ("iff", "⟺", .rel),
        ("mapsto", "↦", .rel),
        ("longmapsto", "⟼", .rel),
        ("hookrightarrow", "↪", .rel),
        ("hookleftarrow", "↩", .rel),
        ("uparrow", "↑", .rel),
        ("downarrow", "↓", .rel),
        ("updownarrow", "↕", .rel),
        ("Uparrow", "⇑", .rel),
        ("Downarrow", "⇓", .rel),
        ("Updownarrow", "⇕", .rel),
        ("nearrow", "↗", .rel),
        ("searrow", "↘", .rel),
        ("swarrow", "↙", .rel),
        ("nwarrow", "↖", .rel),
        ("rightharpoonup", "⇀", .rel),
        ("rightharpoondown", "⇁", .rel),
        ("leftharpoonup", "↼", .rel),
        ("leftharpoondown", "↽", .rel),
        ("rightleftharpoons", "⇌", .rel),
        ("leftrightharpoons", "⇋", .rel),
        ("leadsto", "⇝", .rel),
        ("rightsquigarrow", "⇝", .rel),
        ("twoheadrightarrow", "↠", .rel),
        ("twoheadleftarrow", "↞", .rel),
        ("rightrightarrows", "⇉", .rel),
        ("leftleftarrows", "⇇", .rel),
        ("circlearrowleft", "↺", .rel),
        ("circlearrowright", "↻", .rel),
        ("nrightarrow", "↛", .rel),
        ("nleftarrow", "↚", .rel),
        ("nRightarrow", "⇏", .rel),
        ("nLeftarrow", "⇍", .rel),
        ("nleftrightarrow", "↮", .rel),
        ("nLeftrightarrow", "⇎", .rel),
        ("infty", "∞", .ord),
        ("partial", "∂", .ord),
        ("nabla", "∇", .ord),
        ("forall", "∀", .ord),
        ("exists", "∃", .ord),
        ("nexists", "∄", .ord),
        ("neg", "¬", .ord),
        ("lnot", "¬", .ord),
        ("emptyset", "∅", .ord),
        ("varnothing", "⌀", .ord),
        ("hbar", "ℏ", .ord),
        ("hslash", "ℏ", .ord),
        ("ell", "ℓ", .ord),
        ("Re", "ℜ", .ord),
        ("Im", "ℑ", .ord),
        ("wp", "℘", .ord),
        ("aleph", "ℵ", .ord),
        ("beth", "ℶ", .ord),
        ("gimel", "ℷ", .ord),
        ("prime", "′", .ord),
        ("backprime", "‵", .ord),
        ("angle", "∠", .ord),
        ("measuredangle", "∡", .ord),
        ("triangle", "△", .ord),
        ("triangledown", "▿", .ord),
        ("top", "⊤", .ord),
        ("bot", "⊥", .ord),
        ("therefore", "∴", .rel),
        ("because", "∵", .rel),
        ("ldots", "…", .inner),
        ("dots", "…", .inner),
        ("dotsc", "…", .inner),
        ("dotso", "…", .inner),
        ("cdots", "⋯", .inner),
        ("dotsb", "⋯", .inner),
        ("dotsm", "⋯", .inner),
        ("vdots", "⋮", .ord),
        ("ddots", "⋱", .inner),
        ("surd", "√", .ord),
        ("flat", "♭", .ord),
        ("natural", "♮", .ord),
        ("sharp", "♯", .ord),
        ("clubsuit", "♣", .ord),
        ("diamondsuit", "♢", .ord),
        ("heartsuit", "♡", .ord),
        ("spadesuit", "♠", .ord),
        ("checkmark", "✓", .ord),
        ("square", "□", .ord),
        ("Box", "□", .ord),
        ("blacksquare", "■", .ord),
        ("lozenge", "◊", .ord),
        ("blacklozenge", "⧫", .ord),
        ("bigstar", "★", .ord),
        ("complement", "∁", .ord),
        ("Finv", "Ⅎ", .ord),
        ("mho", "℧", .ord),
        ("eth", "ð", .ord),
        ("imath", "ı", .ord),
        ("jmath", "ȷ", .ord),
        ("S", "§", .ord),
        ("P", "¶", .ord),
        ("copyright", "©", .ord),
        ("pounds", "£", .ord),
        ("degree", "°", .ord),
        ("langle", "⟨", .open),
        ("rangle", "⟩", .close),
        ("lbrace", "{", .open),
        ("rbrace", "}", .close),
        ("{", "{", .open),
        ("}", "}", .close),
        ("lbrack", "[", .open),
        ("rbrack", "]", .close),
        ("lfloor", "⌊", .open),
        ("rfloor", "⌋", .close),
        ("lceil", "⌈", .open),
        ("rceil", "⌉", .close),
        ("lgroup", "⟮", .open),
        ("rgroup", "⟯", .close),
        ("vert", "|", .ord),
        ("lvert", "|", .open),
        ("rvert", "|", .close),
        ("Vert", "‖", .ord),
        ("|", "‖", .ord),
        ("lVert", "‖", .open),
        ("rVert", "‖", .close),
        ("backslash", "\\", .ord),
        ("colon", ":", .punct),
        ("cdotp", "⋅", .punct),
        ("ldotp", ".", .punct),
        ("#", "#", .ord),
        ("$", "$", .ord),
        ("%", "%", .ord),
        ("&", "&", .ord),
        ("_", "_", .ord),
    ]

    /// Big operators: the symbol, and whether its limits go above and below it in display style.
    static let operators: [(String, String, Bool)] = [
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
    ]

    /// Function names set upright: the name as shown, and whether its limits go below it in display style.
    static let functions: [(String, String, Bool)] = [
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
    ]

    /// Relations `\not` has a symbol for.
    static let negations: [(String, String)] = [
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
    ]

    /// The first entry of each name and of each symbol, for looking them up.
    static let symbolByName: [String: (String, MathClass)] = {
        var map: [String: (String, MathClass)] = [:]
        for (name, text, kind) in symbols where map[name] == nil { map[name] = (text, kind) }
        return map
    }()
    static let classByText: [String: MathClass] = {
        var map: [String: MathClass] = [:]
        for (_, text, kind) in symbols where map[text] == nil { map[text] = kind }
        return map
    }()

    static func symbol(_ name: String) -> (String, MathClass)? {
        symbolByName[name]
    }

    /// A character typed as itself: the symbol it stands for in mathematics and its class.
    static func character(_ c: Unicode.Scalar) -> (String, MathClass) {
        let kind: MathClass
        switch c {
        case "+", "-", "*": kind = .bin
        case "=", "<", ">", ":": kind = .rel
        case ",", ";": kind = .punct
        case "(", "[": kind = .open
        case ")", "]", "!", "?": kind = .close
        case let c where c.isASCII: kind = .ord
        default: kind = classByText[String(Character(c))] ?? .ord
        }
        let shown: Unicode.Scalar = c == "-" ? "−" : c == "*" ? "∗" : c
        return (String(Character(shown)), kind)
    }

    /// A relation struck through by `\not`.
    static func negated(_ text: String) -> String {
        negations.first { $0.0 == text }?.1 ?? text + "\u{338}"
    }

    static func op(_ name: String) -> (String, Bool)? {
        operators.first { $0.0 == name }.map { ($0.1, $0.2) }
    }

    /// A big operator typed as itself (`∑` for `\sum`).
    static func operatorChar(_ c: Unicode.Scalar) -> (String, Bool)? {
        let text = String(Character(c))
        return operators.first { $0.1 == text }.map { ($0.1, $0.2) }
    }

    static func function(_ name: String) -> (String, Bool)? {
        functions.first { $0.0 == name }.map { ($0.1, $0.2) }
    }

    /// Where an operator's limits go when nothing says otherwise.
    static func naturalLimits(_ text: String, symbol: Bool) -> Bool {
        symbol ? operators.contains { $0.1 == text && $0.2 && $0.0 != "intop" } : functions.contains { $0.1 == text && $0.2 }
    }

    /// Spaces, in mu.
    static func space(_ name: String) -> Double? {
        switch name {
        case ",", "thinspace": return 3
        case ":", ">", "medspace": return 4
        case ";", "thickspace": return 5
        case "!", "negthinspace": return -3
        case "negmedspace": return -4
        case "negthickspace": return -5
        case " ", "space", "nobreakspace": return nbspMu
        case "enspace", "enskip": return 9
        case "quad": return 18
        case "qquad": return 36
        default: return nil
        }
    }

    static let accents: [(String, MathAccent)] = [
        ("hat", .hat), ("check", .check), ("tilde", .tilde), ("acute", .acute), ("grave", .grave), ("dot", .dot),
        ("ddot", .ddot), ("breve", .breve), ("bar", .bar), ("vec", .vec), ("mathring", .ring), ("widehat", .wideHat),
        ("widetilde", .wideTilde), ("overline", .overline), ("underline", .underline), ("overrightarrow", .overRightArrow),
        ("overleftarrow", .overLeftArrow), ("overbrace", .overBrace), ("underbrace", .underBrace),
    ]

    static func accent(_ name: String) -> MathAccent? {
        accents.first { $0.0 == name }?.1
    }

    /// The command an accent is written with.
    static func accentName(_ accent: MathAccent) -> String {
        accents.first { $0.1 == accent }?.0 ?? ""
    }

    /// `\mathbf{…}` and the like.
    static func font(_ name: String) -> MathVariant? {
        switch name {
        case "mathrm", "mathup": return .normal
        case "mathit", "mathnormal": return .italic
        case "mathbf": return .bold
        case "boldsymbol", "bm": return .boldItalic
        case "mathsf": return .sansSerif
        case "mathtt": return .monospace
        case "mathcal", "mathscr": return .script
        case "mathfrak": return .fraktur
        case "mathbb": return .doubleStruck
        default: return nil
        }
    }

    /// The old switches (`\rm`), over what follows in the group.
    static func fontSwitch(_ name: String) -> MathVariant? {
        switch name {
        case "rm": return .normal
        case "it": return .italic
        case "bf": return .bold
        case "sf": return .sansSerif
        case "tt": return .monospace
        case "cal": return .script
        default: return nil
        }
    }

    /// `\text{…}` and the like.
    static func textFont(_ name: String) -> MathVariant? {
        switch name {
        case "text", "textrm", "textnormal", "textup", "mbox", "hbox": return .normal
        case "textbf": return .bold
        case "textit", "textsl", "emph": return .italic
        case "textsf": return .sansSerif
        case "texttt": return .monospace
        default: return nil
        }
    }

    static func classCommand(_ name: String) -> MathClass? {
        switch name {
        case "mathord": return .ord
        case "mathop": return .op
        case "mathbin": return .bin
        case "mathrel": return .rel
        case "mathopen": return .open
        case "mathclose": return .close
        case "mathpunct": return .punct
        case "mathinner": return .inner
        default: return nil
        }
    }

    static func style(_ name: String) -> MathLevel? {
        switch name {
        case "displaystyle": return .display
        case "textstyle": return .text
        case "scriptstyle": return .script
        case "scriptscriptstyle": return .scriptScript
        default: return nil
        }
    }

    /// `\big` and the like: the size (1 to 4), and the class the `l`, `r` and `m` forms give.
    static func big(_ name: String) -> (Int, MathClass)? {
        var stem = name
        var kind = MathClass.ord
        switch name.last {
        case "l": kind = .open; stem.removeLast()
        case "r": kind = .close; stem.removeLast()
        case "m": kind = .rel; stem.removeLast()
        default: break
        }
        switch stem {
        case "big": return (1, kind)
        case "Big": return (2, kind)
        case "bigg": return (3, kind)
        case "Bigg": return (4, kind)
        default: return nil
        }
    }

    static func fraction(_ name: String) -> MathFracKind? {
        switch name {
        case "frac": return .frac
        case "dfrac": return .dfrac
        case "tfrac": return .tfrac
        case "cfrac": return .cfrac
        case "binom": return .binom
        case "dbinom": return .dbinom
        case "tbinom": return .tbinom
        default: return nil
        }
    }

    /// What may follow `\left` and the like, as a character.
    static func delimiterChar(_ c: Unicode.Scalar) -> String? {
        switch c {
        case "(", ")", "[", "]", "|", "/", ".", "‖", "⌊", "⌋", "⌈", "⌉", "↑", "↓", "↕", "⇑", "⇓", "⇕": return String(Character(c))
        case "<", "⟨": return "⟨"
        case ">", "⟩": return "⟩"
        default: return nil
        }
    }

    /// What may follow `\left` and the like, as a command.
    static func delimiterCommand(_ name: String) -> String? {
        switch name {
        case "{", "lbrace": return "{"
        case "}", "rbrace": return "}"
        case "lbrack": return "["
        case "rbrack": return "]"
        case "langle": return "⟨"
        case "rangle": return "⟩"
        case "vert", "lvert", "rvert": return "|"
        case "|", "Vert", "lVert", "rVert": return "‖"
        case "lfloor": return "⌊"
        case "rfloor": return "⌋"
        case "lceil": return "⌈"
        case "rceil": return "⌉"
        case "backslash": return "\\"
        case "uparrow": return "↑"
        case "downarrow": return "↓"
        case "updownarrow": return "↕"
        case "Uparrow": return "⇑"
        case "Downarrow": return "⇓"
        case "Updownarrow": return "⇕"
        default: return nil
        }
    }

    /// The environments there are, by name.
    static let environments = [
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix", "cases", "rcases", "array",
        "aligned", "align", "align*", "split", "gathered", "gather", "gather*", "equation", "equation*",
    ]

    static func environment(_ name: String) -> String? {
        environments.contains(name) ? name : nil
    }

    static let colors: [(String, UInt32)] = [
        ("black", 0x000000), ("white", 0xFFFFFF), ("red", 0xFF0000), ("green", 0x008000), ("blue", 0x0000FF),
        ("cyan", 0x00FFFF), ("magenta", 0xFF00FF), ("yellow", 0xFFFF00), ("gray", 0x808080), ("grey", 0x808080),
        ("darkgray", 0xA9A9A9), ("lightgray", 0xD3D3D3), ("orange", 0xFFA500), ("purple", 0x800080),
        ("brown", 0xA52A2A), ("pink", 0xFFC0CB), ("lime", 0x00FF00), ("olive", 0x808000), ("teal", 0x008080),
        ("navy", 0x000080), ("maroon", 0x800000), ("violet", 0xEE82EE), ("silver", 0xC0C0C0), ("gold", 0xFFD700),
        ("indigo", 0x4B0082), ("aqua", 0x00FFFF), ("fuchsia", 0xFF00FF), ("crimson", 0xDC143C), ("coral", 0xFF7F50),
        ("salmon", 0xFA8072), ("tomato", 0xFF6347), ("turquoise", 0x40E0D0), ("skyblue", 0x87CEEB),
        ("royalblue", 0x4169E1), ("steelblue", 0x4682B4), ("darkblue", 0x00008B), ("darkred", 0x8B0000),
        ("darkgreen", 0x006400), ("forestgreen", 0x228B22), ("seagreen", 0x2E8B57), ("orangered", 0xFF4500),
        ("goldenrod", 0xDAA520), ("chocolate", 0xD2691E), ("plum", 0xDDA0DD), ("orchid", 0xDA70D6), ("tan", 0xD2B48C),
    ]

    /// A colour by name (those of CSS that TeX users write) or as `#RRGGBB`, `#RGB` or `RRGGBB`.
    static func color(_ text: String) -> UInt32? {
        let hex = text.hasPrefix("#") ? String(text.dropFirst()) : text
        let bytes = Array(hex.utf8)
        let digits = bytes.count == 6 || (bytes.count == 3 && text.hasPrefix("#"))
        let isHex = { (b: UInt8) in (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66) }
        if digits && bytes.allSatisfy(isHex), let value = UInt32(hex, radix: 16) {
            if bytes.count == 6 { return value }
            let (r, g, b) = ((value >> 8) & 0xF, (value >> 4) & 0xF, value & 0xF)
            return ((r * 0x11) << 16) | ((g * 0x11) << 8) | (b * 0x11)
        }
        let lower = String(String.UnicodeScalarView(text.unicodeScalars.map { ("A"..."Z").contains($0) ? Unicode.Scalar($0.value + 32)! : $0 }))
        return colors.first { $0.0 == lower }?.1
    }

    // MARK: - Alphabets

    /// Letters TeX sets in italic when no font is asked for: Latin, lowercase Greek, dotless i and j.
    static func isItalicByDefault(_ c: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("α"..."ω").contains(c) || "ϵϑϰϕϱϖıȷ".unicodeScalars.contains(c)
    }

    /// Where a Greek letter stands in each Greek alphabet of the Mathematical Alphanumeric Symbols.
    static func greekIndex(_ c: Unicode.Scalar) -> UInt32? {
        let code = c.value
        switch c {
        case "Α"..."Ω" where code != 0x3A2: return code - 0x391
        case "ϴ": return 17
        case "∇": return 25
        case "α"..."ω": return 26 + code - 0x3B1
        case "∂": return 51
        case "ϵ": return 52
        case "ϑ": return 53
        case "ϰ": return 54
        case "ϕ": return 55
        case "ϱ": return 56
        case "ϖ": return 57
        default: return nil
        }
    }

    /// `c` in the alphabet `variant` of the Mathematical Alphanumeric Symbols, with the letterlike symbols that
    /// stand in for its gaps (ℎ, ℬ, ℝ…); nil where the alphabet has no such letter.
    static func alphanumeric(_ c: Unicode.Scalar, _ variant: MathVariant) -> Unicode.Scalar? {
        func latin(_ upper: UInt32, _ lower: UInt32) -> Unicode.Scalar? {
            switch c {
            case "A"..."Z": return Unicode.Scalar(upper + c.value - 0x41)
            case "a"..."z": return Unicode.Scalar(lower + c.value - 0x61)
            default: return nil
            }
        }
        func digit(_ zero: UInt32) -> Unicode.Scalar? {
            ("0"..."9").contains(c) ? Unicode.Scalar(zero + c.value - 0x30) : nil
        }
        func greek(_ alpha: UInt32) -> Unicode.Scalar? {
            greekIndex(c).flatMap { Unicode.Scalar(alpha + $0) }
        }
        switch variant {
        case .normal: return nil
        case .italic:
            switch c {
            case "h": return "ℎ"
            case "ı": return "𝚤"
            case "ȷ": return "𝚥"
            default: return latin(0x1D434, 0x1D44E) ?? greek(0x1D6E2)
            }
        case .bold: return latin(0x1D400, 0x1D41A) ?? digit(0x1D7CE) ?? greek(0x1D6A8)
        case .boldItalic: return latin(0x1D468, 0x1D482) ?? greek(0x1D71C)
        case .script: return letterlike(c, variant) ?? latin(0x1D49C, 0x1D4B6)
        case .fraktur: return letterlike(c, variant) ?? latin(0x1D504, 0x1D51E)
        case .doubleStruck: return letterlike(c, variant) ?? latin(0x1D538, 0x1D552) ?? digit(0x1D7D8)
        case .sansSerif: return latin(0x1D5A0, 0x1D5BA) ?? digit(0x1D7E2)
        case .monospace: return latin(0x1D670, 0x1D68A) ?? digit(0x1D7F6)
        }
    }

    /// The letterlike symbols that fill the gaps of the script, Fraktur and double-struck alphabets: they are in
    /// most faces, so they serve even where the math face has no alphanumerics.
    static func letterlike(_ c: Unicode.Scalar, _ variant: MathVariant) -> Unicode.Scalar? {
        let table: [Unicode.Scalar: Unicode.Scalar]
        switch variant {
        case .script: table = ["B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ", "M": "ℳ", "R": "ℛ", "e": "ℯ", "g": "ℊ", "o": "ℴ"]
        case .fraktur: table = ["C": "ℭ", "H": "ℌ", "I": "ℑ", "R": "ℜ", "Z": "ℨ"]
        case .doubleStruck: table = ["C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ"]
        default: return nil
        }
        return table[c]
    }


    // MARK: - Metrics

    /// How far a symbol reaches above and below the baseline, in ems: its ink, near enough, in STIX Two Math, by
    /// the shape it has. Nil for what this does not know.
    static func extent(_ c: Unicode.Scalar, slanted: Bool) -> (Double, Double)? {
        switch c {
        case " ", "\u{a0}": return (0.0, 0.0)
        case "f" where slanted: return (0.711, 0.225)
        case "b", "d", "f", "h", "k", "l": return (0.706, 0.01)
        case "t": return (0.61, 0.01)
        case "i": return (0.673, 0.01)
        case "j": return (0.673, 0.225)
        case "g", "p", "q", "y": return (0.485, 0.225)
        case "a"..."z", "ı": return (0.485, 0.01)
        case "ȷ": return (0.482, 0.235)
        case "Q": return (0.669, 0.173)
        case "A"..."Z": return (0.662, 0.01)
        case "0"..."9": return (0.647, 0.012)
        case "δ", "θ", "λ", "ϑ", "∂", "ð": return (0.715, 0.014)
        case "β", "ζ", "ξ", "ψ", "ϕ": return (0.74, 0.225)
        case "γ", "η", "μ", "ρ", "φ", "χ", "ϱ", "ς", "ϝ": return (0.487, 0.225)
        case "α"..."ω", "ϵ", "ϰ", "ϖ": return (0.485, 0.014)
        case "Α"..."Ω": return (0.669, 0.0)
        case "(", ")", "[", "]", "{", "}", "⟨", "⟩", "⌊", "⌋", "⌈", "⌉", "⟮", "⟯": return (0.736, 0.196)
        case "|", "‖", "∣", "∥", "∤", "∦": return (0.706, 0.22)
        case "/", "\\", "∖": return (0.709, 0.089)
        case "+", "−", "±", "∓", "×", "÷", "∔": return (0.576, 0.09)
        case "=", "≡", "∼", "≃", "≈", "≍", "∝", "∞": return (0.49, 0.0)
        case "<", ">", "⊂", "⊃", "∈", "∋", "≺", "≻", "⊏", "⊐", "⊲", "⊳", "≅", "≪", "≫": return (0.547, 0.027)
        case "≤", "≥", "⊆", "⊇", "⪯", "⪰", "⊑", "⊒", "⩽", "⩾", "⊴", "⊵", "⊊", "⊋", "≲", "≳": return (0.64, 0.14)
        case "≠", "∉", "∌", "≮", "≯", "⊄", "⊅", "≢", "⊀", "⊁", "≰", "≱", "⊈", "⊉", "≇": return (0.678, 0.16)
        case "→", "←", "↔", "↦", "⟶", "⟵", "⟷", "⟼", "↪", "↩", "↠", "↞", "⇝", "↛", "↚", "↮": return (0.46, 0.0)
        case "⇒", "⇐", "⇔", "⟹", "⟸", "⟺", "⇏", "⇍", "⇎", "⇌", "⇋", "⇉", "⇇": return (0.564, 0.046)
        case "↑", "↓", "⇑", "⇓", "↗", "↘", "↙", "↖": return (0.678, 0.16)
        case "↕", "⇕": return (0.747, 0.23)
        case "∑", "∏", "∐": return (0.782, 0.248)
        case "∫", "∬", "∭", "∮", "∯", "∰": return (0.727, 0.226)
        case "⋃", "⋂", "⨁", "⨂", "⨀", "⨄", "⨆", "⋁", "⋀": return (0.786, 0.27)
        case "∪", "∩", "∧", "∨", "⊔", "⊓", "⊎": return (0.549, 0.032)
        case "⊕", "⊖", "⊗", "⊘", "⊙": return (0.638, 0.122)
        case "⋅", "∘", "∙", "∗", "⋆", "⋄": return (0.5, 0.0)
        case "∀", "∃", "∇", "⊤", "⊥", "⊢", "⊣", "⊨", "⊩": return (0.678, 0.0)
        case "△", "▽": return (0.83, 0.13)
        case "∄": return (0.793, 0.125)
        case "¬": return (0.416, 0.0)
        case "∅": return (0.597, 0.081)
        case "ℏ", "ℓ", "ℜ", "ℑ", "ℵ", "ℶ", "ℷ": return (0.706, 0.022)
        case "′", "‵": return (0.703, 0.0)
        case "…", ".": return (0.114, 0.008)
        case ",": return (0.121, 0.132)
        case ";": return (0.478, 0.132)
        case ":": return (0.478, 0.008)
        case "!", "?": return (0.669, 0.008)
        case "⋯": return (0.32, 0.0)
        case "⋮": return (0.626, 0.107)
        case "⋱": return (0.536, 0.017)
        case "√": return (0.922, 0.265)

        default: return nil
        }
    }

    /// How far an italic letter leans out past its advance, in ems (STIX Two Math's italic corrections).
    static func italicCorrection(_ c: Unicode.Scalar) -> Double {
        let upper: [Int] = [0, 30, 50, 20, 30, 65, 25, 45, 45, 60, 65, 0, 45, 65, 20, 35, 20, 15, 30, 65, 75, 100, 100, 80, 110, 35]
        let lower: [Int] = [0, 5, 0, 20, 0, 20, 0, 10, 20, 20, 5, 20, 0, 0, 0, 0, 0, 0, 0, 15, 0, 15, 15, 10, 15, 10]
        let thousandths: Int
        switch c {
        case "A"..."Z": thousandths = upper[Int(c.value - 0x41)]
        case "a"..."z": thousandths = lower[Int(c.value - 0x61)]
        case "β": thousandths = 30
        case "δ", "ζ": thousandths = 20
        case "θ", "ξ", "ϑ": thousandths = 25
        case "κ": thousandths = 10
        default: thousandths = 0
        }
        return Double(thousandths) / 1000
    }

    /// How far right of the middle of an italic letter an accent over it is centred, in ems (after STIX Two Math's
    /// top accent attachments): the top of a slanted letter is right of its middle.
    static func skew(_ c: Unicode.Scalar) -> Double {
        let upper: [Int] = [139, 83, 152, 69, 103, 118, 131, 101, 98, 136, 122, 5, 85, 103, 96, 95, 96, 70, 108, 100, 114, 120, 93, 111, 116, 97]
        let lower: [Int] = [62, 91, 83, 102, 88, 181, 48, 105, 83, 144, 83, 81, 65, 57, 57, 111, 81, 59, 72, 61, 52, 68, 76, 65, 75, 63]
        let thousandths: Int
        switch c {
        case "A"..."Z": thousandths = upper[Int(c.value - 0x41)]
        case "a"..."z": thousandths = lower[Int(c.value - 0x61)]
        case let c where greekIndex(c) != nil: thousandths = 70
        default: thousandths = 0
        }
        return Double(thousandths) / 1000
    }

    /// Whether a big operator is an integral, whose display form is taller and whose scripts lean with it.
    static func isIntegral(_ c: Unicode.Scalar) -> Bool {
        ("∫"..."∳").contains(c)
    }
}
