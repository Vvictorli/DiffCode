import CoreGraphics
import Foundation

// Pie charts: slices from the largest clockwise from the top, each with its share, a legend beside the pie (with the
// values when `showData` asks for them) and a title. The Rust port is `mermaid/pie.rs`.

extension Mermaid {
    enum Pie {
        /// A pie chart as written.
        struct Chart {
            var title: String?
            var showData: Bool
            /// The slices as written; a label written twice keeps its first value.
            var slices: [(label: String, value: Double)]
        }

        static func layout(_ source: Source, _ fonts: Fonts) throws -> MermaidDiagram {
            let pie = try parse(source)
            return draw(pie, pie.title ?? source.title, fonts)
        }

        // MARK: - Reading

        static func parse(_ source: Source) throws -> Chart {
            let (rest, lines) = source.body()
            let first = source.keyword()?.line ?? 1
            var pie = Chart(title: nil, showData: false, slices: [])
            // The keyword's line may carry `showData` and a title.
            var head = rest[...].trim()
            if let after = head.stripPrefix("showData") {
                pie.showData = true
                head = after.trim()
            }
            if !head.isEmpty {
                try statement(&pie, head, first)
            }
            for (number, line) in lines {
                let line = line[...].trim()
                if !line.isEmpty {
                    try statement(&pie, line, number)
                }
            }
            return pie
        }

        private static func statement(_ pie: inout Chart, _ line: Substring, _ number: Int) throws {
            if line == "showData" {
                pie.showData = true
                return
            }
            if let title = line.stripPrefix("title"),
               title.isEmpty || title.startsWith(where: { $0.isWhitespace }) || title.startsWith(":") {
                let text = String(title.trimStart(":").trim())
                pie.title = text.isEmpty ? nil : text
                return
            }
            guard let quote = line.firstScalar, quote == "\"" || quote == "'" else {
                throw Mermaid.error("expected a quoted label, found `\(line)`", number)
            }
            let afterQuote = line.after(line.startIndex)
            guard let close = afterQuote.find(quote) else { throw Mermaid.error("unclosed quote", number) }
            let label = String(Mermaid.unquote(line.head(line.unicodeScalars.index(after: close))))
            guard let raw = line.after(close).trim().stripPrefix(":") else {
                throw Mermaid.error("expected `:` and a value after the label", number)
            }
            guard let value = Mermaid.number(raw.trim()) else {
                throw Mermaid.error("`\(raw.trim())` is not a number", number)
            }
            if !value.isFinite || value < 0 {
                throw Mermaid.error("a slice cannot be negative", number)
            }
            if !pie.slices.contains(where: { $0.label.unicodeScalars.elementsEqual(label.unicodeScalars) }) {
                pie.slices.append((label, value))
            }
        }

        // MARK: - Drawing

        private static func draw(_ pie: Chart, _ title: String?, _ fonts: Fonts) -> MermaidDiagram {
            let f = fonts.size
            let r = f * 7.5
            let center = CGPoint(x: r, y: r)
            var out: [MermaidShape] = []
            let total = pie.slices.reduce(0) { $0 + $1.value }
            // Largest first, the order written among equals.
            let order = pie.slices.indices.sorted { a, b in
                let (ka, kb) = (totalOrder(pie.slices[a].value), totalOrder(pie.slices[b].value))
                return ka != kb ? ka > kb : a < b
            }

            if total <= 0 {
                out.append(.ellipse(center, r, r, .none, .role(.grid), 1))
            } else {
                var angle = -CGFloat.pi / 2
                var labels: [(at: CGPoint, text: String)] = []
                for (k, i) in order.enumerated() {
                    // The share in single precision, as the Rust engine works it out, so that both write it alike.
                    let share = Float(pie.slices[i].value / total)
                    if share <= 0 {
                        continue
                    }
                    let paint = MermaidPaint.role(.series(k % 12))
                    let end = angle + CGFloat(share) * 2 * .pi
                    if share >= 0.9999 {
                        out.append(.ellipse(center, r, r, paint, .none, 0))
                    } else {
                        var ops: [MermaidPathOp] = [.move(center), .line(CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle)))]
                        Shapes.arc(center, r, angle, end, &ops)
                        ops.append(.close)
                        out.append(.path(ops, paint, .role(.background), 1.5))
                    }
                    if share >= 0.03 {
                        let mid = (angle + end) / 2
                        let at = CGPoint(x: center.x + r * 0.7 * cos(mid), y: center.y + r * 0.7 * sin(mid))
                        labels.append((at, String(format: "%.0f%%", Double(share * 100))))
                    }
                    angle = end
                }
                // A label that would run into one before it is left out; the legend still names its slice.
                var placed: [MermaidRect] = []
                for (at, text) in labels {
                    let block = fonts.lay(Label.plain(text), f * 0.9, false, nil)
                    let room = MermaidRect.centered(at, block.w + f * 0.3, block.h)
                    let clear = { (p: MermaidRect) in
                        p.right <= room.x || room.right <= p.x || p.bottom <= room.y || room.bottom <= p.y
                    }
                    if !placed.allSatisfy(clear) {
                        continue
                    }
                    placed.append(room)
                    block.draw(at.x, at.y - block.h / 2, .middle, .role(.text), into: &out)
                }
            }

            // The legend, in the order of the slices.
            let entries = order.map { i -> String in
                let (label, value) = pie.slices[i]
                return pie.showData ? "\(label) [\(Mermaid.display(value))]" : label
            }
            let blocks = entries.map { fonts.lay(Label.parse($0), f, false, f * 18) }
            let row = blocks.reduce(f * 1.6) { max($0, $1.h) } + f * 0.25
            var y = center.y - row * CGFloat(blocks.count) / 2
            let x = 2 * r + f * 2.2
            let square = f * 0.95
            for (k, block) in blocks.enumerated() {
                let paint = MermaidPaint.role(.series(k % 12))
                out.append(.rect(MermaidRect(x, y + (row - square) / 2, square, square), 2, paint, .none, 0))
                block.draw(x + square + f * 0.5, y + (row - block.h) / 2, .start, .role(.text), into: &out)
                y += row
            }
            titled(&out, title, fonts)
            return MermaidDiagram(width: 0, height: 0, shapes: out)
        }

        /// A key that orders numbers as Rust's `f64::total_cmp` does (-0 before +0).
        private static func totalOrder(_ value: Double) -> Int64 {
            let bits = Int64(bitPattern: value.bitPattern)
            return bits ^ Int64(bitPattern: UInt64(bitPattern: bits >> 63) >> 1)
        }

        /// The title over everything drawn so far, bold and a little larger. (The flowchart's `titled` in the Rust
        /// engine.)
        private static func titled(_ out: inout [MermaidShape], _ title: String?, _ fonts: Fonts) {
            guard let title, !title[...].trim().isEmpty else { return }
            let size = CGFloat((Float(fonts.size) * 1.2).rounded())
            let block = fonts.lay(Label.parse(title), size, true, nil)
            let bounds = Shapes.bounds(out) ?? .zero
            block.draw(bounds.center.x, bounds.y - block.h - fonts.size * 0.8, .middle, .role(.text), into: &out)
        }
    }
}
