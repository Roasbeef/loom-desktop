import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// The sessions the Insights page lists, built from what the app already reads, and the
/// words under a quote whose author a daemon names (135's addendum of 2026-12-03).
final class InsightsSessionsTests: XCTestCase {
    private func record(_ id: String, name: String = "", workspace: String = "/work/loom", status: String = "resident", extra: String = "") throws -> SessionRecord {
        let json = #"{"session_id":"\#(id)","name":"\#(name)","workspace":"\#(workspace)","status":{"state":"\#(status)"\#(extra)}}"#
        return try XCTUnwrap(SessionRecord(JSONValue.parse(Data(json.utf8))))
    }

    private func activity(_ id: String, state: String, approvals: Int = 0) throws -> SessionActivity {
        let json = #"{"session_id":"\#(id)","state":"\#(state)","approvals":\#(approvals)}"#
        return try XCTUnwrap(SessionActivity(JSONValue.parse(Data(json.utf8))))
    }

    private func build(
        _ records: [SessionRecord], activity: [SessionActivity] = [], feed: [AttentionRow] = [], saved: SavedReading = .unchecked
    ) -> [InsightsSession] {
        InsightsSessions.build(
            records: records, activity: Dictionary(uniqueKeysWithValues: activity.map { ($0.sessionID, $0) }),
            feed: Dictionary(uniqueKeysWithValues: feed.map { ($0.sessionID, $0) }), saved: saved
        )
    }

    /// A running session the feed read, with an ask, an approval and a stuck strand, carries each of them,
    /// and the workspace is the folder's name.
    func testAReadSessionCarriesItsNeeds() throws {
        let feed = AttentionRow(
            sessionID: "a",
            asks: .init(count: 1, items: [AttentionAsk(id: "ask-1", strand: "main", createdAt: 5, head: "Which branch?", questions: 1)]),
            stuck: .init(count: 2, items: [])
        )
        let sessions = try build(
            [record("a", name: "retry")], activity: [activity("a", state: "working", approvals: 3)], feed: [feed]
        )
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.session, InsightSessionID("a"))
        XCTAssertEqual(session.name, "retry")
        XCTAssertEqual(session.workspace, "loom")
        XCTAssertEqual(session.run, .running)
        XCTAssertEqual(session.needs, .checked)
        XCTAssertEqual(session.asks.map(\.head), ["Which branch?"])
        XCTAssertEqual(session.asks.first?.at, 5)
        XCTAssertEqual(session.approvals, 3)
        XCTAssertEqual(session.stuck, 2)
    }

    /// A resident session the feed did not read is not checked, which is never "nothing waits".
    func testAResidentSessionTheFeedDidNotReadIsNotChecked() throws {
        let sessions = try build([record("a")], activity: [activity("a", state: "idle")])
        XCTAssertEqual(sessions.first?.needs, .notChecked)
        XCTAssertEqual(sessions.first?.run, .idle)
    }

    /// A saved session is checked only when the catalogue's counts read it and hold no open ask, since
    /// the counts name no ask and a session with one must not read as having none.
    func testASavedSessionIsCheckedOnlyWithNoOpenAsk() throws {
        let none = SavedAttention(sessionID: "a", pendingApprovals: 0, openAsks: 0, openFinds: 1, updatedAt: 1)
        let asking = SavedAttention(sessionID: "b", pendingApprovals: 2, openAsks: 1, openFinds: 0, updatedAt: 1)
        let records = try [record("a", status: "saved"), record("b", status: "saved"), record("c", status: "saved")]
        let sessions = build(records, saved: .read(["a": none, "b": asking]))
        XCTAssertEqual(sessions.map(\.run), [.saved, .saved, .saved])
        XCTAssertEqual(sessions.map(\.needs), [.checked, .notChecked, .notChecked])
        XCTAssertEqual(sessions.map(\.approvals), [0, 2, 0])
        XCTAssertEqual(build(records, saved: .unchecked).map(\.needs), [.notChecked, .notChecked, .notChecked])
    }

    /// A session the daemon could not start, or that is blocked from recovery, is stopped. Nothing else is.
    func testOnlyAFailedSessionIsStopped() throws {
        let sessions = try build([
            record("a", status: "reserved", extra: #","failure":{"reason":"start_failed"}"#),
            record("b", status: "reserved"),
            record("c", status: "recovery_blocked"),
            record("d", status: "opening", extra: #","operation":"op-1""#),
        ])
        XCTAssertEqual(sessions.map(\.run), [.stopped, .unknown, .stopped, .unknown])
    }

    /// A project's router and its tickets' workers are not conversations and are not listed.
    func testAProjectsSessionsAreLeftOut() throws {
        let project = try XCTUnwrap(SessionRecord(JSONValue.parse(Data(
            #"{"session_id":"p","status":{"state":"resident"},"standing":{"kind":"router","project":"x"}}"#.utf8
        ))))
        XCTAssertNotNil(project.standing)
        let listed = try build([record("a"), project])
        XCTAssertEqual(listed.map(\.session.rawValue), ["a"])
    }

    // MARK: The words under a quote

    /// Each author an open problem can name, in the words under its quote: only a person who
    /// is the reader is "You", and a person called "You" is not.
    func testTheWordsUnderAQuoteNameTheAuthor() throws {
        func by(_ role: InsightRole, name: String? = nil) -> InsightBy {
            InsightBy(from: .other, role: role, principal: nil, name: name, same: nil)
        }
        XCTAssertEqual(InsightsRule.byWords(by(.agent)), "The agent wrote")
        XCTAssertEqual(InsightsRule.byWords(by(.subagent)), "A subagent wrote")
        XCTAssertEqual(InsightsRule.byWords(by(.tool)), "A tool wrote")
        XCTAssertEqual(InsightsRule.byWords(by(.attachment)), "From an attachment")
        XCTAssertEqual(InsightsRule.byWords(by(.harness)), "Loom's records")
        XCTAssertEqual(InsightsRule.byWords(by(.person)), "Another person wrote")
        XCTAssertEqual(InsightsRule.byWords(by(.person, name: "   ")), "Another person wrote")
        XCTAssertEqual(InsightsRule.byWords(by(.person, name: "Ana")), "Ana (another person) wrote")
        XCTAssertEqual(InsightsRule.byWords(by(.person, name: "You")), "You (another person) wrote")
        XCTAssertEqual(InsightsRule.byWords(nil), "Another source")
        XCTAssertEqual(InsightsRule.byWords(InsightBy(from: .reader, role: .person, principal: nil, name: "Ana", same: nil)), "You wrote")
    }
}
