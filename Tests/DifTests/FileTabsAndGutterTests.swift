import XCTest
@testable import DifKit

final class FileTabsAndGutterTests: XCTestCase {
    @MainActor
    func testFileTabsOpenEvictSwitchAndClose() {
        let model = FileTabsModel()
        let root = URL(fileURLWithPath: "/tmp/demo")
        let r1 = DiffRequest(root: root, path: "A.java", source: .file)
        let r2 = DiffRequest(root: root, path: "B.java", source: .file)
        let r3 = DiffRequest(root: root, path: "C.java", source: .file)
        let r4 = DiffRequest(root: root, path: "D.java", source: .file)

        model.record(request: r1, in: root, previousScrollY: nil, limit: 3)
        model.record(request: r2, in: root, previousScrollY: 120, limit: 3)
        model.record(request: r3, in: root, previousScrollY: 240, limit: 3)
        XCTAssertEqual(["A.java", "B.java", "C.java"], model.tabs(for: root).map(\.fileName))
        XCTAssertEqual(120, model.tabs(for: root)[0].scrollY)

        // Adding a 4th tab with limit=3 evicts the oldest non-active tab (A.java)
        model.record(request: r4, in: root, previousScrollY: 360, limit: 3)
        XCTAssertEqual(["B.java", "C.java", "D.java"], model.tabs(for: root).map(\.fileName))
        XCTAssertEqual(FileTab.tabID(workspace: root, request: r4), model.activeTabID(for: root))

        // Re-opening B.java activates it without duplicating
        model.record(request: r2, in: root, previousScrollY: 50, limit: 3)
        XCTAssertEqual(3, model.tabs(for: root).count)
        XCTAssertEqual(FileTab.tabID(workspace: root, request: r2), model.activeTabID(for: root))

        // Closing active B.java selects its right neighbor C.java
        let closed = model.close(FileTab.tabID(workspace: root, request: r2), in: root)
        XCTAssertTrue(closed.wasActive)
        XCTAssertEqual("C.java", closed.next?.fileName)
        XCTAssertEqual(["C.java", "D.java"], model.tabs(for: root).map(\.fileName))

        // Close others keeps only D.java
        _ = model.closeOthers(keeping: FileTab.tabID(workspace: root, request: r4), in: root)
        XCTAssertEqual(["D.java"], model.tabs(for: root).map(\.fileName))
    }

    @MainActor
    func testFileTabsSettingsPersistence() {
        let suite = "FileTabsSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = Settings(defaults: defaults)
        XCTAssertEqual(.multiRow, settings.fileTabsMode)
        XCTAssertEqual(3, settings.fileTabMaxRows)

        settings.fileTabsMode = .singleRow
        settings.fileTabMaxRows = 5
        settings.save()

        let reloaded = Settings(defaults: defaults)
        XCTAssertEqual(.singleRow, reloaded.fileTabsMode)
        XCTAssertEqual(5, reloaded.fileTabMaxRows)
    }

    func testJavaSymbolScannerFindsInterfaceAndAbstractMethodMarkers() {
        let lines = [
            "package com.heli.common.web.base;",
            "",
            "public interface BaseCrudRemoteApi<Q, V> {",
            "    /* interface comment should be ignored */",
            "    @RequestMapping(value = \"/findListByParam\")",
            "    HLResponse<?> findListByParam(@Valid @RequestBody Q queryParam);",
            "    static void helper() {}",
            "    HLResponse<?> deleteById(@RequestParam Long id);",
            "}",
        ]
        let markers = JavaSymbolScanner.implementationMarkers(in: lines)
        XCTAssertEqual(Set([2, 5, 7]), Set(markers.keys))
        XCTAssertEqual((lines[2] as NSString).range(of: "BaseCrudRemoteApi").location, markers[2])
        XCTAssertEqual((lines[5] as NSString).range(of: "findListByParam").location, markers[5])
        XCTAssertEqual((lines[7] as NSString).range(of: "deleteById").location, markers[7])
    }

    func testJavaSymbolScannerFindsAbstractClassAndAbstractMethods() {
        let lines = [
            "public abstract class BaseController {",
            "    public void concrete() {}",
            "    protected abstract String handle(int id);",
            "}",
        ]
        let markers = JavaSymbolScanner.implementationMarkers(in: lines)
        XCTAssertEqual(Set([0, 2]), Set(markers.keys))
        XCTAssertEqual((lines[0] as NSString).range(of: "BaseController").location, markers[0])
        XCTAssertEqual((lines[2] as NSString).range(of: "handle").location, markers[2])
    }
}
