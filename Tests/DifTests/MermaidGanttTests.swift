import XCTest
@testable import DifKit

extension MermaidDescribe {
    /// What the reader makes of a Gantt chart, in the words of `Tests/Mermaid/cases.txt`.
    static func gantt(_ source: Mermaid.Source) throws -> String {
        let g = try Mermaid.Gantt.parse(source)
        var out = ["gantt"]
        if let title = g.title {
            out.append("title «\(title)»")
        }
        out.append("date format \(g.dateFormat)")
        if let axis = g.axisFormat {
            out.append("axis format \(axis)")
        }
        if let tick = g.tick {
            out.append("tick every \(tick.every) \(tick.unit.described)")
        }
        if !g.excludes.isEmpty {
            out.append("excludes \(g.excludes.joined(separator: " "))")
        }
        if g.topAxis {
            out.append("top axis")
        }
        if g.compact {
            out.append("compact")
        }
        for (s, name) in g.sections.enumerated() {
            out.append("section «\(name)»")
            for t in g.tasks where t.section == s {
                var line = "  task \(t.id) «\(t.name)» \(describeTime(t.start)) → \(describeTime(t.end))"
                for (on, tag) in [(t.done, "done"), (t.active, "active"), (t.crit, "crit"), (t.milestone, "milestone")] where on {
                    line += " \(tag)"
                }
                out.append(line)
            }
        }
        return out.joined(separator: "\n")
    }

    /// A time as the test cases print it: the date, and the time of day when there is one.
    static func describeTime(_ t: Double) -> String {
        let p = Mermaid.Gantt.parts(t)
        if p.hour == 0 && p.minute == 0 && p.second == 0 && p.milli == 0 {
            return Mermaid.Gantt.formatDate(t, "%Y-%m-%d")
        }
        return Mermaid.Gantt.formatDate(t, "%Y-%m-%d %H:%M")
    }
}

extension Mermaid.Gantt.Unit {
    /// The unit's name as Rust writes it (`{:?}`).
    var described: String {
        switch self {
        case .millisecond: return "Millisecond"
        case .second: return "Second"
        case .minute: return "Minute"
        case .hour: return "Hour"
        case .day: return "Day"
        case .week: return "Week"
        case .month: return "Month"
        case .year: return "Year"
        }
    }
}

/// Gantt charts read and laid out: the ports of the Rust engine's own tests.
final class MermaidGanttTests: XCTestCase {
    func testGanttDatesReadAndWrite() throws {
        func day(_ y: Int, _ m: Int, _ d: Int) throws -> Double {
            try XCTUnwrap(Mermaid.Gantt.parseDate(String(format: "%04d-%02d-%02d", y, m, d), "YYYY-MM-DD"), "a date")
        }
        let hour = 3_600_000.0
        XCTAssertEqual(try day(1970, 1, 1), 0)
        XCTAssertEqual(try day(2000, 3, 1) - day(2000, 2, 28), 2 * 86_400_000)
        XCTAssertNil(Mermaid.Gantt.parseDate("2023-02-29", "YYYY-MM-DD"))
        XCTAssertNil(Mermaid.Gantt.parseDate("2014-1-1", "YYYY-MM-DD"))
        XCTAssertEqual(Mermaid.Gantt.parseDate("05/03/2024 14:30", "DD/MM/YYYY HH:mm"), try day(2024, 3, 5) + 14.5 * hour)
        XCTAssertEqual(Mermaid.Gantt.parseDate("Mar 5th 24", "MMM Do YY"), try day(2024, 3, 5))
        XCTAssertEqual(Mermaid.Gantt.parseDate("1700000000", "X"), 1_700_000_000_000)
        XCTAssertEqual(Mermaid.Gantt.parseDate("7:05 pm", "h:mm a"), 19 * hour + 5 * 60_000)
        let t = try day(2024, 3, 5) + 9 * hour
        XCTAssertEqual(Mermaid.Gantt.formatDate(t, "%Y-%m-%d %H:%M"), "2024-03-05 09:00")
        XCTAssertEqual(Mermaid.Gantt.formatDate(t, "%a %b %e, %-I %p"), "Tue Mar  5, 9 AM")
        XCTAssertEqual(Mermaid.Gantt.formatDate(t, "%A %B %d %j"), "Tuesday March 05 065")
    }

    func testGanttBarsFollowTheirDates() throws {
        let source = "gantt\n    dateFormat YYYY-MM-DD\n    section One\n    First  :a, 2024-01-01, 2d\n    Second :after a, 2d\n"
            + "    section Two\n    Third  :2024-01-02, 1d"
        let d = try Mermaid.layout(source, fontSize: 13, measure: MermaidFixed())
        MermaidTests.check("gantt", d)
        // Bars are the rounded rectangles, in the order of their tasks.
        let bars: [MermaidRect] = d.shapes.compactMap { shape in
            guard case .rect(let rect, let radius) = shape.geometry, radius > 0 else { return nil }
            return rect
        }
        XCTAssertEqual(bars.count, 3)
        guard bars.count == 3 else { return }
        let (first, second, third) = (bars[0], bars[1], bars[2])
        let day = first.w / 2
        XCTAssert(abs(second.x - first.right) < 0.01 && abs(second.w - first.w) < 0.01, "\(bars)")
        XCTAssert(abs(third.x - (first.x + day)) < 0.01 && abs(third.w - day) < 0.01, "\(bars)")
        XCTAssert(first.y < second.y && second.y < third.y, "\(bars)")
    }
}
