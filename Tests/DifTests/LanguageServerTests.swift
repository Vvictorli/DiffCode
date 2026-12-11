import XCTest
@testable import DifKit

final class LanguageServerTests: XCTestCase {
    func testFramesUseByteLengthsAndSurviveSplitHeadersAndBodies() throws {
        let body = Data(#"{"result":"你好😀"}"#.utf8)
        let packet = LSPFramer.packet(body)
        var reader = LSPFramer()
        var received: [Data] = []
        for byte in packet { received += try reader.append(Data([byte])) }
        XCTAssertEqual([body], received)
    }

    func testMultipleMessagesAndExtraHeaders() throws {
        var reader = LSPFramer()
        let packets = Data("Content-Type: application/vscode-jsonrpc; charset=utf-8\r\nContent-Length: 2\r\n\r\n{}".utf8)
            + LSPFramer.packet(Data("[]".utf8))
        XCTAssertEqual([Data("{}".utf8), Data("[]".utf8)], try reader.append(packets))
    }

    func testMalformedAndOversizedFramesAreRejected() {
        for header in ["Content-Length: -1", "Content-Length: nope", "Other: 1", "Content-Length: 999999999"] {
            var reader = LSPFramer()
            XCTAssertThrowsError(try reader.append(Data((header + "\r\n\r\n").utf8)))
        }
    }

    func testLocationsAndLocationLinksUseTheSelectionRange() throws {
        let location = Data(#"{"result":{"uri":"file:///tmp/A%20B.java","range":{"start":{"line":4,"character":7},"end":{"line":4,"character":10}}}}"#.utf8)
        let first = try XCTUnwrap(DefinitionLocation.decodeResponse(location).first)
        XCTAssertEqual("/tmp/A B.java", first.url.path)
        XCTAssertEqual(4, first.position.row)
        XCTAssertEqual(7, first.position.column)
        XCTAssertEqual(DefinitionLocation.Position(row: 4, column: 10), first.end)
        XCTAssertTrue(first.contains(.init(row: 4, column: 8), in: URL(fileURLWithPath: "/tmp/A B.java")))
        XCTAssertFalse(first.contains(.init(row: 4, column: 11), in: URL(fileURLWithPath: "/tmp/A B.java")))
        XCTAssertFalse(first.contains(.init(row: 4, column: 8), in: URL(fileURLWithPath: "/tmp/Other.java")))
        let link = Data(#"{"result":[{"targetUri":"file:///tmp/A.java","targetRange":{"start":{"line":1,"character":0}},"targetSelectionRange":{"start":{"line":8,"character":12}}}]}"#.utf8)
        let target = try XCTUnwrap(DefinitionLocation.decodeResponse(link).first)
        XCTAssertEqual(8, target.position.row)
        XCTAssertEqual(12, target.position.column)
        XCTAssertTrue(try DefinitionLocation.decodeResponse(Data(#"{"result":null}"#.utf8)).isEmpty)
    }

    func testServerErrorsAreNotReportedAsNoDefinition() {
        XCTAssertThrowsError(try DefinitionLocation.decodeResponse(Data(#"{"error":{"code":-32603,"message":"Import failed"}}"#.utf8)))
    }
}
