import AppKit
import XCTest
@testable import DifKit

/// Pictures pasted into or dropped on a Markdown page (#42). The Rust tests in `markdown_assets.rs` check the same.
final class MarkdownAssetsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dif-assets-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    func testNamesAndReferences() {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second) = (2026, 12, 6, 9, 5, 7)
        let date = Calendar(identifier: .gregorian).date(from: parts)!
        XCTAssertEqual(MarkdownAssets.pastedName(at: date), "image-20261206-090507.png")

        let docs = URL(fileURLWithPath: "/r/docs")
        XCTAssertEqual(MarkdownAssets.reference(to: URL(fileURLWithPath: "/r/docs/assets/a b.png"), from: docs), "assets/a%20b.png")
        XCTAssertEqual(MarkdownAssets.reference(to: URL(fileURLWithPath: "/r/img/x(1)<2>%.png"), from: docs), "../img/x%281%29%3C2%3E%25.png")
        XCTAssertEqual(MarkdownAssets.reference(to: URL(fileURLWithPath: "/r/docs/图.png"), from: docs), "图.png")
        XCTAssertEqual(MarkdownAssets.markdown("assets/a.png", file: URL(fileURLWithPath: "/r/a [1].png")), "![a \\[1\\]](assets/a.png)")
        XCTAssertTrue(MarkdownAssets.isPicture(URL(fileURLWithPath: "/a/B.JPG")))
        XCTAssertFalse(MarkdownAssets.isPicture(URL(fileURLWithPath: "/a/notes.txt")))
    }

    func testPicturesArePlacedBesideTheDocument() throws {
        let docs = root.appendingPathComponent("docs")
        let inside = root.appendingPathComponent("img/logo.png")
        try fm.createDirectory(at: inside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("logo".utf8).write(to: inside)
        let outside = fm.temporaryDirectory.appendingPathComponent("dif-outside-\(UUID().uuidString).png")
        try Data("outside".utf8).write(to: outside)
        defer { try? fm.removeItem(at: outside) }
        try fm.createDirectory(at: docs.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("taken".utf8).write(to: docs.appendingPathComponent("assets/image-20261206-090507.png"))

        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second) = (2026, 12, 6, 9, 5, 7)
        let now = Calendar(identifier: .gregorian).date(from: parts)!
        let markdown = MarkdownAssets.place(files: [inside, outside, root.appendingPathComponent("notes.txt")], png: Data("png".utf8),
                                            folder: docs, root: root, now: now)
        let stem = (outside.lastPathComponent as NSString).deletingPathExtension
        XCTAssertEqual(markdown, "![logo](../img/logo.png)\n\n![\(stem)](assets/\(outside.lastPathComponent))\n\n"
                       + "![image-20261206-090507-2](assets/image-20261206-090507-2.png)")
        XCTAssertEqual(try Data(contentsOf: docs.appendingPathComponent("assets/\(outside.lastPathComponent)")), Data("outside".utf8))
        XCTAssertEqual(try Data(contentsOf: docs.appendingPathComponent("assets/image-20261206-090507-2.png")), Data("png".utf8))
        XCTAssertNil(MarkdownAssets.place(files: [], png: nil, folder: docs, root: root))
    }

    @MainActor
    func testAScreenshotPastedOnThePageIsSavedAndShown() throws {
        let docs = root.appendingPathComponent("docs")
        let harness = MarkdownViewTests.Harness("Before ", height: 300, base: docs, root: root, focused: true)
        harness.text.setSelectedRange(NSRange(location: 7, length: 0))
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let board = NSPasteboard(name: NSPasteboard.Name("dif-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(rep.representation(using: .png, properties: [:]), forType: .png)
        XCTAssertTrue(harness.text.insertPictures(from: board))
        let source = harness.text.source
        XCTAssertTrue(source.hasPrefix("Before ![image-"), source)
        let reference = String(source[source.range(of: "](")!.upperBound...].dropLast())
        XCTAssertTrue(fm.fileExists(atPath: docs.appendingPathComponent(reference).path), reference)

        // Text on the clipboard is pasted as text, even with a picture beside it.
        board.clearContents()
        board.setString("words", forType: .string)
        board.setData(rep.representation(using: .png, properties: [:]), forType: .png)
        XCTAssertFalse(harness.text.insertPictures(from: board))
    }
}
