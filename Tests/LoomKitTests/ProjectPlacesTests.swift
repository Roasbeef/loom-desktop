import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// A project as a place to work (`MissionKit/ProjectPlaces.swift`): which sessions are in
/// it, how its work is grouped, what its card counts, and the sidebar's project headings.
final class ProjectPlacesTests: XCTestCase {
    private static let resident: JSONValue = ["state": "resident", "incarnation": "i"]

    private func record(
        _ id: String, workspace: String = "/src/loom", created: Double = 1, state: JSONValue = resident, extra: [String: JSONValue] = [:]
    ) -> SessionRecord {
        var fields: [String: JSONValue] = [
            "session_id": .string(id), "workspace": .string(workspace), "name": .string("work \(id)"),
            "created_at": .double(created * 1000), "status": state,
        ]
        fields.merge(extra) { _, new in new }
        return SessionRecord(.object(fields))!
    }

    private func member(_ id: String, of project: String, workspace: String = "/src/loom", created: Double = 1) -> SessionRecord {
        record(id, workspace: workspace, created: created, extra: ["project": .string(project)])
    }

    private func activity(_ id: String, _ state: String, message: String? = nil, at: Int? = nil) -> SessionActivity {
        var fields: [String: JSONValue] = ["session_id": .string(id), "state": .string(state)]
        if let message { fields["last_message"] = .string(message) }
        if let at { fields["last_message_at"] = .int(Int64(at)) }
        return SessionActivity(.object(fields))!
    }

    private func summary(_ id: String = "p1", workspace: String = "/src/loom", extra: [String: JSONValue] = [:]) -> ProjectSummary {
        var fields: [String: JSONValue] = ["id": .string(id), "workspace": .string(workspace), "router_session": "router"]
        fields.merge(extra) { _, new in new }
        return ProjectSummary(.object(fields))!
    }

    private func project(_ tickets: [JSONValue] = [], total: Int? = nil, extra: [String: JSONValue] = [:]) -> ProjectState {
        ProjectState(summary: summary(extra: extra), page: ProjectPage([
            "project": "p1", "revision": 1, "total": .int(Int64(total ?? tickets.count)), "tickets": .array(tickets),
        ]))
    }

    private func ticket(_ id: String, _ stage: String, session: String? = nil, opened: Int = 5) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "title": .string("ticket \(id)"), "stage": .string(stage), "opened_ms": .int(Int64(opened)),
        ]
        if let session { fields["session"] = .string(session) }
        return .object(fields)
    }

    private func work(
        _ project: ProjectState, _ sessions: [SessionRecord], _ activity: [SessionActivity] = [], needing: Set<String> = []
    ) -> [ProjectWorkSection] {
        ProjectPlaces.work(
            project, sessions: sessions, activity: Dictionary(uniqueKeysWithValues: activity.map { ($0.sessionID, $0) }),
            needing: needing, projects: [project.summary]
        )
    }

    // MARK: Decoding

    func testARowFromAnOlderDaemonSaysNothingItWasNotTold() {
        let old = summary()
        XCTAssertEqual(old.name, "loom")
        XCTAssertNil(old.isRunning)
        XCTAssertNil(old.needsPerson)
        XCTAssertFalse(old.keepsMembers)
    }

    func testARowCarriesTheNameDescriptionAndCounts() {
        let row = summary(extra: [
            "name": "Loom core", "description": "The daemon", "running": .bool(false), "session_count": 0, "needs_person": 3, "created_ms": 9,
        ])
        XCTAssertEqual(row.name, "Loom core")
        XCTAssertEqual(row.about, "The daemon")
        XCTAssertEqual(row.isRunning, false)
        XCTAssertTrue(row.keepsMembers, "a count of zero still says the daemon keeps members")
        XCTAssertEqual(ProjectRule.needing(row), 3, "the engine's own count is used when it is sent")
        XCTAssertEqual(summary(extra: ["name": "  "]).name, "loom", "a blank name is no name")
    }

    func testAMemberIsStillAConversationAndNotAPartOfTheProject() {
        let session = member("a", of: "p1")
        XCTAssertEqual(session.membership, "p1")
        XCTAssertNil(session.standing)
        XCTAssertNil(record("r", extra: ["standing": ["kind": "router", "project": "p1"]]).membership)
    }

    // MARK: Membership

    func testWithNoMembersKeptASessionIsPlacedByItsFolder() {
        let old = [summary()]
        XCTAssertEqual(ProjectPlaces.project(of: record("a"), among: old), "p1")
        XCTAssertNil(ProjectPlaces.project(of: record("a", workspace: "/src/other"), among: old))
        XCTAssertNil(ProjectPlaces.project(of: record("a", extra: ["executor": "box"]), among: old), "an executor's workspace is a name")
        XCTAssertNil(ProjectPlaces.project(of: record("r", extra: ["standing": ["kind": "router", "project": "p1"]]), among: old))
    }

    func testWithMembersKeptOnlyTheDaemonsWordPlacesASession() {
        let new = [summary(extra: ["session_count": 1])]
        XCTAssertNil(ProjectPlaces.project(of: record("a"), among: new), "a session a person kept out stays out")
        XCTAssertEqual(ProjectPlaces.project(of: member("a", of: "p1", workspace: "/elsewhere"), among: new), "p1")
        XCTAssertNil(ProjectPlaces.project(of: member("a", of: "gone"), among: new))
    }

    // MARK: Work

    func testWorkIsGroupedByWhoseMoveItIs() {
        let state = project([
            ticket("ask", "person/answer"), ticket("read", "person/review"), ticket("run", "working"), ticket("wait", "queued"),
            ticket("done", "ended/closed"), ticket("odd", "sideways"), ticket("new", "person/novel"),
        ])
        let sections = work(state, [record("s"), record("z", state: ["state": "saved"])], [activity("s", "working")])
        let ids = Dictionary(uniqueKeysWithValues: sections.map { ($0.group, Set($0.items.map(\.id))) })
        XCTAssertEqual(sections.map(\.group), ProjectWorkGroup.allCases)
        XCTAssertEqual(ids[.needsYou], ["ticket/ask", "ticket/new"], "an unknown person/ stage still needs a person")
        XCTAssertEqual(ids[.toReview], ["ticket/read"])
        XCTAssertEqual(ids[.working], ["ticket/run", "ticket/wait", "session/s"])
        XCTAssertEqual(ids[.idle], ["ticket/odd"])
        XCTAssertEqual(ids[.saved], ["session/z"])
        XCTAssertEqual(ids[.ended], ["ticket/done"])
    }

    func testAWaitingWorkerOrRouterOpensItsSession() {
        let state = project([ticket("run", "working", session: "w"), ticket("ask", "person/answer", session: "w2")])
        let first = work(state, [], needing: ["w", "w2", "router"]).first
        XCTAssertEqual(first?.group, .needsYou)
        XCTAssertEqual(
            first.map { Set($0.items.map(\.target)) }, [.session("w"), .ticket("ask"), .session("router")],
            "an approval is decided in the session, and a ticket's own question in the ticket"
        )
        XCTAssertEqual(work(project(), [], needing: []), [], "a router that waits on nothing is no row")
    }

    func testASessionTheBoardListsNeedsYouWhateverItsActivitySays() {
        let sections = work(project(), [record("s")], [activity("s", "idle")], needing: ["s"])
        XCTAssertEqual(sections.map(\.group), [.needsYou])
    }

    func testRowsAreNewestFirstAndSayTheLatestWord() {
        let sessions = [record("a", created: 1), record("b", created: 2)]
        let items = work(project(), sessions, [activity("a", "idle", message: "Done.\nAll tests pass.", at: 9_000)]).flatMap(\.items)
        XCTAssertEqual(items.map(\.id), ["session/a", "session/b"], "activity after creation moves a session up")
        XCTAssertFalse(items[0].detail.contains("\n"))
        XCTAssertTrue(items[0].detail.hasPrefix("Done."))
        XCTAssertEqual(items[1].detail, "")
    }

    func testACreateInFlightIsNotWork() {
        XCTAssertEqual(work(project(), [record("s", state: ["state": "reserved"])]), [])
        let failed = work(project(), [record("s", state: ["state": "reserved", "failure": ["reason": "no space"]])])
        XCTAssertEqual(failed.flatMap(\.items).map(\.detail), ["failed to start: no space"])
    }

    // MARK: The page

    func testTheMiddleIsTheTicketThenTheConversationThenTheWelcome() {
        let running = record("r", extra: ["standing": ["kind": "router", "project": "p1"]])
        let saved = record("r", state: ["state": "saved"], extra: ["standing": ["kind": "router", "project": "p1"]])
        let page = ProjectSelection.project("p1")
        XCTAssertEqual(ProjectPlaces.middle(selection: .ticket(project: "p1", ticket: "t"), talk: .entries, router: running, hasWords: true), .ticket("t"))
        XCTAssertEqual(ProjectPlaces.middle(selection: page, talk: .unserved, router: running, hasWords: true), .transcript)
        XCTAssertEqual(ProjectPlaces.middle(selection: page, talk: .entries, router: running, hasWords: true), .talk)
        XCTAssertEqual(ProjectPlaces.middle(selection: page, talk: .empty, router: running, hasWords: true), .welcome(savedRouter: nil))
        XCTAssertEqual(ProjectPlaces.middle(selection: page, talk: .unread(problem: "no"), router: running, hasWords: false), .reading(problem: "no"))
        XCTAssertEqual(ProjectPlaces.middle(selection: page, talk: .unserved, router: running, hasWords: false), .welcome(savedRouter: nil))
        XCTAssertEqual(ProjectPlaces.middle(selection: page, talk: .unserved, router: saved, hasWords: false), .welcome(savedRouter: "r"))
        XCTAssertEqual(ProjectPlaces.lane(router: running, talk: .unserved), "r")
        XCTAssertNil(ProjectPlaces.lane(router: running, talk: .entries), "the conversation is read without the router's session")
        XCTAssertNil(ProjectPlaces.lane(router: saved, talk: .unserved), "opening a saved router takes a slot, which is the owner's choice")
    }

    // MARK: Cards

    func testACardCountsWhatThePageLists() {
        let state = project([ticket("ask", "person/answer"), ticket("read", "person/check"), ticket("run", "working", session: "w")])
        let sections = work(state, [record("s"), record("t")], [activity("s", "working")], needing: ["w", "router"])
        let card = ProjectPlaces.card(state, work: sections)
        XCTAssertEqual(card.needing, 3, "work to read is not what the inbox's badge counts")
        XCTAssertEqual(card.reviewing, 1)
        XCTAssertEqual(card.waiting, "3 need you \u{00B7} 1 to review")
        XCTAssertEqual(card.working, 1)
        XCTAssertEqual(card.sessions, 2, "neither the router nor a worker is one of the owner's sessions")
        XCTAssertEqual(card.words, "1 to review \u{00B7} 1 working \u{00B7} 3 tickets \u{00B7} 2 sessions")
    }

    func testACardCountsWaitingTicketsTheBoardDidNotCarry() {
        let past = project([ticket("ask", "person/answer")], total: 30, extra: ["needs_person": 4])
        XCTAssertEqual(ProjectPlaces.card(past, work: work(past, [])).needing, 4)
        let unread = ProjectState(summary: summary(extra: ["needs_person": 2]), page: nil)
        XCTAssertEqual(ProjectPlaces.card(unread, work: work(unread, [])).needing, 2)

        let mixed = project(
            [ticket("ask", "person/answer"), ticket("read", "person/check")], total: 30,
            extra: ["counts": ["person/answer": 2, "person/check": 3, "working": 4]]
        )
        let card = ProjectPlaces.card(mixed, work: work(mixed, []))
        XCTAssertEqual([card.needing, card.reviewing], [2, 3], "each ticket past the board counts in its own lane")
    }

    func testACardOfEndedWorkDoesNotReadAsUnused() {
        let done = project([ticket("a", "ended/closed"), ticket("b", "ended/closed")])
        XCTAssertEqual(ProjectPlaces.card(done, work: work(done, [])).words, "2 tickets")
        XCTAssertEqual(ProjectPlaces.card(project(), work: []).words, "No work yet")
        XCTAssertEqual(ProjectPlaces.card(project(), work: []).waiting, "Nothing needs you")
    }

    func testCardsAreInOrderOfActivity() {
        func card(_ id: String, _ name: String, _ last: Int?, needing: Int = 0) -> ProjectCard {
            ProjectCard(id: id, name: name, about: "the \(name) work", needing: needing, reviewing: 0, working: 0, tickets: 0, sessions: 1, lastMs: last)
        }
        let cards = [card("1", "zed", nil, needing: 5), card("2", "Beta", 1), card("3", "alpha", 1), card("4", "new", 2)]
        XCTAssertEqual(ProjectPlaces.ordered(cards).map(\.id), ["4", "3", "2", "1"])
    }

    // MARK: Sidebar

    func testProjectsHeadTheSidebarAndLooseSessionsFollowByFolder() {
        let cards = [("p2", "zed"), ("p1", "Loom")].map {
            ProjectCard(id: $0.0, name: $0.1, about: "", needing: $0.0 == "p1" ? 2 : 0, reviewing: 0, working: 0, tickets: 0, sessions: 0, lastMs: nil)
        }
        func sections(filter: String? = nil) -> [SidebarSection] {
            SidebarRows.sections(
                [record("in", created: 1), record("in2", created: 2), record("out", workspace: "/a/Loom")], activity: [:], grouping: .project,
                machine: { _ in "m" }, machineFilter: filter, projects: cards, projectOf: { $0.workspace == "/src/loom" ? "p1" : nil }
            )
        }
        let all = sections()
        XCTAssertEqual(all.map(\.title), ["Loom", "zed", "Loom"])
        XCTAssertEqual(all.map(\.project), ["p1", "p2", nil])
        XCTAssertEqual(all.map(\.needing), [2, 0, 0])
        XCTAssertEqual(all[0].rows.map(\.id), ["in2", "in"])
        XCTAssertEqual(Set(all.map(\.id)).count, 3, "a project and a folder of one name are two headings")
        XCTAssertEqual(sections(filter: "m").map(\.project), ["p1", nil], "a filter leaves out a project with no session there")
    }
}
