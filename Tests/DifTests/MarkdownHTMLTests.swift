import XCTest
@testable import DifKit

/// A Markdown file as a web page (#42). The same cases as the Rust tests in `markdown_html.rs`.
final class MarkdownHTMLTests: XCTestCase {
    private func html(_ text: String, parts: MarkdownHTML.Parts = .init()) -> String {
        let units = Array(text.utf16)
        return MarkdownHTML.body(units, MarkdownDocument.parse(units), parts: parts)
    }

    func testBlocksBecomeTheirElements() {
        XCTAssertEqual(html("# Hello *world*\n\nOne\ntwo\n"), "<h1 id=\"hello-world\">Hello <em>world</em></h1>\n<p>One<br>\ntwo</p>\n")
        XCTAssertEqual(html("Title\n===\n\n---\n"), "<h1 id=\"title\">Title</h1>\n<hr>\n")
        XCTAssertEqual(html("```rust\nfn main() {\n\n    a < b\n}\n```\n"),
                       "<pre><code class=\"language-rust\">fn main() {\n\n    a &lt; b\n}</code></pre>\n")
        XCTAssertEqual(html("    indented\n    code\n"), "<pre><code>indented\ncode</code></pre>\n")
        XCTAssertEqual(html("---\ntitle: x\n---\n\nText\n"), "<p>Text</p>\n")
        XCTAssertEqual(html("<div align=\"center\">\n  <b>hi</b>\n</div>\n"), "<div align=\"center\">\n<b>hi</b>\n</div>\n")
    }

    func testQuotesAndListsNestAsWritten() {
        XCTAssertEqual(html("> a\n> b\n\n> c\n"), "<blockquote>\n<p>a<br>\nb</p>\n</blockquote>\n<blockquote>\n<p>c</p>\n</blockquote>\n")
        XCTAssertEqual(html("> quote\nlazy\n"), "<blockquote>\n<p>quote<br>\nlazy</p>\n</blockquote>\n")
        XCTAssertEqual(html("- a\n- b\n  more\n"), "<ul>\n<li>a\n</li>\n<li>b<br>\nmore\n</li>\n</ul>\n")
        XCTAssertEqual(html("3. x\n4. y\n"), "<ol start=\"3\">\n<li>x\n</li>\n<li>y\n</li>\n</ol>\n")
        XCTAssertEqual(html("- [ ] todo\n- [x] done\n"),
                       "<ul>\n<li class=\"task\"><input type=\"checkbox\" disabled> todo\n</li>\n"
                       + "<li class=\"task\"><input type=\"checkbox\" disabled checked> done\n</li>\n</ul>\n")
        XCTAssertEqual(html("- a\n\n  second\n  - inner\n- b\n\nafter\n"),
                       "<ul>\n<li>a\n<p>second</p>\n<ul>\n<li>inner\n</li>\n</ul>\n</li>\n<li>b\n</li>\n</ul>\n<p>after</p>\n")
        XCTAssertEqual(html("> - a\n>   ```\n>   x\n>   ```\n"), "<blockquote>\n<ul>\n<li>a\n<pre><code>x</code></pre>\n</li>\n</ul>\n</blockquote>\n")
    }

    func testSpansBecomeTheirElementsAndTextIsEscaped() {
        XCTAssertEqual(html("**b** _i_ ~~s~~ `a<b` [l](https://x.y \"t\") <https://a.b> \\* & \"q\"\n"),
                       "<p><strong>b</strong> <em>i</em> <del>s</del> <code>a&lt;b</code> <a href=\"https://x.y\" title=\"t\">l</a> "
                       + "<a href=\"https://a.b\">https://a.b</a> * &amp; &quot;q&quot;</p>\n")
        XCTAssertEqual(html("![a *b*](p.png)\n"), "<p><img src=\"p.png\" alt=\"a b\"></p>\n")
        XCTAssertEqual(html("a <kbd>K</kbd> b\n"), "<p>a <kbd>K</kbd> b</p>\n")
        XCTAssertEqual(html("*one\ntwo*\n"), "<p><em>one<br>\ntwo</em></p>\n")
        XCTAssertEqual(html("hard  \nbreak\\\nend\n"), "<p>hard<br>\nbreak<br>\nend</p>\n")
    }

    func testTablesKeepTheirAlignment() {
        XCTAssertEqual(html("| a | b |\n|:--|--:|\n| 1 | **2** |\n| 3 |\n"),
                       "<table>\n<thead>\n<tr><th style=\"text-align: left\">a</th><th style=\"text-align: right\">b</th></tr>\n</thead>\n<tbody>\n"
                       + "<tr><td style=\"text-align: left\">1</td><td style=\"text-align: right\"><strong>2</strong></td></tr>\n"
                       + "<tr><td style=\"text-align: left\">3</td><td style=\"text-align: right\"></td></tr>\n</tbody>\n</table>\n")
    }

    func testFootnotesAreNumberedByFirstReferenceAndListedAtTheEnd() {
        XCTAssertEqual(html("A[^z] B[^a] C[^z]\n\n[^a]: First *note*\n[^z]: Second\n"),
                       "<p>A<sup class=\"footnote-ref\"><a href=\"#fn-z\" id=\"fnref-z\">1</a></sup> B<sup class=\"footnote-ref\"><a href=\"#fn-a\" id=\"fnref-a\">2</a></sup> "
                       + "C<sup class=\"footnote-ref\"><a href=\"#fn-z\">1</a></sup></p>\n<section class=\"footnotes\">\n<ol>\n"
                       + "<li id=\"fn-z\">Second <a href=\"#fnref-z\" class=\"footnote-back\">↩</a></li>\n"
                       + "<li id=\"fn-a\">First <em>note</em> <a href=\"#fnref-a\" class=\"footnote-back\">↩</a></li>\n</ol>\n</section>\n")
    }

    func testPicturesFormulasDiagramsAndCodeComeFromTheParts() {
        var parts = MarkdownHTML.Parts()
        parts.picture = { "data:\($0)" }
        parts.math = { tex, display in "<math\(display ? " display=\"block\"" : "")>\(MarkdownHTML.escaped(tex))</math>" }
        parts.diagram = { "<svg>\($0.split(separator: "\n").count)</svg>" }
        parts.code = { language, code in "<span class=\"tok-keyword\">\(language)</span>\(MarkdownHTML.escaped(code))" }
        let text = "![x](a.png) $a<b$\n\n$$\nx^2\n$$\n\n```mermaid\ngraph TD\nA-->B\n```\n\n```js\nlet\n```\n\n```math\ny\n```\n"
        XCTAssertEqual(html(text, parts: parts),
                       "<p><img src=\"data:a.png\" alt=\"x\"> <span class=\"math\"><math>a&lt;b</math></span></p>\n"
                       + "<div class=\"math display\"><math display=\"block\">x^2</math></div>\n"
                       + "<figure class=\"diagram\"><svg>2</svg></figure>\n"
                       + "<pre><code class=\"language-js\"><span class=\"tok-keyword\">js</span>let</code></pre>\n"
                       + "<div class=\"math display\"><math display=\"block\">y</math></div>\n")
        let units = Array(text.utf16)
        XCTAssertTrue(MarkdownHTML.page(units, MarkdownDocument.parse(units), title: "T & U", language: "en").contains("<title>T &amp; U</title>"))
        let intro = Array("Intro\n\n## The *Name*\n".utf16)
        XCTAssertEqual(MarkdownHTML.title(intro, MarkdownDocument.parse(intro), fallback: "f.md"), "The Name")
    }

    /// The two versions write the same look.
    func testTheLookIsTheRustVersions() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("windows/crates/core/src/markdown_html.rs")
        let rust = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(rust.range(of: "pub const STYLE: &str = r#\""))
        let end = try XCTUnwrap(rust.range(of: "\"#;", range: start.upperBound..<rust.endIndex))
        XCTAssertEqual(String(rust[start.upperBound..<end.lowerBound]), MarkdownHTML.style + "\n")
    }
}
