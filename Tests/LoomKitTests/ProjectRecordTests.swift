import XCTest
@testable import LoomKit
import MissionKit

final class ProjectRecordTests: XCTestCase {
    /// The example of loom's protocol-change/138.
    private let record: JSONValue = [
        "id": "p-0123456789ab", "name": "loom", "description": "", "instructions": "Use\ttabs.\n\u{200B}", "revision": 3,
        "state": "archived", "running": .bool(false), "workspace": "/src/loom", "router_session": "0198", "created_ms": 1_767_312_000_000,
        "session_count": 1, "sessions": [["session": "0198", "added_ms": 1_767_312_000_000]],
    ]

    func testARecordKeepsItsTextExactly() {
        let read = ProjectRecord(record)
        XCTAssertEqual(read?.words.instructions, "Use\ttabs.\n\u{200B}", "an editor gives back what it was given")
        XCTAssertEqual(read?.revision, 3)
        XCTAssertEqual(read?.isArchived, true)
        XCTAssertNil(ProjectRecord(["id": "p", "name": "x"]), "a record with no revision cannot be written back")
    }

    func testOnlyADaemonThatSaysWhoReadsTheNoteKeepsOne() {
        XCTAssertEqual(ProjectRecord(record)?.fields, [.name, .description, .instructions])
        func reader(_ value: JSONValue) -> ProjectNoteReader? {
            ProjectRecord(["id": "p", "name": "x", "revision": 0, "routing_note": "Sweeps.", "decision_service": value])?.noteReader
        }
        XCTAssertEqual(reader(.null), .router)
        XCTAssertEqual(reader("hosted"), .hosted)
        XCTAssertEqual(reader("local"), .local)
        XCTAssertEqual(reader("elsewhere"), .unknown("elsewhere"))
        XCTAssertTrue(ProjectWording.routingNote(.hosted).contains("sent to Jev's service"))
        XCTAssertNotNil(ProjectWording.problem(.routingNote, String(repeating: "x", count: 501)))
    }

    func testOnlyARowThatSaysItIsArchivedIs() {
        XCTAssertEqual(ProjectSummary(record)?.isArchived, true)
        XCTAssertNil(ProjectSummary(["id": "p", "workspace": "/w"])?.isArchived, "an older daemon says neither")
        XCTAssertEqual(ProjectCreated(["project": "p", "state": "archived"])?.isArchived, true)
        XCTAssertNil(ProjectCreated(["project": "p"])?.isArchived)
    }

    func testATextTheDaemonWouldRefuseIsSaidInWords() {
        XCTAssertNil(ProjectWording.problem(.description, ""), "an empty description clears it")
        XCTAssertNotNil(ProjectWording.problem(.name, "  "))
        XCTAssertNil(ProjectWording.problem(.instructions, "a\r\n\tb"))
        XCTAssertNotNil(ProjectWording.problem(.instructions, "a\u{0C}b"))
        XCTAssertNotNil(ProjectWording.problem(.name, "a\tb"))

        // The bound is in bytes, as the daemon counts.
        XCTAssertNil(ProjectWording.problem(.name, String(repeating: "\u{e9}", count: 128)))
        XCTAssertNotNil(ProjectWording.problem(.name, String(repeating: "\u{e9}", count: 129)))
    }

    func testAClashNamesTheFields() {
        XCTAssertTrue(ProjectWording.clashWords([.name, .description, .instructions]).hasPrefix("The name, description and instructions changed"))
        XCTAssertTrue(ProjectWording.clashWords([.name]).hasPrefix("The name changed"))
    }
}
