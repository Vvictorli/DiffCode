import XCTest
@testable import DifKit

/// Changes of a table's source (#42), as `windows/crates/ui/src/markdown/editing.rs` tests them.
final class MarkdownTablesTests: XCTestCase {
    /// The text without its `^`, and where the `^` was.
    private func unmarked(_ marked: String) -> (String, Int) {
        let at = (marked as NSString).range(of: "^").location
        precondition(at != NSNotFound, "a ^ for the caret")
        return ((marked as NSString).replacingCharacters(in: NSRange(location: at, length: 1), with: ""), at)
    }

    private func marked(_ text: String, _ edit: MarkdownTables.Edit) -> String {
        let out = NSMutableString(string: text)
        out.replaceCharacters(in: edit.range, with: edit.replacement)
        XCTAssertEqual(edit.selection.length, 0)
        out.insert("^", at: edit.selection.location)
        return out as String
    }

    private typealias Change = (NSString, MarkdownDocument, Int, Int, Int) -> MarkdownTables.Edit?

    /// The table changed by `change`, given the table, row and column the caret is in.
    private func after(_ marked: String, _ change: Change) -> String? {
        let (text, at) = unmarked(marked)
        let doc = MarkdownDocument.parse(text)
        guard let cell = MarkdownTables.cell(at: at, in: doc, text: text as NSString) else { return "no cell" }
        guard let edit = change(text as NSString, doc, cell.table, cell.row, cell.column) else { return nil }
        return self.marked(text, edit)
    }

    private let insertRow: Change = { MarkdownTables.insertRow($0, $1, table: $2, after: $3, column: $4) }
    private let deleteRow: Change = { MarkdownTables.deleteRow($0, $1, table: $2, row: $3, column: $4) }
    private let deleteColumn: Change = { MarkdownTables.deleteColumn($0, $1, table: $2, row: $3, column: $4) }
    private func insertColumn(after: Bool) -> Change {
        { MarkdownTables.insertColumn($0, $1, table: $2, row: $3, column: $4, after: after) }
    }

    func testRowsAndColumnsComeAndGoWithoutTheRestOfTheTableChanging() {
        let table = "| Name | Count |\n|:-----|------:|\n| a^ | 1 |\n| b | 2 |\n"
        // A row below, its cells as wide as the header's; the caret in the same column.
        XCTAssertEqual(after(table, insertRow), "| Name | Count |\n|:-----|------:|\n| a | 1 |\n|      ^|       |\n| b | 2 |\n")
        // Below the header: after the delimiter line.
        XCTAssertEqual(after("| N^ame | Count |\n|---|---|\n| a | 1 |", insertRow), "| Name | Count |\n|---|---|\n|      ^|       |\n| a | 1 |")
        // Taken out: the caret goes to the row above.
        XCTAssertEqual(after("| N | C |\n|---|---|\n| a | 1 |\n| b^ | 2 |\n", deleteRow), "| N | C |\n|---|---|\n| a^ | 1 |\n")
        XCTAssertNil(after("| N^ | C |\n|---|---|\n| a | 1 |", deleteRow))
        // A column after, on every line; the delimiter gets dashes.
        XCTAssertEqual(after("| N | C |\n|---|--:|\n| a^ | 1 |\n", insertColumn(after: true)), "| N |  | C |\n|---| --- |--:|\n| a |  ^| 1 |\n")
        // Before the first, in a table without pipes at its sides: the lines start with one.
        XCTAssertEqual(after("N | C\n--|--\na^ | 1\n", insertColumn(after: false)), "|  | N | C\n| --- | --|--\n|  ^| a | 1\n")
        // After a last cell without a pipe after it.
        XCTAssertEqual(after("N | C^\n--|--\na | 1\n", insertColumn(after: true)), "N | C |  ^|\n--|-- | --- |\na | 1 |  |\n")
        // Taken out: the caret goes to the cell before.
        XCTAssertEqual(after("| N | C | D |\n|---|:-:|---|\n| a | 1^ | x |\n", deleteColumn), "| N | D |\n|---|---|\n| a^ | x |\n")
        XCTAssertEqual(after("| N^ | C |\n|---|---|\n| a | 1 |\n", deleteColumn), "| C^ |\n|---|\n| 1 |\n")
        // Two columns without pipes at the sides: the one left gets them.
        XCTAssertEqual(after("N | C^\n--|--\na | 1\n", deleteColumn), "| N^ |\n| -- |\n| a |\n")
        XCTAssertNil(after("| N^ |\n|---|\n| a |", deleteColumn))
    }

    func testAColumnIsAlignedByItsDelimiterCell() {
        func align(_ marked: String, _ alignment: MarkdownDocument.Alignment) -> String? {
            let (text, at) = unmarked(marked)
            let doc = MarkdownDocument.parse(text)
            guard let cell = MarkdownTables.cell(at: at, in: doc, text: text as NSString),
                  let edit = MarkdownTables.align(text as NSString, doc, table: cell.table, column: cell.column, alignment,
                                                  selection: NSRange(location: at, length: 0)) else { return nil }
            return self.marked(text, edit)
        }
        XCTAssertEqual(align("| N | C |\n|-----|---|\n| a | 1^ |", .center), "| N | C |\n|-----|:-:|\n| a | 1^ |")
        XCTAssertEqual(align("| N^ | C |\n|-----|---|\n| a | 1 |", .right), "| N^ | C |\n|----:|---|\n| a | 1 |")
        XCTAssertEqual(align("| N^ | C |\n|:---:|---|", .none), "| N^ | C |\n|-----|---|")
        XCTAssertEqual(align("| N | C |\n|-|---|\n| a^ | 1 |", .center), "| N | C |\n|:-:|---|\n| a^ | 1 |")
    }

    func testTextForACellKeepsItsPipesInIt() {
        XCTAssertEqual(MarkdownTables.cellText("a|b\r\nc", escaped: false), "a\\|b c")
        XCTAssertEqual(MarkdownTables.cellText("a\\|b", escaped: false), "a\\|b")
        XCTAssertEqual(MarkdownTables.cellText("|", escaped: true), "|")
        XCTAssertEqual(MarkdownTables.cellText("\\\\|", escaped: false), "\\\\\\|")
        func typed(_ marked: String, _ put: String) -> String? {
            let (text, at) = unmarked(marked)
            return MarkdownTables.intoEmptyCell(text as NSString, at: at, typed: put).map { self.marked(text, $0) }
        }
        XCTAssertEqual(typed("|  ^|", "x"), "| x^ |")
        XCTAssertEqual(typed("| ^|", "x"), "| x^ |")
        XCTAssertEqual(typed("|^|", "x"), "| x^ |")
        XCTAssertEqual(typed("|    ^|", "xy"), "| xy^   |")
    }

    func testAPlaceIsInTheCellBetweenItsPipes() {
        let text = "| Name | Count |\n|:-----|------:|\n| a |  |\n| b | 2 |"
        let doc = MarkdownDocument.parse(text)
        func cell(_ needle: String, _ shift: Int = 0) -> String? {
            let at = (text as NSString).range(of: needle).location + shift
            return MarkdownTables.cell(at: at, in: doc, text: text as NSString).map { "\($0.row),\($0.column)" }
        }
        XCTAssertEqual(cell("Name"), "0,0")
        XCTAssertEqual(cell("| Count", 1), "0,1", "the space before the text is the cell's")
        XCTAssertEqual(cell(":-----"), "0,0", "the delimiter line is the header's")
        XCTAssertEqual(cell("------:"), "0,1")
        XCTAssertEqual(cell("|  |", 2), "1,1", "an empty cell")
        XCTAssertEqual(cell("| a |", 0), "1,0", "a leading pipe goes with the first cell")
        XCTAssertEqual(cell("2 |", 3), "2,1", "after the last pipe: the last cell")
        XCTAssertNil(MarkdownTables.cell(at: 0, in: MarkdownDocument.parse("Not a table"), text: "Not a table"))
    }
}
