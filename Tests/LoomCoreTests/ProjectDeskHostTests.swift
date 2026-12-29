import XCTest
import LoomCore
import LoomKit
import LoomShell

/// The app's real `ProjectDeskHost`, over a real `ControlClient` and `DaemonHost` and a fake
/// control socket. The simulation drives `ProjectDesk` itself; these tests drive the host that
/// sends what it decides, which is where a reply that never comes is told from a refusal.
@MainActor
final class ProjectDeskHostTests: XCTestCase {
    /// What the app's side of the door saw.
    @MainActor
    final class Seen {
        var reads = 0
        var opened: [String] = []
        var isShowing = true
    }

    @MainActor
    private struct Setup {
        let time = VirtualClock()
        let socket = FakeControlSocket(daemon: FakeControl())
        let host = ProjectDeskHost(makeSeed: { "seed" })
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
        }

        func door(connected: Bool = true) -> ProjectDeskHost.Door {
            let seen = self.seen
            return .init(
                control: connected ? control : nil, dispatch: { _ in .sent(session: "s1") }, readBoard: { seen.reads += 1 },
                isShowing: { seen.isShowing }, open: { seen.opened.append($0) }
            )
        }

        func until(_ done: () -> Bool) async {
            for _ in 0..<200 where !done() { await time.settle() }
        }
    }

    private func posts(_ setup: Setup) -> [String: String] {
        var found: [String: String] = [:]
        setup.socket.mutate { found = $0.posts }
        return found
    }

    private func react(_ s: Setup, connected: Bool = true) async {
        s.host.send(.press(line: 1, emoji: "👍", shown: []), to: "p", through: s.door(connected: connected))
        await s.until { s.host.desk("p").reacting.isEmpty }
    }

    func testAPressIsSentAndTheBoardIsReadAgain() async {
        let s = await Setup()
        s.socket.mutate {
            $0.projects.projects = [.init(id: "p", words: ProjectWords(name: "P"))]
            $0.projects.talk!.post(1)
        }
        await react(s)
        XCTAssertNil(s.host.desk("p").reactionProblems[1])
        await s.until { s.seen.reads == 1 }
        XCTAssertEqual(s.seen.reads, 1)
        var held: [ProjectReaction] = []
        s.socket.mutate { held = $0.projects.talk!.entries[0].reactions }
        XCTAssertEqual(held, [ProjectReaction(emoji: "👍", by: ["owner"])])
    }

    func testAPressTheDaemonCannotTakeSaysWhy() async {
        let s = await Setup()
        s.socket.mutate { $0.projects.projects = [.init(id: "p", words: ProjectWords(name: "P"))] }
        await react(s)
        XCTAssertEqual(s.host.desk("p").reactionProblems[1], "there is nothing at that line")

        await react(s, connected: false)
        XCTAssertEqual(s.host.desk("p").reactionProblems[1], "Not connected to the daemon. The reaction was not sent.")
        XCTAssertEqual(s.seen.reads, 0)
    }

    func testARequestIsPostedAndTheBoardIsReadAgain() async {
        let s = await Setup()
        s.host.send(.typed(" fix it "), to: "p", through: s.door())
        s.host.send(.submit, to: "p", through: s.door())
        XCTAssertTrue(s.host.desk("p").isPosting)
        await s.until { !s.host.desk("p").isPosting }
        XCTAssertEqual(posts(s), ["seed-1": "fix it"])
        XCTAssertEqual(s.host.desk("p").notice?.kind, .posted)
        XCTAssertEqual(s.host.desk("p").text, "")
        await s.until { s.seen.reads == 1 }
        XCTAssertEqual(s.seen.reads, 1)
        XCTAssertNil(s.host.desk("other").notice, "each project has a desk of its own")
    }

    func testARefusalIsToldFromAConnectionThatIsGone() async {
        let s = await Setup()
        s.socket.mutate { $0.refusePosts = true }
        s.host.send(.typed("fix it"), to: "p", through: s.door())
        s.host.send(.submit, to: "p", through: s.door())
        await s.until { !s.host.desk("p").isPosting }
        XCTAssertEqual(s.host.desk("p").notice?.words, "Only the owner can post to a project.")
        XCTAssertEqual(s.host.desk("p").text, "fix it", "what was typed stays")

        s.host.send(.submit, to: "p", through: s.door(connected: false))
        await s.until { !s.host.desk("p").isPosting }
        XCTAssertEqual(s.host.desk("p").notice?.kind, .refused)
        XCTAssertEqual(posts(s), [:])
    }

    func testAReplyThatIsLostLeavesTheRequestToBeSentAgainUnderItsId() async {
        let s = await Setup()
        s.socket.holding = true
        s.host.send(.typed("fix it"), to: "p", through: s.door())
        s.host.send(.submit, to: "p", through: s.door())
        await s.until { posts(s).count == 1 }
        s.socket.close()
        await s.until { !s.host.desk("p").isPosting }
        XCTAssertEqual(s.host.desk("p").notice?.kind, .unknown, "the daemon may hold it")
        XCTAssertEqual(posts(s), ["seed-1": "fix it"])
        var again = s.host.desk("p")
        XCTAssertEqual(again.apply(.submit), [.post(id: "seed-1", text: "fix it")])
    }

    func testASessionOpensOnlyWhileThePageItWasStartedOnIsShown() async {
        let s = await Setup()
        let edits: [DispatchForm.Edit] = [
            .daemon("d", disk: .elsewhere), .workspace("/w", folder: .ok("/w"), worktreeProblem: nil), .prompt("go"),
        ]
        for isShowing in [true, false] {
            s.seen.isShowing = isShowing
            s.host.send(.form(edits), to: "p", through: s.door())
            s.host.send(.launch, to: "p", through: s.door())
            XCTAssertTrue(s.host.desk("p").form.isSending)
            await s.until { !s.host.desk("p").form.isSending }
        }
        XCTAssertEqual(s.seen.opened, ["s1"])
        XCTAssertEqual(s.host.desk("p").form.fields.prompt, "", "a form that is done is a new one")
    }

    func testADeclinedMessageIsQueuedOnceForTwoPresses() async {
        let s = await Setup()
        s.host.send(.offerAgain(trigger: "t1"), to: "p", through: s.door())
        s.host.send(.offerAgain(trigger: "t1"), to: "p", through: s.door())
        await s.until { s.host.desk("p").offering.isEmpty }
        XCTAssertEqual(s.socket.commands.filter { $0 == "projects.requeue" }.count, 1)
        await s.until { s.seen.reads == 1 }
        XCTAssertEqual(s.seen.reads, 1)
    }
}
