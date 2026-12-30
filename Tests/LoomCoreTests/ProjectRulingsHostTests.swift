import XCTest
import LoomCore
import LoomKit
import LoomShell

/// The app's real `ProjectRulingsHost` over a real `ControlClient` and a fake control socket.
/// The simulation drives `ProjectRulings` itself.
@MainActor
final class ProjectRulingsHostTests: XCTestCase {
    @MainActor
    private final class Seen {
        var reads = 0
    }

    @MainActor
    private struct Setup {
        let time = VirtualClock()
        let socket: FakeControlSocket
        let host = ProjectRulingsHost()
        let seen = Seen()
        let control: ControlClient

        init(reminders: [String]? = []) async {
            var daemon = FakeControl()
            daemon.projects.projects = [.init(id: "p", words: ProjectWords(name: "loom"))]
            daemon.projects.waiting = ["h1", "s1", "r1"]
            daemon.projects.reminders = reminders
            let socket = FakeControlSocket(daemon: daemon)
            self.socket = socket
            let link = DaemonHost(clock: time.clock) {
                socket.greet()
                return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
            }
            control = ControlClient(exchange: link)
            await link.start()
            await time.settle()
        }

        func send(_ event: ProjectRulings.Event, isConnected: Bool = true) {
            let seen = self.seen
            host.send(event, to: "p", through: .init(control: isConnected ? control : nil, readBoard: { seen.reads += 1 }))
        }

        func settled(_ item: ProjectRulings.Item) async {
            for _ in 0..<200 where host.rulings("p").isOut(item) { await time.settle() }
            await time.settle()
        }
    }

    private let all: Set<ProjectRulings.Item> = [.held("h1"), .proposal("s1"), .reminder("r1")]

    func testEachRulingReachesItsCommandAndHidesItsRow() async {
        let s = await Setup()
        s.send(.board(all))
        s.send(.rule(.held("h1"), .accept))
        s.send(.rule(.proposal("s1"), .reject))
        s.send(.rule(.reminder("r1"), .reject))
        for item in all { await s.settled(item) }
        XCTAssertEqual(s.socket.state.projects.ruled, ["h1": "send", "s1": "decline", "r1": "drop"])
        XCTAssertTrue(all.allSatisfy { !s.host.rulings("p").isShown($0) })
        XCTAssertEqual(s.seen.reads, 3)
    }

    func testARefusalKeepsTheRowAndSaysTheDaemonsWords() async {
        let s = await Setup()
        s.send(.board([.held("gone")]))
        s.send(.rule(.held("gone"), .accept))
        await s.settled(.held("gone"))
        XCTAssertTrue(s.host.rulings("p").isShown(.held("gone")))
        XCTAssertEqual(s.host.rulings("p").problem(.held("gone")), "nothing waits under that key")
    }

    func testRemindersAreReadToTheLastPage() async throws {
        let ids = (0..<45).map { "r\($0)" }
        let s = await Setup(reminders: ids)
        let found = try await s.control.projectReminders("p")
        XCTAssertEqual(found?.map(\.id), ids)
    }

    func testADaemonWithoutTheCommandListsNoRemindersOfItsOwn() async throws {
        let s = await Setup(reminders: nil)
        let found = try await s.control.projectReminders("p")
        XCTAssertNil(found)
    }

    func testWithNoDaemonNothingIsSent() async {
        let s = await Setup()
        s.send(.board(all))
        s.send(.rule(.held("h1"), .accept), isConnected: false)
        await s.settled(.held("h1"))
        XCTAssertEqual(s.host.rulings("p").problem(.held("h1")), ProjectRulings.notSentWords)
        XCTAssertEqual(s.socket.state.projects.ruled, [:])
    }
}
