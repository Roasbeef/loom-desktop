import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// How the Agent feed is laid out and what its header says (`InsightsFeedLayout`, the strip,
/// the expanded session and `InsightsHeader`). The shared fixture is the contract sample, with
/// the sessions replaced where a test needs a case the sample lacks.
final class InsightsFeedLayoutTests: XCTestCase {
    private let gateway = InsightsSample.id("s-gateway")

    // MARK: Columns

    /// As many columns as fit at 360 points with 14 between them, never more than there are
    /// sessions with cards and never fewer than one, whatever width is measured.
    func testColumnCountFillsTheWidthAndNoMore() {
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 2, width: 1760), 2, "two sessions, no empty band")
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 5, width: 1240), 3)
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 5, width: 1108), 3)
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 5, width: 1107), 2)
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 5, width: 700), 1)
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 1, width: 3000), 1)

        // A width not measured yet, or nonsense, is one column.
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 4, width: 0), 1)
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 4, width: -5), 1)
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 4, width: .infinity), 1)
        XCTAssertEqual(InsightsFeedLayout.columnCount(items: 0, width: 2000), 1)
    }

    /// Every item lands in exactly one column, each column keeps the items in their order, and the
    /// next item goes under the column with the least so far, the first when they tie.
    func testMasonryKeepsEveryItemOnceInOrder() {
        XCTAssertEqual(InsightsFeedLayout.masonry(weights: [5, 2, 2, 2], columns: 2), [[0], [1, 2, 3]])
        XCTAssertEqual(InsightsFeedLayout.masonry(weights: [1, 1, 1, 1, 1], columns: 3), [[0, 3], [1, 4], [2]])
        XCTAssertEqual(InsightsFeedLayout.masonry(weights: [], columns: 3), [[], [], []])
        XCTAssertEqual(InsightsFeedLayout.masonry(weights: [3, 0, -4], columns: 0), [[0, 1, 2]], "no columns is one")

        for columns in 1...6 {
            for weights in [[1], [4, 1, 1, 7, 2, 2, 9], Array(repeating: 3, count: 11)] {
                let lists = InsightsFeedLayout.masonry(weights: weights, columns: columns)
                XCTAssertEqual(lists.count, columns)
                XCTAssertEqual(lists.flatMap { $0 }.sorted(), Array(weights.indices))
                for list in lists { XCTAssertEqual(list, list.sorted()) }
            }
        }
    }

    /// With few sessions on a wide page each session's groups flow into several columns inside its own
    /// column, and with many sessions each column is narrow and holds one. The table is sessions with
    /// cards against page widths, for a session with six groups.
    func testGroupColumnsFollowTheSessionColumnWidth() {
        let expected: [(sessions: Int, page: Double, columns: Int, groupColumns: Int)] = [
            (1, 2000, 1, 4), (2, 2000, 2, 2), (3, 2000, 3, 1),
            (1, 1280, 1, 2), (2, 1280, 2, 1), (3, 1280, 3, 1),
            (1, 900, 1, 1), (2, 900, 2, 1), (3, 900, 2, 1),
        ]
        for row in expected {
            let content = InsightsFeedLayout.contentWidth(pageWidth: row.page)
            XCTAssertEqual(InsightsFeedLayout.columnCount(items: row.sessions, width: content), row.columns, "\(row)")
            let width = InsightsFeedLayout.sessionColumnWidth(sessions: row.sessions, pageWidth: row.page)
            XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 6, columnWidth: width), row.groupColumns, "\(row)")
        }

        // The columns and the gaps between them fill the content width exactly.
        let width = InsightsFeedLayout.sessionColumnWidth(sessions: 3, pageWidth: 2000)
        XCTAssertEqual(width * 3 + InsightsFeedLayout.gap * 2, 1960, accuracy: 0.001)

        // Never more group columns than groups, and a width not measured yet is one.
        XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 2, columnWidth: 1960), 2)
        XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 3, columnWidth: 973), 2)
        XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 0, columnWidth: 1960), 1)
        XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 6, columnWidth: 0), 1)
        XCTAssertEqual(InsightsFeedLayout.sessionColumnWidth(sessions: 2, pageWidth: 0), 0)
    }

    /// A group column count is taken from the room inside the card's padding, so two columns are never
    /// narrower than 420 points each, and the strip's lists use the room inside their own padding.
    func testGroupColumnsUseTheRoomInsideThePadding() {
        // 2 x 420 + 14 of gap + 24 of padding is 878: one point under it, there is one column.
        XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 6, columnWidth: 878), 2)
        XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 6, columnWidth: 877), 1)
        XCTAssertEqual(InsightsFeedLayout.groupColumnCount(groups: 6, columnWidth: 10), 1)

        XCTAssertEqual(InsightsFeedLayout.openNowColumnCount(lists: 3, contentWidth: 1240), 3)
        XCTAssertEqual(InsightsFeedLayout.openNowColumnCount(lists: 3, contentWidth: 780), 2)
        XCTAssertEqual(InsightsFeedLayout.openNowColumnCount(lists: 3, contentWidth: 500), 1)
        XCTAssertEqual(InsightsFeedLayout.stripColumnCount(rows: 5, contentWidth: 1240), 3)
        XCTAssertEqual(InsightsFeedLayout.stripColumnCount(rows: 1, contentWidth: 1240), 1)
    }

    // MARK: Columns and the strip

    /// A session with cards to read is a column. Every other session is one row of the strip, and a
    /// session whose only content is a need keeps that need in its row. Each session is in one place.
    func testSessionsWithNothingToReadGoInTheStripAndKeepTheirNeed() throws {
        let board = try InsightsSample.board()
        let state = InsightsPageState()
        let columns = board.columnCards(state).map(\.id.rawValue)
        let strip = board.stripRows(state).map(\.id.rawValue)
        XCTAssertEqual(columns, ["s-gateway", "s-index", "s-review", "s-budget", "s-parser"])
        XCTAssertEqual(strip, ["s-hidden", "s-docs", "s-play", "s-saved", "s-unread"])
        XCTAssertEqual(Set(columns + strip).count, 10, "no session is in both, and none is missing")

        let hidden = try XCTUnwrap(board.stripRows(state).first { $0.id.rawValue == "s-hidden" })
        XCTAssertEqual(hidden.needs.map(\.text), ["1 approval is waiting."])
        XCTAssertEqual(hidden.needs.map(\.controlTitle), ["Open the session"])
        XCTAssertEqual(hidden.stateWords, "Running \u{00B7} Insights off")
        XCTAssertTrue(board.stripRows(state).filter { $0.id.rawValue != "s-hidden" }.allSatisfy { $0.needs.isEmpty })
    }

    /// The filter leaves one session, as a column or as a row.
    func testTheFilterLeavesOneColumnOrOneRow() throws {
        let board = try InsightsSample.board()
        var state = InsightsPageState()
        state.filter = gateway
        XCTAssertEqual(board.columnCards(state).map(\.id), [gateway])
        XCTAssertTrue(board.stripRows(state).isEmpty)

        state.filter = InsightsSample.id("s-hidden")
        XCTAssertTrue(board.columnCards(state).isEmpty)
        XCTAssertEqual(board.stripRows(state).map(\.id.rawValue), ["s-hidden"])
    }

    // MARK: The header

    /// The headline is the board's title, the sentence says the counts, and Mark all is available with
    /// the number of sessions a press moves.
    func testHeaderSaysTheCountsAndOffersTheMark() throws {
        let board = try InsightsSample.board()
        XCTAssertEqual(board.header.headline, board.title)
        XCTAssertEqual(
            board.header.summary,
            "In 4 of 10 sessions. 1 open ask for you, 1 approval is waiting, 1 stopped session. "
                + "1 session has no mark, so its new cards are not counted."
        )
        XCTAssertEqual(board.header.mark, .available(sessions: board.marking.targets.count))
        XCTAssertTrue(board.header.mark.isAvailable)
        XCTAssertEqual(board.header.caughtUp, "Last caught up " + InsightsSample.clock.words(1_795_456_800_000))
    }

    /// When no session can be marked the control is unavailable with one sentence that names the sessions
    /// and why. The sentence is the whole reason: it never starts a second one.
    func testNothingToMarkIsOneSentenceWithItsReasons() throws {
        let sessions = [
            InsightsSample.session("s-unread", "first-look", "misc", .idle, approvals: 1),
            InsightsSample.session("s-play", "playground", "misc", .running),
        ]
        let board = try InsightsSample.board(sessions: sessions)
        XCTAssertTrue(board.marking.targets.isEmpty)
        XCTAssertEqual(
            board.header.mark,
            .unavailable(reason: "Nothing to mark yet: first-look (not read yet) and playground (insights off).")
        )
        XCTAssertFalse(board.header.mark.isAvailable)
        XCTAssertEqual(board.header.caughtUp, nil)
        XCTAssertEqual(board.header.headline, "Not marked by you yet")
        XCTAssertEqual(board.header.summary, "1 approval is waiting.")

        // The press does nothing: no confirmation opens and no event is sent.
        let pressed = InsightsPage.reduce(InsightsPageState(), .askToConfirm, board: board)
        XCTAssertNil(pressed.state.confirmation)
        XCTAssertNil(pressed.event)
        let confirmed = InsightsPage.reduce(InsightsPageState(), .confirm, board: board)
        XCTAssertNil(confirmed.event)
    }

    /// A session with no cards says so without repeating the sentence's own opening.
    func testNothingToMarkIsNotSaidTwice() {
        let skipped = [InsightsSkipped(session: InsightsSample.id("s-1"), name: "stopper", reason: "Nothing to mark yet")]
        let reason = InsightsMarking(targets: [], skipped: skipped).control
        XCTAssertEqual(reason, .unavailable(reason: "Nothing to mark yet: stopper (no cards to mark)."))
    }

    /// A session with a note or a damaged row but no cards keeps both in its strip row.
    func testAStripRowKeepsItsNotes() throws {
        let board = try InsightsSample.board()
        let state = InsightsPageState()
        let row = try XCTUnwrap(board.stripRows(state).first { $0.id.rawValue == "s-hidden" })
        let card = try XCTUnwrap(board.sessionCard(row.id))
        XCTAssertEqual(row.stateWords, ([card.stateWords] + card.notes).joined(separator: " \u{00B7} "))

        // A card with no groups and no fold is a strip row, and a damaged row's words are kept in it.
        let damaged = InsightsSessionCard(
            id: card.id, name: card.name, workspaceWords: nil, stateWords: "Idle", run: .idle, coversWords: nil, newer: nil,
            pillWords: nil, callouts: [], notes: ["Needs not checked"], groups: [], fold: nil, incompleteWords: "Some cards could not be read"
        )
        XCTAssertFalse(damaged.hasContent)
        XCTAssertEqual(
            InsightsStripRow(card: damaged).stateWords, "Idle \u{00B7} Needs not checked \u{00B7} Some cards could not be read"
        )
    }

    /// Many sessions left alone are named two at a time, and the rest counted.
    func testAFewNamesAndTheRestCounted() throws {
        let sessions = (1...4).map { InsightsSample.session("s-\($0)", "n\($0)", "w", .idle) }
        let board = try InsightsSample.board(sessions: sessions, heads: [], rows: [])
        guard case .unavailable(let reason) = board.header.mark else { return XCTFail("nothing can be marked") }
        XCTAssertEqual(reason.components(separatedBy: ".").count, 2, "one sentence")
        XCTAssertTrue(reason.hasPrefix("Nothing to mark yet: "))
        XCTAssertTrue(reason.hasSuffix(" and 2 more."), reason)

        let empty = try InsightsSample.board(sessions: [], heads: [], rows: [])
        XCTAssertEqual(empty.header.mark, .unavailable(reason: "Nothing to mark yet: no sessions are listed."))
        XCTAssertEqual(empty.header.summary, "No sessions are listed yet.")
    }

    /// The time the sessions were marked is said once when they agree, and as a span when not.
    func testCaughtUpNamesTheMarkTimes() throws {
        let one = try InsightsSample.loneBoard(
            heads: [#"{"session":"s-1","status":"current","mark":\#(InsightsSample.loneMark),"new_cards":0,"newer_records":0,"newer":"exact","open_rows":0,"may_wait":"no","gaps":0}"#]
        )
        XCTAssertEqual(one.header.caughtUp, "Last caught up " + InsightsSample.clock.words(1_795_456_800_000))
    }

    // MARK: A session fills the page

    /// Expanding a column shows only that session, the choice is the page's own state, and going back
    /// restores the board. A session that is not a column cannot be expanded.
    func testExpandingAColumnAndGoingBack() throws {
        let board = try InsightsSample.board()
        let opened = InsightsPage.reduce(InsightsPageState(), .expand(gateway), board: board)
        XCTAssertEqual(opened.state.expanded, gateway)
        XCTAssertEqual(board.expandedCard(opened.state)?.id, gateway)
        XCTAssertTrue(board.showsStrip(InsightsPageState(showsOpenNow: true)), "on the board the strip shows")

        var shown = opened.state
        shown.showsOpenNow = true
        XCTAssertFalse(board.showsStrip(shown), "the strip is hidden while one session fills the page")
        XCTAssertTrue(InsightsRule.openNowButton(board: board, state: shown).title.hasSuffix("hidden"))

        let back = InsightsPage.reduce(opened.state, .collapse, board: board)
        XCTAssertNil(back.state.expanded)
        XCTAssertNil(board.expandedCard(back.state))

        for notAColumn in ["s-hidden", "s-docs", "s-nowhere"] {
            let refused = InsightsPage.reduce(InsightsPageState(), .expand(InsightsSample.id(notAColumn)), board: board)
            XCTAssertNil(refused.state.expanded, notAColumn)
        }
    }

    /// A session that disappears, or loses its cards, sends the page back to the board, and it does not
    /// come back when the session returns.
    func testAnExpandedSessionThatGoesAwayFallsBackToTheBoard() throws {
        let board = try InsightsSample.board()
        let opened = InsightsPage.reduce(InsightsPageState(), .expand(gateway), board: board).state

        let without = try InsightsSample.board(sessions: InsightsSample.sessions().filter { $0.session != gateway })
        XCTAssertNil(without.expandedCard(opened), "derived, so the view falls back at once")
        let settled = InsightsPage.reduce(opened, .setOpenNow(true), board: without)
        XCTAssertNil(settled.state.expanded, "and the next action forgets it")
        let returned = InsightsPage.reduce(settled.state, .setOpenNow(false), board: board)
        XCTAssertNil(returned.state.expanded)

        let bare = try InsightsSample.board(rows: [])
        XCTAssertNil(bare.expandedCard(opened), "a session with no cards loaded is not a column")
    }

    /// Choosing another session or all sessions in the filter leaves the expanded one. Filtering to the
    /// expanded session itself keeps it. A card open in another session is closed when one is expanded.
    func testFilterAndExpandedAgree() throws {
        let board = try InsightsSample.board()
        let opened = InsightsPage.reduce(InsightsPageState(), .expand(gateway), board: board).state

        XCTAssertEqual(InsightsPage.reduce(opened, .filter(gateway), board: board).state.expanded, gateway)
        XCTAssertNil(InsightsPage.reduce(opened, .filter(nil), board: board).state.expanded)
        XCTAssertNil(InsightsPage.reduce(opened, .filter(InsightsSample.id("s-index")), board: board).state.expanded)

        let other = try XCTUnwrap(board.sessionCard(InsightsSample.id("s-index"))?.groups.first?.cards.first?.ref)
        var withOpen = InsightsPageState()
        withOpen.openCard = other
        let expanded = InsightsPage.reduce(withOpen, .expand(gateway), board: board).state
        XCTAssertNil(expanded.openCard)
        XCTAssertNil(board.openCard(expanded))
    }
}
