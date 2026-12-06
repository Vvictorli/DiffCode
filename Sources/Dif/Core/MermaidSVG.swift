import CoreGraphics
import Foundation

/// A diagram written out as a standalone SVG document, for exporting a page to HTML: every colour resolved by the
/// theme, text in the system's interface face. The Rust port is `mermaid/svg.rs`.
enum MermaidSVG {
    /// A standalone `<svg>` element of the diagram at its natural size.
    static func string(_ diagram: MermaidDiagram, theme: MermaidTheme) -> String {
        let (w, h) = (number(diagram.width), number(diagram.height))
        var out = #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(w)" height="\#(h)" viewBox="0 0 \#(w) \#(h)" "#
            + #"font-family="system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif">"#
        for shape in diagram.shapes {
            write(shape, theme, &out)
        }
        out += "</svg>"
        return out
    }

    private static func write(_ shape: MermaidShape, _ theme: MermaidTheme, _ out: inout String) {
        let paint = paintAttributes(shape, theme)
        func pair(_ p: CGPoint) -> String { "\(number(p.x)) \(number(p.y))" }
        switch shape.geometry {
        case .rect(let rect, let radius):
            let r = max(min(radius, rect.w / 2, rect.h / 2), 0)
            let corner = r > 0 ? #" rx="\#(number(r))""# : ""
            out += #"<rect x="\#(number(rect.x))" y="\#(number(rect.y))" width="\#(number(max(rect.w, 0)))" "#
                + #"height="\#(number(max(rect.h, 0)))"\#(corner)\#(paint)/>"#
        case .ellipse(let center, let rx, let ry):
            out += #"<ellipse cx="\#(number(center.x))" cy="\#(number(center.y))" rx="\#(number(rx))" ry="\#(number(ry))"\#(paint)/>"#
        case .polygon(let points):
            let list = points.map { "\(number($0.x)),\(number($0.y))" }.joined(separator: " ")
            out += #"<polygon points="\#(list)"\#(paint)/>"#
        case .path(let ops):
            var d = ""
            for op in ops {
                switch op {
                case .move(let p): d += "M" + pair(p)
                case .line(let p): d += "L" + pair(p)
                case .quad(let c, let p): d += "Q" + pair(c) + " " + pair(p)
                case .cubic(let a, let b, let p): d += "C" + pair(a) + " " + pair(b) + " " + pair(p)
                case .close: d += "Z"
                }
            }
            out += #"<path d="\#(d)"\#(paint)/>"#
        case .text(let t):
            guard let color = theme.paint(shape.fill) else { return }
            let anchor: String
            switch t.align {
            case .start: anchor = "start"
            case .middle: anchor = "middle"
            case .end: anchor = "end"
            }
            var attributes = #" font-size="\#(number(t.size))" text-anchor="\#(anchor)" dominant-baseline="central""#
                + colorAttributes("fill", color)
            if t.bold { attributes += #" font-weight="bold""# }
            if t.italic { attributes += #" font-style="italic""# }
            if t.underline { attributes += #" text-decoration="underline""# }
            out += "<text\(attributes)>"
            for (i, line) in t.lines.enumerated() {
                let y = t.y + t.lineHeight * (CGFloat(i) + 0.5)
                // The baseline said again on each line: WebKit does not hand it down from the text.
                out += #"<tspan x="\#(number(t.x))" y="\#(number(y))" dominant-baseline="central">\#(escape(line))</tspan>"#
            }
            out += "</text>"
        }
    }

    private static func paintAttributes(_ shape: MermaidShape, _ theme: MermaidTheme) -> String {
        if case .text = shape.geometry { return "" }
        var out = ""
        if let color = theme.paint(shape.fill) {
            out += colorAttributes("fill", color)
        } else {
            out += #" fill="none""#
        }
        if shape.strokeWidth > 0, let color = theme.paint(shape.stroke) {
            out += colorAttributes("stroke", color)
            out += #" stroke-width="\#(number(shape.strokeWidth))""#
            if !shape.dash.isEmpty {
                out += #" stroke-dasharray="\#(shape.dash.map(number).joined(separator: " "))""#
            }
        } else {
            out += #" stroke="none""#
        }
        return out
    }

    /// `fill="#rrggbb"`, with its opacity when the colour is not opaque.
    private static func colorAttributes(_ name: String, _ rgba: UInt32) -> String {
        let alpha = rgba & 0xFF
        var out = ##" \##(name)="#\##(String(format: "%06x", rgba >> 8))""##
        if alpha < 0xFF {
            out += #" \#(name)-opacity="\#(number(CGFloat(alpha) / 255))""#
        }
        return out
    }

    /// A number as short as it can be written to a hundredth.
    static func number(_ value: CGFloat) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded(.towardZero), abs(rounded) < 1e15 {
            return String(Int64(rounded))
        }
        var text = String(format: "%.2f", Double(rounded))
        while text.hasSuffix("0") { text.removeLast() }
        return text
    }

    private static func escape(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            switch c {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": out.append(contentsOf: "&quot;".unicodeScalars)
            case _ where c.value < 0x20: break
            default: out.append(c)
            }
        }
        return String(out)
    }
}
