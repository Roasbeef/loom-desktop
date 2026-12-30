import XCTest
import LoomKit
import MissionKit

final class ProjectRulingTests: XCTestCase {
    private func page(_ fields: [String: JSONValue]) -> ProjectPage {
        var body: [String: JSONValue] = ["project": "p", "revision": 1, "tickets": []]
        body.merge(fields) { _, new in new }
        return ProjectPage(.object(body))!
    }

    private func held(_ to: String, _ purpose: String) -> ProjectHeld {
        page(["held": [["key": "k", "to": .string(to), "purpose": .string(purpose), "text": "t"]]]).held[0]
    }

    func testAStartIsNotWordedAsAReply() {
        XCTAssertEqual(ProjectRulingRule.heading(held("room/ada", "new thread")), "Opens a thread on room for ada")
        XCTAssertEqual(ProjectRulingRule.heading(held("room/bot", "hand-off")), "Hands work to bot on room")
        XCTAssertEqual(ProjectRulingRule.heading(held("room/t1", "clarify")), "Asks a question on room/t1")
        XCTAssertEqual(ProjectRulingRule.heading(held("#12", "later")), "Replies on #12")
        XCTAssertFalse(ProjectRulingRule.sending(held("room/ada", "new thread")).contains("brought"))
        XCTAssertTrue(ProjectRulingRule.sending(held("#12", "answer")).contains("GitHub"))
    }

    func testAProposalWithNoValueIsLeftOutAndAValueIsNotCut() {
        let long = String(repeating: "x", count: 5000)
        let found = page(["proposals": [["id": "s-1", "setting": "check", "value": .string(long)], ["id": "s-2", "setting": "setup"]]]).proposals
        XCTAssertEqual(found.map(\.id), ["s-1"])
        XCTAssertEqual(found[0].value.count, 5000)
        XCTAssertEqual(ProjectRulingRule.changeWords(found[0]), "Set check, which has no value now")
    }

    func testAReminderSaysWhenAndWho() {
        let found = page(["reminders": [
            ["id": "r1", "text": "read CI", "by": "owner", "in_minutes": 90, "every_ms": 86_400_000],
            ["id": "r2", "text": "look", "in_minutes": 180],
        ]]).reminders
        XCTAssertEqual(ProjectRulingRule.when(found[0]), "In 90 minutes, then every 24 hours, set by you")
        XCTAssertEqual(ProjectRulingRule.when(found[1]), "In 3 hours, set by the router")
    }

    func testABoardFromAnOlderDaemonHoldsNone() {
        let empty = page([:])
        XCTAssertTrue(empty.held.isEmpty && empty.proposals.isEmpty && empty.reminders.isEmpty)
    }
}
