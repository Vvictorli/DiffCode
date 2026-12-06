import XCTest
@testable import DifKit

extension MermaidDescribe {
    /// What the reader makes of a sequence diagram, in the words of `Tests/Mermaid/cases.txt`.
    static func sequence(_ source: Mermaid.Source) throws -> String {
        let seq = try Mermaid.Sequence.parse(source)
        func name(_ p: Int) -> String { seq.participants[p].id }
        var out = ["sequence"]
        if let title = seq.title {
            out.append("title «\(title)»")
        }
        for p in seq.participants {
            let kind = p.figure == .actor ? "actor" : "participant"
            out.append("\(kind) \(p.id) «\(p.label.described)»")
        }
        for g in seq.groups {
            let fill = g.fill.map { " fill \(paint($0))" } ?? ""
            out.append("box «\(g.label.described)»\(fill) members \(g.members.map(name).joined(separator: " "))")
        }
        var depth = 0
        for e in seq.events {
            var indent = depth
            let line: String
            switch e {
            case .message(let m):
                let text = m.text.isEmpty ? "" : " «\(m.text.described)»"
                line = "message \(name(m.from)) \(arrowText(m)) \(name(m.to))\(text)"
            case .note(let side, let first, let last, let text):
                let place: String
                switch side {
                case .left: place = "left of"
                case .right: place = "right of"
                case .over: place = "over"
                }
                let who = first == last ? name(first) : "\(name(first)) \(name(last))"
                line = "note \(place) \(who) «\(text.described)»"
            case .activate(let p):
                line = "activate \(name(p))"
            case .deactivate(let p):
                line = "deactivate \(name(p))"
            case .start(let kind, let label):
                depth += 1
                indent = depth - 1
                if case .rect(let fill) = kind {
                    line = "\(kind.name) \(paint(fill))"
                } else {
                    line = "\(kind.name) «\(label.described)»"
                }
            case .section(let label):
                indent = max(depth - 1, 0)
                line = "section «\(label.described)»"
            case .end:
                depth = max(depth - 1, 0)
                indent = depth
                line = "end"
            case .numbering(let numbering?):
                line = "autonumber \(numbering.start) \(numbering.step)"
            case .numbering(nil):
                line = "autonumber off"
            }
            out.append(String(repeating: "  ", count: indent) + line)
        }
        return out.joined(separator: "\n")
    }

    /// A message's arrow as Mermaid writes it.
    static func arrowText(_ m: Mermaid.Sequence.Message) -> String {
        let dash = m.dotted ? "--" : "-"
        switch (m.head, m.both) {
        case (.arrow, true): return "<<\(dash)>>"
        case (.arrow, false): return "\(dash)>>"
        case (.none, _): return "\(dash)>"
        case (.open, _): return "\(dash))"
        case (.cross, _): return "\(dash)x"
        }
    }
}

/// Sequence diagrams laid out: the ports of the Rust engine's own tests.
final class MermaidSequenceTests: XCTestCase {
    func testSequenceMessagesKeepTheirOrder() throws {
        var source = "sequenceDiagram\n    participant A\n    participant B\n    participant C\n"
        for i in 0..<12 {
            let (from, to) = [("A", "B"), ("B", "C"), ("C", "A"), ("B", "B")][i % 4]
            source += "    \(from)->>\(to): m\(i)\n"
            if i == 5 {
                source += "    loop again\n    A->>C: inside\n    end\n    Note over A,C: between\n"
            }
        }
        let d = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
        MermaidTests.check("sequence", d)
        let texts = MermaidTests.texts(d)
        let ys = try (0..<12).map { i in try XCTUnwrap(texts.first { $0.text == "m\(i)" }, "every message is drawn").y }
        XCTAssert(zip(ys, ys.dropFirst()).allSatisfy { $1 > $0 }, "\(ys)")
        // Each participant is drawn at the top and at the foot.
        XCTAssertEqual(texts.filter { $0.text == "B" }.count, 2)
    }
}
