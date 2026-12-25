import XCTest
import LoomCore
import LoomKit
import LoomShell
import MissionKit

/// The app's real `CourierHost`, over a real `ControlClient` and a fake control socket. The
/// simulation drives `Courier` itself; these tests drive the host that sends what it decides.
@MainActor
final class CourierHostTests: XCTestCase {
    /// What the app's side of the door saw, and what it answers a worker's message with.
    @MainActor
    final class Seen {
        var told: [String] = []
        var stopped: [String] = []
        var reads: [String] = []
        var failure: Error?
    }

    @MainActor
    private struct Setup {
        let time = VirtualClock()
        let socket = FakeControlSocket(daemon: FakeControl())
        let host = CourierHost(seed: "seed")
        let seen = Seen()
        let daemon: DaemonHost
        let control: ControlClient

        init() async {
            let socket = self.socket
            daemon = DaemonHost(clock: time.clock) {
                socket.greet()
                return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
            }
            control = ControlClient(exchange: daemon)
            await daemon.start()
            await time.settle()
            host.send(.book(AddressBook(
                projects: [.init(id: "l", name: "loom"), .init(id: "b", name: "btcd")],
                tickets: [.init(id: "fit", project: "l", title: "Fit page at 880pt", session: "s1")]
            )), through: door())
        }

        func door(connected: Bool = true) -> CourierHost.Door {
            let seen = self.seen
            let control = connected ? self.control : nil
            return .init(
                control: { _ in control },
                tell: { session, text in
                    if let failure = seen.failure { throw failure }
                    seen.told.append("\(session): \(text)")
                },
                interrupt: { session in
                    if let failure = seen.failure { throw failure }
                    seen.stopped.append(session)
                },
                readBoard: { seen.reads.append($0) }
            )
        }

        func type(_ text: String, connected: Bool = true) {
            host.send(.typed(text), through: door(connected: connected))
            host.send(.send, through: door(connected: connected))
        }

        func until(_ done: () -> Bool) async {
            for _ in 0..<200 where !done() { await time.settle() }
        }

        func settled() async -> [Courier.Receipt] {
            await until { host.courier.receipts.allSatisfy { $0.state != .sending } }
            return host.courier.receipts
        }
    }

    private func posts(_ setup: Setup) -> [String: String] {
        var found: [String: String] = [:]
        setup.socket.mutate { found = $0.posts }
        return found
    }

    func testARequestGoesToTheProjectItNamesAndItsBoardIsReadAgain() async {
        let s = await Setup()
        s.type("tidy the btcd readme")
        let receipts = await s.settled()
        XCTAssertEqual(receipts.map(\.state), [.delivered])
        XCTAssertEqual(receipts.map(\.name), ["btcd"])
        XCTAssertEqual(posts(s), ["seed-1": "tidy the btcd readme"])
        await s.until { !s.seen.reads.isEmpty }
        XCTAssertEqual(s.seen.reads, ["b"])
    }

    func testAMessageAboutAWorkersTicketGoesToItsSessionAndItsTurnCanBeStopped() async {
        let s = await Setup()
        s.type("the 880pt page clips")
        let receipts = await s.settled()
        XCTAssertEqual(s.seen.told, ["s1: the 880pt page clips"])
        XCTAssertEqual(posts(s), [:])
        s.host.send(.stop(id: receipts[0].id), through: s.door())
        s.host.send(.stop(id: receipts[0].id), through: s.door())
        await s.until { s.host.courier.receipts[0].stop == .stopped }
        XCTAssertEqual(s.seen.stopped, ["s1"], "two presses stop once")
    }

    func testEachWayAMessageFailsIsToldApart() async {
        let s = await Setup()
        s.socket.mutate { $0.refusePosts = true }
        s.type("tidy the btcd readme")
        var last = await s.settled().last
        XCTAssertEqual(last?.state, .refused("Only the owner can post to a project."))

        s.type("tidy the btcd readme", connected: false)
        last = await s.settled().last
        XCTAssertEqual(last?.state, .refused(ProjectPost.notSentWords))

        s.seen.failure = UnsentError(words: "The session is not running.")
        s.type("the 880pt page clips")
        last = await s.settled().last
        XCTAssertEqual(last?.state, .refused("The session is not running."))

        // A lane that ended before it wrote the message says `closed`, so nothing was sent.
        s.seen.failure = LoomError.closed("the lane has ended")
        s.type("the 880pt page clips")
        last = await s.settled().last
        XCTAssertEqual(last?.state, .refused(ProjectPost.notSentWords))

        s.seen.failure = LoomError.outcomeUnknown(command: "prompt")
        s.type("the 880pt page clips")
        last = await s.settled().last
        XCTAssertEqual(last?.state, .unsure)
        XCTAssertEqual(posts(s), [:])
    }

    func testASettingThatWasNotReadIsAskedForAgain() async {
        let s = await Setup()
        s.host.send(.typed("the 880pt page clips"), through: s.door(connected: false))
        for _ in 0..<5 { await s.time.settle() }
        var asked = s.host.courier
        XCTAssertEqual(asked.apply(.typed("the 880pt page clips again")), [.readPublishing(project: "l")])
    }

    func testAStopThatFailsSaysWhy() async {
        let s = await Setup()
        s.type("the 880pt page clips")
        let id = await s.settled()[0].id
        s.seen.failure = UnsentError(words: "Not running.")
        s.host.send(.stop(id: id), through: s.door())
        await s.until { s.host.courier.receipts[0].stop != .stopping }
        XCTAssertEqual(s.host.courier.receipts[0].stop, .failed("Not running."))
    }
}
