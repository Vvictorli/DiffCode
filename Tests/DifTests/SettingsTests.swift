import XCTest
@testable import DifKit

/// Preferences kept in the user defaults. The tests write to a defaults domain of their own, emptied before and after
/// each one, never to the test runner's.
final class SettingsTests: XCTestCase {
    private let suite = "DifTests.settings"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// The floor plan (#43) starts as the terminals were placed before there were plans (#38): full width is a plan
    /// of its own, and anything else, a first launch included, the standard one.
    @MainActor
    func testTheLayoutStartsWhereTheTerminalsWere() {
        XCTAssertEqual(Settings(defaults: defaults).layout, .standard, "a first launch")

        defaults.set("underDiff", forKey: "terminalPlacement")
        XCTAssertEqual(Settings(defaults: defaults).layout, .standard)

        defaults.set("fullWidth", forKey: "terminalPlacement")
        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.layout, .terminalBottom)

        settings.layout = .terminalRight
        settings.save()
        XCTAssertNil(defaults.object(forKey: "terminalPlacement"), "the old key gives way to the plan")
        XCTAssertEqual(Settings(defaults: defaults).layout, .terminalRight)
    }

    /// What shows and how long each part is come back as they were left.
    @MainActor
    func testWhatShowsAndTheLengthsAreKept() {
        let settings = Settings(defaults: defaults)
        XCTAssertTrue(settings.sidebarVisible && settings.listVisible && settings.viewerVisible)
        XCTAssertEqual(settings.layoutSizes, WindowLayout.Sizes(), "every length starts at its default")

        settings.viewerVisible = false
        settings[size: .terminalWidth] = 640
        settings.save()
        let again = Settings(defaults: defaults)
        XCTAssertFalse(again.viewerVisible)
        XCTAssertTrue(again.sidebarVisible)
        XCTAssertEqual(again.terminalWidth, 640)
        XCTAssertEqual(again.layoutSizes[.terminalWidth], 640)
    }
}

/// Holding the scroll past the end of a diff to move to the next file is a setting, off until it is turned on.
@MainActor
final class ScrollIntoNextFileTests: XCTestCase {
    private let suite = "DifTests.scrollIntoNextFile"
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeContainer() -> CodeScrollContainer {
        CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
    }

    /// A viewer on these settings with a container attached, as a window has.
    private func attachedViewer(_ settings: Settings) -> (viewer: ViewerModel, container: CodeScrollContainer) {
        let viewer = ViewerModel()
        viewer.settings = settings
        let container = makeContainer()
        viewer.attach(container)
        return (viewer, container)
    }

    func testTheSettingStartsOffAndIsKept() {
        let settings = Settings(defaults: defaults)
        XCTAssertFalse(settings.scrollIntoNextFile)
        settings.scrollIntoNextFile = true
        settings.save()
        XCTAssertTrue(Settings(defaults: defaults).scrollIntoNextFile)
        settings.scrollIntoNextFile = false
        settings.save()
        XCTAssertFalse(Settings(defaults: defaults).scrollIntoNextFile)
    }

    func testTheContainerGetsTheOverscrollOnlyWhileOn() {
        let (viewer, container) = attachedViewer(Settings(defaults: defaults))
        XCTAssertNil(container.onOverscroll, "off by default")

        viewer.setScrollIntoNextFile(true)
        XCTAssertNotNil(container.onOverscroll)
        XCTAssertTrue(Settings(defaults: defaults).scrollIntoNextFile, "saved")

        viewer.setScrollIntoNextFile(false)
        XCTAssertNil(container.onOverscroll)

        viewer.settings.scrollIntoNextFile = true
        let again = makeContainer()
        viewer.attach(again)
        XCTAssertNotNil(again.onOverscroll, "a container attached while on")
    }

    func testEveryViewerFollowsTheSettingChangedInAnother() {
        let settings = Settings(defaults: defaults)
        let (first, firstContainer) = attachedViewer(settings)
        let (second, secondContainer) = attachedViewer(settings)

        first.setScrollIntoNextFile(true)
        XCTAssertNotNil(firstContainer.onOverscroll)
        XCTAssertNotNil(secondContainer.onOverscroll)

        second.setScrollIntoNextFile(false)
        XCTAssertNil(firstContainer.onOverscroll)
        XCTAssertNil(secondContainer.onOverscroll)
    }
}
