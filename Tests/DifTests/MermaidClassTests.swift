import XCTest
@testable import DifKit

extension MermaidDescribe {
    /// What the reader makes of a class diagram.
    static func classes(_ source: Mermaid.Source) throws -> String {
        let d = try Mermaid.ClassDiagram.parse(source)
        var out = ["class \(name(d.dir))"]
        for c in d.classes {
            var line = "class \(c.id) «\(c.name)»"
            for a in c.annotations { line += " «\(a)»" }
            if let n = c.namespace { line += " in «\(d.namespaces[n])»" }
            if !c.classes.isEmpty { line += " class \(c.classes.joined(separator: " "))" }
            line += styled(c.style)
            out.append(line)
            for (kind, members) in [("attribute", c.attributes), ("method", c.methods)] {
                for m in members {
                    var line = "  \(kind) «\(m.text)»"
                    if m.isAbstract { line += " abstract" }
                    if m.isStatic { line += " static" }
                    out.append(line)
                }
            }
        }
        func head(_ h: Mermaid.ClassDiagram.Head, _ left: Bool) -> String {
            switch h {
            case .none: return ""
            case .triangle: return left ? "<|" : "|>"
            case .diamond: return "*"
            case .hollowDiamond: return "o"
            case .arrow: return left ? "<" : ">"
            case .lollipop: return "()"
            }
        }
        for r in d.relations {
            let link = head(r.start, true) + (r.dashed ? ".." : "--") + head(r.end, false)
            var line = "relation \(r.from) \(link) \(r.to)"
            if !r.label.isEmpty { line += " «\(r.label)»" }
            if !r.fromCard.isEmpty || !r.toCard.isEmpty { line += " cardinality «\(r.fromCard)» «\(r.toCard)»" }
            out.append(line)
        }
        for n in d.notes {
            let text = n.text.replacingScalars("\n", with: "\\n")
            if let c = n.forClass {
                out.append("note for \(c) «\(text)»")
            } else {
                out.append("note «\(text)»")
            }
        }
        for def in d.classDefs {
            out.append("classDef \(def.name) \(def.style.described)")
        }
        return out.joined(separator: "\n")
    }
}

final class MermaidClassTests: XCTestCase {
    func testClassBoxesStayApart() throws {
        let files = try MermaidCases.gallery().filter { $0.0.hasPrefix("class-") }
        XCTAssertFalse(files.isEmpty)
        for (name, source) in files {
            let d = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
            let boxes: [MermaidRect] = d.shapes.compactMap { shape in
                guard shape.fill == .role(.nodeFill), case .rect(let rect, _) = shape.geometry else { return nil }
                return rect
            }
            XCTAssertFalse(boxes.isEmpty, name)
            for (i, a) in boxes.enumerated() {
                for b in boxes[(i + 1)...] {
                    XCTAssertFalse(MermaidFlowchartTests.overlap(a, b), "\(name): \(a) and \(b) overlap")
                }
            }
            // Every member is drawn inside its class.
            for t in MermaidTests.texts(d) where t.text.hasPrefix("+") || t.text.hasPrefix("-") {
                XCTAssert(boxes.contains { $0.contains(CGPoint(x: t.x + 1, y: t.y + 1)) }, "\(name): \(t.text) outside every class")
            }
        }
    }

    func testGenericsBecomeAngleBrackets() {
        XCTAssertEqual(Mermaid.ClassDiagram.generics("List~int~"), "List<int>")
        XCTAssertEqual(Mermaid.ClassDiagram.generics("Map~K, V~"), "Map<K, V>")
        XCTAssertEqual(Mermaid.ClassDiagram.generics("List~List~int~~"), "List<List<int>>")
        XCTAssertEqual(Mermaid.ClassDiagram.generics("plain"), "plain")
    }
}
