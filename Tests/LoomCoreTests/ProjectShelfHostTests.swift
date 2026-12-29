import XCTest
import LoomCore
@testable import LoomKit
import LoomShell
import MissionKit

/// The app's real `ProjectShelfHost`, over a real `ControlClient` and `DaemonHost`, a fake
/// control socket, and a fake of the two HTTP routes that share the socket's daemon. The
/// simulation drives `ProjectShelf` itself; these tests drive the host that sends its requests.
@MainActor
final class ProjectShelfHostTests: XCTestCase {
    /// The daemon's HTTP half: it reads the added files itself, as the routes do.
    private struct FakeRoutes: ProjectFileTransfer {
        let socket: FakeControlSocket
        var isDown = false

        func upload(_ file: URL, project: String, name: String) async throws {
            if isDown { throw LoomError.closed("gone") }
            let text = try String(contentsOf: file, encoding: .utf8)
            socket.mutate { $0.projects.shelf?.save(name, text) }
        }

        func contents(project: String, version: Int) async throws -> Data {
            guard let found = socket.state.projects.shelf?.versions.first(where: { $0.id == version }) else {
                throw LoomError.server(code: "not_found", message: "no such version", details: nil)
            }
            return found.name.hasSuffix(".png") ? ProjectShelfHostTests.picture(width: 3, height: 2) : Data(found.text.utf8)
        }

        func download(project: String, version: Int, to destination: URL) async throws {
            try await contents(project: project, version: version).write(to: destination)
        }
    }

    @MainActor
    private struct Setup {
        let time = VirtualClock()
        let socket: FakeControlSocket
        let host = ProjectShelfHost()
        let control: ControlClient

        init(_ change: (inout FakeProjects) -> Void = { _ in }) async {
            var fake = FakeControl()
            fake.projects.projects = [.init(id: "p", words: ProjectWords(name: "loom"))]
            for name in ["a.md", "b.png", "c.md", "d.md"] { fake.projects.shelf?.save(name, "one", by: "worker") }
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

        var shelf: ProjectShelf { host.shelf("p") }

        func send(_ event: ProjectShelf.Event, isConnected: Bool = true, isDown: Bool = false) {
            let reach = ProjectShelfHost.Reach(control: control, transfer: FakeRoutes(socket: socket, isDown: isDown))
            host.send(event, to: "p", reach: isConnected ? reach : nil)
        }

        func until(_ done: () -> Bool) async {
            for _ in 0..<200 where !done() { await time.settle() }
        }

        func shown() async {
            send(.show)
            await until { shelf.phase != .unread }
        }
    }

    private func local(_ name: String, _ text: String) throws -> ProjectShelf.Local {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return ProjectShelf.Local(path: url.path, name: name, size: text.utf8.count)
    }

    func testEveryPageIsListedAndAThreadsSaveArrivesWithTheBoard() async {
        let s = await Setup()
        await s.shown()
        XCTAssertEqual(s.shelf.files.map(\.name), ["a.md", "b.png", "c.md", "d.md"], "a page holds three")
        XCTAssertEqual(s.shelf.usage?.fileLimit, FakeShelf.fileLimit)

        s.socket.mutate { $0.projects.shelf?.save("e.md", "new", by: "worker") }
        s.send(.board)
        await s.until { s.shelf.files.count == 5 }
        XCTAssertEqual(s.shelf.file("e.md")?.version.author.part, .worker)
    }

    func testAnAddedFileGoesUpAndIsListed() async throws {
        let s = await Setup()
        await s.shown()
        s.send(.add([try local("n1.md", "first"), try local("n2.md", "second")]))
        await s.until { s.shelf.files.count == 6 }
        XCTAssertEqual(s.shelf.uploads, [])
        XCTAssertEqual(s.shelf.file("n2.md")?.version.size, 6)
    }

    func testAnUploadThatFailsSaysWhyAndGoesAgainWhenAsked() async throws {
        let s = await Setup()
        await s.shown()
        let file = try local("n.md", "text")
        s.send(.add([file]), isDown: true)
        await s.until { s.shelf.uploads.first?.state == .failed(ProjectFileRule.lostWords) }
        XCTAssertEqual(s.shelf.uploads.first?.state, .failed(ProjectFileRule.lostWords))

        s.send(.retry(upload: s.shelf.uploads[0].id), isConnected: false)
        await s.until { s.shelf.uploads.first?.state == .failed(ProjectFileRule.notSentWords) }
        XCTAssertEqual(s.shelf.uploads.first?.state, .failed(ProjectFileRule.notSentWords))

        s.send(.retry(upload: s.shelf.uploads[0].id))
        await s.until { s.shelf.uploads.isEmpty }
        XCTAssertNotNil(s.socket.state.projects.shelf?.current.first { $0.name == "n.md" })

        // A file that is not there is this Mac's trouble and not the connection's.
        s.send(.add([ProjectShelf.Local(path: "/nonexistent/x", name: "x", size: 1)]))
        await s.until { s.shelf.uploads.first?.state == .failed(ProjectFileRule.localWords) }
        XCTAssertEqual(s.shelf.uploads.first?.state, .failed(ProjectFileRule.localWords))
    }

    func testTheOpenDocumentFollowsItsFile() async {
        let s = await Setup()
        await s.shown()
        s.send(.open(file: "a.md"))
        await s.until { s.shelf.document?.contents != nil }
        XCTAssertEqual(s.shelf.document?.contents, .text("one"))
        s.socket.mutate { $0.projects.shelf?.save("a.md", "two", by: "worker") }
        s.send(.board)
        await s.until { s.shelf.document?.contents == .text("two") }
        XCTAssertEqual(s.shelf.document?.contents, .text("two"))

        s.send(.open(file: "b.png"))
        await s.until { s.shelf.document?.contents != nil }
        guard case .picture(let picture)? = s.shelf.document?.contents else { return XCTFail("\(String(describing: s.shelf.document?.contents))") }
        XCTAssertEqual(picture.pixelSize?.width, 3)
    }

    /// The start of a PNG, which says its size.
    fileprivate nonisolated static func picture(width: UInt32, height: UInt32) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])
        for side in [width, height] { for shift in [24, 16, 8, 0] { data.append(UInt8(truncatingIfNeeded: side >> UInt32(shift))) } }
        return data
    }

    func testTheBytesSayWhatAFileIs() {
        XCTAssertEqual(ProjectShelf.Contents(Data("one".utf8), version: 1), .text("one"))
        XCTAssertEqual(ProjectShelf.Contents(Data([0xff, 0xfe, 0x00]), version: 1), .binary)
        XCTAssertEqual(ProjectShelf.Contents(Data(repeating: 65, count: ProjectShelf.textBytes + 1), version: 1), .binary, "a text called a picture is not read whole")
        guard case .picture = ProjectShelf.Contents(Self.picture(width: 4_000, height: 3_000), version: 1) else { return XCTFail("a photograph is a picture") }

        // A few bytes that claim to unpack into gigabytes, and ones that claim nothing.
        XCTAssertEqual(ProjectShelf.Contents(Self.picture(width: 200_000, height: 200_000), version: 1), .binary)
        XCTAssertEqual(ProjectShelf.Contents(Self.picture(width: .max, height: .max), version: 1), .binary)
        XCTAssertEqual(ProjectShelf.Contents(Self.picture(width: 0, height: 5), version: 1), .binary)
    }

    func testAPictureMayBeLargerThanAText() {
        let size = ProjectShelf.textBytes + 1
        for (name, isRead) in [("a.md", false), ("a.png", true)] {
            var shelf = ProjectShelf()
            _ = shelf.apply(.open(file: name))
            _ = shelf.apply(.show)
            let page = ProjectFilePage([
                "revision": 1, "usage": ["stored": 1, "limit": 9, "file_limit": 9],
                "files": [["name": .string(name), "version": 7, "size": .int(Int64(size)), "saved_by": ["part": "owner"]]],
            ])!
            XCTAssertEqual(shelf.apply(.read(after: "", .page(page))), isRead ? [.contents(version: 7)] : [], name)
            XCTAssertEqual(shelf.document?.problem != nil, !isRead, name)
        }
    }

    func testAnActIsDoneAndItsRefusalIsSaidAgainstItsFile() async {
        let s = await Setup()
        await s.shown()
        s.send(.press(.pin(true), file: "a.md"))
        await s.until { s.shelf.file("a.md")?.isPinned == true }
        XCTAssertEqual(s.shelf.file("a.md")?.isPinned, true)

        s.send(.history(file: "a.md"))
        await s.until { s.shelf.history?.versions != nil }
        XCTAssertEqual(s.shelf.history?.versions?.count, 1)

        s.socket.mutate { $0.projects.projects[0].isArchived = true }
        s.send(.press(.remove, file: "a.md"))
        await s.until { s.shelf.actProblems["a.md"] != nil }
        XCTAssertEqual(s.shelf.actProblems["a.md"], "the project is archived; restore it to change its files")
        XCTAssertNotNil(s.shelf.file("a.md"))
    }

    func testAnOlderDaemonIsNotAFailure() async {
        let s = await Setup { $0.shelf = nil }
        await s.shown()
        XCTAssertEqual(s.shelf.phase, .unsupported)
        XCTAssertNil(s.shelf.problem)
        s.send(.board)
        await s.time.settle()
        XCTAssertEqual(s.socket.commands.filter { $0 == "projects.files" }.count, 1, "it is not asked again")
    }
}
