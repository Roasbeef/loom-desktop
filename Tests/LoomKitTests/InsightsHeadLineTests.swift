import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// The head line of a session's card, the clock's words, the "Open now" button and
/// what new data does to a page that is open (loom protocol-change/135 and the
/// contract, version 6). They share the contract sample with `InsightsRuleTests`.
final class InsightsHeadLineTests: XCTestCase {
    private let gateway = InsightsSample.id("s-gateway")

    // MARK: The head line

    /// What a session's state says. "Idle since <time>" is the desktop's own wording
    /// for an idle session whose time is known, and a stopped one says only that it
    /// stopped. Contract lines 219-225.
    func testIdleSinceAndHeadLine() throws {
        let board = try InsightsSample.board()
        func card(_ name: String) throws -> InsightsSessionCard {
            try XCTUnwrap(board.sessionCard(InsightsSample.id(name)), name)
        }
        XCTAssertEqual(
            ["s-gateway", "s-index", "s-review", "s-budget", "s-parser"].map { try? card($0).stateWords },
            ["Running", "Stopped", "Idle since Tue 12:20", "Idle since Tue 08:40", "Idle since Tue 09:30"]
        )

        // A session with no card has its head line in the parts of its row of others.
        let others = Dictionary(uniqueKeysWithValues: board.others.map { ($0.id.rawValue, $0.detailWords) })
        XCTAssertEqual(others["s-unread"], ["workspace misc", "Idle since Sun 09:00"])
        XCTAssertEqual(others["s-docs"], ["workspace loom", "Saved", "Covers up to Mon 12:00"])

        // An idle session whose time is not known says only that it is idle.
        let idle = InsightsRule.Entry(session: InsightsSample.lone, head: nil, row: nil, readFailed: false)
        XCTAssertEqual(InsightsRule.headParts(idle, clock: InsightsSample.clock).state, "Idle")
    }

    /// What the head line says about the records newer than the Insights cover.
    /// Contract lines 219-225.
    func testCoversAndNewerWords() throws {
        let board = try InsightsSample.board()
        let first = try XCTUnwrap(board.sessionCard(gateway))
        XCTAssertEqual(first.coversWords, "Covers up to Tue 14:06")
        XCTAssertEqual(first.newer, .uncovered("at least 14 newer records"))

        let index = try XCTUnwrap(board.sessionCard(InsightsSample.id("s-index")))
        XCTAssertEqual(index.newer, .uncovered("3 newer records not covered"))

        // A lower bound of zero says nothing.
        let review = try XCTUnwrap(board.sessionCard(InsightsSample.id("s-review")))
        XCTAssertNil(review.newer)

        // A current head that counts no newer record, exactly, and covers somewhere,
        // covers everything.
        let head = try XCTUnwrap(InsightsSample.headsRead(
            #"{"session":"s-1","status":"current","covers_to":{"seq":1,"at":1795456800000},"newer_records":0,"newer":"exact"}"#
        ).heads.first)
        let entry = InsightsRule.Entry(session: InsightsSample.lone, head: head, row: nil, readFailed: false)
        XCTAssertEqual(InsightsRule.newerNote(entry), .coversEverything)
    }

    // MARK: The clock

    /// Times within the last six days name the weekday, and older ones the date. An
    /// instant outside the range is "an unknown time". Contract lines 125-127.
    func testClockWords() {
        let clock = InsightsSample.clock
        XCTAssertEqual(clock.words(1_795_456_800_000), "Mon 18:00")
        XCTAssertEqual(clock.titleWords(1_795_456_800_000), "Mon 18:00 UTC")

        let day = 86_400_000
        XCTAssertEqual(clock.words(InsightsSample.now - 6 * day), "Wed 14:20")
        XCTAssertEqual(clock.words(InsightsSample.now - 7 * day), "17 Nov 14:20")
        XCTAssertEqual(clock.words(0), "1 Jan 1970 00:00")
        XCTAssertEqual(clock.words(-1), "an unknown time")
    }

    // MARK: The Open now button

    /// The words of the button in the four cases of its setting and the filter, and
    /// the one event a change of the setting sends. Contract lines 254-258.
    func testOpenNowButtonWords() throws {
        let board = try InsightsSample.board()

        let off = InsightsRule.openNowButton(board: board, state: InsightsPageState())
        XCTAssertEqual(off.title, "Open now 9")
        XCTAssertEqual(off.help, "Shows what is open now, above the cards.")

        var filtered = InsightsPageState(showsOpenNow: true)
        filtered = InsightsPage.reduce(filtered, .filter(InsightsSample.id("s-index")), board: board).state
        let hidden = InsightsRule.openNowButton(board: board, state: filtered)
        XCTAssertEqual(hidden.title, "Open now 9, hidden by the filter")
        XCTAssertFalse(board.showsStrip(filtered))

        var offFiltered = InsightsPageState()
        offFiltered = InsightsPage.reduce(offFiltered, .filter(InsightsSample.id("s-index")), board: board).state
        XCTAssertEqual(
            InsightsRule.openNowButton(board: board, state: offFiltered).help,
            "Open now is off. It shows only for All sessions."
        )

        // Turning the setting on is told to the host once, and turning it on again is not.
        let on = InsightsPage.reduce(InsightsPageState(), .setOpenNow(true), board: board)
        XCTAssertEqual(on.event, .openNowChanged(true))
        let again = InsightsPage.reduce(on.state, .setOpenNow(true), board: board)
        XCTAssertNil(again.event)
    }

    // MARK: New data

    /// New data moves nothing the reader is using, and a page never opens a card that
    /// a filter or a closed fold hides. Contract lines 147-152.
    func testNewDataMovesNothing() throws {
        let board = try InsightsSample.board()
        let f60 = InsightsSample.ref("s-gateway", "f60")

        // The session the page was filtered to and the card that was open are gone.
        let without = try InsightsSample.board(sessions: InsightsSample.sessions().filter { $0.session != gateway })
        var stale = InsightsPageState()
        stale.filter = gateway
        stale.openCard = f60
        XCTAssertNil(without.filter(stale))
        XCTAssertNil(without.openCard(stale))

        // Filtering to another session closes a card the filter hides.
        var open = InsightsPageState()
        open.openCard = f60
        XCTAssertEqual(board.openCard(open), f60)
        let moved = InsightsPage.reduce(open, .filter(InsightsSample.id("s-index")), board: board)
        XCTAssertNil(board.openCard(moved.state))

        // Closing a fold closes the card that is open inside it.
        let fold = InsightsSample.ref("s-gateway", "b1795529160000.r1")
        var state = InsightsPage.reduce(InsightsPageState(), .toggleFold(gateway), board: board).state
        state = InsightsPage.reduce(state, .toggleCard(fold), board: board).state
        XCTAssertEqual(board.openCard(state), fold)
        state = InsightsPage.reduce(state, .toggleFold(gateway), board: board).state
        XCTAssertNil(board.openCard(state))

        // Pressing a line of Open now opens its card and asks for its session once.
        let blocker = InsightsSample.ref("s-index", "f13")
        let pressed = InsightsPage.reduce(InsightsPageState(), .pressLine(.card(blocker)), board: board)
        XCTAssertEqual(pressed.state.openCard, blocker)
        XCTAssertEqual(pressed.state.reveal?.count, 1)
        XCTAssertEqual(pressed.state.reveal?.session, InsightsSample.id("s-index"))
    }
}
