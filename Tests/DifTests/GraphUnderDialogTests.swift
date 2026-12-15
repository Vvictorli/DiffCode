import XCTest
@testable import DifKit

/// A question asked over the Git graph (#84), such as the push's list of commits, floats over it, and the graph is back
/// once it is answered; conflicts close it, since they are resolved in the window.
final class GraphUnderDialogTests: XCTestCase {
    @MainActor private func question() -> DialogRequest {
        DialogRequest(style: .caution, symbol: "arrow.up", title: "Push?", message: "", confirmTitle: "Push")
    }

    @MainActor func testAQuestionOverTheGraphGoesBackToItUnlessConflictsCloseIt() {
        let store = AppStore()
        store.present(.gitGraph)
        store.ask(question())
        XCTAssertTrue(store.graphUnderDialog)
        store.answerDialog(confirmed: true)
        XCTAssertEqual(store.popup, .gitGraph)
        store.ask(question())
        store.answerDialog(confirmed: false)
        XCTAssertEqual(store.popup, .gitGraph, "cancelled, too")

        // Conflicts are resolved in the window: the graph under the question goes, and the question stays.
        store.ask(question())
        store.closeGitGraph()
        XCTAssertEqual(store.popup, .dialog)
        store.answerDialog(confirmed: true)
        XCTAssertNil(store.popup)

        // Another popup takes the graph's place for good.
        store.present(.gitGraph)
        store.present(.settings)
        store.dismissPopup()
        XCTAssertNil(store.popup)
    }
}
