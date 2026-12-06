import AppKit
import XCTest
@testable import DifKit

/// Markdown shown as it reads and edited in place (#42).
final class MarkdownViewTests: XCTestCase {
    /// The rendered view in a window that is never shown.
    @MainActor
    final class Harness {
        let window: NSWindow
        let view: MarkdownView
        var text: MarkdownTextView { view.textView }

        init(_ source: String, width: CGFloat = 860, height: CGFloat = 900, dark: Bool = true, base: URL? = nil, root: URL? = nil,
             focused: Bool = false) {
            view = MarkdownView(theme: MarkdownTheme(dark: dark), metrics: MarkdownMetrics(codeSize: 12, codeFamily: nil))
            view.frame = NSRect(x: 0, y: 0, width: width, height: height)
            window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            text.setSource(source, base: base, root: root)
            if focused {
                window.makeFirstResponder(text)
                text.updateReveal()
            }
            view.layoutSubtreeIfNeeded()
        }

        /// Writes what the view shows to `$DIF_MD_SNAPSHOTS/<name>.png`, when that folder is given.
        func snapshot(_ name: String) {
            guard let folder = ProcessInfo.processInfo.environment["DIF_MD_SNAPSHOTS"] else { return }
            text.layoutManager?.ensureLayout(for: text.textContainer!)
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }

        func scroll(to y: CGFloat) {
            view.scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            view.scrollView.reflectScrolledClipView(view.scrollView.contentView)
        }

        deinit { MainActor.assumeIsolated { window.close() } }
    }

    // MARK: Helpers

    /// A focused view on `source`, the caret where `|` stands in it.
    @MainActor
    private func editor(_ marked: String) -> Harness {
        let caret = (marked as NSString).range(of: "|").location
        let source = marked.replacingOccurrences(of: "|", with: "")
        let harness = Harness(source, height: 400, focused: true)
        if caret != NSNotFound { harness.text.setSelectedRange(NSRange(location: caret, length: 0)) }
        return harness
    }

    /// The text with `|` where the caret is (or around what is selected).
    @MainActor
    private func state(_ harness: Harness) -> String {
        let selection = harness.text.selectedRange()
        let result = NSMutableString(string: harness.text.source)
        if selection.length > 0 { result.insert("|", at: NSMaxRange(selection)) }
        result.insert("|", at: selection.location)
        return result as String
    }

    @MainActor
    private func type(_ string: String, in harness: Harness) {
        harness.text.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @MainActor
    private func isHidden(_ needle: String, in harness: Harness) -> Bool {
        let range = (harness.text.source as NSString).range(of: needle)
        XCTAssertNotEqual(range.location, NSNotFound, "no \(needle) in the text")
        let storage = harness.text.textStorage!
        return (range.location..<NSMaxRange(range)).allSatisfy {
            storage.attribute(.markdownHidden, at: $0, effectiveRange: nil) != nil || storage.attribute(.markdownBox, at: $0, effectiveRange: nil) != nil
        }
    }

    // MARK: Showing

    /// Showing a text never changes it, whatever it holds and wherever the caret goes.
    @MainActor
    func testShowingNeverChangesTheText() throws {
        for source in try MarkdownTests.loadCases().map({ $0.source }) + [Self.sample] {
            let harness = Harness(source, height: 300, focused: true)
            XCTAssertEqual(harness.text.source, source)
            let length = (source as NSString).length
            for offset in stride(from: 0, through: length, by: max(1, length / 40)) {
                harness.text.setSelectedRange(NSRange(location: offset, length: 0))
            }
            harness.text.selectAll(nil)
            harness.text.layoutManager?.ensureLayout(for: harness.text.textContainer!)
            XCTAssertEqual(harness.text.source, source)
        }
    }

    @MainActor
    func testMarkersShowOnlyWhileTheCaretIsInWhatTheyMake() {
        let harness = editor("|Plain start.\n\nSome **bold** text and a [link](https://example.com).\n\n## Heading\n")
        XCTAssertTrue(isHidden("**", in: harness))
        XCTAssertTrue(isHidden("](https://example.com)", in: harness))
        XCTAssertTrue(isHidden("## ", in: harness))
        let source = harness.text.source as NSString
        harness.text.setSelectedRange(NSRange(location: source.range(of: "bold").location + 2, length: 0))
        XCTAssertFalse(isHidden("**", in: harness), "the caret is in the bold text")
        XCTAssertTrue(isHidden("](https://example.com)", in: harness))
        harness.text.setSelectedRange(NSRange(location: source.range(of: "link").location + 1, length: 0))
        XCTAssertTrue(isHidden("**", in: harness))
        XCTAssertFalse(isHidden("](https://example.com)", in: harness))
        harness.text.setSelectedRange(NSRange(location: source.range(of: "Heading").location, length: 0))
        XCTAssertFalse(isHidden("## ", in: harness))
        // A selection that reaches past a thing does not open it.
        harness.text.selectAll(nil)
        XCTAssertTrue(isHidden("**", in: harness))
        XCTAssertTrue(isHidden("## ", in: harness))
    }

    @MainActor
    func testCodeARowStartsWithKeepsItsBackgroundInTheColumn() {
        // Code long enough to go on for several rows. Where it starts, the mark before it (not shown) leaves the
        // room its background takes; a row it carries on in starts as far in.
        let code = Array(repeating: "word", count: 60).joined(separator: " ")
        let harness = Harness("`\(code)` and the end.\n\nPlain\n", height: 400)
        let manager = harness.text.layoutManager!
        manager.ensureLayout(for: harness.text.textContainer!)
        let source = harness.text.source as NSString
        let plain = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: source.range(of: "Plain").location), effectiveRange: nil)
        var first = NSRange()
        let start = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &first)
        let next = manager.lineFragmentRect(forGlyphAt: NSMaxRange(first), effectiveRange: nil)
        XCTAssertGreaterThan(next.minY, start.minY)
        XCTAssertEqual(start.minX, plain.minX)
        XCTAssertEqual(next.minX, plain.minX + MarkdownTextView.chipPadding)
        harness.snapshot("code-wrap")
    }

    @MainActor
    func testAFileJustOpenedReadsAsAPageUntilTheCaretIsPutSomewhere() {
        // The caret is at the start, in the bold words, and nobody put it there.
        let harness = Harness("**Bold** start.\n\n- [ ] task\n", height: 300, focused: true)
        XCTAssertEqual(harness.text.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertTrue(isHidden("**", in: harness))
        // A box ticked is not the caret put anywhere.
        harness.text.toggleTask(line: 2)
        XCTAssertEqual(harness.text.source, "**Bold** start.\n\n- [x] task\n")
        XCTAssertTrue(isHidden("**", in: harness))
        // A key that moves it is.
        harness.text.moveRight(nil)
        XCTAssertFalse(isHidden("**", in: harness))
        // Another file starts as a page again.
        harness.text.setSource("**Other** text.\n", base: nil, root: nil)
        XCTAssertTrue(isHidden("**", in: harness))
    }

    @MainActor
    func testNothingShowsAsWrittenWithoutTheKeyboard() {
        let harness = Harness("Some **bold** text.\n", height: 300)
        harness.text.setSelectedRange(NSRange(location: 8, length: 0))
        XCTAssertTrue(isHidden("**", in: harness))
    }

    @MainActor
    func testTheCaretStaysOutOfTheMarkersBeforeALine() {
        let harness = editor("Above\n- item|\n> quote\n")
        let source = harness.text.source as NSString
        let item = source.range(of: "item").location
        harness.text.setSelectedRange(NSRange(location: item - 1, length: 0))
        XCTAssertEqual(harness.text.selectedRange().location, item, "between the bullet and the text is no place for the caret")
        harness.text.moveLeft(nil)
        XCTAssertEqual(harness.text.selectedRange().location, source.range(of: "Above").length, "left of the text is the end of the line above")
        harness.text.moveRight(nil)
        XCTAssertEqual(harness.text.selectedRange().location, item)
        harness.text.setSelectedRange(NSRange(location: item + 2, length: 0))
        harness.text.moveToBeginningOfLine(nil)
        XCTAssertEqual(harness.text.selectedRange().location, item, "the start of the line is the start of its text")
        harness.text.moveToBeginningOfLine(nil)
        XCTAssertEqual(harness.text.selectedRange().location, item)
    }

    // MARK: Typing

    @MainActor
    func testReturnCarriesOnListsAndQuotes() {
        var harness = editor("- one|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "- one\n- |")
        harness = editor("3. three|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "3. three\n4. |")
        harness = editor("- [x] done|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "- [x] done\n- [ ] |")
        harness = editor("> quoted|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "> quoted\n> |")
        harness = editor("- one\n  - two|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "- one\n  - two\n  - |")
        harness = editor("- be|fore")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "- be\n- |fore")
        harness = editor("Plain|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "Plain\n|")
    }

    @MainActor
    func testReturnInAnEmptyItemStepsOut() {
        var harness = editor("- one\n- |")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "- one\n\n|", "an empty line stays above: right under the item, what is typed next would be read as the item going on")
        harness = editor("- one\n\n- |")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "- one\n\n|")
        harness = editor("# Title\n- |")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "# Title\n|")
        harness = editor("1. one\n   - two\n   - |")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "1. one\n   - two\n2. |", "an item inside another becomes the next item of the list around it")
        harness = editor("> quoted\n> |")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "> quoted\n\n|")
        harness = editor("- one\n- |")
        harness.text.insertLineBreak(nil)
        XCTAssertEqual(state(harness), "- one\n- \n- |", "with shift the list goes on")
    }

    @MainActor
    func testReturnAfterAFenceClosesIt() {
        var harness = editor("```swift|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "```swift\n|\n```")
        harness = editor("```swift\n    let x = 1|\n```")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "```swift\n    let x = 1\n    |\n```", "code keeps its indentation")
        harness = editor("- item\n  ```|")
        harness.text.insertNewline(nil)
        XCTAssertEqual(state(harness), "- item\n  ```\n  |\n  ```")
    }

    @MainActor
    func testDeleteAtTheStartOfTheTextTakesTheMarkerAway() {
        var harness = editor("- [ ] |task")
        harness.text.deleteBackward(nil)
        XCTAssertEqual(state(harness), "- |task", "first the tick box")
        harness.text.deleteBackward(nil)
        XCTAssertEqual(state(harness), "|task", "then the bullet")
        harness = editor("> |quoted")
        harness.text.deleteBackward(nil)
        XCTAssertEqual(state(harness), "|quoted")
        harness = editor("- one\n  |more")
        harness.text.deleteBackward(nil)
        XCTAssertEqual(state(harness), "- one|more", "a line that carries on an item joins the line above")
        harness = editor("- one\n  - |two")
        harness.text.deleteBackward(nil)
        XCTAssertEqual(state(harness), "- one\n  |two")
        harness = editor("- on|e")
        harness.text.deleteBackward(nil)
        XCTAssertEqual(state(harness), "- o|e")
    }

    @MainActor
    func testTabMovesItemsInAndOut() {
        var harness = editor("- one\n- tw|o\n  more\n- three")
        harness.text.insertTab(nil)
        XCTAssertEqual(state(harness), "- one\n  - tw|o\n    more\n- three", "what is inside the item moves with it")
        harness.text.insertBacktab(nil)
        XCTAssertEqual(state(harness), "- one\n- tw|o\n  more\n- three")
        harness = editor("1. one\n2. tw|o")
        harness.text.insertTab(nil)
        XCTAssertEqual(state(harness), "1. one\n   2. tw|o", "under the text of the item above")
        harness = editor("- on|e\n- two")
        harness.text.insertTab(nil)
        XCTAssertEqual(state(harness), "- on|e\n- two", "the first item has nothing to go inside")
        harness = editor("```\nco|de\n```")
        harness.text.insertTab(nil)
        XCTAssertEqual(state(harness), "```\nco    |de\n```")
    }

    @MainActor
    func testEmphasisGoesAroundTheSelectionAndComesOffAgain() {
        let harness = editor("Some words here.")
        harness.text.setSelectedRange(NSRange(location: 5, length: 5))
        harness.text.toggle(.strong, marker: "**")
        XCTAssertEqual(state(harness), "Some **|words|** here.")
        harness.text.toggle(.strong, marker: "**")
        XCTAssertEqual(state(harness), "Some |words| here.")
        harness.text.toggle(.emphasis, marker: "*")
        XCTAssertEqual(state(harness), "Some *|words|* here.")
        type("`", in: harness)
        XCTAssertEqual(state(harness), "Some *`|words|`* here.", "a marker typed over a selection goes around it")
        harness.text.setSelectedRange(NSRange(location: 0, length: 0))
        harness.text.toggle(.strong, marker: "**")
        XCTAssertEqual(state(harness), "**|**Some *`words`* here.")
        harness.text.toggle(.strong, marker: "**")
        XCTAssertEqual(state(harness), "|Some *`words`* here.", "a pair with nothing in it yet comes out again")
    }

    @MainActor
    func testTheKeyThatBeganBoldEndsIt() {
        let harness = editor("A |")
        harness.text.toggle(.strong, marker: "**")
        type("bold", in: harness)
        XCTAssertEqual(state(harness), "A **bold|**")
        harness.text.toggle(.strong, marker: "**")
        XCTAssertEqual(state(harness), "A **bold**|", "the caret steps out; what is typed next is plain")
        type(" word", in: harness)
        XCTAssertEqual(state(harness), "A **bold** word|")
        // Anywhere else in it, the key takes the bold away.
        harness.text.setSelectedRange(NSRange(location: 6, length: 0))
        harness.text.toggle(.strong, marker: "**")
        XCTAssertEqual(state(harness), "A bo|ld word")
        // Inside a marker the pair is not one that was just put in.
        let inside = editor("*|*bold**")
        inside.text.toggle(.emphasis, marker: "*")
        XCTAssertEqual(state(inside), "**|**bold**")
    }

    @MainActor
    func testTickingATask() {
        let harness = editor("- [ ] one\n- [x] two|")
        harness.text.toggleTask(line: 0)
        XCTAssertEqual(state(harness), "- [x] one\n- [x] two|")
        harness.text.toggleTask(line: 1)
        XCTAssertEqual(state(harness), "- [x] one\n- [ ] two|")
    }

    // MARK: Reporting

    @MainActor
    func testChangesAreReportedAsTheyAreMade() {
        let harness = editor("Hello|")
        var edits: [MarkdownEdit] = []
        harness.text.onEdit = { edits.append($0); return true }
        type(" world", in: harness)
        XCTAssertEqual(edits.count, 1)
        XCTAssertEqual(edits.last?.range, NSRange(location: 5, length: 0))
        XCTAssertEqual(edits.last?.replacement, " world")
        XCTAssertEqual(edits.last?.before, NSRange(location: 5, length: 0))
        XCTAssertEqual(edits.last?.after, NSRange(location: 11, length: 0))
        harness.text.deleteBackward(nil)
        XCTAssertEqual(edits.last?.range, NSRange(location: 10, length: 1))
        XCTAssertEqual(edits.last?.replacement, "")
        // A composition is not text until it is taken.
        harness.text.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        harness.text.setMarkedText("ni h", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(edits.count, 2)
        type("你好", in: harness)
        XCTAssertEqual(edits.count, 3)
        XCTAssertEqual(edits.last?.range, NSRange(location: 10, length: 0))
        XCTAssertEqual(edits.last?.replacement, "你好")
        XCTAssertEqual(harness.text.source, "Hello worl你好")
    }

    @MainActor
    func testARefusedChangeIsTakenBack() {
        let harness = editor("Hello|")
        harness.text.onEdit = { _ in false }
        type("!", in: harness)
        XCTAssertEqual(harness.text.source, "Hello")
    }

    @MainActor
    func testTextChangedElsewhereKeepsTheCaretWithItsText() {
        let harness = editor("First line\nSecond| line\nThird line")
        var edits = 0
        harness.text.onEdit = { _ in edits += 1; return true }
        harness.text.syncSource("A new first line\nSecond line\nThird line")
        XCTAssertEqual(state(harness), "A new first line\nSecond| line\nThird line")
        harness.text.syncSource("A new first line\nSecond line\nThird")
        XCTAssertEqual(state(harness), "A new first line\nSecond| line\nThird")
        XCTAssertEqual(edits, 0, "what comes from outside is not reported back")
    }

    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let sample = """
    # Heading one

    Some **bold** text, *italic*, ~~struck~~ and `code` here, with a [link](https://example.com) inside. 中文也可以，**注意：**这里是*斜体*。

    ## Lists

    - A bullet
    - Another with `code`
      - Nested bullet
        - Third level
    1. First
    2. Second
       continues here
    - [ ] a task
    - [x] done task

    > A quote that says something
    > over two lines.
    > > And one inside it.

    ```swift
    struct Point {
        var x = 0  // a comment
        let name = "p"
    }
    ```

    | Name | Value | Notes |
    |------|:-----:|------:|
    | a    | **1** | first |
    | b    | `x`   | second row with longer text |

    ---

    Text with <b>bold</b> and <kbd>⌘</kbd><kbd>K</kbd>, a footnote[^1] and a bare https://example.com link.

    Setext heading
    --------------

    [^1]: The footnote.
    """

    @MainActor
    func testTheCaretIsAsTallAsItsTextAndNotAsItsLine() throws {
        let source = "# Heading\n\nA paragraph of text.\n"
        let h = Harness(source, height: 400, focused: true)
        let manager = try XCTUnwrap(h.text.layoutManager)
        let origin = h.text.textContainerOrigin
        for needle in ["Head", "parag"] {
            let at = (source as NSString).range(of: needle).location + 2
            h.text.setSelectedRange(NSRange(location: at, length: 0))
            let fragment = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: at), effectiveRange: nil)
                .offsetBy(dx: origin.x, dy: origin.y)
            // What the text system asks for: the whole line, with the room above and below the text.
            let caret = h.text.caretRect(for: NSRect(x: 100, y: fragment.minY, width: 1, height: fragment.height))
            XCTAssertLessThan(caret.height, fragment.height, needle)
            XCTAssertGreaterThan(caret.height, 12, needle)
            XCTAssertGreaterThanOrEqual(caret.minY, fragment.minY, needle)
            XCTAssertLessThanOrEqual(caret.maxY, fragment.maxY, needle)
        }
        // A heading's line is taller than a paragraph's, and so is its caret.
        h.text.setSelectedRange(NSRange(location: 4, length: 0))
        let first = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: 4), effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        let heading = h.text.caretRect(for: first)
        let at = (source as NSString).range(of: "parag").location
        h.text.setSelectedRange(NSRange(location: at, length: 0))
        let second = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: at), effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
        XCTAssertGreaterThan(heading.height, h.text.caretRect(for: second).height + 6)
    }

    /// How long a long document takes to show and to type in: `DIF_MD_PERF=<lines>` (meaningful on a release build).
    /// What the view draws in `rect` (view points from the top left), as bytes to compare.
    @MainActor
    private func pixels(_ harness: Harness, in rect: NSRect) -> Data {
        harness.text.layoutManager?.ensureLayout(for: harness.text.textContainer!)
        harness.view.layoutSubtreeIfNeeded()
        guard let rep = harness.view.bitmapImageRepForCachingDisplay(in: rect) else { return Data() }
        harness.view.cacheDisplay(in: rect, to: rep)
        return rep.tiffRepresentation ?? Data()
    }

    /// The table box on the line that starts with `header`.
    @MainActor
    private func tableBox(_ harness: Harness, header: String) -> MarkdownBox? {
        let location = (harness.text.source as NSString).range(of: header).location
        guard location != NSNotFound else { return nil }
        return harness.text.textStorage?.attribute(.markdownBox, at: location, effectiveRange: nil) as? MarkdownBox
    }

    @MainActor
    func testThePageIsAsWideAsTheViewAndItsColumnIsInTheMiddle() {
        // Made at one width and shown at another, as the viewer's panel does.
        let harness = Harness("# Title\n\nSome text.", width: 860)
        XCTAssertEqual(harness.text.frame.width, harness.view.scrollView.contentSize.width, accuracy: 0.5)
        let column = harness.text.textContainer!.size.width
        XCTAssertEqual(harness.text.textContainerInset.width * 2 + column, 860, accuracy: 1.5, "the column is centred")
        harness.view.frame.size.width = 1300
        harness.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(harness.text.frame.width, 1300, accuracy: 0.5)
        XCTAssertEqual(harness.text.textContainerInset.width * 2 + harness.text.textContainer!.size.width, 1300, accuracy: 1.5)
        harness.view.frame.size.width = 500
        harness.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(harness.text.frame.width, 500, accuracy: 0.5)
        XCTAssertEqual(harness.text.textContainerInset.width, MarkdownTextView.margin, accuracy: 0.5)
    }

    @MainActor
    func testATableIsStillDrawnAfterTypingElsewhere() {
        let source = "| Platform | Language |\n|---|---|\n| macOS | Swift |\n| Linux | Rust |\n\nA paragraph."
        let harness = Harness(source, height: 500, focused: true)
        // The table, not the paragraph under it.
        let top = NSRect(x: 0, y: 0, width: 860, height: 140)
        let before = pixels(harness, in: top)
        harness.text.setSelectedRange(NSRange(location: (source as NSString).length, length: 0))
        type(" More.", in: harness)
        XCTAssertEqual(harness.text.source, source + " More.")
        XCTAssertEqual(pixels(harness, in: top), before, "the table looks as it did")
    }

    @MainActor
    func testATableKeptAcrossAnEditIsLaidOutAgainWhenTheWidthChanges() {
        let wide = (1...6).map { "A long heading number \($0)" }.joined(separator: " | ")
        let source = "| \(wide) |\n|" + String(repeating: "---|", count: 6) + "\n| " + (1...6).map { "cell \($0)" }.joined(separator: " | ") + " |\n\nA paragraph."
        let harness = Harness(source, width: 1200, height: 500, focused: true)
        harness.text.setSelectedRange(NSRange(location: (source as NSString).length, length: 0))
        type(" More.", in: harness)
        guard let wideBox = tableBox(harness, header: "| A long") else { return XCTFail("no table") }
        harness.view.frame.size.width = 600
        harness.view.layoutSubtreeIfNeeded()
        guard let narrowBox = tableBox(harness, header: "| A long") else { return XCTFail("no table") }
        let column = harness.text.textContainer!.size.width
        XCTAssertLessThan(narrowBox.size.width, wideBox.size.width, "laid out again")
        XCTAssertLessThanOrEqual(narrowBox.size.width, column + 0.5, "within the column")
    }

    @MainActor
    func testWhatChangedIsMarkedLeftOfTheColumn() {
        let harness = Harness("# Title\n\nKept.\n\nChanged.\n\nAdded.", width: 860, height: 400)
        let margin = NSRect(x: harness.text.textContainerInset.width - 20, y: 0, width: 16, height: 400)
        let plain = pixels(harness, in: margin)
        harness.text.changes = [MarkdownChange(lines: 4..<5, kind: .modified), MarkdownChange(lines: 6..<7, kind: .added)]
        harness.snapshot("changes")
        XCTAssertNotEqual(pixels(harness, in: margin), plain, "bars beside the changed blocks")
    }

    /// A table drawn as one hides its own lines: what changed in it is marked beside its row.
    @MainActor
    func testAChangedTableRowIsMarkedBesideItsRow() {
        let source = "Above.\n\n| Platform | Language |\n|---|---|\n| macOS | Swift |\n| Linux | Rust |\n| Windows | Rust |\n\nBelow."
        let harness = Harness(source, height: 500)
        guard let header = harness.text.markRect(2), let first = harness.text.markRect(4), let second = harness.text.markRect(5),
              let third = harness.text.markRect(6), let below = harness.text.lineRect(8) else { return XCTFail("no rows") }
        XCTAssertEqual(harness.text.markRect(3), header, "the delimiter is the header's")
        XCTAssertGreaterThan(header.height, 10)
        XCTAssertEqual(first.minY, header.maxY, accuracy: 0.5)
        XCTAssertEqual(second.minY, first.maxY, accuracy: 0.5)
        XCTAssertEqual(third.minY, second.maxY, accuracy: 0.5)
        XCTAssertLessThan(third.maxY, below.minY, "above what follows the table")

        func beside(_ row: NSRect) -> NSRect {
            let origin = harness.text.textContainerOrigin
            return harness.view.convert(NSRect(x: origin.x - 20, y: origin.y + row.minY + 2, width: 16, height: row.height - 4), from: harness.text)
        }
        let plain = [first, second, third].map { pixels(harness, in: beside($0)) }
        harness.text.changes = [MarkdownChange(lines: 5..<6, kind: .modified)]
        harness.snapshot("table-row-change")
        XCTAssertEqual(pixels(harness, in: beside(first)), plain[0])
        XCTAssertNotEqual(pixels(harness, in: beside(second)), plain[1], "a bar beside the changed row")
        XCTAssertEqual(pixels(harness, in: beside(third)), plain[2])

        // With the caret in it, the table shows as written and its lines are marked as any others.
        harness.window.makeFirstResponder(harness.text)
        harness.text.setSelectedRange(NSRange(location: (source as NSString).range(of: "Linux").location, length: 0))
        harness.text.updateReveal()
        XCTAssertEqual(harness.text.markRect(5), harness.text.lineRect(5))
    }

    @MainActor
    func testScrollingToALineKeepsItClearOfWhatCoversTheTop() {
        let source = (1...80).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let harness = Harness(source, height: 500)
        // In the window, the title bar and the viewer's header cover the top of the scroll view.
        harness.view.scrollView.automaticallyAdjustsContentInsets = false
        harness.view.scrollView.contentInsets = NSEdgeInsets(top: 60, left: 0, bottom: 0, right: 0)
        harness.view.layoutSubtreeIfNeeded()
        harness.text.scroll(toLine: 0, fraction: 0)
        XCTAssertEqual(harness.view.scrollView.contentView.bounds.minY, -60, accuracy: 0.5, "the top of the page, not 60 points into it")
        XCTAssertEqual(harness.text.topLinePosition().line, 0)
        harness.text.scroll(toLine: 40, fraction: 0)
        XCTAssertEqual(harness.text.topLinePosition().line, 40, "the line is the first that shows")
        let rect = harness.text.lineRect(40)!
        XCTAssertEqual(harness.view.scrollView.contentView.bounds.minY + 60, harness.text.textContainerOrigin.y + rect.minY, accuracy: 0.5)
    }

    @MainActor
    func testAPageScrolledToItsTopShowsItsStart() {
        // As the viewer's panel makes it: at one size, then put in a window and laid out at another.
        let view = MarkdownView(theme: MarkdownTheme(dark: true), metrics: MarkdownMetrics(codeSize: 12, codeFamily: nil))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 859, height: 861), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 859, height: 861))
        window.contentView?.addSubview(view)
        view.frame = NSRect(x: 0, y: 0, width: 859, height: 861)
        view.layoutSubtreeIfNeeded()
        view.textView.setSource("# Guide\n\nFirst paragraph.", base: nil, root: nil)
        view.textView.scroll(toLine: 0, fraction: 0)
        XCTAssertEqual(view.textView.frame.origin, .zero, "the text starts at the top of the clip view")
        XCTAssertEqual(view.scrollView.contentView.bounds.minY, 0)
        let heading = view.textView.lineRect(0)!.offsetBy(dx: 0, dy: view.textView.textContainerOrigin.y)
        XCTAssertTrue(view.scrollView.documentVisibleRect.contains(heading), "the heading shows")
    }

    /// The system shows the caret with a view of its own. An override of drawInsertionPoint(in:color:turnedOn:) makes
    /// AppKit draw it into the page on every blink instead, which held about 115 MB of graphics memory on macOS 27.
    @MainActor
    func testTheCaretIsTheSystemsOwnView() {
        let selector = #selector(NSTextView.drawInsertionPoint(in:color:turnedOn:))
        XCTAssertEqual(class_getMethodImplementation(MarkdownTextView.self, selector), class_getMethodImplementation(NSTextView.self, selector))
    }

    /// Nothing offers text to accept or rewrites what was typed: Tab moves list items here.
    @MainActor
    func testNothingSuggestsOrRewritesText() {
        let text = Harness("Some words").text
        XCTAssertEqual(text.inlinePredictionType, .no)
        XCTAssertFalse(text.isAutomaticTextCompletionEnabled)
        if #available(macOS 15.0, *) {
            XCTAssertEqual(text.writingToolsBehavior, .none)
            XCTAssertEqual(text.mathExpressionCompletionType, .no)
        }
    }

    @MainActor
    func testTheMatchFindIsAtOpensWhatHidesIt() {
        let source = "See [the guide](https://example.com/DiffCode) and DiffCode."
        let harness = Harness(source)
        XCTAssertTrue(isHidden("https://", in: harness))
        // Find is at a word in the link's address: the link shows as written, so the match can be seen.
        let inAddress = (source as NSString).range(of: "DiffCode")
        let inText = (source as NSString).range(of: "DiffCode", options: .backwards)
        harness.text.showMatches([inAddress, inText], current: inAddress, reveal: false)
        XCTAssertFalse(isHidden("https://", in: harness))
        // At a word in plain text: nothing to open.
        harness.text.showMatches([inAddress, inText], current: inText, reveal: false)
        XCTAssertTrue(isHidden("https://", in: harness))
        harness.text.showMatches([], current: nil, reveal: false)
        XCTAssertTrue(isHidden("https://", in: harness))
    }

    @MainActor
    func testTimings() throws {
        guard let wanted = ProcessInfo.processInfo.environment["DIF_MD_PERF"], let lines = Int(wanted) else {
            throw XCTSkip("set DIF_MD_PERF to a number of lines")
        }
        let block = """
        ## Section %d

        A paragraph with **bold**, *emphasis*, `code` and a [link](https://example.com/%d) that runs on for a while so \
        that it wraps over more than one line of the column it is shown in.

        - an item with `code`
        - [ ] a task
          1. nested one
          2. nested two

        ```swift
        let value = %d
        print(value)
        ```

        | Name | Value |
        |------|------:|
        | a    | %d    |

        > A quote of one line.

        """
        var source = ""
        var number = 0
        while source.split(separator: "\n", omittingEmptySubsequences: false).count < lines {
            number += 1
            source += block.replacingOccurrences(of: "%d", with: String(number)) + "\n"
        }
        func time(_ body: () -> Void) -> Double {
            let started = CACurrentMediaTime()
            body()
            return (CACurrentMediaTime() - started) * 1000
        }
        var harness: Harness!
        let shown = time {
            harness = Harness(source, height: 900, focused: true)
            harness.text.layoutManager?.ensureLayout(for: harness.text.textContainer!)
        }
        let h = harness!
        let length = (h.text.source as NSString).length
        func typing(at offset: Int) -> (mean: Double, slowest: Double) {
            h.text.setSelectedRange(NSRange(location: offset, length: 0))
            h.text.scrollRangeToVisible(h.text.selectedRange())
            var total = 0.0, slowest = 0.0
            for character in "typed here" {
                let taken = time {
                    h.text.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                    h.text.layoutManager?.ensureLayout(forBoundingRect: h.text.visibleRect, in: h.text.textContainer!)
                    h.text.displayIfNeeded()
                }
                total += taken
                slowest = max(slowest, taken)
            }
            return (total / 10, slowest)
        }
        let middle = (h.text.source as NSString).range(of: "A paragraph", options: [], range: NSRange(location: length / 2, length: length / 2)).location
        let start = typing(at: (h.text.source as NSString).range(of: "A paragraph").location)
        let mid = typing(at: middle)
        let caret = time { h.text.setSelectedRange(NSRange(location: middle + 40, length: 0)) }
        print(String(format: "MDPERF lines=%d chars=%d show=%.0fms type@start mean=%.2f slowest=%.2f type@middle mean=%.2f slowest=%.2f caretmove=%.2f",
                     h.text.document.lines.count, length, shown, start.mean, start.slowest, mid.mean, mid.slowest, caret))
    }

    @MainActor
    func testSnapshots() throws {
        guard ProcessInfo.processInfo.environment["DIF_MD_SNAPSHOTS"] != nil else { throw XCTSkip("no snapshot folder given") }
        Harness(Self.sample).snapshot("sample-dark")
        Harness(Self.sample, dark: false).snapshot("sample-light")
        let readme = try String(contentsOf: Self.root.appendingPathComponent("README.md"), encoding: .utf8)
        let h = Harness(readme, width: 980, height: 1100, dark: false, base: Self.root, root: Self.root)
        h.snapshot("readme-1")
        h.scroll(to: 1000)
        h.snapshot("readme-2")
        h.scroll(to: 2000)
        h.snapshot("readme-3")
        h.scroll(to: 2900)
        h.snapshot("readme-4")
        Harness(readme, width: 980, height: 1100, dark: true, base: Self.root, root: Self.root).snapshot("readme-dark")
        // The caret in different things: what it is in shows as written.
        let source = Self.sample as NSString
        for (name, needle) in [("bold", "bold** text"), ("heading", "Lists"), ("code", "var x"), ("table", "| a "), ("link", "link](")] {
            let focused = Harness(Self.sample, height: 620, focused: true)
            focused.text.setSelectedRange(NSRange(location: source.range(of: needle).location + 2, length: 0))
            if name == "table" || name == "code" { focused.scroll(to: 480) }
            focused.snapshot("caret-" + name)
        }
    }
}
