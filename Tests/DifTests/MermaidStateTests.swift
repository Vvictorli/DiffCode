import XCTest
@testable import DifKit

/// State diagrams: composite states, regions, forks, joins, choices and notes.
final class MermaidStateTests: XCTestCase {
    func testCompositeStatesHoldTheirStates() throws {
        let source = try XCTUnwrap(MermaidCases.gallery().first { $0.name == "state-composite.mmd" }, "the sample").source
        let d = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
        MermaidTests.check("state-composite", d)
        let texts = MermaidTests.texts(d)
        func at(_ name: String) throws -> CGPoint {
            let text = try XCTUnwrap(texts.first { $0.text == name }, "\(name) is drawn")
            return CGPoint(x: text.x, y: text.y + 1)
        }
        let composites: [MermaidRect] = d.shapes.compactMap { s in
            guard s.fill == .role(.clusterFill), case .rect(let rect, _) = s.geometry else { return nil }
            return rect
        }
        func holder(_ name: String) throws -> Int? {
            let p = try at(name)
            return composites.firstIndex { $0.contains(p) }
        }
        XCTAssertEqual(try holder("ReadIndex"), try holder("Loading"))
        XCTAssertEqual(try holder("Clean"), try holder("Ready"))
        XCTAssert(try holder("Loading") != nil && holder("Loading") != holder("Ready"))
        XCTAssertNil(try holder("Idle"))
        // Ready lays out its states left to right, as it asks.
        let (clean, dirty) = (try at("Clean"), try at("Dirty"))
        XCTAssert(clean.x < dirty.x && abs(clean.y - dirty.y) < 1, "\(clean) \(dirty)")
    }
}

extension MermaidDescribe {
    /// What the reader makes of a state diagram.
    static func states(_ source: Mermaid.Source) throws -> String {
        let d = try Mermaid.StateDiagram.parse(source)
        var out = ["state \(name(d.dir))"]
        for c in d.composites {
            var line = "\(c.region ? "region" : "composite") \(c.id)"
            if let p = c.parent { line += " in \(d.composites[p].id)" }
            if let dir = c.dir { line += " dir \(name(dir))" }
            out.append(line)
        }
        for s in d.states {
            var line = "\(s.kind.name) \(s.id) «\(s.label.replacingScalars("\n", with: "\\n"))»"
            if let c = s.scope { line += " in \(d.composites[c].id)" }
            if s.composite != nil { line += " composite" }
            if !s.classes.isEmpty { line += " class \(s.classes.joined(separator: " "))" }
            line += styled(s.style)
            out.append(line)
            for text in s.descriptions {
                out.append("  description «\(text)»")
            }
        }
        for t in d.transitions {
            var line = "transition \(t.from) --> \(t.to)"
            if !t.label.isEmpty { line += " «\(t.label)»" }
            out.append(line)
        }
        for n in d.notes {
            out.append("\(n.note) \(n.side == .left ? "left" : "right") of \(n.state)")
        }
        for def in d.classDefs {
            out.append("classDef \(def.name) \(def.style.described)")
        }
        return out.joined(separator: "\n")
    }
}

extension Mermaid.StateDiagram.Kind {
    /// The kind as the test cases print it.
    var name: String {
        switch self {
        case .state: return "state"
        case .start: return "start"
        case .end: return "end"
        case .fork: return "fork"
        case .join: return "join"
        case .choice: return "choice"
        case .note: return "note"
        }
    }
}
