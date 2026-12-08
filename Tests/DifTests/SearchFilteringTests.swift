import XCTest
@testable import DifKit

final class SearchFilteringTests: XCTestCase {
    @MainActor
    private final class Harness {
        let root: URL
        let store = AppStore()
        let project: Project

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-search-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let git = Process()
            git.executableURL = URL(fileURLWithPath: Git.executable)
            git.arguments = ["init", "-q"]
            git.currentDirectoryURL = root
            try git.run()
            git.waitUntilExit()
            XCTAssertEqual(0, git.terminationStatus)
            for name in ["DeviceService.java", "DeviceService.xml", "HealthService.java", "notes.md"] {
                try "needle\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            project = Project(url: root)
            store.projects = [project]
            store.selectedProjectID = project.id
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTFail("Search did not finish")
        }

        var paths: [String] {
            store.quickOpen.items.compactMap { if case .file(_, let path, _, _) = $0 { return path }; return nil }
        }
    }

    @MainActor
    func testFileSearchFiltersBeforeRankingAndSupportsEmptyQuery() async throws {
        let h = try Harness()
        let model = h.store.quickOpen
        model.scope = .files
        model.query = "deviceser"
        model.fileMask = "*.java"
        model.update()
        try await h.wait { !model.isIndexing }
        XCTAssertEqual(["DeviceService.java"], h.paths)
        model.query = ""
        model.update()
        try await h.wait { !model.isIndexing }
        XCTAssertEqual(Set(["DeviceService.java", "HealthService.java"]), Set(h.paths))
        model.fileMaskEnabled = false
        model.query = "deviceser"
        model.update()
        try await h.wait { !model.isIndexing }
        XCTAssertEqual(2, h.paths.count)
    }

    @MainActor
    func testFileTypeFilteringHappensBeforeTheResultLimit() async throws {
        let h = try Harness()
        for index in 0..<90 {
            let folder = h.root.appendingPathComponent("a\(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "needle\n".write(to: folder.appendingPathComponent("DeviceService.xml"), atomically: true, encoding: .utf8)
        }
        let model = h.store.quickOpen
        model.scope = .files
        model.query = "DeviceService"
        model.fileMask = "*.java"
        model.update()
        try await h.wait { !model.isIndexing }
        XCTAssertEqual(["DeviceService.java"], h.paths)
    }

    @MainActor
    func testOldFileResultsClearImmediatelyAndCannotPublishForANewQuery() async throws {
        let h = try Harness()
        let model = h.store.quickOpen
        model.scope = .files
        model.query = "Health"
        model.update()
        try await h.wait { !model.isIndexing }
        XCTAssertEqual(["HealthService.java"], h.paths)
        model.update()
        XCTAssertTrue(h.paths.isEmpty)
        model.query = "deviceser"
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(h.paths.isEmpty, "An older request must not publish after query changes")
        model.update()
        try await h.wait { !model.isIndexing }
        XCTAssertEqual(Set(["DeviceService.java", "DeviceService.xml"]), Set(h.paths))
    }

    @MainActor
    func testContentSearchFiltersFilesAndClearsOldHitsDuringDebounce() async throws {
        let h = try Harness()
        let model = h.store.finder
        model.query = "needle"
        model.options.fileMask = "*.java"
        model.search()
        try await h.wait { !model.isSearching }
        XCTAssertEqual(Set(["DeviceService.java", "HealthService.java"]), Set(model.hits.map(\.path)))
        model.query = "no-such-text"
        model.queryChanged()
        XCTAssertTrue(model.hits.isEmpty)
        try await Task.sleep(for: .milliseconds(200))
        model.query = "needle"
        model.fileMaskEnabled = false
        model.search()
        try await h.wait { !model.isSearching }
        XCTAssertEqual(4, model.fileCount)
    }
}
