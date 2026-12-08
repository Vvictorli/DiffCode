import AppKit
import XCTest
@testable import DifKit

final class DefinitionNavigationTests: XCTestCase {
    @MainActor
    func testHistoricalAndStagedSourcesAreRejectedBeforeStartingServer() {
        let viewer = ViewerModel()
        var messages: [String] = []
        viewer.onToast = { messages.append($0) }
        for source in [DiffRequest.Source.commit(hash: "abc", parent: nil), .staged(base: "HEAD")] {
            viewer.request = DiffRequest(root: URL(fileURLWithPath: "/tmp"), path: "A.java", source: source)
            viewer.goToDefinition(side: .right, position: TextPosition(row: 0, column: 1))
        }
        XCTAssertEqual(2, messages.count)
        XCTAssertNil(viewer.definitionNavigation.service.workspace)
    }

    @MainActor
    func testLeftSideIsRejectedWithoutNavigation() {
        let viewer = ViewerModel()
        viewer.request = DiffRequest(root: URL(fileURLWithPath: "/tmp"), path: "A.java", source: .worktree(base: "HEAD"))
        var message: String?
        viewer.onToast = { message = $0 }
        viewer.goToDefinition(side: .left, position: TextPosition(row: 0, column: 1))
        XCTAssertNotNil(message)
        XCTAssertTrue(viewer.definitionNavigation.history.isEmpty)
    }

    @MainActor
    func testDependencySourceIsReadOnlyAndBackReturnsToWorkspace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-nav-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let source = workspace.appendingPathComponent("A.java")
        let dependency = root.appendingPathComponent("Library.java")
        try "class A {}".write(to: source, atomically: true, encoding: .utf8)
        try "class Library {\n void work() {}\n}".write(to: dependency, atomically: true, encoding: .utf8)
        let viewer = ViewerModel()
        let suite = "dif-nav-tests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        viewer.settings = Settings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let container = CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        viewer.attach(container)
        viewer.definitionNavigation.history.append(.init(location: .init(url: source, position: .init(row: 0, column: 6)), workspace: workspace))
        viewer.navigateToDefinition(.init(location: .init(url: dependency, position: .init(row: 1, column: 6)), workspace: workspace))
        try await waitForLoad(viewer)
        XCTAssertNil(viewer.editor)
        XCTAssertNotNil(viewer.readOnlyReason)
        XCTAssertEqual(1, container.canvas.focusLine?.line)
        viewer.goBackFromDefinition()
        try await waitForLoad(viewer)
        XCTAssertEqual("A.java", viewer.request?.path)
        XCTAssertNotNil(viewer.editor)
        XCTAssertEqual(6, container.canvas.editSelection?.head.column)
        viewer.clear()
    }

    @MainActor
    private func waitForLoad(_ viewer: ViewerModel) async throws {
        for _ in 0..<200 {
            if !viewer.isLoading { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Viewer did not finish loading")
    }
}
