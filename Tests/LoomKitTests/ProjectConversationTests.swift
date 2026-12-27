import XCTest
@testable import LoomKit
import MissionKit

final class ProjectConversationTests: XCTestCase {
    /// The example of loom's protocol-change/139.
    private let page: JSONValue = [
        "project": "p1", "revision": 91, "next": 41,
        "entries": [
            ["kind": "post", "seq": 41, "at_ms": 1_767_312_000_000, "trigger": "r-7", "outcome": "answered", "ticket": .null,
             "text": "what is left?", "truncated": .bool(false)],
            ["kind": "answer", "seq": 43, "at_ms": 1_767_312_009_000, "trigger": "r-7", "text": "One ticket.", "truncated": .bool(true)],
            ["kind": "ticket", "seq": 88, "at_ms": 1_767_312_600_000, "ticket": "t-r-5", "title": "Fix the sweep",
             "change": "needs_person", "stage": "person/review"],
        ],
    ]

    func testAPageIsRead() throws {
        let read = try XCTUnwrap(ProjectTalkPage(page))
        XCTAssertEqual(read.revision, 91)
        XCTAssertEqual(read.next, 41)
        XCTAssertEqual(read.unreadable, 0)
        XCTAssertEqual(read.entries.map(\.kind), [
            .post(trigger: "r-7", text: "what is left?", isCut: false, outcome: .answered, ticket: nil),
            .answer(trigger: "r-7", text: "One ticket.", isCut: true),
            .ticket(id: "t-r-5", title: "Fix the sweep", hasEnded: false, stage: ProjectStage(word: "person/review")),
        ])
    }

    func testAWaitingRequestSaysHowLong() {
        XCTAssertEqual(ProjectTalkRule.waitingWords(since: 1_000, now: 14_900), "Waiting for the router \u{00B7} 13s")
        XCTAssertEqual(ProjectTalkRule.waitingWords(since: 0, now: 125_000), "Waiting for the router \u{00B7} 2m 5s")
        XCTAssertEqual(ProjectTalkRule.waitingWords(since: 0, now: 3_720_000), "Waiting for the router \u{00B7} 1h 2m")
        XCTAssertEqual(ProjectTalkRule.waitingWords(since: 9_000, now: 1_000), "Waiting for the router", "the clocks disagree")
        XCTAssertEqual(ProjectTalkRule.waitingWords(since: nil, now: 1), "Waiting for the router")
        XCTAssertEqual((0..<4).map(ProjectTalkRule.letter), ["A", "B", "C", "D"])
    }

    private func message(asks: Bool, open: Bool, options: [JSONValue]) throws -> ProjectTalkMessage {
        let entry = try XCTUnwrap(ProjectTalkEntry([
            "kind": "message", "seq": 93, "at_ms": 5, "id": "say-93", "ticket": .null, "title": .null,
            "asks": .bool(asks), "open": .bool(open), "options": .array(options), "text": "Ship it?", "truncated": .bool(false),
        ]))
        XCTAssertEqual(entry.id, "93/message/say-93")
        guard case .message(let message) = entry.kind else { throw LoomError.protocolViolation("the entry is no message") }
        return message
    }

    func testAMessageOfTheRoutersSaysWhetherItWaits() throws {
        let asked = try message(asks: true, open: true, options: ["Ship it", 7, "Wait"])
        XCTAssertEqual(asked.want, .answer)
        XCTAssertEqual(asked.options, ["Ship it", "Wait"])
        XCTAssertNil(asked.ticket)
        XCTAssertEqual(try message(asks: true, open: false, options: ["Yes"]).want, .noLonger)
        XCTAssertEqual(try message(asks: false, open: false, options: []).want, .nothing)
        XCTAssertNil(ProjectTalkEntry(["kind": "message", "seq": 1, "text": "x"]), "a message with no id names nothing")
    }

    func testOnlyAnOpenQuestionOffersItsAnswers() throws {
        XCTAssertEqual(ProjectTalkRule.answers(try message(asks: true, open: true, options: ["Ship it", "Wait"])), ["Ship it", "Wait"])
        XCTAssertEqual(ProjectTalkRule.answers(try message(asks: true, open: false, options: ["Yes"])), [])
        XCTAssertEqual(ProjectTalkRule.answers(try message(asks: false, open: false, options: ["Yes"])), [])
    }

    func testTheNewLineSkipsWhatThePersonWrote() throws {
        let entries = try XCTUnwrap(ProjectTalkPage(page)).entries
        XCTAssertEqual(ProjectTalkRule.firstNew(in: entries, since: 1_767_311_000_000), "43/answer/r-7")
        XCTAssertEqual(ProjectTalkRule.firstNew(in: entries, since: 1_767_312_009_000), "88/ticket/t-r-5")
        XCTAssertNil(ProjectTalkRule.firstNew(in: entries, since: 1_767_312_600_000))
        XCTAssertNil(ProjectTalkRule.firstNew(in: Array(entries.dropFirst()), since: 0), "a line above everything says nothing")
    }

    func testWhatAThreadMadeGoesUnderTheLastWordOnIt() throws {
        let entries = try [
            ["kind": "post", "seq": 1, "at_ms": 1, "trigger": "r-1", "outcome": "ticket", "ticket": "t1", "text": "a", "truncated": .bool(false)],
            ["kind": "post", "seq": 2, "at_ms": 2, "trigger": "r-2", "outcome": "ticket", "ticket": "t2", "text": "b", "truncated": .bool(false)],
            ["kind": "ticket", "seq": 3, "at_ms": 3, "ticket": "t1", "title": "A", "change": "needs_person", "stage": "person/review"],
        ].map { (value: JSONValue) in try XCTUnwrap(ProjectTalkEntry(value)) }
        XCTAssertEqual(ProjectTalkRule.lastWords(entries), [entries[1].id: "t2", entries[2].id: "t1"])
    }

    func testOnlyARequestTheDaemonTakesBackIsOfferedAgain() {
        XCTAssertEqual(ProjectTalkRule.again(.answered), .asWork)
        XCTAssertEqual(ProjectTalkRule.again(.ignored), .offer)
        XCTAssertEqual(ProjectTalkRule.again(.unrouted), .offer)
        for outcome in [ProjectPostOutcome.waiting, .ticket, .stopped, .unknown("parked")] {
            XCTAssertNil(ProjectTalkRule.again(outcome))
        }
        XCTAssertEqual(ProjectTalkRule.outcomeWords(.unknown("parked")), "parked")
        XCTAssertNil(ProjectTalkRule.outcomeWords(.answered))
    }

    func testWhatThisBuildDoesNotKnowIsLeftOutAndCounted() throws {
        let read = try XCTUnwrap(ProjectTalkPage([
            "project": "p1", "revision": 1, "next": .null,
            "entries": [["kind": "poll", "seq": 1], ["kind": "post", "seq": 2, "trigger": "r", "text": "x", "outcome": "parked"]],
        ]))
        XCTAssertNil(read.next)
        XCTAssertEqual(read.unreadable, 1)
        XCTAssertEqual(read.entries.map(\.kind), [.post(trigger: "r", text: "x", isCut: false, outcome: .unknown("parked"), ticket: nil)])
        XCTAssertNil(ProjectTalkPage(["project": "p1", "entries": []]), "a page with no revision cannot say when it is old")
    }
}
