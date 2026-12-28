import XCTest
@testable import LoomKit
import MissionKit

final class ProjectRemarkRuleTests: XCTestCase {
    private let project = ProjectSummary(["id": "p", "name": "loom"])!
    private func ticket(_ stage: String, question: JSONValue = .null) -> ProjectTicket {
        ProjectTicket(["id": "t1", "title": "Fix retries", "stage": .string(stage), "session": "s1", "question": question])!
    }

    func testACommentGoesToAThreadThatTakesMessages() {
        let subject = RemarkSubject(name: "plan.md", ticket: "t1", version: nil)
        let resident = SessionState.resident(incarnation: "i1")
        func recipient(_ ticket: ProjectTicket?, _ state: SessionState?, _ subject: RemarkSubject) -> (to: Recipient, name: String) {
            ProjectRemarkRule.recipient(subject, project: project, tickets: ticket.map { [$0] } ?? []) { _ in state }
        }
        let told = recipient(ticket("working"), resident, subject)
        XCTAssertEqual(told.to, .worker(project: "p", ticket: "t1", session: "s1"))
        XCTAssertEqual(told.name, "Fix retries")

        // A thread that ended, one whose worker is saved, one the board does not list, and a
        // document of the owner's own all go to the project.
        for (found, state, on) in [
            (ticket("ended/landed"), resident as SessionState?, subject), (ticket("working"), nil, subject), (nil, resident, subject),
            (ticket("working"), resident, RemarkSubject(name: "plan.md", ticket: nil, version: 1)),
        ] {
            XCTAssertEqual(recipient(found, state, on).to, .project("p"))
        }
        XCTAssertEqual(recipient(nil, nil, subject).name, "loom")
    }

    func testAPassageIsQuotedWithoutItsBlankLines() {
        XCTAssertEqual(ProjectRemarkRule.quote("  One \n\n\u{2029}\u{2022}\tTwo\r\n"), "One\n\u{2022} Two")
        XCTAssertNil(ProjectRemarkRule.quote(" \n\t"))
        let long = String(repeating: "x", count: ProjectRemarkRule.quoteLimit + 1)
        XCTAssertEqual(ProjectRemarkRule.quote(long)?.count, ProjectRemarkRule.quoteLimit + 1)
        XCTAssertEqual(ProjectRemarkRule.quote(long)?.last, "\u{2026}")
    }
}
