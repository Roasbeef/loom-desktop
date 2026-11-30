import XCTest
@testable import MissionKit

final class ChangeFoldsTests: XCTestCase {
    func testFilesStartOpenAndOneFoldsAlone() {
        var folds = ChangeFolds()
        folds.toggle("a.go")
        XCTAssertFalse(folds.isOpen("a.go"))
        XCTAssertTrue(folds.isOpen("b.go"))

        folds.toggle("a.go")
        XCTAssertTrue(folds.isOpen("a.go"))
    }

    /// Collapse all speaks for every file, so it overrides earlier choices and a
    /// file the agent touches afterwards arrives folded.
    func testCollapseAllCoversEarlierChoicesAndLaterFiles() {
        var folds = ChangeFolds()
        folds.toggle("a.go")
        folds.setAll(.folded)
        XCTAssertFalse(folds.anyOpen(["a.go", "b.go", "written-later.go"]))

        folds.toggle("b.go")
        XCTAssertTrue(folds.isOpen("b.go"))
        XCTAssertFalse(folds.isOpen("a.go"))
    }

    func testExpandAllOpensEveryFile() {
        var folds = ChangeFolds(rule: .folded)
        folds.toggle("a.go")
        folds.setAll(.open)
        XCTAssertTrue(folds.isOpen("a.go"))
        XCTAssertTrue(folds.isOpen("b.go"))
    }

    /// The control offers to collapse while anything listed is open, and a choice
    /// for a file no longer listed does not hold it there.
    func testAnyOpenReadsOnlyTheListedFiles() {
        var folds = ChangeFolds(rule: .folded)
        folds.toggle("gone.go")
        XCTAssertFalse(folds.anyOpen(["a.go"]))
        XCTAssertFalse(folds.anyOpen([]))
        XCTAssertTrue(folds.anyOpen(["a.go", "gone.go"]))
    }
}
