import XCTest
import LoomCore
import LoomKit
import LoomShell

/// Two real `DaemonHost`s over two fake daemons whose projects have the same id, as two machines
/// that keep their project in the same folder do.
@MainActor
final class ProjectScopeHostTests: XCTestCase {
    @MainActor
    private struct Machine {
        let time = VirtualClock()
        let socket: FakeControlSocket
        let link: DaemonHost
        let control: ControlClient

        init(_ scope: ProjectScope, name: String) async {
            var daemon = FakeControl()
            daemon.projects.projects = [.init(id: "p", words: ProjectWords(name: name))]
            daemon.projects.members = ["s": "p"]
            daemon.sessions = [.init(id: "s", resident: false, approvals: 0, createdAt: 1)]
            let socket = FakeControlSocket(daemon: daemon)
            self.socket = socket
            link = DaemonHost(clock: time.clock, scope: scope) {
                socket.greet()
                return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
            }
            control = ControlClient(exchange: link)
            await link.start()
            await time.settle()
        }
    }

    func testAPostReachesOnlyTheMachineThatHoldsTheProject() async throws {
        let one = await Machine(ProjectScope(connection: "one"), name: "first")
        let two = await Machine(ProjectScope(connection: "two"), name: "second")
        let listedOne = try await one.control.projects()
        let listedTwo = try await two.control.projects()
        let first = try XCTUnwrap(listedOne.first), second = try XCTUnwrap(listedTwo.first)
        XCTAssertNotEqual(first.id, second.id)

        _ = try await two.control.postToProject(second.id, requestID: "r1", text: "for the second")
        XCTAssertEqual(two.socket.state.posts, ["r1": "for the second"])
        XCTAssertEqual(one.socket.state.posts, [:])

        // The wrong connection refuses it and writes nothing.
        do {
            _ = try await one.control.postToProject(second.id, requestID: "r2", text: "for the second")
            XCTFail("a project of another machine was accepted")
        } catch LoomError.server(let code, _, _) {
            XCTAssertEqual(code, "not_found")
        }
        XCTAssertEqual(one.socket.state.posts, [:])

        // A change reads back under the id it was asked for.
        let record = try await two.control.updateProject(second.id, revision: 0, changes: [.name: "renamed"])
        XCTAssertEqual(record.id, second.id)
        XCTAssertEqual(one.socket.state.projects.projects.first?.words.name, "first")
    }

    func testTheCatalogueNamesAMembersProjectAsTheListDoes() async throws {
        let machine = await Machine(ProjectScope(connection: "one"), name: "first")
        let projects = try await machine.control.projects()
        for await output in machine.link.outputs {
            guard case .catalogue(let snapshot) = output else { continue }
            XCTAssertEqual(snapshot.sessions.map(\.membership), [projects.first?.id])
            return
        }
    }
}
