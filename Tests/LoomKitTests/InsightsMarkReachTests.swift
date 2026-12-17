import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// How far a press of "Mark caught up" reaches (`InsightsRule.markReach`): a press moves the
/// reader's place only to the row's `mark_to`, so a new card with a `seq` above it stays new.
/// The page draws no press that would clear none of its new cards, says what stays new, and
/// "Mark all caught up" leaves such a session out. The session is the lone `s-1`, marked at
/// seq 10, with `mark_to` at seq 20.
final class InsightsMarkReachTests: XCTestCase {
    private let markToAt = 1_795_500_000_000

    private var reachWords: String { InsightsSample.clock.words(markToAt) }

    /// A head for `s-1`, with `newCards` as its count of new cards, or none when nil.
    private func head(newCards: Int? = 1, newerRecords: Int = 0, repeated: Bool = false) -> [String] {
        var members = [
            #""session":"s-1""#, #""status":"current""#, #""mark":\#(InsightsSample.loneMark)"#, #""may_wait":"no""#,
            #""gaps":0"#, #""open_rows":0"#, #""newer_records":\#(newerRecords)"#, #""newer":"exact""#,
        ]
        if let newCards { members.append(#""new_cards":\#(newCards)"#) }
        let one = "{" + members.joined(separator: ",") + "}"
        return repeated ? [one, one] : [one]
    }

    private func card(_ id: String, seq: Int?, age: String = "new") -> String {
        let place = seq.map { #""seq":\#($0),"# } ?? ""
        return #"{"id":"\#(id)","group":"results","kind":"milestone",\#(place)"at":1795490000000,"age":"\#(age)","source":"brief","text":"A card.","quote":null,"by":null,"refs":[],"changed":"no","my_mark":null,"clipped":[]}"#
    }

    private func row(cards: [String], markTo: Bool = true, status: String = "current") -> String {
        let markTo = markTo ? #"{"seq":20,"brief":3,"at":\#(markToAt)}"# : "null"
        return #"{"session":"s-1","status":"\#(status)","view":"v","mark":\#(InsightsSample.loneMark),"mark_to":\#(markTo),"left":[],"cards":[\#(cards.joined(separator: ","))]}"#
    }

    private func entry(heads: [String], rows: [String]) throws -> InsightsRule.Entry {
        let readHeads = try InsightsSample.headsRead(heads.joined(separator: ",")).heads
        let readRows = InsightsFeedReader.cards(try InsightsSample.json(#"{"rows":["# + rows.joined(separator: ",") + "]}")).rows
        return InsightsRule.Entry(session: InsightsSample.lone, head: readHeads.first, row: readRows.first, readFailed: false)
    }

    private func page(heads: [String], rows: [String]) throws -> SessionInsightsPage {
        let item = try entry(heads: heads, rows: rows)
        return SessionInsightsPage.make(
            session: item.session, head: item.head, row: item.row, readFailed: false, clock: InsightsSample.clock
        )
    }

    func testACardExactlyAtMarkToIsClearedAndOneAboveItStaysNew() throws {
        let at = try entry(heads: head(newCards: 1), rows: [row(cards: [card("a", seq: 20)])])
        XCTAssertEqual(InsightsRule.markReach(at), .reach(cleared: 1, left: 0, upTo: markToAt))
        XCTAssertNil(InsightsRule.staysNewWords(InsightsRule.markReach(at), clock: InsightsSample.clock))

        let above = try entry(heads: head(newCards: 1), rows: [row(cards: [card("a", seq: 21)])])
        XCTAssertEqual(InsightsRule.markReach(above), .reach(cleared: 0, left: 1, upTo: markToAt))

        let mixed = try entry(heads: head(newCards: 2), rows: [row(cards: [card("a", seq: 20), card("b", seq: 21)])])
        XCTAssertEqual(InsightsRule.markReach(mixed), .reach(cleared: 1, left: 1, upTo: markToAt))
    }

    func testAnOldCardOrACardWithNoSeqIsNotCountedAsAboveTheMark() throws {
        let old = try entry(heads: head(newCards: 0), rows: [row(cards: [card("a", seq: 99, age: "before")])])
        XCTAssertEqual(InsightsRule.markReach(old), .reach(cleared: 0, left: 0, upTo: markToAt))

        let unplaced = try entry(heads: head(newCards: 1), rows: [row(cards: [card("a", seq: nil)])])
        XCTAssertEqual(InsightsRule.markReach(unplaced), .reach(cleared: 1, left: 0, upTo: markToAt))
    }

    func testAHeadCountAboveTheRowsLeavesTheDifferenceNew() throws {
        let item = try entry(heads: head(newCards: 5), rows: [row(cards: [card("a", seq: 20)])])
        XCTAssertEqual(InsightsRule.markReach(item), .reach(cleared: 1, left: 4, upTo: markToAt))
        XCTAssertEqual(
            InsightsRule.staysNewWords(InsightsRule.markReach(item), clock: InsightsSample.clock),
            "4 newer than the brief (it covers up to \(reachWords)) stay new."
        )
    }

    func testOneCardStaysNewIsSaidInTheSingular() throws {
        let page = try page(heads: head(newCards: 1), rows: [row(cards: [card("a", seq: 21)])])
        XCTAssertEqual(page.staysNewWords, "1 newer than the brief (it covers up to \(reachWords)) stays new.")
        XCTAssertEqual(page.card.pillWords, "1 new")
    }

    func testAPressThatClearsNothingIsNotOfferedAndAllCaughtUpLeavesItOut() throws {
        let heads = head(newCards: 2)
        let rows = [row(cards: [card("a", seq: 21), card("b", seq: 30)])]
        let page = try page(heads: heads, rows: rows)
        XCTAssertNil(page.mark)
        XCTAssertNil(page.markWords)
        XCTAssertEqual(page.staysNewWords, "2 newer than the brief (it covers up to \(reachWords)) stay new.")

        let board = try InsightsSample.loneBoard(heads: heads, rows: rows)
        XCTAssertTrue(board.marking.targets.isEmpty)
        XCTAssertEqual(board.marking.skipped.map(\.reason), ["Its new cards are newer than the brief"])
    }

    func testAPressThatClearsSomeIsOfferedAndSaysWhatStays() throws {
        let page = try page(heads: head(newCards: 2), rows: [row(cards: [card("a", seq: 20), card("b", seq: 21)])])
        XCTAssertEqual(page.markWords, "Mark caught up to \(reachWords)")
        XCTAssertNotNil(page.mark)
        XCTAssertEqual(page.staysNewWords, "1 newer than the brief (it covers up to \(reachWords)) stays new.")
    }

    func testADoubtedSessionOrOneWithNoMarkToHasNoPress() throws {
        let cards = [card("a", seq: 21)]
        let repeated = try entry(heads: head(repeated: true), rows: [row(cards: cards)])
        XCTAssertEqual(InsightsRule.markReach(repeated), .noPress)

        let noMarkTo = try entry(heads: head(), rows: [row(cards: cards, markTo: false)])
        XCTAssertEqual(InsightsRule.markReach(noMarkTo), .noPress)

        let unread = try entry(heads: head(), rows: [])
        XCTAssertEqual(InsightsRule.markReach(unread), .noPress)
        XCTAssertFalse(InsightsRule.markReach(unread).clearsNothing)
        XCTAssertNil(InsightsRule.staysNewWords(.noPress, clock: InsightsSample.clock))
    }

    func testAnUnknownCountGivesNoKnownLeftAndTheSessionStillMarks() throws {
        let heads = head(newCards: nil)
        let rows = [row(cards: [card("a", seq: 21)])]
        let item = try entry(heads: heads, rows: rows)
        XCTAssertEqual(InsightsRule.markReach(item), .reach(cleared: 0, left: 0, upTo: markToAt))
        let board = try InsightsSample.loneBoard(heads: heads, rows: rows)
        XCTAssertEqual(board.marking.targets.map(\.session.rawValue), ["s-1"])
    }

    func testTheEmptyHeadingIsNotNothingNewWhileNewerRecordsWait() throws {
        func reason(newerRecords: Int) throws -> String? {
            try InsightsSample.loneBoard(heads: head(newCards: 0, newerRecords: newerRecords)).others.first?.reason
        }
        XCTAssertEqual(try reason(newerRecords: 0), "Nothing new")
        XCTAssertEqual(try reason(newerRecords: 4), "No new cards yet")
    }
}
