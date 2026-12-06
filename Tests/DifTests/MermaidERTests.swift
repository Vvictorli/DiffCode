import XCTest
@testable import DifKit

/// Entity relationship diagrams: entities as tables, relationships with crow's feet.
final class MermaidERTests: XCTestCase {
    func testRelationshipsMeetTheirEntitiesApart() throws {
        for (name, source) in try MermaidCases.gallery() where name.hasPrefix("er-") {
            let d = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
            let boxes: [MermaidRect] = d.shapes.compactMap { s in
                guard s.fill == .role(.nodeFill), case .rect(let rect, _) = s.geometry else { return nil }
                return rect
            }
            XCTAssertGreaterThan(boxes.count, 3, name)
            for (i, a) in boxes.enumerated() {
                for b in boxes[(i + 1)...] {
                    XCTAssertFalse(MermaidFlowchartTests.overlap(a, b), "\(name): \(a) and \(b) overlap")
                }
            }
            // Each line starts and ends on the side of an entity, and no two ends meet in one place. (The straight
            // strokes of crow's feet are not lines between entities.)
            var ends: [CGPoint] = []
            for shape in d.shapes where shape.stroke == .role(.edge) && shape.fill == .none {
                guard case .path(let ops) = shape.geometry else { continue }
                guard ops.contains(where: { if case .cubic = $0 { return true } else { return false } }) else { continue }
                let points: [CGPoint] = ops.compactMap { op in
                    switch op {
                    case .move(let p), .line(let p), .quad(_, let p), .cubic(_, _, let p): return p
                    case .close: return nil
                    }
                }
                for end in [points[0], points[points.count - 1]] {
                    let onSide = boxes.contains { b in
                        let inside = b.x - 0.5 <= end.x && end.x <= b.right + 0.5 && b.y - 0.5 <= end.y && end.y <= b.bottom + 0.5
                        let edge = min(abs(end.x - b.x), abs(end.x - b.right), abs(end.y - b.y), abs(end.y - b.bottom))
                        return inside && edge < 0.5
                    }
                    XCTAssert(onSide, "\(name): a line ends at \(end), on no entity's side")
                    XCTAssert(ends.allSatisfy { Mermaid.Shapes.distance($0, end) > 13 }, "\(name): two lines end at \(end)")
                    ends.append(end)
                }
            }
            XCTAssertGreaterThanOrEqual(ends.count, 8, name)
        }
    }
}

extension MermaidDescribe {
    /// What the reader makes of an entity relationship diagram.
    static func entities(_ source: Mermaid.Source) throws -> String {
        let d = try Mermaid.ErDiagram.parse(source)
        var out = ["er \(name(d.dir))"]
        for e in d.entities {
            var line = "entity \(e.id)"
            if let alias = e.alias { line += " «\(alias)»" }
            if !e.classes.isEmpty { line += " class \(e.classes.joined(separator: " "))" }
            line += styled(e.style)
            out.append(line)
            for a in e.attributes {
                var line = "  attribute «\(a.kind)» «\(a.name)»"
                if !a.keys.isEmpty { line += " \(a.keys.joined(separator: " "))" }
                if !a.comment.isEmpty { line += " comment «\(a.comment)»" }
                out.append(line)
            }
        }
        for r in d.relationships {
            let line = r.identifying ? "--" : ".."
            out.append("relation \(r.from) \(r.fromCard.symbols.left)\(line)\(r.toCard.symbols.right) \(r.to) «\(r.label)»")
        }
        for def in d.classDefs {
            out.append("classDef \(def.name) \(def.style.described)")
        }
        return out.joined(separator: "\n")
    }
}

extension Mermaid.ErDiagram.Card {
    /// How it is written on the left of a relationship, and on the right.
    var symbols: (left: String, right: String) {
        switch self {
        case .one: return ("||", "||")
        case .zeroOrOne: return ("|o", "o|")
        case .oneOrMore: return ("}|", "|{")
        case .zeroOrMore: return ("}o", "o{")
        }
    }
}
