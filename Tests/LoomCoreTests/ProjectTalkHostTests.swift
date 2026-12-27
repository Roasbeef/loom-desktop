import XCTest
import LoomCore
@testable import LoomKit
import LoomShell
import MissionKit

/// The app's real `ProjectTalkHost`, over a real `ControlClient` and `DaemonHost` and a fake
/// control socket. The simulation drives `ProjectTalk` itself; these tests drive the host that
/// sends its reads and tells an older daemon from a refusal.
@MainActor
final class ProjectTalkHostTests: XCTestCase {
    @MainActor
    fileprivate struct Setup {
        let time = VirtualClock()
        let socket: FakeControlSocket
        let host = ProjectTalkHost()
        let control: ControlClient

        init(_ change: (inout FakeProjects) -> Void = { _ in }) async {
            var fake = FakeControl()
            fake.projects.projects = [.init(id: "p", words: ProjectWords(name: "loom"))]
            for _ in 0..<5 { fake.projects.talk?.post(1) }
            change(&fake.projects)
            let socket = FakeControlSocket(daemon: fake)
            self.socket = socket
            let daemon = DaemonHost(clock: time.clock) {
                socket.greet()
                return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
            }
            control = ControlClient(exchange: daemon)
            await daemon.start()
            await time.settle()
        }

        var talk: ProjectTalk { host.talk("p") }
        var reads: Int { socket.commands.filter { $0 == "projects.conversation" }.count }
        func send(_ event: ProjectTalk.Event, connected: Bool = true) { host.send(event, to: "p", control: connected ? control : nil) }

        func until(_ done: () -> Bool) async {
            for _ in 0..<200 where !done() { await time.settle() }
        }
    }

    func testPagesAreReadUpwardsAndReadAgainWhenTheProjectMoves() async {
        let s = await Setup()
        s.send(.show)
        await s.until { s.talk.phase == .held }
        XCTAssertEqual(s.talk.entries.map(\.seq), [3, 4, 5])
        XCTAssertTrue(s.talk.hasOlder)

        s.send(.older)
        s.send(.older)
        XCTAssertTrue(s.talk.isReadingOlder)
        await s.until { !s.talk.isReadingOlder }
        XCTAssertEqual(s.talk.entries.map(\.seq), [1, 2, 3, 4, 5])
        XCTAssertFalse(s.talk.hasOlder)
        XCTAssertEqual(s.reads, 2, "a second press asks for nothing")

        // A board that has not moved reads nothing, and one that has reads both pages.
        s.send(.board(revision: 5))
        await s.time.settle()
        XCTAssertEqual(s.reads, 2)
        s.socket.mutate { $0.projects.talk?.decide(0) }
        s.send(.board(revision: 6))
        await s.until { s.reads == 4 }
        await s.until { s.outcome(at: 0) != .waiting }
        XCTAssertEqual(s.outcome(at: 0), .unknown("answered@6"), "the oldest request was decided")
    }

    func testAnOlderDaemonIsNotAFailure() async {
        let s = await Setup { $0.talk = nil }
        s.send(.show)
        await s.until { s.talk.phase != .unread }
        XCTAssertEqual(s.talk.phase, .unsupported)
        XCTAssertNil(s.talk.problem)
        s.send(.board(revision: 9))
        await s.time.settle()
        XCTAssertEqual(s.reads, 1, "it is not asked again")
    }

    func testAFailedReadIsSaidAndTriedAgainWithTheBoard() async {
        let s = await Setup { $0.talkFailures = 1 }
        s.send(.show)
        await s.until { s.talk.problem != nil }
        XCTAssertEqual(s.talk.problem, ProjectWording.readRefusal(code: "unavailable", message: ""))
        s.send(.board(revision: 5))
        await s.until { s.talk.phase == .held }
        XCTAssertNil(s.talk.problem)
        XCTAssertEqual(s.talk.entries.count, 3)

        s.send(.board(revision: 6), connected: false)
        await s.until { s.talk.problem != nil }
        XCTAssertEqual(s.talk.problem, ProjectWording.unreadWords)
        XCTAssertEqual(s.talk.entries.count, 3, "what was read stays")
    }
}

extension ProjectTalkHostTests.Setup {
    @MainActor
    func outcome(at index: Int) -> ProjectPostOutcome? {
        guard talk.entries.indices.contains(index), case .post(_, _, _, let outcome, _) = talk.entries[index].kind else { return nil }
        return outcome
    }
}
