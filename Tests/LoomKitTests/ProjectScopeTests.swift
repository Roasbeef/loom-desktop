import XCTest
import LoomKit
import MissionKit

final class ProjectScopeTests: XCTestCase {
    private let here = ProjectScope.local
    private let one = ProjectScope(connection: "one")
    private let two = ProjectScope(connection: "two")

    private func isRefused(_ run: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try run(), line: line) { error in
            guard case LoomError.server(code: "not_found", _, _) = error else { return XCTFail("\(error)", line: line) }
        }
    }

    func testOneWireIdIsThreeProjectsOnThreeDaemons() {
        XCTAssertEqual(Set([here, one, two].map { $0.id("p-1") }).count, 3)
        XCTAssertEqual(here.id("p-1"), "p-1")
    }

    func testAnIdGoesBackToItsOwnDaemonAndToNoOther() throws {
        let all = [here, one, two]
        for holder in all {
            for asked in all {
                let id = holder.id("p-1")
                if holder == asked {
                    XCTAssertEqual(try asked.wire(id), "p-1")
                } else {
                    isRefused { _ = try asked.wire(id) }
                    isRefused { _ = try asked.sent(["project": .string(id), "text": "hello"]) }
                }
            }
        }
    }

    func testACommandCarriesTheDaemonsOwnIdAndNothingElseChanges() throws {
        XCTAssertEqual(
            try one.sent(["project": "one/p-1", "text": "one/p-1", "changes": [["project": "one/p-1"]]]),
            ["project": "p-1", "text": "one/p-1", "changes": [["project": "one/p-1"]]]
        )
        XCTAssertEqual(try one.sent(["after": ""]), ["after": ""])
    }

    func testEachReplyNamesTheProjectAsTheAppDoes() {
        XCTAssertEqual(
            one.received(["projects": [["id": "p-1", "name": "p-1"]]], to: "projects.list"),
            ["projects": [["id": "one/p-1", "name": "p-1"]]]
        )
        for command in ["projects.get", "projects.update", "projects.archive", "projects.restore"] {
            XCTAssertEqual(one.received(["id": "p-1", "revision": 1], to: command), ["id": "one/p-1", "revision": 1])
        }

        // The id of a ticket or a reminder is not a project's.
        XCTAssertEqual(
            one.received(["project": "p-1", "id": "t-1", "tickets": [["id": "t-1"]]], to: "projects.board"),
            ["project": "one/p-1", "id": "t-1", "tickets": [["id": "t-1"]]]
        )
        XCTAssertEqual(one.received(["project": "p-1"], to: "models.list"), ["project": "p-1"])
    }

    func testASessionNamesItsProjectAsTheListDoes() throws {
        let worker: JSONValue = ["session_id": "s", "standing": ["kind": "worker", "project": "p-1", "ticket": "t"]]
        let member: JSONValue = ["session_id": "m", "project": "p-1"]
        let listed = one.received(["sessions": [worker, member]], to: "sessions.list")["sessions"]?.array ?? []
        let records = listed.compactMap(SessionRecord.init)
        XCTAssertEqual(records.first?.standing, .worker(project: "one/p-1", ticket: "t"))
        XCTAssertEqual(records.last?.membership, "one/p-1")

        let summary = try XCTUnwrap(ProjectSummary(["id": .string(one.id("p-1")), "session_count": 1]))
        XCTAssertEqual(ProjectPlaces.project(of: try XCTUnwrap(records.last), among: [summary]), "one/p-1")

        XCTAssertEqual(SessionRecord(one.received(member, to: "sessions.create"))?.membership, "one/p-1")
        let elsewhere = one.received(["orchestrators": [["name": "o", "sessions": [member]]]], to: "sessions.elsewhere")
        XCTAssertEqual(elsewhere["orchestrators"]?.array?.first?["sessions"]?.array?.first?["project"], "one/p-1")
    }

    func testTheLocalDaemonsFramesAreUntouched() throws {
        let body: JSONValue = ["project": "p-1", "sessions": [["project": "p-1"]], "projects": [["id": "p-1"]]]
        for command in ["projects.list", "projects.board", "sessions.list"] {
            XCTAssertEqual(here.received(body, to: command), body)
        }
        XCTAssertEqual(try here.sent(body), body)
    }

    /// A saved connection is named by a UUID, and the id it makes still decodes.
    func testAConnectionsIdFitsTheListsBound() {
        let scope = ProjectScope(connection: UUID().uuidString)
        XCTAssertNotNil(ProjectSummary(["id": .string(scope.id(String(repeating: "p", count: 64)))]))
    }

    // MARK: Names

    private func project(_ id: String, _ fields: [String: JSONValue]) -> ProjectState {
        ProjectState(summary: ProjectSummary(.object(fields.merging(["id": .string(id)]) { $1 }))!, page: nil)
    }

    func testOneNameOnTwoMachinesSaysWhichMachine() {
        let folder: [String: JSONValue] = ["workspace": "/work/project"]
        let merged = ProjectState.merged([
            ("laptop", [project("p-1", folder), project("p-2", ["name": "loom"])]),
            ("server", [project("one/p-1", folder)]),
        ])
        XCTAssertEqual(merged.map(\.summary.name), ["project on laptop", "loom", "project on server"])
        XCTAssertEqual(merged.map(\.id), ["p-1", "p-2", "one/p-1"])
    }

    func testANameUsedTwiceOnOneMachineIsLeftAlone() {
        let twins = [project("p-1", ["name": "loom"]), project("p-2", ["name": "Loom"])]
        XCTAssertEqual(ProjectState.merged([("laptop", twins)]).map(\.summary.name), ["loom", "Loom"])
    }

    /// A message that names the machine goes to the project there, and one that does not is a question.
    func testAMessageNamesAProjectByItsMachine() {
        let merged = ProjectState.merged([
            ("laptop", [project("p-1", ["name": "loom"])]), ("server", [project("one/p-1", ["name": "loom"])]),
        ])
        let book = AddressBook(merged, resident: [])
        XCTAssertEqual(AddressRule.resolve("tell loom on server to stop", book: book).recipient, .project("one/p-1"))
        XCTAssertNil(AddressRule.resolve("tell loom to stop", book: book).recipient)
    }
}
