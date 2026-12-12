import XCTest
@testable import TactCore

final class AppSwitchHistoryTests: XCTestCase {
    func testActivationMovesAppToFrontWithoutDuplicatingIt() {
        var history = AppSwitchHistory<String>()
        history.include("Finder")
        history.include("Notes")
        history.activate("Notes")
        history.include("Notes")
        XCTAssertEqual(history.recent, ["Notes", "Finder"])
    }

    func testTerminatedAppIsRemoved() {
        var history = AppSwitchHistory<Int>()
        for id in 1...4 { history.include(id) }
        history.remove(3)
        XCTAssertEqual(history.recent, [1, 2, 4])
    }

    func testSelectionClampsAndTicksOnceAtEachBoundary() {
        var selection = AppSwitchSelection(index: 0)
        XCTAssertFalse(selection.move(by: 1, count: 4))
        XCTAssertTrue(selection.move(by: 8, count: 4))
        XCTAssertFalse(selection.move(by: 1, count: 4))
        XCTAssertEqual(selection.index, 3)
        XCTAssertFalse(selection.move(by: -1, count: 4))
        XCTAssertTrue(selection.move(by: -9, count: 4))
        XCTAssertFalse(selection.move(by: -1, count: 4))
        XCTAssertEqual(selection.index, 0)
    }
}
