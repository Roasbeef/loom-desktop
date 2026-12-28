import XCTest
import LoomCore
import LoomKit
import LoomShell
import MissionKit

/// The app's real `ProjectRemarksHost` through the composer's door, over a real `ControlClient`
/// and a fake control socket. The simulation drives `ProjectRemarks` itself.
@MainActor
final class ProjectRemarksHostTests: XCTestCase {
    @MainActor
    private final class Seen {
        var told: [String] = []
        var failure: Error?
    }

    @MainActor
    private struct Setup {
        let time = VirtualClock()
        let socket = FakeControlSocket(daemon: FakeControl())
        let host = ProjectRemarksHost(seed: "seed")
        let seen = Seen()
        let control: ControlClient

        init() async {
            let socket = self.socket
            let daemon = DaemonHost(clock: time.clock) {
                socket.greet()
                return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
            }
            control = ControlClient(exchange: daemon)
            await daemon.start()
            await time.settle()
        }

        func send(_ event: ProjectRemarks.Event, isConnected: Bool = true) {
            let seen = self.seen
            let control = isConnected ? self.control : nil
            host.send(event, to: "p", through: .init(
                control: { _ in control },
                tell: { session, text in
                    if let failure = seen.failure { throw failure }
                    seen.told.append("\(session): \(text)")
                },
                interrupt: { _ in }, readBoard: { _ in }
            ))
        }

        func comment(_ text: String, to recipient: Recipient, isConnected: Bool = true) {
            send(.select(RemarkSubject(name: "plan.md", ticket: "t1", version: 2), passage: "Retry\nforever"))
            send(.typed(text))
            send(.send(to: recipient, name: "x"), isConnected: isConnected)
        }

        func settled() async -> ProjectRemarks.Remark? {
            for _ in 0..<200 where host.remarks("p").remarks.last?.state == .sending { await time.settle() }
            return host.remarks("p").remarks.last
        }
    }

    private let worker = Recipient.worker(project: "p", ticket: "t1", session: "s1")

    func testACommentReachesTheThreadWithItsPassage() async {
        let s = await Setup()
        s.comment("Cap it at five.", to: worker)
        let remark = await s.settled()
        XCTAssertEqual(remark?.state, .sent)
        XCTAssertEqual(s.seen.told, ["s1: My comment on `plan.md` (version 2 of the project's shared file), on this passage:\n\n> Retry\n> forever\n\nCap it at five."])
        XCTAssertNil(s.host.remarks("p").draft)
    }

    func testACommentToTheProjectNamesTheThreadAndIsPostedOnce() async {
        let s = await Setup()
        s.comment("Cap it.", to: .project("p"), isConnected: false)
        let unsent = await s.settled()
        XCTAssertEqual(unsent?.state, .refused(ProjectPost.notSentWords))
        s.send(.retry(id: unsent?.id ?? ""))
        let sent = await s.settled()
        XCTAssertEqual(sent?.state, .sent)
        XCTAssertEqual(s.socket.state.posts.keys.sorted(), ["seed-1"])
        XCTAssertTrue(s.socket.state.posts["seed-1"]?.contains("which the thread on ticket t1 wrote") == true)
    }

    func testAnUnansweredMessageToAThreadSaysItMayHaveArrived() async {
        let s = await Setup()
        s.seen.failure = LoomError.outcomeUnknown(command: "prompt")
        s.comment("Cap it.", to: worker)
        let remark = await s.settled()
        XCTAssertEqual(remark?.state, .unsure(ProjectRemarkRule.threadLostWords))
        s.seen.failure = LoomError.closed("no lane")
        s.send(.retry(id: remark?.id ?? ""))
        let again = await s.settled()
        XCTAssertEqual(again?.state, .unsure(ProjectRemarkRule.threadLostWords), "the first try is still in doubt")
    }
}
