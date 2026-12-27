import XCTest
@testable import LoomKit
@testable import MissionKit

/// A ticket drawn as a thread (`MissionKit/ProjectThreadRule.swift`).
final class ProjectThreadRuleTests: XCTestCase {
    private func ticket(_ stage: String, session: String? = "w", extra: [String: JSONValue] = [:]) -> ProjectTicket {
        var fields: [String: JSONValue] = ["id": "t", "title": "Fix it", "stage": .string(stage)]
        if let session { fields["session"] = .string(session) }
        fields.merge(extra) { _, new in new }
        return ProjectTicket(.object(fields))!
    }

    private func file(_ path: String, change: String = "added", lines: [String], added: Int? = nil) -> JSONValue {
        [
            "path": .string(path), "change": .string(change), "section": "docs", "content": "text",
            "added": .int(Int64(added ?? lines.count)), "removed": 0, "hunks_omitted": 0, "extent": "whole",
            "hunks": [["header": "@@", "omitted": 0, "shortened": 0, "lines": .array(lines.map { ["k": "+", "t": .string($0)] })]],
        ]
    }

    private func review(_ files: [JSONValue]) -> ReviewRead {
        ReviewRead([
            "observed_at_ms": 1, "repository": "head", "extent": "whole", "omitted": 0, "files": .array(files),
            "stat": ["files": .int(Int64(files.count)), "added": 1, "removed": 0],
        ])!
    }

    private let resident = SessionRecord(["session_id": "w", "workspace": "/w", "name": "w", "created_at": 1, "status": ["state": "resident", "incarnation": "i"]])!.state
    private let saved = SessionRecord(["session_id": "w", "workspace": "/w", "name": "w", "created_at": 1, "status": ["state": "saved"]])!.state

    func testAnOpenQuestionIsAnsweredBeforeTheWorkerIsWrittenTo() {
        let asking = ticket("person/answer", extra: ["question": ["seq": 9, "text": "Which?", "options": []], "actions": ["answer"]])
        XCTAssertEqual(ProjectThreadRule.reply(asking, state: resident), .answer(seq: 9))
        XCTAssertEqual(ProjectThreadRule.reply(asking, state: nil), .answer(seq: 9), "an answer waits for the next worker")
        XCTAssertFalse(ProjectThreadRule.showsCard(asking), "the question's own card asks for it")
        XCTAssertEqual(ProjectThreadRule.reply(ticket("working"), state: resident), .chat(session: "w"))
    }

    func testAThreadThatTakesNoReplySaysWhy() {
        for (each, state) in [
            (ticket("ended/closed"), resident), (ticket("ended/stopped"), resident), (ticket("queued", session: nil), nil), (ticket("idle"), saved),
        ] {
            guard case .closed(let words) = ProjectThreadRule.reply(each, state: state) else { return XCTFail("\(each.stage) takes a reply") }
            XCTAssertFalse(words.isEmpty)
        }
        guard case .closed(let stopped) = ProjectThreadRule.reply(ticket("ended/stopped"), state: nil) else { return XCTFail("stopped") }
        XCTAssertTrue(stopped.contains("can't be reopened"), "a stop is final")
    }

    func testTheCardSaysWhatTheTicketWaitsFor() {
        XCTAssertTrue(ProjectThreadRule.showsCard(ticket("person/review")))
        XCTAssertFalse(ProjectThreadRule.showsCard(ticket("working")))
        XCTAssertEqual(ProjectThreadRule.cardWords(ticket("person/check", extra: ["check": ["commit": "c", "outcome": "failed", "cause": "test"]])), "The check failed (test).")
        XCTAssertEqual(ProjectThreadRule.cardWords(ticket("person/review", extra: ["review": "Publishing is off."])), "Publishing is off.")
        XCTAssertEqual(ProjectThreadRule.cardWords(ticket("person/failed", extra: ["failure": "No slot."])), "No slot.")
        XCTAssertTrue(ProjectThreadRule.cardWords(ticket("person/blocked")).hasPrefix("Waiting for you"))
    }

    func testTheFirstAskOfAnotherThreadIsDocked() {
        func row(_ id: String, _ stage: String, session: String, asks: Bool = false) -> JSONValue {
            var fields: [String: JSONValue] = ["id": .string(id), "stage": .string(stage), "session": .string(session)]
            if asks { fields["question"] = ["seq": 1, "text": "Which?", "options": ["a"]]; fields["actions"] = ["answer"] }
            return .object(fields)
        }
        let page = ProjectPage(["project": "p", "revision": 1, "total": 3, "tickets": [
            row("run", "working", session: "w1"), row("ask", "person/answer", session: "w2", asks: true), row("read", "person/review", session: "w3"),
        ]])
        let first = ProjectThreadRule.docked(page, needing: ["w1"], open: nil)
        XCTAssertEqual(first?.ticket.id, "ask")
        XCTAssertEqual(first?.more, 1)
        XCTAssertEqual(ProjectThreadRule.docked(page, needing: ["w1"], open: "ask")?.ask, .approval(session: "w1"), "an open thread draws its own")
        XCTAssertNil(ProjectThreadRule.docked(page, needing: [], open: "ask"), "work to read asks nothing that can be settled here")
        XCTAssertNil(ProjectThreadRule.docked(nil, needing: ["w1"], open: nil))
    }

    func testANewMarkdownFileIsADocument() throws {
        let read = review([
            file("docs/plan.md", lines: ["# Plan", "", "Ship it."]), file("src/a.swift", lines: ["let a = 1"]),
            file("README.md", change: "modified", lines: ["one line"]), file("long.MD", lines: ["# Long"], added: 90),
        ])
        let documents = ProjectThreadRule.documents(read)
        XCTAssertEqual(documents.map(\.path), ["docs/plan.md", "long.MD"], "a changed file is read as its changes")
        XCTAssertEqual(documents.first?.text, "# Plan\n\nShip it.")
        XCTAssertEqual(documents.map(\.missing), [0, 89], "a file the daemon cut says how much is not here")
        XCTAssertEqual(documents.first?.name, "plan.md")
        XCTAssertEqual(ProjectThreadRule.documents(nil), [])
        XCTAssertEqual(ProjectThreadRule.changeWords(read), "4 files")
        XCTAssertNil(ProjectThreadRule.changeWords(review([])))
    }

    func testASearchKeepsTheThreadsThatHoldEveryWord() {
        func item(_ id: String, _ title: String, _ detail: String, _ group: ProjectWorkGroup) -> ProjectWorkItem {
            ProjectWorkItem(id: id, title: title, detail: detail, group: group, target: .ticket(id), atMs: nil)
        }
        let work = [
            ProjectWorkSection(group: .needsYou, items: [item("a", "Fix the retry loop", "person/answer", .needsYou)]),
            ProjectWorkSection(group: .ended, items: [item("b", "Retry log", "ended/closed", .ended), item("c", "Docs", "", .ended)]),
        ]
        XCTAssertEqual(ProjectThreadRule.found(work, query: "  "), work)
        XCTAssertEqual(ProjectThreadRule.found(work, query: "RETRY").flatMap(\.items).map(\.id), ["a", "b"])
        XCTAssertEqual(ProjectThreadRule.found(work, query: "retry answer").flatMap(\.items).map(\.id), ["a"])
        XCTAssertEqual(ProjectThreadRule.found(work, query: "zebra"), [])
    }
}
