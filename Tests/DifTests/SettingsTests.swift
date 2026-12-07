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
