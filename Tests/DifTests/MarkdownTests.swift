import XCTest
@testable import DifKit

/// What the Markdown reader makes of text, against `Tests/Markdown/cases.txt`. The Rust reader is checked against
/// the same file, so the two cannot drift apart: what is written there names text, never offsets.
///
/// `DIF_UPDATE_MARKDOWN=1 swift test --filter MarkdownTests` writes the file again from what the reader says now;
/// read the difference before keeping it.
final class MarkdownTests: XCTestCase {
    private static let casesFile = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Markdown/cases.txt")

    static func describe(_ source: String) -> String {
        let text = Array(source.utf16)
        let doc = MarkdownDocument.parse(text)
        func s(_ r: Range<Int>) -> String { "«" + String(utf16CodeUnits: Array(text[r]), count: r.count) + "»" }
        var out: [String] = []
        for line in doc.lines {
            var parts: [String] = []
            switch line.kind {
            case .blank: parts.append("blank")
            case .paragraph: parts.append("para")
            case .heading(let level, let marker, let closing): parts.append("h\(level) marker\(s(marker)) closing\(s(closing))")
            case .setextUnderline(let level): parts.append("setext\(level)")
            case .thematicBreak: parts.append("hr")
            case .fenceOpen(let b): parts.append("fence+\(b)")
            case .fenceClose(let b): parts.append("fence-\(b)")
            case .code(let b): parts.append("code\(b)")
            case .tableHeader(let t): parts.append("th\(t)")
            case .tableDelimiter(let t): parts.append("tdelim\(t)")
            case .tableRow(let t, let row): parts.append("tr\(t).\(row)")
            case .html(let b): parts.append("html\(b)")
            case .definition: parts.append("def")
            case .footnote(let marker): parts.append("fn marker\(s(marker))")
            }
            parts.append("q\(line.quoteDepth) l\(line.listDepth)")
            for prefix in line.prefixes {
                switch prefix {
                case .quote(let r): parts.append("quote\(s(r))")
                case .indent(let r): parts.append("indent\(s(r))")
                case .item(let r, let marker, let ordered, let number, let task):
                    var item = "item\(s(r)) marker\(s(marker))"
                    if ordered { item += " #\(number)" }
                    if let task { item += " task\(s(task.box))" + (task.checked ? " checked" : "") }
                    parts.append(item)
                }
            }
            parts.append(s(line.contentStart..<max(line.contentStart, line.range.upperBound)))
            out.append(parts.joined(separator: " "))
        }
        for span in doc.spans {
            var line = "  \(span.kind) \(s(span.range)) open\(s(span.open)) close\(s(span.close))"
            if !span.url.isEmpty { line += " url=\(span.url)" }
            if !span.title.isEmpty { line += " title=\(span.title)" }
            if let tag = span.tag {
                line += " tag=" + (tag.closing ? "/" : "") + tag.name + (tag.selfClosing ? "/" : "")
                for key in tag.attributes.keys.sorted() { line += " \(key)=\(tag.attributes[key] ?? "")" }
            }
            out.append(line)
        }
        for (i, block) in doc.codeBlocks.enumerated() {
            out.append("  block\(i) \(block.flavor) lines \(block.lines.lowerBound)..<\(block.lines.upperBound) language=\(block.language)" + (block.closed ? " closed" : ""))
        }
        for (i, table) in doc.tables.enumerated() {
            out.append("  table\(i) lines \(table.lines.lowerBound)..<\(table.lines.upperBound) " + table.alignments.map { "\($0)" }.joined(separator: ","))
            for row in table.rows { out.append("    " + row.map(s).joined(separator: " ")) }
        }
        for heading in doc.headings { out.append("  heading line \(heading.line) level \(heading.level) \(s(heading.text))") }
        for key in doc.references.keys.sorted() {
            let reference = doc.references[key]!
            out.append("  reference \(key) url=\(reference.url)" + (reference.title.isEmpty ? "" : " title=\(reference.title)"))
        }
        return out.joined(separator: "\n")
    }

    struct Case {
        var name: String
        var source: String
        var expected: String
    }

    static func loadCases() throws -> [Case] {
        let whole = try String(contentsOf: casesFile, encoding: .utf8)
        var cases: [Case] = []
        var name: String?
        var source: [String] = [], expected: [String] = []
        var inExpected = false
        func close() {
            if let name { cases.append(Case(name: name, source: source.joined(separator: "\n"), expected: expected.joined(separator: "\n"))) }
            source = []; expected = []; inExpected = false
        }
        for line in whole.components(separatedBy: "\n") {
            if line.hasPrefix("=== ") {
                close()
                name = String(line.dropFirst(4))
            } else if line == "--->" {
                inExpected = true
            } else if inExpected {
                expected.append(line)
            } else {
                source.append(line)
            }
        }
        close()
        // The line break before the next case's header is the file's, not the case's.
        return cases.map { c in
            var c = c
            while c.expected.hasSuffix("\n") { c.expected.removeLast() }
            return c
        }
    }

    func testCases() throws {
        let cases = try Self.loadCases()
        XCTAssertGreaterThan(cases.count, 20)
        if ProcessInfo.processInfo.environment["DIF_UPDATE_MARKDOWN"] == "1" {
            var out = ""
            for c in cases { out += "=== \(c.name)\n\(c.source)\n--->\n\(Self.describe(c.source))\n\n" }
            try out.write(to: Self.casesFile, atomically: true, encoding: .utf8)
            return
        }
        for c in cases {
            XCTAssertEqual(Self.describe(c.source), c.expected, "case: \(c.name)")
        }
    }

    /// Every offset the reader gives is inside the text and on the line it says, whatever it is given.
    func testOffsetsStayInsideTheText() throws {
        let cases = try Self.loadCases()
        var sources = cases.map { $0.source }
        sources.append(sources.joined(separator: "\n"))
        // Cut anywhere: half a construct must not send an offset outside.
        for source in cases.map(\.source) {
            let units = Array(source.utf16)
            for cut in stride(from: 0, to: units.count, by: max(1, units.count / 12)) {
                sources.append(String(utf16CodeUnits: Array(units[..<cut]), count: cut))
                sources.append(String(utf16CodeUnits: Array(units[cut...]), count: units.count - cut))
            }
        }
        for source in sources {
            let text = Array(source.utf16)
            let doc = MarkdownDocument.parse(text)
            var end = 0
            for line in doc.lines {
                XCTAssertGreaterThanOrEqual(line.range.lowerBound, end)
                XCTAssertLessThanOrEqual(line.range.upperBound, text.count)
                XCTAssert(line.contentStart >= line.range.lowerBound && line.contentStart <= line.range.upperBound, source)
                for prefix in line.prefixes {
                    XCTAssert(prefix.range.lowerBound >= line.range.lowerBound && prefix.range.upperBound <= line.range.upperBound, source)
                }
                end = line.range.upperBound
            }
            for span in doc.spans {
                XCTAssert(span.range.lowerBound >= 0 && span.range.upperBound <= text.count, source)
                XCTAssert(span.open.lowerBound >= span.range.lowerBound && span.close.upperBound <= span.range.upperBound, source)
                XCTAssertLessThanOrEqual(span.open.upperBound, span.close.lowerBound, source)
            }
            for block in doc.codeBlocks { XCTAssert(block.lines.upperBound <= doc.lines.count && !block.lines.isEmpty, source) }
            for table in doc.tables { XCTAssert(table.lines.upperBound <= doc.lines.count && table.lines.count >= 2, source) }
        }
    }

    func testALongDocumentIsReadQuickly() {
        var source = ""
        for i in 0..<4000 {
            source += "## Section \(i)\n\nSome *text* with `code`, a [link](https://example.com/\(i)) and **bold words** in it, 中文也有。\n\n"
            source += "- item one\n- [ ] item **two**\n  1. nested\n\n| a | b |\n|---|:-:|\n| 1 | 2 |\n\n```swift\nlet x = \(i)\n```\n\n"
        }
        let text = Array(source.utf16)
        let started = Date()
        let doc = MarkdownDocument.parse(text)
        let seconds = Date().timeIntervalSince(started)
        XCTAssertEqual(doc.headings.count, 4000)
        // 60,000 lines; a debug build takes a few hundred milliseconds.
        XCTAssertLessThan(seconds, 5)
    }

    /// The same document as the Rust test `headings_read_as_text_and_take_github_anchors`.
    func testHeadingsReadAsTextAndTakeGitHubAnchors() {
        let source = """
        # Hello **World**
        ## Install `dif` [now](https://example.com)
        ## Install `dif` [now](https://example.com)
        ### 中文  标题！
        # Hello\tWorld<a name="x"></a>[^1]
        ## C++ & Rust: 2024_v1
        ## Hello World 1

        [^1]: A note.
        """
        let text = Array(source.utf16)
        let doc = MarkdownDocument.parse(text)
        XCTAssertEqual(doc.headings.map { doc.plainText($0.text, in: text) },
                       ["Hello World", "Install dif now", "Install dif now", "中文 标题！", "Hello World", "C++ & Rust: 2024_v1", "Hello World 1"])
        XCTAssertEqual(doc.headingAnchors(in: text),
                       ["hello-world", "install-dif-now", "install-dif-now-1", "中文-标题", "hello-world-1", "c--rust-2024_v1", "hello-world-1-1"])
    }
}
