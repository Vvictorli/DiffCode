import XCTest
@testable import DifKit

final class FileMaskTests: XCTestCase {
    func testEmptyFilterAndCommaSeparatedFileTypes() {
        XCTAssertTrue(FileMask("").matches("src/a.java"))
        let mask = FileMask("*.java, *.xml; *.md")
        for path in ["src/A.java", "resources/a.xml", "README.md"] { XCTAssertTrue(mask.matches(path), path) }
        for path in ["src/A.java.bak", "src/java/a.json", "image.png"] { XCTAssertFalse(mask.matches(path), path) }
    }

    func testPathPatternsAndGitPatternsKeepExistingSemantics() {
        let mask = FileMask("src/*.java, README.md")
        XCTAssertTrue(mask.matches("src/nested/A.java"))
        XCTAssertFalse(mask.matches("test/A.java"))
        XCTAssertEqual(["*.java", "*.xml"], FileMask("*.java; *.xml").gitPatterns)
    }
}
