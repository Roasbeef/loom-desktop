import XCTest
@testable import LoomCore
@testable import LoomKit
import LoomShell
import MissionKit

/// The app's real `ProjectCabinetHost`, over a real `ControlClient` and `DaemonHost` and a fake
/// control socket. The simulation drives `ProjectCabinet` itself; these tests drive the host
/// that sends what it decides and tells a refusal from a silence.
@MainActor
final class ProjectCabinetHostTests: XCTestCase {
    /// What the app's side of the door saw.
    @MainActor
    final class Seen {
        var projectReads = 0
        var sessionReads = 0
        var opened: [String] = []
    }

    @MainActor
    private struct Setup {
        let time = VirtualClock()
        let socket: FakeControlSocket
        let host = ProjectCabinetHost()
        let seen = Seen()
        let daemon: DaemonHost
        let control: ControlClient

        init() async {
            var fake = FakeControl()
            fake.projects.projects = [.init(id: "p", words: ProjectWords(name: "loom", instructions: "Be brief."))]
            let socket = FakeControlSocket(daemon: fake)
            self.socket = socket
            daemon = DaemonHost(clock: time.clock) {
                socket.greet()
                return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
            }
            control = ControlClient(exchange: daemon)
            await daemon.start()
            await time.settle()
        }

        var cabinet: ProjectCabinet { host.cabinet("d") }
        func send(_ event: ProjectCabinet.Event, connected: Bool = true) { host.send(event, to: "d", through: door(connected: connected)) }

        /// The app's side: it reads the list as the app does and reports what it read.
        private func door(connected: Bool) -> ProjectCabinetHost.Door {
            let (seen, host, control) = (self.seen, self.host, self.control)
            return .init(
                control: connected ? control : nil,
                readProjects: {
                    seen.projectReads += 1
                    guard let rows = try? await control.projects() else { return }
                    host.send(.listed(rows), to: "d", through: door(connected: connected))
                },
                readSessions: { seen.sessionReads += 1 },
                open: { seen.opened.append($0) }
            )
        }

        func held() -> FakeProjects {
            var found = FakeProjects()
            socket.mutate { found = $0.projects }
            return found
        }

        func until(_ done: () -> Bool) async {
            for _ in 0..<200 where !done() { await time.settle() }
        }
    }

    func testWordsAreReadChangedAndSavedAtTheRevisionRead() async {
        let s = await Setup()
        s.send(.show(project: "p"))
        await s.until { s.cabinet.profile("p").record != nil }
        XCTAssertEqual(s.cabinet.profile("p").draft.instructions, "Be brief.")

        s.send(.typed(project: "p", .name, "Loom "))
        s.send(.save(project: "p"))
        XCTAssertTrue(s.cabinet.profile("p").isSaving)
        await s.until { !s.cabinet.profile("p").isSaving }
        XCTAssertEqual(s.cabinet.profile("p").notice?.kind, .saved)
        XCTAssertEqual(s.held().projects[0].words, ProjectWords(name: "Loom", instructions: "Be brief."), "only the name was sent")
        XCTAssertEqual(s.held().projects[0].revision, 1)
        await s.until { s.seen.projectReads == 1 }
        XCTAssertEqual(s.seen.projectReads, 1, "the name is on the sidebar too")
    }

    func testAChangeMadeElsewhereIsSaidBeforeItIsReplaced() async {
        let s = await Setup()
        s.send(.show(project: "p"))
        await s.until { s.cabinet.profile("p").record != nil }
        s.send(.typed(project: "p", .instructions, "Be kind."))
        s.socket.mutate {
            $0.projects.projects[0].words.instructions = "Be loud."
            $0.projects.projects[0].revision += 1
        }
        s.send(.save(project: "p"))
        await s.until { !s.cabinet.profile("p").clashes.isEmpty }
        XCTAssertEqual(s.held().projects[0].words.instructions, "Be loud.", "nothing was written over it")
        XCTAssertEqual(s.cabinet.profile("p").draft.instructions, "Be kind.")

        s.send(.save(project: "p"))
        await s.until { s.cabinet.profile("p").notice?.kind == .saved }
        XCTAssertEqual(s.held().projects[0].words.instructions, "Be kind.")
    }

    func testAnArchivedProjectIsListedAndOpensOnceItIsRestored() async {
        let s = await Setup()
        s.send(.openArchive)
        await s.until { s.cabinet.archive.rows != nil }
        XCTAssertEqual(s.cabinet.archive.rows, [])

        s.send(.archive(project: "p"))
        s.send(.archive(project: "p"))
        await s.until { s.cabinet.archive.rows?.count == 1 }
        XCTAssertEqual(s.cabinet.archive.rows?.map(\.name), ["loom"])
        XCTAssertEqual(s.socket.commands.filter { $0 == "projects.archive" }.count, 1, "a second press sends nothing")

        s.send(.restore(project: "p"))
        await s.until { !s.seen.opened.isEmpty }
        XCTAssertEqual(s.seen.opened, ["p"])
        await s.until { s.cabinet.archive.rows == [] }
        XCTAssertEqual(s.cabinet.archive.rows, [])
    }

    func testARefusalKeepsTheDaemonsSentenceAndNoDaemonIsSaid() async {
        let s = await Setup()
        s.socket.mutate { $0.projects.projects[0].isBusy = true }
        s.send(.archive(project: "p"))
        await s.until { !s.cabinet.problems.isEmpty }
        XCTAssertEqual(s.cabinet.problems.map(\.words), ["a ticket is still being worked"])
        s.send(.dismissProblem)
        XCTAssertTrue(s.cabinet.problems.isEmpty)

        s.send(.archive(project: "p"), connected: false)
        await s.until { !s.cabinet.problems.isEmpty }
        XCTAssertEqual(s.cabinet.problems.map(\.words), [ProjectWording.notSentWords])
    }

    func testASessionMovesBetweenProjectsAndTheListsAreReadAgain() async {
        let s = await Setup()
        s.send(.place(session: "s1", from: nil, to: "p"))
        await s.until { s.cabinet.moving.isEmpty && s.seen.sessionReads == 1 }
        XCTAssertEqual(s.held().members, ["s1": "p"])
        s.send(.place(session: "s1", from: "p", to: nil))
        await s.until { s.cabinet.moving.isEmpty && s.seen.sessionReads == 2 }
        XCTAssertEqual(s.held().members, [:])
        XCTAssertTrue(s.cabinet.problems.isEmpty)
    }

    func testASaveWhoseReplyIsLostIsSettledByTheNextRead() async {
        let s = await Setup()
        s.send(.show(project: "p"))
        await s.until { s.cabinet.profile("p").record != nil }
        s.send(.typed(project: "p", .description, "A harness."))
        s.socket.holding = true
        s.send(.save(project: "p"))
        await s.until { s.held().projects[0].revision == 1 }
        s.socket.close()
        await s.until { !s.cabinet.profile("p").isSaving }
        XCTAssertEqual(s.cabinet.profile("p").notice?.kind, .unknown)
        XCTAssertTrue(s.cabinet.profile("p").isUnsure)
        XCTAssertEqual(s.cabinet.profile("p").draft.description, "A harness.")

        // The daemon is back, and the next read says that the save had arrived.
        s.socket.holding = false
        for _ in 0..<40 where s.cabinet.profile("p").isUnsure {
            await s.time.advance(by: 1_000)
            s.send(.show(project: "p"))
            await s.time.settle()
        }
        XCTAssertEqual(s.cabinet.profile("p").notice?.kind, .saved)
    }
}

/// Orders of a form's events that the simulation meets once in a hundred thousand runs.
final class ProjectProfileTests: XCTestCase {
    private func record(_ name: String, _ description: String = "", at revision: Int) -> ProjectRecord {
        ProjectRecord(["id": "p", "name": .string(name), "description": .string(description), "revision": .int(Int64(revision))])!
    }

    func testAReplyThatALaterReadPassedDoesNotBringTheOldWordsBack() {
        var form = ProjectProfile()
        form.adopt(record("loom", at: 0))
        form.type(.description, "Mine.")
        XCTAssertNotNil(form.submit())
        form.adopt(record("theirs", "Mine.", at: 2))
        XCTAssertFalse(form.settle(.done(record("loom", "Mine.", at: 1))))
        XCTAssertEqual(form.draft.name, "theirs")
        XCTAssertEqual(form.record?.revision, 2)
        XCTAssertEqual(form.notice?.kind, .saved)
    }

    func testASaveThatWasTakenBackIsNotOfferedAgain() {
        var form = ProjectProfile()
        form.adopt(record("loom", at: 0))
        form.type(.name, "other")
        XCTAssertNotNil(form.submit())
        XCTAssertTrue(form.settle(.lost))
        form.type(.name, "loom")
        form.adopt(record("loom", at: 0))
        XCTAssertNil(form.notice)
        XCTAssertFalse(form.canSave)
    }

    /// An older daemon took the place of the one the form was read from.
    func testANoteTheDaemonNoLongerKeepsIsNeitherSentNorCalledAClash() throws {
        var form = ProjectProfile()
        form.adopt(try XCTUnwrap(ProjectRecord(["id": "p", "name": "x", "revision": 0, "routing_note": "Sweeps.", "decision_service": .null])))
        form.type(.routingNote, "Sweeps and leases.")
        XCTAssertEqual(form.changes, [.routingNote: "Sweeps and leases."])
        form.adopt(try XCTUnwrap(ProjectRecord(["id": "p", "name": "x", "revision": 1])))
        XCTAssertEqual(form.changes, [:])
        XCTAssertEqual(form.clashes, [])
        XCTAssertFalse(form.canSave)
    }
}
