import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// The Insights tab of a session's panel and the inbox thread (`SessionInsightsPage`,
/// `InspectorTab`, `InboxInsights`), over the contract sample's `s-gateway`.
final class SessionInsightsPageTests: XCTestCase {
    private func page(_ session: String = "s-gateway", heads: [InsightHead]? = nil) throws -> SessionInsightsPage {
        let allHeads = try heads ?? InsightsSample.sampleHeads().heads
        let rows = try InsightsSample.sampleRows().rows
        let known = InsightsSample.sessions().first { $0.session.rawValue == session }!
        return SessionInsightsPage.make(
            session: known, head: allHeads.first { $0.session.rawValue == session },
            row: rows.first { $0.session.rawValue == session }, readFailed: false, clock: InsightsSample.clock
        )
    }

    // MARK: The tab

    func testInsightsIsTheFirstTabAndThePanelOpensOnIt() {
        XCTAssertEqual(InspectorTab.allCases.first, .insights)
        XCTAssertEqual(InspectorTab.opening, .insights)
        XCTAssertEqual(InspectorTab.shown(.present).first, .insights)
        XCTAssertEqual(InspectorTab.shown(.unknown).first, .insights)
    }

    func testTheRememberedTabMovedToANewKey() {
        XCTAssertEqual(InspectorTab.storageKey, "inspectorTab.v2")
        XCTAssertNotEqual(InspectorTab.storageKey, "inspectorTab")
    }

    func testAbsentCapabilityShowsNoInsightsTabAndFallsBackToChanges() {
        XCTAssertFalse(InspectorTab.shown(.absent).contains(.insights))
        XCTAssertEqual(InspectorTab.shown(.absent), [.changes, .agents, .trace, .details])
        XCTAssertEqual(InspectorTab.effective(.insights, .absent), .changes)
        XCTAssertEqual(InspectorTab.effective(.trace, .absent), .trace)
        XCTAssertEqual(InspectorTab.effective(.insights, .present), .insights)
    }

    func testTheTitlesOfTheOldTabsAreUnchanged() {
        XCTAssertEqual(InspectorTab.allCases.dropFirst().map(\.rawValue), ["Changes", "Strands", "Programs", "Session"])
    }

    // MARK: The page

    func testTheHeaderSaysHowManyAreNewSinceTheMarkAndWhereAPressWouldMoveIt() throws {
        let page = try page()
        XCTAssertEqual(page.card.pillWords, "8 new")
        XCTAssertEqual(page.newCards, 8)
        XCTAssertEqual(page.sinceWords, "since Mon 18:00")
        XCTAssertEqual(page.markWords, "Mark caught up to Tue 14:06")
        XCTAssertEqual(page.mark?.session.rawValue, "s-gateway")
        XCTAssertEqual(page.card.coversWords, "Covers up to Tue 14:06")
        XCTAssertEqual(page.card.newer?.words, "at least 14 newer records")
        XCTAssertEqual(SessionInsightsPage.trialWords, "Trial")
    }

    func testTheTabsPillAndTheUpdatesBadgeAreOneCount() throws {
        let heads = try InsightsSample.sampleHeads().heads
        let rows = try InsightsSample.sampleRows().rows
        let badges = InboxInsights.newCards(heads: heads, rows: rows)
        for head in heads {
            let page = SessionInsightsPage.make(
                session: InsightsSample.session(head.session.rawValue, "n", "w", .running), head: head,
                row: rows.first { $0.session == head.session }, readFailed: false, clock: InsightsSample.clock
            )
            XCTAssertEqual(badges[head.session.rawValue], (page.newCards ?? 0) > 0 ? page.newCards : nil, head.session.rawValue)
        }
    }

    func testAMissingRowThatFailedToReadIsNotAnEmptyTab() throws {
        let head = try XCTUnwrap(InsightsSample.sampleHeads().heads.first { $0.status == .current || $0.status == .behind })
        let session = InsightsSample.session(head.session.rawValue, "docs", "w", .running)
        let failed = SessionInsightsPage.make(session: session, head: head, row: nil, readFailed: true, clock: InsightsSample.clock)
        let waiting = SessionInsightsPage.make(session: session, head: head, row: nil, readFailed: false, clock: InsightsSample.clock)
        XCTAssertEqual(failed.emptyWords, "The cards could not be read.")
        XCTAssertEqual(waiting.emptyWords, "Nothing to show yet.")
    }

    func testNewCardsAndOpenProblemsComeFirstAndTheRestIsFolded() throws {
        let page = try page()
        XCTAssertEqual(page.groups.first?.title, "Where it stands")
        XCTAssertEqual(page.fold?.title, "Before you last caught up")
        XCTAssertFalse(page.fold?.groups.flatMap(\.cards).isEmpty ?? true)
        XCTAssertTrue(page.groups.flatMap(\.cards).allSatisfy { $0.isNew || $0.isOpenProblem })
    }

    func testNothingToMarkWhenNothingIsNew() throws {
        let page = try page("s-review")
        XCTAssertNotEqual(page.newCards, nil)
        if page.newCards == 0 {
            XCTAssertNil(page.mark)
            XCTAssertNil(page.markWords)
        }
    }

    // MARK: Empty states

    func testEveryEmptyStateHasItsWords() throws {
        let cases: [(String, String)] = [
            ("s-play", "Insights are off for this session."),
            ("s-unread", "Nothing has been read from this session yet."),
        ]
        for (session, words) in cases {
            let page = try page(session)
            XCTAssertEqual(page.emptyWords, words, session)
        }
        let statuses: [(InsightStatus, String)] = [
            (.noRoute, "No summarize model is set, so nothing can be written."),
            (.consent, "The model that would write these changed. It needs approval again."),
            (.budget, "The budget for this session's Insights is reached."),
            (.limit, "The size limit for this session's Insights is reached."),
            (.failed, "Insights could not be written for this session."),
            (.tooLarge, "This session's insights are too large to show. You can delete them to start again, or read the transcript."),
            (.working, "Catching up."),
            (.current, "Nothing to show yet."),
        ]
        for (status, words) in statuses {
            let entry = InsightsRule.Entry(
                session: InsightsSample.lone, head: nil, row: try row(status), readFailed: false
            )
            XCTAssertEqual(SessionInsightsPage.emptyWords(entry), words, "\(status)")
        }
    }

    private func row(_ status: InsightStatus) throws -> InsightRow {
        let word = ["noRoute": "no_route", "tooLarge": "too_large"]["\(status)"] ?? "\(status)"
        let read = try InsightsSample.rowsRead(#"{"session":"s-1","status":"\#(word)","view":"v","cards":[],"left":[]}"#)
        return try XCTUnwrap(read.rows.first)
    }

    func testARewoundSessionSaysSoAndIsNotCaughtUp() throws {
        let read = try InsightsSample.rowsRead(#"{"session":"s-1","status":"current","view":"v","mark":null,"mark_reset":"rewind","cards":[{"id":"a","group":"results","kind":"milestone","age":"unmarked","source":"brief","text":"x"}],"left":[]}"#)
        let page = SessionInsightsPage.make(
            session: InsightsSample.lone, head: nil, row: read.rows.first, readFailed: false, clock: InsightsSample.clock
        )
        XCTAssertEqual(page.card.pillWords, "Not caught up yet: this session was rewound")
        XCTAssertNil(page.sinceWords)
    }

    // MARK: Settled

    func testSettledCardsLeaveTheGroupsAndFoldUnderTheirOwnTitle() throws {
        let read = try InsightsSample.rowsRead(#"{"session":"s-1","status":"current","view":"v","mark":\#(InsightsSample.loneMark),"cards":[{"id":"a","group":"results","kind":"milestone","age":"new","source":"brief","text":"fresh"},{"id":"b","group":"results","kind":"settled","age":"before","source":"fact","text":"old"}],"left":[]}"#)
        let page = SessionInsightsPage.make(
            session: InsightsSample.lone, head: nil, row: read.rows.first, readFailed: false, clock: InsightsSample.clock
        )
        XCTAssertEqual(page.groups.flatMap(\.cards).map(\.ref.id), ["a"])
        XCTAssertEqual(page.settled?.title, "Settled")
        XCTAssertEqual(page.settled?.groups.flatMap(\.cards).map(\.ref.id), ["b"])
        XCTAssertNotNil(page.board.card(InsightCardRef(session: InsightSessionID("s-1"), id: "b")))
    }

    // MARK: The inbox thread

    func testTheThreadHoldsWhereItStandsAndTheNewCardsOnly() throws {
        let page = try page()
        let titles = page.thread.map(\.title)
        XCTAssertEqual(titles.first, "Where it stands")
        XCTAssertEqual(titles.last, "New since you last caught up")
        XCTAssertTrue(page.thread.last?.cards.allSatisfy(\.isNew) ?? false)
    }

    func testAnUpdateRowCountsNewCardsAndNeverJoinsTheNeedCount() throws {
        let heads = try InsightsSample.sampleHeads().heads
        let counts = InboxInsights.newCards(heads: heads, rows: [])
        XCTAssertEqual(counts["s-gateway"], 8)
        XCTAssertNil(counts["s-docs"])
        XCTAssertEqual(InboxInsights.words(8), "8 new cards")
        XCTAssertEqual(InboxInsights.words(1), "1 new card")
        XCTAssertNil(InboxInsights.words(0))
        XCTAssertNil(InboxInsights.words(nil))

        // The tally is a function of the inbox's own inputs, which these counts are not among.
        let source = try String(contentsOfFile: #filePath.replacingOccurrences(
            of: "Tests/LoomKitTests/SessionInsightsPageTests.swift", with: "Sources/MissionKit/InboxRule.swift"
        ), encoding: .utf8)
        XCTAssertFalse(source.contains("InboxInsights"), "InboxRule must not read the Insights counts")
    }

    func testAHeadWithoutAMarkOrRepeatedCountsNothing() throws {
        let heads = try InsightsSample.sampleHeads().heads
        XCTAssertTrue(heads.contains { $0.mark == nil })
        let counts = InboxInsights.newCards(heads: heads, rows: [])
        for head in heads where head.mark == nil { XCTAssertNil(counts[head.session.rawValue]) }
    }
}
