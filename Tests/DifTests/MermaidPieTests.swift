import XCTest
@testable import DifKit

extension MermaidDescribe {
    /// What the reader makes of a pie chart, in the words of `Tests/Mermaid/cases.txt`.
    static func pie(_ source: Mermaid.Source) throws -> String {
        let pie = try Mermaid.Pie.parse(source)
        var out = ["pie"]
        if let title = pie.title {
            out.append("title «\(title)»")
        }
        if pie.showData {
            out.append("show data")
        }
        for (label, value) in pie.slices {
            out.append("slice «\(label)» \(Mermaid.display(value))")
        }
        return out.joined(separator: "\n")
    }
}

/// Pie charts laid out: the ports of the Rust engine's own tests.
final class MermaidPieTests: XCTestCase {
    func testPieSlicesShareTheCircle() throws {
        let d = try Mermaid.layout("pie\n    \"A\" : 1\n    \"B\" : 2\n    \"C\" : 1\n    \"Nothing\" : 0", fontSize: 13,
                                   measure: MermaidFixed())
        MermaidTests.check("pie", d)
        let slices = d.shapes.filter { shape in
            if case .path = shape.geometry { return true }
            return false
        }
        XCTAssertEqual(slices.count, 3, "an empty slice draws nothing")
        let texts = MermaidTests.texts(d).map(\.text)
        for share in ["50%", "25%"] {
            XCTAssert(texts.contains(share), "\(texts)")
        }
        // The legend names every slice, the largest first.
        let legend = texts.filter { !$0.hasSuffix("%") }
        XCTAssertEqual(legend, ["B", "A", "C", "Nothing"])
    }

    /// Shares are written as the Rust engine writes them: worked out in single precision, a half rounded to even.
    func testPieSharesRoundAsRustDoes() throws {
        let d = try Mermaid.layout("pie\n    \"A\" : 1\n    \"B\" : 7", fontSize: 13, measure: MermaidFixed())
        let texts = MermaidTests.texts(d).map(\.text)
        // 12.5 and 87.5 are halves: to even, 12% and 88%.
        XCTAssert(texts.contains("12%") && texts.contains("88%"), "\(texts)")
    }
}
