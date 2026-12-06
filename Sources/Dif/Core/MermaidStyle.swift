import CoreGraphics
import Foundation

// Styles a diagram gives its own shapes (`style`, `classDef`, `linkStyle`): the few properties of CSS they use, and
// the colours CSS writes. The Rust port is `mermaid/style.rs`.

extension Mermaid {
    /// What a style sets; what it leaves out comes from the theme.
    struct Style: Equatable {
        var fill: MermaidPaint?
        var stroke: MermaidPaint?
        var strokeWidth: CGFloat?
        var dash: [CGFloat]?
        /// The colour of text.
        var color: MermaidPaint?
        var bold: Bool?
        var italic: Bool?

        var isEmpty: Bool { self == Style() }

        /// Declarations like `fill:#f9f,stroke:#333,stroke-width:4px` (commas or semicolons between them).
        static func parse(_ text: Substring) -> Style {
            var style = Style()
            for declaration in splitTopLevel(text, [",", ";"]) {
                guard let (key, raw) = declaration.splitOnce(":") else { continue }
                let value = raw.trim().trimEnd("!important").trim()
                switch key.trim().asciiLowercased() {
                case "fill", "background", "background-color": style.fill = parsePaint(value)
                case "stroke", "border-color": style.stroke = parsePaint(value)
                case "stroke-width", "border-width": style.strokeWidth = parseLength(value)
                case "stroke-dasharray":
                    let lengths = value.pieces(where: { $0 == " " || $0 == "," }).compactMap(parseLength)
                    style.dash = lengths.allSatisfy { $0 <= 0 } ? [] : lengths
                case "color": style.color = parsePaint(value)
                case "font-weight":
                    style.bold = value == "bold" || value == "bolder" || (unsigned(value).map { $0 >= 600 } ?? false)
                case "font-style": style.italic = value == "italic" || value == "oblique"
                default: break
                }
            }
            return style
        }

        static func parse(_ text: String) -> Style { parse(text[...]) }

        /// This style with what `other` sets laid over it.
        mutating func merge(_ other: Style) {
            if let fill = other.fill { self.fill = fill }
            if let stroke = other.stroke { self.stroke = stroke }
            if let width = other.strokeWidth { strokeWidth = width }
            if let dash = other.dash { self.dash = dash }
            if let color = other.color { self.color = color }
            if let bold = other.bold { self.bold = bold }
            if let italic = other.italic { self.italic = italic }
        }
    }

    /// Pieces of `text` between `separators` that stand outside parentheses (a comma in `rgb(1,2,3)` stays), trimmed,
    /// the empty ones left out.
    static func splitTopLevel(_ text: Substring, _ separators: [Unicode.Scalar]) -> [Substring] {
        var out: [Substring] = []
        var depth = 0
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        var i = scalars.startIndex
        while i < scalars.endIndex {
            let c = scalars[i]
            let next = scalars.index(after: i)
            if c == "(" {
                depth += 1
            } else if c == ")" {
                depth = max(depth - 1, 0)
            } else if depth == 0, separators.contains(c) {
                out.append(text.slice(start, i))
                start = next
            }
            i = next
        }
        out.append(text.tail(start))
        return out.map { $0.trim() }.filter { !$0.isEmpty }
    }

    /// `4px`, `2`, `1.5pt`.
    static func parseLength(_ text: Substring) -> CGFloat? {
        let number = text.trim().trimEnd { $0.isASCIILetter || $0 == "%" }
        guard let value = Mermaid.number(number), value.isFinite, value >= 0 else { return nil }
        return CGFloat(value)
    }

    /// A paint from CSS: `none`, a colour, or `transparent`.
    static func parsePaint(_ text: Substring) -> MermaidPaint? {
        let t = text.trim().asciiLowercased()
        if t == "none" || t == "transparent" { return MermaidPaint.none }
        guard let (rgb, alpha) = parseColor(t[...]) else { return nil }
        return alpha >= 255 ? .rgb(rgb) : .rgba(rgb << 8 | alpha)
    }

    /// A CSS colour as 0xRRGGBB and its alpha (0–255): `#f9f`, `#ff99ff`, `#ff99ff80`, `rgb(…)`, `rgba(…)`, `hsl(…)`,
    /// or a name. Worked out in single precision, as the Rust engine does, so that both round alike.
    static func parseColor(_ text: Substring) -> (UInt32, UInt32)? {
        let t = text.trim().asciiLowercased()[...]
        if let hex = t.stripPrefix("#") {
            var digits: [UInt32] = []
            for c in hex.unicodeScalars {
                guard let d = UInt32(String(c), radix: 16) else { return nil }
                digits.append(d)
            }
            func pair(_ i: Int) -> UInt32 { digits[i] * 16 + digits[i + 1] }
            switch digits.count {
            case 3: return (((digits[0] * 17) << 16) | ((digits[1] * 17) << 8) | (digits[2] * 17), 255)
            case 4: return (((digits[0] * 17) << 16) | ((digits[1] * 17) << 8) | (digits[2] * 17), digits[3] * 17)
            case 6: return (pair(0) << 16 | pair(2) << 8 | pair(4), 255)
            case 8: return (pair(0) << 16 | pair(2) << 8 | pair(4), pair(6))
            default: return nil
            }
        }
        if let open = t.find("(") {
            let name = t.head(open).trim()
            let inner = t.after(open).trimEnd(")")
            let parts = inner.pieces(where: { $0 == "," || $0 == " " || $0 == "/" }).map { $0.trim() }.filter { !$0.isEmpty }
            func number(_ p: Substring, _ scale: Float) -> Float? {
                if let percent = p.stripSuffix("%") {
                    return Mermaid.float(percent).map { $0 / 100 * scale }
                }
                return Mermaid.float(p)
            }
            var alpha: UInt32 = 255
            if parts.count > 3 {
                guard let a = number(parts[3], 1) else { return nil }
                alpha = a.isNaN ? 0 : UInt32((min(max(a, 0), 1) * 255).rounded())
            }
            func channel(_ v: Float) -> UInt32 {
                let r = v.rounded()
                return r.isNaN ? 0 : UInt32(min(max(r, 0), 255))
            }
            guard parts.count >= 3 else { return nil }
            switch name {
            case "rgb", "rgba":
                guard let r = number(parts[0], 255), let g = number(parts[1], 255), let b = number(parts[2], 255) else { return nil }
                return (channel(r) << 16 | channel(g) << 8 | channel(b), alpha)
            case "hsl", "hsla":
                guard let h = Mermaid.float(parts[0].trimEnd("deg")),
                      let s = number(parts[1], 1), let l = number(parts[2], 1) else { return nil }
                let (r, g, b) = hslToRGB(h, Float.minimum(s, 1), Float.minimum(l, 1))
                return (channel(r * 255) << 16 | channel(g * 255) << 8 | channel(b * 255), alpha)
            default:
                return nil
            }
        }
        return namedColor(String(t)).map { ($0, 255) }
    }

    private static func hslToRGB(_ h: Float, _ s: Float, _ l: Float) -> (Float, Float, Float) {
        let c = (1 - abs(2 * l - 1)) * s
        var hue = h.truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        hue /= 60
        let x = c * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
        let rgb: (Float, Float, Float)
        // A hue that is no number counts as 0, as Rust casts it.
        switch hue.isNaN ? 0 : Int(hue) {
        case 0: rgb = (c, x, 0)
        case 1: rgb = (x, c, 0)
        case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c)
        case 4: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        let m = l - c / 2
        return (rgb.0 + m, rgb.1 + m, rgb.2 + m)
    }

    private static func namedColor(_ name: String) -> UInt32? {
        namedColors[name]
    }

    private static let namedColors: [String: UInt32] = [
        "black": 0x000000, "white": 0xFFFFFF, "red": 0xFF0000, "green": 0x008000, "blue": 0x0000FF,
        "yellow": 0xFFFF00, "orange": 0xFFA500, "purple": 0x800080, "pink": 0xFFC0CB, "gray": 0x808080,
        "grey": 0x808080, "lightgray": 0xD3D3D3, "lightgrey": 0xD3D3D3, "darkgray": 0xA9A9A9, "darkgrey": 0xA9A9A9,
        "dimgray": 0x696969, "dimgrey": 0x696969, "silver": 0xC0C0C0, "gainsboro": 0xDCDCDC, "whitesmoke": 0xF5F5F5,
        "slategray": 0x708090, "slategrey": 0x708090, "lightblue": 0xADD8E6, "lightgreen": 0x90EE90,
        "lightyellow": 0xFFFFE0, "lightpink": 0xFFB6C1, "lightcoral": 0xF08080, "lightsalmon": 0xFFA07A,
        "lightcyan": 0xE0FFFF, "lightsteelblue": 0xB0C4DE, "darkblue": 0x00008B, "darkgreen": 0x006400,
        "darkred": 0x8B0000, "darkorange": 0xFF8C00, "darkviolet": 0x9400D3, "navy": 0x000080, "teal": 0x008080,
        "aqua": 0x00FFFF, "cyan": 0x00FFFF, "fuchsia": 0xFF00FF, "magenta": 0xFF00FF, "lime": 0x00FF00,
        "limegreen": 0x32CD32, "maroon": 0x800000, "olive": 0x808000, "gold": 0xFFD700, "brown": 0xA52A2A,
        "coral": 0xFF7F50, "salmon": 0xFA8072, "tomato": 0xFF6347, "orangered": 0xFF4500, "violet": 0xEE82EE,
        "indigo": 0x4B0082, "turquoise": 0x40E0D0, "beige": 0xF5F5DC, "ivory": 0xFFFFF0, "khaki": 0xF0E68C,
        "lavender": 0xE6E6FA, "plum": 0xDDA0DD, "orchid": 0xDA70D6, "tan": 0xD2B48C, "crimson": 0xDC143C,
        "chocolate": 0xD2691E, "skyblue": 0x87CEEB, "steelblue": 0x4682B4, "royalblue": 0x4169E1,
        "dodgerblue": 0x1E90FF, "deepskyblue": 0x00BFFF, "cornflowerblue": 0x6495ED, "powderblue": 0xB0E0E6,
        "aliceblue": 0xF0F8FF, "azure": 0xF0FFFF, "honeydew": 0xF0FFF0, "mintcream": 0xF5FFFA, "palegreen": 0x98FB98,
        "forestgreen": 0x228B22, "seagreen": 0x2E8B57, "hotpink": 0xFF69B4, "deeppink": 0xFF1493,
        "mediumpurple": 0x9370DB, "rebeccapurple": 0x663399, "wheat": 0xF5DEB3, "linen": 0xFAF0E6, "snow": 0xFFFAFA,
        "mistyrose": 0xFFE4E1, "peachpuff": 0xFFDAB9, "moccasin": 0xFFE4B5, "papayawhip": 0xFFEFD5,
        "lemonchiffon": 0xFFFACD, "palegoldenrod": 0xEEE8AA, "goldenrod": 0xDAA520, "sienna": 0xA0522D,
        "peru": 0xCD853F, "firebrick": 0xB22222, "indianred": 0xCD5C5C, "cadetblue": 0x5F9EA0, "darkcyan": 0x008B8B,
        "darkslategray": 0x2F4F4F, "darkslategrey": 0x2F4F4F, "midnightblue": 0x191970, "slateblue": 0x6A5ACD,
        "darkslateblue": 0x483D8B, "mediumseagreen": 0x3CB371, "springgreen": 0x00FF7F, "yellowgreen": 0x9ACD32,
        "olivedrab": 0x6B8E23, "darkolivegreen": 0x556B2F, "thistle": 0xD8BFD8,
    ]
}
