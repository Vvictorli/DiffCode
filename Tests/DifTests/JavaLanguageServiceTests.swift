import XCTest
@testable import DifKit

final class JavaLanguageServiceTests: XCTestCase {
    @MainActor
    func testRealServerResolvesAcrossFilesAndUsesUnsavedText() async throws {
        guard let path = ProcessInfo.processInfo.environment["DIFFCODE_TEST_JAVA_ANALYZER"] else {
            throw XCTSkip("Set DIFFCODE_TEST_JAVA_ANALYZER to run the real language server integration test")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("java-navigation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("src/main/java")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let pom = "<project><modelVersion>4.0.0</modelVersion><groupId>test</groupId><artifactId>navigation</artifactId><version>1</version></project>"
        try pom.write(to: root.appendingPathComponent("pom.xml"), atomically: true, encoding: .utf8)
        let helper = sources.appendingPathComponent("Helper.java")
        try "class Helper {\n static void work() {}\n static void other() {}\n}\n".write(to: helper, atomically: true, encoding: .utf8)
        let file = sources.appendingPathComponent("Main.java")
        let original = "class Main { String value; void run() { Helper.work(); } }\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let service = JavaLanguageService(executable: URL(fileURLWithPath: path))
        defer { service.stop() }
        let first = try await service.definitions(in: root, document: .init(
            url: file, text: original, position: .init(row: 0, column: (original as NSString).range(of: "work").location)))
        XCTAssertEqual(helper.resolvingSymlinksInPath(), first.first?.url.resolvingSymlinksInPath())
        XCTAssertEqual(1, first.first?.position.row)
        let edited = original.replacingOccurrences(of: "work", with: "other")
        let second = try await service.definitions(in: root, document: .init(
            url: file, text: edited, position: .init(row: 0, column: (edited as NSString).range(of: "other").location)))
        XCTAssertEqual(2, second.first?.position.row)
        XCTAssertEqual(original, try String(contentsOf: file, encoding: .utf8), "Navigation must not save the buffer")
        let library = try await service.definitions(in: root, document: .init(
            url: file, text: edited, position: .init(row: 0, column: (edited as NSString).range(of: "String").location)))
        let string = try XCTUnwrap(library.first)
        XCTAssertEqual("String.java", string.url.lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: string.url.path))
        XCTAssertNil(DefinitionNavigation.relativePath(string.url, in: root))
    }

    @MainActor
    func testRealServerResolvesAcrossMavenModules() async throws {
        guard let executable = ProcessInfo.processInfo.environment["DIFFCODE_TEST_JAVA_ANALYZER"] else {
            throw XCTSkip("Set DIFFCODE_TEST_JAVA_ANALYZER for integration tests")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-maven-navigation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ text: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        _ = try write("pom.xml", "<project><modelVersion>4.0.0</modelVersion><groupId>test</groupId><artifactId>parent</artifactId><version>1</version><packaging>pom</packaging><modules><module>core</module><module>app</module></modules></project>")
        let parent = "<modelVersion>4.0.0</modelVersion><parent><groupId>test</groupId><artifactId>parent</artifactId><version>1</version></parent>"
        _ = try write("core/pom.xml", "<project>\(parent)<artifactId>core</artifactId></project>")
        _ = try write("app/pom.xml", "<project>\(parent)<artifactId>app</artifactId><dependencies><dependency><groupId>test</groupId><artifactId>core</artifactId><version>1</version></dependency></dependencies></project>")
        let helper = try write("core/src/main/java/demo/Helper.java", "package demo;\npublic class Helper { public static void work() {} }\n")
        let text = "package demo;\nclass Main { void run() { Helper.work(); } }\n"
        let file = try write("app/src/main/java/demo/Main.java", text)
        let service = JavaLanguageService(executable: URL(fileURLWithPath: executable))
        defer { service.stop() }
        let line = text.components(separatedBy: "\n")[1]
        let targets = try await service.definitions(in: root, document: .init(
            url: file, text: text, position: .init(row: 1, column: (line as NSString).range(of: "work").location)))
        XCTAssertEqual(helper.resolvingSymlinksInPath(), targets.first?.url.resolvingSymlinksInPath())
        XCTAssertEqual(1, targets.first?.position.row)
    }

    @MainActor
    func testRealServerFindsReferencesFromMethodDeclaration() async throws {
        guard let path = ProcessInfo.processInfo.environment["DIFFCODE_TEST_JAVA_ANALYZER"] else {
            throw XCTSkip("Set DIFFCODE_TEST_JAVA_ANALYZER to run the real language server integration test")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("java-refs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let targetText = "public class A {\n    public void aaa() {}\n}\n"
        let targetFile = sources.appendingPathComponent("A.java")
        try targetText.write(to: targetFile, atomically: true, encoding: .utf8)
        let callerOne = sources.appendingPathComponent("B.java")
        try "public class B {\n    void run(A a) { a.aaa(); }\n}\n".write(to: callerOne, atomically: true, encoding: .utf8)
        let callerTwo = sources.appendingPathComponent("C.java")
        try "public class C {\n    void run(A a) { a.aaa(); }\n}\n".write(to: callerTwo, atomically: true, encoding: .utf8)

        let service = JavaLanguageService(executable: URL(fileURLWithPath: path))
        defer { service.stop() }
        let declLine = targetText.components(separatedBy: "\n")[1]
        let pos = DefinitionLocation.Position(row: 1, column: (declLine as NSString).range(of: "aaa").location + 1)
        let doc = JavaLanguageService.Document(url: targetFile, text: targetText, position: pos)

        let defs = try await service.definitions(in: root, document: doc)
        XCTAssertFalse(defs.isEmpty)
        XCTAssertTrue(defs.allSatisfy { $0.contains(pos, in: targetFile) })

        let refs = try await service.references(in: root, document: doc, includeDeclaration: false)
        let refPaths = Set(refs.map { $0.url.resolvingSymlinksInPath().lastPathComponent })
        XCTAssertEqual(Set(["B.java", "C.java"]), refPaths)
    }

    @MainActor
    func testRealServerFindsImplementationsFromInterfaceAndCallSite() async throws {
        guard let path = ProcessInfo.processInfo.environment["DIFFCODE_TEST_JAVA_ANALYZER"] else {
            throw XCTSkip("Set DIFFCODE_TEST_JAVA_ANALYZER to run the real language server integration test")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("java-impls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let ifaceText = "public interface MyService {\n    void work();\n}\n"
        let ifaceFile = sources.appendingPathComponent("MyService.java")
        try ifaceText.write(to: ifaceFile, atomically: true, encoding: .utf8)
        try "public class ImplA implements MyService {\n    @Override public void work() {}\n}\n"
            .write(to: sources.appendingPathComponent("ImplA.java"), atomically: true, encoding: .utf8)
        try "public class ImplB implements MyService {\n    @Override public void work() {}\n}\n"
            .write(to: sources.appendingPathComponent("ImplB.java"), atomically: true, encoding: .utf8)
        let callerText = "public class Caller {\n    void run(MyService s) { s.work(); }\n}\n"
        let callerFile = sources.appendingPathComponent("Caller.java")
        try callerText.write(to: callerFile, atomically: true, encoding: .utf8)

        let service = JavaLanguageService(executable: URL(fileURLWithPath: path))
        defer { service.stop() }

        let ifaceLine = ifaceText.components(separatedBy: "\n")[1]
        let ifaceImpls = try await service.implementations(in: root, document: .init(
            url: ifaceFile, text: ifaceText,
            position: .init(row: 1, column: (ifaceLine as NSString).range(of: "work").location + 1)))
        XCTAssertEqual(Set(["ImplA.java", "ImplB.java"]), Set(ifaceImpls.map { $0.url.lastPathComponent }))

        let callerLine = callerText.components(separatedBy: "\n")[1]
        let callerImpls = try await service.implementations(in: root, document: .init(
            url: callerFile, text: callerText,
            position: .init(row: 1, column: (callerLine as NSString).range(of: "work").location + 1)))
        XCTAssertEqual(Set(["ImplA.java", "ImplB.java"]), Set(callerImpls.map { $0.url.lastPathComponent }))
    }

    @MainActor
    func testMissingExecutableReportsAnError() async {
        let service = JavaLanguageService(executable: URL(fileURLWithPath: "/no-such-java-analyzer"))
        defer { service.stop() }
        do {
            _ = try await service.definitions(in: FileManager.default.temporaryDirectory, document: .init(
                url: URL(fileURLWithPath: "/tmp/A.java"), text: "class A {}", position: .init(row: 0, column: 6)))
            XCTFail("Missing server should be reported")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
    }
}
