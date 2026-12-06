//! Styles a diagram gives its own shapes (`style`, `classDef`, `linkStyle`): the few properties of CSS they use,
//! and the colours CSS writes.

use super::Paint;

/// What a style sets; what it leaves out comes from the theme.
#[derive(Clone, Debug, Default, PartialEq)]
pub(crate) struct Style {
    pub fill: Option<Paint>,
    pub stroke: Option<Paint>,
    pub stroke_width: Option<f32>,
    pub dash: Option<Vec<f32>>,
    /// The colour of text.
    pub color: Option<Paint>,
    pub bold: Option<bool>,
    pub italic: Option<bool>,
}

impl Style {
    /// Declarations like `fill:#f9f,stroke:#333,stroke-width:4px` (commas or semicolons between them).
    pub fn parse(text: &str) -> Style {
        let mut style = Style::default();
        for declaration in split_top_level(text, &[',', ';']) {
            let Some((key, value)) = declaration.split_once(':') else { continue };
            let value = value.trim().trim_end_matches("!important").trim();
            match key.trim().to_ascii_lowercase().as_str() {
                "fill" | "background" | "background-color" => style.fill = parse_paint(value),
                "stroke" | "border-color" => style.stroke = parse_paint(value),
                "stroke-width" | "border-width" => style.stroke_width = parse_length(value),
                "stroke-dasharray" => {
                    let lengths: Vec<f32> = value.split([' ', ',']).filter_map(parse_length).collect();
                    style.dash = Some(if lengths.iter().all(|l| *l <= 0.0) { Vec::new() } else { lengths });
                }
                "color" => style.color = parse_paint(value),
                "font-weight" => style.bold = Some(value == "bold" || value == "bolder" || value.parse::<u32>().is_ok_and(|w| w >= 600)),
                "font-style" => style.italic = Some(value == "italic" || value == "oblique"),
                _ => {}
            }
        }
        style
    }

    /// This style with what `other` sets laid over it.
    pub fn merge(&mut self, other: &Style) {
        if other.fill.is_some() {
            self.fill = other.fill;
        }
        if other.stroke.is_some() {
            self.stroke = other.stroke;
        }
        if other.stroke_width.is_some() {
            self.stroke_width = other.stroke_width;
        }
        if other.dash.is_some() {
            self.dash.clone_from(&other.dash);
        }
        if other.color.is_some() {
            self.color = other.color;
        }
        if other.bold.is_some() {
            self.bold = other.bold;
        }
        if other.italic.is_some() {
            self.italic = other.italic;
        }
    }

    #[cfg(test)]
    pub fn is_empty(&self) -> bool {
        *self == Style::default()
    }

    /// As the test cases print it: `fill=#ff99ff stroke=#333333 width=4`.
    #[cfg(test)]
    pub fn describe(&self) -> String {
        let mut parts = Vec::new();
        let paint = |p: &Paint| match p {
            Paint::Rgb(rgb) => format!("#{rgb:06x}"),
            Paint::Rgba(rgba) => format!("#{rgba:08x}"),
            Paint::None => "none".to_string(),
            Paint::Role(role) => format!("{role:?}"),
        };
        if let Some(p) = &self.fill {
            parts.push(format!("fill={}", paint(p)));
        }
        if let Some(p) = &self.stroke {
            parts.push(format!("stroke={}", paint(p)));
        }
        if let Some(w) = self.stroke_width {
            parts.push(format!("width={w}"));
        }
        if let Some(d) = &self.dash {
            parts.push(format!("dash={}", d.iter().map(|l| l.to_string()).collect::<Vec<_>>().join(",")));
        }
        if let Some(p) = &self.color {
            parts.push(format!("color={}", paint(p)));
        }
        if let Some(b) = self.bold {
            parts.push(format!("bold={b}"));
        }
        if let Some(i) = self.italic {
            parts.push(format!("italic={i}"));
        }
        parts.join(" ")
    }
}

/// Pieces of `text` between `separators` that stand outside parentheses (a comma in `rgb(1,2,3)` stays).
pub(crate) fn split_top_level<'a>(text: &'a str, separators: &[char]) -> Vec<&'a str> {
    let mut out = Vec::new();
    let mut depth = 0;
    let mut start = 0;
    for (i, c) in text.char_indices() {
        match c {
            '(' => depth += 1,
            ')' => depth = (depth - 1).max(0),
            _ if depth == 0 && separators.contains(&c) => {
                out.push(&text[start..i]);
                start = i + c.len_utf8();
            }
            _ => {}
        }
    }
    out.push(&text[start..]);
    out.into_iter().map(str::trim).filter(|p| !p.is_empty()).collect()
}

/// `4px`, `2`, `1.5pt`.
fn parse_length(text: &str) -> Option<f32> {
    let t = text.trim();
    let number = t.trim_end_matches(|c: char| c.is_ascii_alphabetic() || c == '%');
    number.parse::<f32>().ok().filter(|v| v.is_finite() && *v >= 0.0)
}

/// A paint from CSS: `none`, a colour, or `transparent`.
pub(crate) fn parse_paint(text: &str) -> Option<Paint> {
    let t = text.trim().to_ascii_lowercase();
    if t == "none" || t == "transparent" {
        return Some(Paint::None);
    }
    parse_color(&t).map(|(rgb, alpha)| if alpha >= 255 { Paint::Rgb(rgb) } else { Paint::Rgba(rgb << 8 | alpha) })
}

/// A CSS colour as 0xRRGGBB and its alpha (0–255): `#f9f`, `#ff99ff`, `#ff99ff80`, `rgb(…)`, `rgba(…)`,
/// `hsl(…)`, or a name.
pub(crate) fn parse_color(text: &str) -> Option<(u32, u32)> {
    let t = text.trim().to_ascii_lowercase();
    if let Some(hex) = t.strip_prefix('#') {
        let digits: Vec<u32> = hex.chars().map(|c| c.to_digit(16)).collect::<Option<_>>()?;
        let pair = |i: usize| digits[i] * 16 + digits[i + 1];
        return match digits.len() {
            3 => Some((((digits[0] * 17) << 16) | ((digits[1] * 17) << 8) | (digits[2] * 17), 255)),
            4 => Some((((digits[0] * 17) << 16) | ((digits[1] * 17) << 8) | (digits[2] * 17), digits[3] * 17)),
            6 => Some((pair(0) << 16 | pair(2) << 8 | pair(4), 255)),
            8 => Some((pair(0) << 16 | pair(2) << 8 | pair(4), pair(6))),
            _ => None,
        };
    }
    if let Some(open) = t.find('(') {
        let name = t[..open].trim();
        let inner = t[open + 1..].trim_end_matches(')');
        let parts: Vec<&str> = inner.split([',', ' ', '/']).map(str::trim).filter(|p| !p.is_empty()).collect();
        let number = |p: &str, scale: f32| -> Option<f32> {
            match p.strip_suffix('%') {
                Some(percent) => percent.parse::<f32>().ok().map(|v| v / 100.0 * scale),
                None => p.parse::<f32>().ok(),
            }
        };
        let alpha = match parts.get(3) {
            Some(a) => (number(a, 1.0)?.clamp(0.0, 1.0) * 255.0).round() as u32,
            None => 255,
        };
        let channel = |v: f32| v.round().clamp(0.0, 255.0) as u32;
        return match name {
            "rgb" | "rgba" if parts.len() >= 3 => {
                let (r, g, b) = (number(parts[0], 255.0)?, number(parts[1], 255.0)?, number(parts[2], 255.0)?);
                Some((channel(r) << 16 | channel(g) << 8 | channel(b), alpha))
            }
            "hsl" | "hsla" if parts.len() >= 3 => {
                let h = parts[0].trim_end_matches("deg").parse::<f32>().ok()?;
                let (s, l) = (number(parts[1], 1.0)?, number(parts[2], 1.0)?);
                let (r, g, b) = hsl_to_rgb(h, s.min(1.0), l.min(1.0));
                Some((channel(r * 255.0) << 16 | channel(g * 255.0) << 8 | channel(b * 255.0), alpha))
            }
            _ => None,
        };
    }
    named_color(&t).map(|rgb| (rgb, 255))
}

fn hsl_to_rgb(h: f32, s: f32, l: f32) -> (f32, f32, f32) {
    let c = (1.0 - (2.0 * l - 1.0).abs()) * s;
    let h = h.rem_euclid(360.0) / 60.0;
    let x = c * (1.0 - (h % 2.0 - 1.0).abs());
    let (r, g, b) = match h as u32 {
        0 => (c, x, 0.0),
        1 => (x, c, 0.0),
        2 => (0.0, c, x),
        3 => (0.0, x, c),
        4 => (x, 0.0, c),
        _ => (c, 0.0, x),
    };
    let m = l - c / 2.0;
    (r + m, g + m, b + m)
}

fn named_color(name: &str) -> Option<u32> {
    Some(match name {
        "black" => 0x000000,
        "white" => 0xFFFFFF,
        "red" => 0xFF0000,
        "green" => 0x008000,
        "blue" => 0x0000FF,
        "yellow" => 0xFFFF00,
        "orange" => 0xFFA500,
        "purple" => 0x800080,
        "pink" => 0xFFC0CB,
        "gray" | "grey" => 0x808080,
        "lightgray" | "lightgrey" => 0xD3D3D3,
        "darkgray" | "darkgrey" => 0xA9A9A9,
        "dimgray" | "dimgrey" => 0x696969,
        "silver" => 0xC0C0C0,
        "gainsboro" => 0xDCDCDC,
        "whitesmoke" => 0xF5F5F5,
        "slategray" | "slategrey" => 0x708090,
        "lightblue" => 0xADD8E6,
        "lightgreen" => 0x90EE90,
        "lightyellow" => 0xFFFFE0,
        "lightpink" => 0xFFB6C1,
        "lightcoral" => 0xF08080,
        "lightsalmon" => 0xFFA07A,
        "lightcyan" => 0xE0FFFF,
        "lightsteelblue" => 0xB0C4DE,
        "darkblue" => 0x00008B,
        "darkgreen" => 0x006400,
        "darkred" => 0x8B0000,
        "darkorange" => 0xFF8C00,
        "darkviolet" => 0x9400D3,
        "navy" => 0x000080,
        "teal" => 0x008080,
        "aqua" | "cyan" => 0x00FFFF,
        "fuchsia" | "magenta" => 0xFF00FF,
        "lime" => 0x00FF00,
        "limegreen" => 0x32CD32,
        "maroon" => 0x800000,
        "olive" => 0x808000,
        "gold" => 0xFFD700,
        "brown" => 0xA52A2A,
        "coral" => 0xFF7F50,
        "salmon" => 0xFA8072,
        "tomato" => 0xFF6347,
        "orangered" => 0xFF4500,
        "violet" => 0xEE82EE,
        "indigo" => 0x4B0082,
        "turquoise" => 0x40E0D0,
        "beige" => 0xF5F5DC,
        "ivory" => 0xFFFFF0,
        "khaki" => 0xF0E68C,
        "lavender" => 0xE6E6FA,
        "plum" => 0xDDA0DD,
        "orchid" => 0xDA70D6,
        "tan" => 0xD2B48C,
        "crimson" => 0xDC143C,
        "chocolate" => 0xD2691E,
        "skyblue" => 0x87CEEB,
        "steelblue" => 0x4682B4,
        "royalblue" => 0x4169E1,
        "dodgerblue" => 0x1E90FF,
        "deepskyblue" => 0x00BFFF,
        "cornflowerblue" => 0x6495ED,
        "powderblue" => 0xB0E0E6,
        "aliceblue" => 0xF0F8FF,
        "azure" => 0xF0FFFF,
        "honeydew" => 0xF0FFF0,
        "mintcream" => 0xF5FFFA,
        "palegreen" => 0x98FB98,
        "forestgreen" => 0x228B22,
        "seagreen" => 0x2E8B57,
        "hotpink" => 0xFF69B4,
        "deeppink" => 0xFF1493,
        "mediumpurple" => 0x9370DB,
        "rebeccapurple" => 0x663399,
        "wheat" => 0xF5DEB3,
        "linen" => 0xFAF0E6,
        "snow" => 0xFFFAFA,
        "mistyrose" => 0xFFE4E1,
        "peachpuff" => 0xFFDAB9,
        "moccasin" => 0xFFE4B5,
        "papayawhip" => 0xFFEFD5,
        "lemonchiffon" => 0xFFFACD,
        "palegoldenrod" => 0xEEE8AA,
        "goldenrod" => 0xDAA520,
        "sienna" => 0xA0522D,
        "peru" => 0xCD853F,
        "firebrick" => 0xB22222,
        "indianred" => 0xCD5C5C,
        "cadetblue" => 0x5F9EA0,
        "darkcyan" => 0x008B8B,
        "darkslategray" | "darkslategrey" => 0x2F4F4F,
        "midnightblue" => 0x191970,
        "slateblue" => 0x6A5ACD,
        "darkslateblue" => 0x483D8B,
        "mediumseagreen" => 0x3CB371,
        "springgreen" => 0x00FF7F,
        "yellowgreen" => 0x9ACD32,
        "olivedrab" => 0x6B8E23,
        "darkolivegreen" => 0x556B2F,
        "thistle" => 0xD8BFD8,
        _ => return None,
    })
}
