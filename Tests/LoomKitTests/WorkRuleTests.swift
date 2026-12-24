import XCTest
@testable import LoomKit
@testable import MissionKit

/// What Now's rows say, and what the words over them count.
final class WorkRuleTests: XCTestCase {
    private func ticket(_ id: String, _ stage: String, _ more: [String: JSONValue] = [:]) -> JSONValue {
        .object(["id": .string(id), "title": .string("Ticket \(id)"), "stage": .string(stage), "opened_ms": 10].merging(more) { $1 })
    }

    private func project(_ tickets: [JSONValue]) -> ProjectState {
        ProjectState(
            summary: ProjectSummary(["id": "p", "workspace": "/w/loom", "router_session": "r"])!,
            page: ProjectPage(["project": "p", "revision": 1, "tickets": .array(tickets)])
        )
    }

    private func activity(_ id: String, _ state: String, said: String? = nil, at: Int = 100, approvals: Int = 0) -> SessionActivity {
        var body: [String: JSONValue] = ["session_id": .string(id), "state": .string(state), "approvals": .int(Int64(approvals))]
        if let said { body["last_message"] = .string(said); body["last_message_at"] = .int(Int64(at)) }
        return SessionActivity(.object(body))!
    }

    private func rows(
        _ states: [ProjectState] = [], sessions: [WorkSession] = [], activity: [SessionActivity] = [], feed: [String: AttentionRow] = [:],
        reviewing: Set<String> = [], saved: [SavedAttention] = [], since: Int? = nil
    ) -> (rows: [WorkRow], board: InboxBoard) {
        let doing = Dictionary(uniqueKeysWithValues: activity.map { ($0.sessionID, $0) })
        let threads = sessions.filter { $0.isResident && $0.standing == nil }.map { InboxThread(id: $0.id, name: $0.name, activity: doing[$0.id]) }
        let board = InboxRule.board(threads: threads, feed: feed, reviewing: reviewing, saved: .read(listed: saved.map(\.sessionID), rows: Dictionary(uniqueKeysWithValues: saved.map { ($0.sessionID, $0) })), tickets: ProjectRule.waiting(states), now: 1_000, clock: { "\($0)" })
        return (WorkRule.rows(board: board, projects: states, sessions: sessions, activity: doing, since: since), board)
    }

    private func session(_ id: String, project: String? = nil, standing: ProjectStanding? = nil, isResident: Bool = true) -> WorkSession {
        WorkSession(id: id, name: "Session \(id)", project: project, standing: standing, isResident: isResident, createdMs: 1)
    }

    func testAWaitingTicketLeadsWithWhatItAsks() {
        let made = rows([project([
            ticket("a", "person/answer", ["question": ["seq": 1, "text": "Page by bytes\nor by entries?"]]),
            ticket("b", "person/review"), ticket("c", "person/check"), ticket("d", "person/failed", ["failure": "no folder"]),
        ])]).rows
        XCTAssertEqual(made.map(\.title), ["Page by bytes or by entries?", "Could not start: Ticket d", "Check failed: Ticket c", "Review: Ticket b"])
        XCTAssertEqual(made[0].detail, "loom \u{00B7} Ticket a")
        XCTAssertEqual(made[1].detail, "loom \u{00B7} no folder")
        XCTAssertTrue(made.allSatisfy(\.isWaiting))
    }

    func testApprovalsOfOneSessionAreOneRowThatSaysHowMany() {
        let made = rows(sessions: [session("s")], activity: [activity("s", "needs_you", approvals: 5)])
        XCTAssertEqual(made.rows.map(\.title), ["5 approvals: Session s"])
        XCTAssertEqual(WorkRule.headline(made.board, rows: made.rows), "1 waiting on you")
    }

    func testASavedSessionThatWaitsIsARowThatCountsAllItHolds() {
        let made = rows(
            sessions: [session("a", isResident: false), session("b", isResident: false), session("c", isResident: false), session("d", isResident: false)],
            saved: [
                SavedAttention(sessionID: "a", pendingApprovals: 0, openAsks: 3, openFinds: 0, oldestOpenAt: 5, updatedAt: 9),
                SavedAttention(sessionID: "b", pendingApprovals: 1, openAsks: 0, openFinds: 0, updatedAt: 9),
                SavedAttention(sessionID: "c", pendingApprovals: 0, openAsks: 0, openFinds: 2, updatedAt: 9),
                SavedAttention(sessionID: "gone", pendingApprovals: 1, openAsks: 1, openFinds: 0, updatedAt: 9),
            ]
        )
        XCTAssertEqual(made.rows.map(\.title), ["Approval: Session b", "3 questions: Session a", "Session c", "Session d"])
        XCTAssertEqual(made.rows.map(\.band), [.waiting, .waiting, .earlier, .earlier])
        XCTAssertEqual(WorkRule.sections(made.rows)[0].needs, 4)
        XCTAssertEqual(WorkRule.headline(made.board, rows: made.rows), "6 waiting on you")
        XCTAssertEqual(WorkRule.unlisted(made.board, rows: made.rows), 2, "a session the catalogue does not list is still counted")
    }

    func testAFinishedSessionIsNewOnlyAfterTheLine() {
        let finished = [activity("s", "idle", said: "Done.", at: 100)]
        XCTAssertEqual(rows(sessions: [session("s")], activity: finished, since: 99).rows.map(\.band), [.fresh])
        XCTAssertEqual(rows(sessions: [session("s")], activity: finished, since: 100).rows.map(\.band), [.earlier])
        XCTAssertEqual(rows(sessions: [session("s")], activity: finished).rows.map(\.band), [.earlier], "with no line nothing is new")
    }

    func testARouterIsARowOnlyWhenItSaidSomethingNewOrIsReading() {
        let router = session("r", standing: .router(project: "p"))
        let said = [activity("r", "idle", said: "Three things are left.", at: 100)]
        let new = rows([project([])], sessions: [router], activity: said, since: 50).rows
        XCTAssertEqual(new.map(\.title), ["loom answered"])
        XCTAssertEqual(new.map(\.detail), ["Three things are left."])
        XCTAssertEqual(rows([project([])], sessions: [router], activity: said, since: 100).rows, [])
        XCTAssertEqual(rows([project([])], sessions: [router], activity: [activity("r", "working")]).rows.map(\.kind), [.working])
    }

    func testAWorkerIsItsTicketsRow() {
        let worker = session("w", standing: .worker(project: "p", ticket: "a"))
        let made = rows([project([ticket("a", "working", ["session": "w"])])], sessions: [worker], activity: [activity("w", "working", said: "Reading the page.")]).rows
        XCTAssertEqual(made.map(\.id), ["ticket/p/a"])
        XCTAssertEqual(made[0].detail, "loom \u{00B7} Reading the page.")
    }

    func testAnEndedTicketCarriesItsPullRequest() {
        let made = rows([project([ticket("a", "ended/closed", ["pull_request": "https://example.com/pull/1"])])], since: 5).rows
        XCTAssertEqual(made.map(\.band), [.fresh])
        XCTAssertEqual(made[0].pullRequest, "https://example.com/pull/1")
        XCTAssertEqual(WorkRule.pullRequestWords("https://example.com/pull/1"), "PR 1")
        XCTAssertEqual(WorkRule.pullRequestWords("https://example.com/pull/new"), "Pull request")
    }

    func testTheWordsCountWhatWaitsApartFromWhatIsRead() {
        let quiet = rows()
        XCTAssertEqual(WorkRule.headline(quiet.board, rows: quiet.rows), "Nothing needs you")
        XCTAssertEqual(WorkRule.subline(quiet.board, rows: quiet.rows), "No agent is working. You can stop here.")

        let busy = rows([project([ticket("a", "person/answer"), ticket("b", "person/review"), ticket("c", "working")])])
        XCTAssertEqual(WorkRule.headline(busy.board, rows: busy.rows), "1 waiting on you")
        XCTAssertEqual(WorkRule.subline(busy.board, rows: busy.rows), "1 to review. 1 agent is working.")

        let reading = rows([project([ticket("b", "person/review")])])
        XCTAssertEqual(WorkRule.headline(reading.board, rows: reading.rows), "1 to review")
        XCTAssertEqual(WorkRule.subline(reading.board, rows: reading.rows), "No agent is working.")
    }

    func testAFilterAndASearchKeepWhatHoldsEveryWord() {
        let made = rows([project([ticket("a", "person/answer"), ticket("b", "person/review"), ticket("c", "working")])]).rows
        XCTAssertEqual(WorkRule.shown(made, filter: .decisions, query: "").map(\.id), ["ticket/p/a"])
        XCTAssertEqual(WorkRule.shown(made, filter: .reviews, query: "").map(\.id), ["ticket/p/b"])
        XCTAssertEqual(WorkRule.shown(made, filter: .everything, query: "LOOM worker").map(\.id), ["ticket/p/c"])
    }

    func testTheSidebarDrawsTheMostUrgentThingAProjectHolds() {
        let made = rows([project([ticket("a", "working"), ticket("b", "person/review")])]).rows
        XCTAssertEqual(WorkRule.state(of: "p", rows: made), .review)
        XCTAssertNil(WorkRule.state(of: "other", rows: made))
    }
}
