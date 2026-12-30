import XCTest
@testable import LoomKit
import LoomShell

/// The commands of loom's protocol-change/138 and 139 against a real loomd, started with its own state
/// directory and port. It runs only when `LOOMD_BIN` names a daemon binary, and it skips on a
/// daemon that does not serve them.
///
/// It checks what `FakeProjects` assumes: that a write at an old revision is `conflict`, which
/// refusals carry a sentence, that an archived project leaves one list for the other and comes
/// back, and that a session's row names its project.
final class ProjectContractTests: XCTestCase {
    func testAProjectIsNamedArchivedRestoredAndGivenASession() async throws {
        let running = try ContractDaemon.launch(port: 17760)
        defer { running.stop() }
        let (host, control) = try await running.connect()
        defer { Task { await host.stop() } }
        try running.makeRepository()

        let made = try await control.createProject(workspace: running.workspace.path, name: "loom")
        let listed = try await control.projects()
        guard listed.first?.keepsMembers == true else { throw XCTSkip("this loomd does not serve projects.get") }
        XCTAssertEqual(listed.map(\.name), ["loom"])
        XCTAssertEqual(listed.first?.isArchived, false)

        // The words, and the revision that guards them.
        let first = try await control.project(made.project)
        XCTAssertEqual(first.words, ProjectWords(name: "loom"))
        let words = "Be brief.\n\tUse tabs, \u{e9}."
        let second = try await control.updateProject(made.project, revision: first.revision, changes: [.name: "Loom", .instructions: words])
        XCTAssertEqual(second.words, ProjectWords(name: "Loom", instructions: words))
        XCTAssertGreaterThan(second.revision, first.revision)
        await refused("conflict") { _ = try await control.updateProject(made.project, revision: first.revision, changes: [.name: "Late"]) }
        await refused("bad_request") { _ = try await control.updateProject(made.project, revision: second.revision, changes: [.name: " "]) }

        // A field at its bound is taken, and one byte more is not.
        let full = String(repeating: "x", count: ProjectField.instructions.limit)
        let third = try await control.updateProject(made.project, revision: second.revision, changes: [.instructions: full])
        XCTAssertEqual(third.words.instructions, full)
        await refused("bad_request") { _ = try await control.updateProject(made.project, revision: third.revision, changes: [.instructions: full + "x"]) }
        let cleared = try await control.updateProject(made.project, revision: third.revision, changes: [.instructions: ""])
        XCTAssertEqual(cleared.words, ProjectWords(name: "Loom"))

        // The routing note, on a daemon that keeps one. This one names no service.
        if cleared.noteReader != nil {
            XCTAssertEqual(cleared.noteReader, .router)
            let noted = try await control.updateProject(made.project, revision: cleared.revision, changes: [.routingNote: "Sweeps.\nNot \u{e9}."])
            XCTAssertEqual(noted.words.routingNote, "Sweeps.\nNot \u{e9}.")
            let long = String(repeating: "x", count: ProjectField.routingNote.limit)
            let most = try await control.updateProject(made.project, revision: noted.revision, changes: [.routingNote: long])
            XCTAssertEqual(most.words.routingNote, long)
            await refused("bad_request") { _ = try await control.updateProject(made.project, revision: most.revision, changes: [.routingNote: long + "x"]) }
        }

        // An ordinary session goes in and comes out, and its row says so.
        let session = try await control.createSession(
            requestKey: UUID().uuidString, workspace: running.workspace.path, name: "work", configuration: running.config.path
        )
        try await control.addSession(session.id, toProject: made.project)
        try await control.addSession(session.id, toProject: made.project)
        let member = try await control.listSessions().first { $0.id == session.id }
        XCTAssertEqual(member?.membership, made.project)
        XCTAssertNil(member?.standing)
        try await control.removeSession(session.id, fromProject: made.project)
        let left = try await control.listSessions().first { $0.id == session.id }
        XCTAssertNil(left?.membership)
        await refused("not_found") { try await control.removeSession(session.id, fromProject: made.project) }
        if let router = made.routerSession {
            await refused("bad_request") { try await control.addSession(router, toProject: made.project) }
        }

        // An archived project is on the other list, takes no sessions, and is what its folder
        // answers with until it is restored.
        let archived = try await control.archiveProject(made.project)
        XCTAssertEqual(archived.isArchived, true)
        let active = try await control.projects()
        XCTAssertEqual(active, [])
        let shelf = try await control.archivedProjects()
        XCTAssertEqual(shelf.map(\.name), ["Loom"])
        await refused("not_found") { try await control.addSession(session.id, toProject: made.project) }
        let again = try await control.createProject(workspace: running.workspace.path, name: "other")
        XCTAssertEqual(again.project, made.project)
        XCTAssertNotEqual(again.isArchived, false, "the folder's project is archived, or the daemon does not say")

        let restored = try await control.restoreProject(made.project)
        XCTAssertEqual(restored.isArchived, false)
        XCTAssertEqual(restored.words.name, "Loom")
        let back = try await control.projects()
        XCTAssertEqual(back.map(\.id), [made.project])
        let empty = try await control.archivedProjects()
        XCTAssertEqual(empty, [])
        await control.close()
    }

    /// protocol-change/139. No model answers here, so the posts wait, and what is checked is the
    /// shape of an entry, the paging, and that a page says where the one above begins.
    func testAConversationIsReadInPages() async throws {
        let running = try ContractDaemon.launch(port: 17761)
        defer { running.stop() }
        let (host, control) = try await running.connect()
        defer { Task { await host.stop() } }
        try running.makeRepository()

        let made = try await control.createProject(workspace: running.workspace.path, name: "loom")
        let empty: ProjectTalkPage
        do {
            empty = try await control.projectConversation(made.project)
        } catch let error as LoomError where error.isUnknownCommand {
            throw XCTSkip("this loomd does not serve projects.conversation")
        }
        XCTAssertEqual(empty.entries, [])
        XCTAssertNil(empty.next)

        // More posts than a page holds.
        var triggers: [String] = []
        for index in 0..<55 {
            triggers.append(try await control.postToProject(made.project, requestID: "r-\(index)", text: "request \(index)").trigger)
        }
        let before = try await control.projectBoard(made.project)
        let newest = try await control.projectConversation(made.project)
        XCTAssertGreaterThanOrEqual(newest.revision, before.revision, "a page reaches the line of a board read before it")
        XCTAssertEqual(newest.unreadable, 0)
        XCTAssertGreaterThan(newest.revision, empty.revision)
        let above = try await control.projectConversation(made.project, before: try XCTUnwrap(newest.next))
        XCTAssertNil(above.next)
        let all = above.entries + newest.entries
        XCTAssertEqual(all.map(\.seq), all.map(\.seq).sorted())
        let posts = all.compactMap { entry -> (String, String)? in
            if case .post(let trigger, let text, false, _, _) = entry.kind { (trigger, text) } else { nil }
        }
        XCTAssertEqual(posts.map(\.0), triggers, "a post's entry is found by its receipt's trigger")
        XCTAssertEqual(posts.first?.1, "request 0")

        let board = try await control.projectBoard(made.project)
        XCTAssertGreaterThanOrEqual(board.revision, newest.revision, "the board counts the same lines")
        await refused("not_found") { _ = try await control.projectConversation("p-none") }
        await control.close()
    }

    /// protocol-change/152. What `FakeProjects` assumes of a reaction: a repeat is taken and
    /// changes nothing, the entry says who left it, and a line nothing is at is refused.
    func testAPostTakesAReactionAndGivesItBack() async throws {
        let running = try ContractDaemon.launch(port: 17764)
        defer { running.stop() }
        let (host, control) = try await running.connect()
        defer { Task { await host.stop() } }
        try running.makeRepository()

        let made = try await control.createProject(workspace: running.workspace.path, name: "loom")
        _ = try await control.postToProject(made.project, requestID: "r-1", text: "hello")
        let posted = try await control.projectConversation(made.project)
        let line = try XCTUnwrap(posted.entries.first).seq
        do {
            try await control.reactInProject(made.project, line: line, emoji: "👍", change: .add)
        } catch let error as LoomError where error.isUnknownCommand {
            throw XCTSkip("this loomd does not serve projects.react")
        }
        try await control.reactInProject(made.project, line: line, emoji: "👍", change: .add)
        let marked = try await control.projectConversation(made.project).entries.first { $0.seq == line }
        XCTAssertEqual(marked?.reactions, [ProjectReaction(emoji: "👍", by: [ProjectReaction.owner])])

        try await control.reactInProject(made.project, line: line, emoji: "👍", change: .remove)
        try await control.reactInProject(made.project, line: line, emoji: "👍", change: .remove)
        let cleared = try await control.projectConversation(made.project).entries.first { $0.seq == line }
        XCTAssertEqual(cleared?.reactions, [])

        await refused("bad_request") { try await control.reactInProject(made.project, line: 999_999, emoji: "👍", change: .add) }
        await refused("bad_request") { try await control.reactInProject(made.project, line: line, emoji: "ok", change: .add) }
        await control.close()
    }

    /// protocol-change/142, 147 and 159. What `FakeProjects` assumes of the owner's rulings: a
    /// thing that does not wait is refused `bad_request`, and a reminder is listed until it is
    /// taken back. No model answers here, so nothing is held or proposed to rule on.
    func testARulingOnNothingIsRefusedAndAReminderIsTakenBack() async throws {
        let running = try ContractDaemon.launch(port: 17765)
        defer { running.stop() }
        let (host, control) = try await running.connect()
        defer { Task { await host.stop() } }
        try running.makeRepository()

        let made = try await control.createProject(workspace: running.workspace.path, name: "loom")
        do {
            _ = try await control.request("projects.set_reminder", body: [
                "project": .string(made.project), "text": "read CI", "in_minutes": 90,
            ])
        } catch let error as LoomError where error.isUnknownCommand {
            throw XCTSkip("this loomd does not serve projects.set_reminder")
        }
        let listed = try await control.reminderPage(made.project, after: nil).rows
        XCTAssertEqual(listed.map(\.text), ["read CI"])
        XCTAssertEqual(listed.first?.isOwners, true)

        let id = try XCTUnwrap(listed.first?.id)
        try await control.dropReminder(made.project, reminder: id)
        let left = try await control.reminderPage(made.project, after: nil).rows
        XCTAssertEqual(left, [])
        await refused("bad_request") { try await control.dropReminder(made.project, reminder: id) }
        await refused("bad_request") { try await control.settleReply(made.project, key: "none", send: true) }
        await refused("bad_request") { try await control.settleProposal(made.project, proposal: "none", approve: false) }
        await control.close()
    }

    /// protocol-change/151. What `FakeShelf` assumes of the commands, and what the two HTTP
    /// routes make of names and contents that are awkward in a URL or are not text.
    func testAProjectsFilesAreSavedReadAndKept() async throws {
        let running = try ContractDaemon.launch(port: 17762)
        defer { running.stop() }
        let (host, control) = try await running.connect()
        defer { Task { await host.stop() } }
        try running.makeRepository()

        let made = try await control.createProject(workspace: running.workspace.path, name: "loom")
        let empty: ProjectFilePage
        do {
            empty = try await control.projectFiles(made.project)
        } catch let error as LoomError where error.isUnknownCommand {
            throw XCTSkip("this loomd does not serve projects.files")
        }
        XCTAssertEqual(empty.files, [])
        XCTAssertNil(empty.next)
        XCTAssertGreaterThan(empty.usage.fileLimit, 0)

        let routes = ProjectFileRoutes(endpoint: try DaemonDiscovery.discover(root: running.state))
        func save(_ name: String, _ contents: Data) async throws {
            let file = running.root.appendingPathComponent("up-\(UUID().uuidString)")
            try contents.write(to: file)
            try await routes.upload(file, project: made.project, name: name)
        }

        // A name with everything that means something else in a query, and contents that are not text.
        let name = "plans/a+b & c=d %20 \u{e9}.md"
        let bytes = Data([0, 255, 10, 13, 128])
        try await save(name, Data("one".utf8))
        try await save("z.bin", bytes)
        let two = try await control.projectFiles(made.project)
        XCTAssertEqual(Set(two.files.map(\.name)), [name, "z.bin"])
        XCTAssertGreaterThan(two.revision, empty.revision)
        let first = try XCTUnwrap(two.files.first { $0.name == name })
        XCTAssertEqual(first.version.author.part, .owner)
        XCTAssertEqual(first.version.size, 3)
        let held = try await routes.contents(project: made.project, version: try XCTUnwrap(two.files.first { $0.name == "z.bin" }).version.id)
        XCTAssertEqual(held, bytes)

        // The same contents make no version. Others do, and the old one is still served.
        try await save(name, Data("one".utf8))
        let same = try await control.projectFiles(made.project)
        XCTAssertEqual(same.files.first { $0.name == name }?.version, first.version)
        try await save(name, Data("three".utf8))
        let kept = try await control.projectFileVersions(made.project, name: name)
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept.last?.id, first.version.id, "the newest comes first")
        XCTAssertNotNil(kept.last?.endedMs)
        let place = running.root.appendingPathComponent("down.md")
        try await routes.download(project: made.project, version: first.version.id, to: place)
        XCTAssertEqual(try String(contentsOf: place, encoding: .utf8), "one")

        try await control.actOnProjectFile(.pin(true), project: made.project, name: name)
        try await control.actOnProjectFile(.restore(version: first.version.id), project: made.project, name: name)
        let back = try await control.projectFiles(made.project)
        let restored = try XCTUnwrap(back.files.first { $0.name == name })
        XCTAssertEqual(restored.version.digest, first.version.digest)
        XCTAssertTrue(restored.isPinned)

        try await control.clearProjectFileHistory(made.project)
        let left = try await control.projectFileVersions(made.project, name: name)
        XCTAssertEqual(left.count, 1)
        try await control.actOnProjectFile(.remove, project: made.project, name: "z.bin")
        await refused("not_found") { try await control.actOnProjectFile(.pin(true), project: made.project, name: "z.bin") }
        await refused("not_found") { _ = try await control.projectFiles("p-none") }
        await refused("bad_request") { try await save("../x", Data("x".utf8)) }

        // A list of more than one page, in order of name with none twice.
        for index in 0..<130 { try await save("many/\(1000 + index)", Data("\(index)".utf8)) }
        var names: [String] = []
        var after = ""
        while true {
            let page = try await control.projectFiles(made.project, after: after)
            names += page.files.map(\.name)
            guard let next = page.next else { break }
            XCTAssertGreaterThan(next, after)
            after = next
        }
        XCTAssertEqual(names.count, 131)
        XCTAssertEqual(Set(names).count, 131)

        _ = try await control.archiveProject(made.project)
        await refused("conflict") { try await save("late", Data("x".utf8)) }
        await control.close()
    }

    private func refused(_ wanted: String, line: UInt = #line, _ act: () async throws -> Void) async {
        do {
            try await act()
            XCTFail("the daemon took what it should refuse as \(wanted)", line: line)
        } catch LoomError.server(let code, _, _) {
            XCTAssertEqual(code, wanted, line: line)
        } catch {
            XCTFail("\(error)", line: line)
        }
    }
}

/// One loomd of a contract test's own, with nothing of the operator's.
struct ContractDaemon {
    let process: Process
    let root: URL
    let state: URL
    let workspace: URL
    let config: URL

    static func launch(port: Int) throws -> ContractDaemon {
        guard let binary = ProcessInfo.processInfo.environment["LOOMD_BIN"] else { throw XCTSkip("set LOOMD_BIN=<loomd>") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loom-contract-\(UUID().uuidString)")
        let state = root.appendingPathComponent("state")
        let home = root.appendingPathComponent("home")
        let workspace = root.appendingPathComponent("ws")
        for directory in [state, home, workspace] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let config = root.appendingPathComponent("loom.toml")
        try """
        [models.fake]
        dialect = "openai"
        base_url = "http://127.0.0.1:1/v1"
        api_key_env = "FAKE_KEY"
        model_id = "fake"
        thinking = "unsupported"
        context_window = 200000
        max_output_tokens = 4096

        [roles]
        main = ["fake"]
        """.write(to: config, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["--config", config.path, "--state-dir", state.path, "--bind", "127.0.0.1:\(port)"]

        // A checkout's daemon looks for its sandbox helper in the working directory, so it is named beside the binary.
        let helper = URL(fileURLWithPath: binary).deletingLastPathComponent().appendingPathComponent("loom-exec")
        if FileManager.default.isExecutableFile(atPath: helper.path) { process.arguments? += ["--helper", helper.path] }
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("LOOM_") }
        environment["HOME"] = home.path
        environment["FAKE_KEY"] = "placeholder"
        process.environment = environment
        let log = root.appendingPathComponent("loomd.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        return ContractDaemon(process: process, root: root, state: state, workspace: workspace, config: config)
    }

    func stop() {
        if !process.isRunning, let text = try? String(contentsOf: root.appendingPathComponent("loomd.log"), encoding: .utf8) {
            print("loomd ended early:\n" + text.split(separator: "\n").suffix(12).joined(separator: "\n"))
        }
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: root)
    }

    /// Gives the workspace one commit, which a project's folder needs.
    func makeRepository() throws {
        try "x\n".write(to: workspace.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        for arguments in [["init", "-q", "-b", "main"], ["add", "a.txt"], ["commit", "-q", "-m", "seed"]] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", workspace.path, "-c", "user.name=loom", "-c", "user.email=loom@example.com"] + arguments
            try git.run()
            git.waitUntilExit()
            XCTAssertEqual(git.terminationStatus, 0, "git \(arguments.first ?? "")")
        }
    }

    /// The owner's control connection, once the daemon answers.
    func connect() async throws -> (DaemonHost, ControlClient) {
        for _ in 0..<100 where (try? DaemonDiscovery.discover(root: state)) == nil {
            try await Task.sleep(for: .milliseconds(300))
        }
        let state = state
        let host = DaemonHost(open: {
            let endpoint = try DaemonDiscovery.discover(root: state)
            return (endpoint, WebSocket(url: try endpoint.url(path: "/v2/control"), bearer: endpoint.token))
        })
        await host.start()
        for await output in host.outputs {
            if case .state(.connected) = output { break }
        }
        let control = ControlClient(exchange: host)
        var answered = false
        for _ in 0..<40 where !answered {
            answered = (try? await control.status()) != nil
            if !answered { try await Task.sleep(for: .milliseconds(500)) }
        }
        XCTAssertTrue(answered, "the daemon never answered status")
        return (host, control)
    }
}
