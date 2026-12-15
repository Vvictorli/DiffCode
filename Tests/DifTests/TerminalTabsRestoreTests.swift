import XCTest
@testable import DifKit

/// Terminal tabs open when DiffCode quit come back (#88), each project's the first time its terminal shows, so the
/// projects not looked at start no shell.
final class TerminalTabsRestoreTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dif-terminal-tabs-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("shop/app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("blog"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    @MainActor func testTabsFromLastTimeOpenWithTheirProjectAndTheOthersWait() {
        let store = AppStore()
        let shop = Project(url: root.appendingPathComponent("shop"))
        let blog = Project(url: root.appendingPathComponent("blog"))
        store.projects = [shop, blog]
        let terminals = store.terminals
        defer { terminals.terminateAll() }
        terminals.pendingTabs = [
            SavedTerminalTab(project: shop.key, directory: shop.url.appendingPathComponent("app").path, active: false),
            SavedTerminalTab(project: shop.key, directory: shop.url.path, active: true),
            SavedTerminalTab(project: blog.key, directory: root.appendingPathComponent("gone").path, active: true),
            SavedTerminalTab(project: "", directory: root.path, active: false),
        ]

        XCTAssertTrue(terminals.restoreTabs(for: shop))
        XCTAssertEqual(terminals.sessions.map(\.projectID), [shop.id, shop.id, nil])
        XCTAssertEqual(terminals.sessions.map { $0.directory.standardizedFileURL.path },
                       [shop.url.appendingPathComponent("app").path, shop.url.path, root.path].map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        // The one used last there is the project's, and the keyboard is left alone.
        XCTAssertEqual(terminals.active(for: shop)?.id, terminals.sessions[1].id)
        XCTAssertNil(terminals.focusedID)
        // The other project's tab waits, and opening again does nothing more.
        XCTAssertEqual(terminals.pendingTabs.map(\.project), [blog.key])
        XCTAssertFalse(terminals.restoreTabs(for: shop))

        // A new tab there brings the old one first; a folder that is gone opens the project's own.
        terminals.open(in: blog, takeFocus: false)
        XCTAssertEqual(terminals.sessions(for: blog).map { $0.directory.standardizedFileURL.path },
                       [blog.url.standardizedFileURL.path, blog.url.standardizedFileURL.path])
        XCTAssertTrue(terminals.pendingTabs.isEmpty)
    }
}
