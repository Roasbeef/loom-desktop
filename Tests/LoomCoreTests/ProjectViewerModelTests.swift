import XCTest
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The simulation of the view that a file, a document or a picture opens in: a person who opens
/// things from three kinds of chat, turns from one to the next, presses what is in the chat
/// beside them and goes elsewhere, while boards and the list of sessions change under them.
///
/// The production `AppCore` runs with the production `ProjectViewer` in it, so the presses go
/// through the project's page as they do in the app. The harness keeps its own account of what
/// the person last asked to see. Faults, one bit each: 0 a ticket leaves its board, 1 a project
/// is gone, 2 a session is gone, 3 a board does not read, 4 no daemon has said what it holds.
///
/// Rules: V1 to V5, as `ProjectViewer` lists them.
struct ProjectViewerModel: SimSpec {
    static let modes = 1
    static let maxSteps = 48

    enum Fault: Int {
        case ticketGone = 0, projectGone, sessionGone, boardUnread, unlisted
    }

    static let projects = ["p1", "p2"]
    static let tickets = ["a", "b"]
    static let sessions = ["s1", "s2"]

    /// What the person asked to see last, which only they change while it exists.
    struct Wish: Equatable {
        var item: ProjectViewer.Item
        var chat: ProjectViewer.Chat
        var isChatOpen = true
        var zoom = 0
    }

    struct World {
        var core = AppCore()
        var boards: [String: Set<String>?] = ["p1": ["a", "b"], "p2": ["a", "b"]]
        var sessions: Set<String> = ["s1", "s2"]
        var isListed = true
        var place = AppCore.Place.project("p1")
        var wish: Wish?
        var now = 1_000
        var faults: Sim.FaultMask
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(faults: faults)
        refresh(&world)
        _ = world.core.apply(.window(.select(.project("p1"))))
        _ = world.core.apply(.place(world.place, now: world.now))
        return world
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let project = Self.projects[arg % 2]
        let ticket = Self.tickets[(arg / 2) % 2]
        let session = Self.sessions[arg % 2]
        switch kind {
        case 0, 1, 2, 3:
            open(&world, Int(rng.next() % 36))
        case 4:
            guard let now = world.wish else { break }
            let next = Self.next(now.item, arg)
            if next != now.item { world.wish?.item = next; world.wish?.zoom = 0; world.count("turned") }
            view(&world, .turn(next))
        case 5:
            world.wish?.isChatOpen = arg % 2 == 0
            view(&world, .chat(isOpen: arg % 2 == 0))
        case 6, 7:
            // A person who wants to be close presses the button until it stops.
            let zoom: ProjectViewer.Zoom = arg % 4 < 2 ? .closer : arg % 4 == 2 ? .wider : .fitted
            for _ in 0..<(arg % 4 == 1 ? 7 : 1) {
                if let at = world.wish?.zoom {
                    world.wish?.zoom = switch zoom {
                    case .closer: min(5, at + 1)
                    case .wider: max(0, at - 1)
                    case .fitted: 0
                    }
                    if at == 5 { world.count("closest") }
                }
                view(&world, .zoom(zoom))
            }
        case 8 where arg % 3 == 0:
            world.wish = nil
            view(&world, .close)
        case 8:
            try escape(&world, project: project, arg)
        case 9, 10:
            press(&world, arg, ticket: ticket)
        case 11:
            // The window goes somewhere, or is said again to be where it is.
            let places: [AppCore.Place] = [world.place, .inbox, .session(session), .project(project), .other]
            let place = places[arg % 5]
            if case .session(let id) = place, !world.sessions.contains(id) { break }
            if case .project(let id) = place, world.boards[id] == nil { break }
            if place != world.place, world.wish != nil { world.wish = nil; world.count("left") }
            world.place = place
            _ = world.core.apply(.place(place, now: world.now))
        case 12:
            if world.faults.has(Fault.ticketGone.rawValue), let board = world.boards[project] ?? nil {
                world.boards[project] = .some(board.subtracting([ticket]))
            }
            if world.faults.has(Fault.projectGone.rawValue), arg % 5 == 0 { world.boards[project] = nil }
            refresh(&world)
        case 13:
            if world.faults.has(Fault.sessionGone.rawValue) { world.sessions.remove(session) }
            if world.faults.has(Fault.unlisted.rawValue) { world.isListed.toggle() }
            refresh(&world)
        case 14:
            if world.faults.has(Fault.boardUnread.rawValue), world.boards[project] != nil { world.boards[project] = .some(nil); world.count("boardUnread") }
            refresh(&world)
        default:
            world.boards[project] = .some(Set(Self.tickets))
            world.sessions = Set(Self.sessions)
            refresh(&world)
        }
        try check(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        for project in Self.projects where world.boards[project] != nil { world.boards[project] = .some(Set(Self.tickets)) }
        world.isListed = true
        refresh(&world)
        try check(world)

        // Whatever is open can always be closed, and what it covered is still there.
        let window = world.core.window
        world.wish = nil
        view(&world, .close)
        try check(world)
        guard world.core.window == window else { throw Sim.Violation("V1", "closing the view moved the page under it") }
    }

    func snapshot(_ world: World) -> String {
        "\(String(describing: world.core.viewer.shown)) at=\(world.place) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The person

    private func open(_ world: inout World, _ arg: Int) {
        let project = Self.projects[arg % 2]
        let ticket = Self.tickets[(arg / 2) % 2]
        let session = Self.sessions[arg % 2]
        let chat: ProjectViewer.Chat
        switch (arg / 4) % 3 {
        case 0: chat = .project(project)
        case 1: chat = .thread(project: project, ticket: ticket)
        default: chat = .session(session)
        }

        // A thing is pressed only in a chat that is drawn.
        switch chat {
        case .project(let id): guard world.boards[id] != nil else { return }
        case .thread(let id, let ticket): guard let board = world.boards[id], board?.contains(ticket) != false else { return }
        case .session(let id): guard world.sessions.contains(id) else { return }
        }
        let item: ProjectViewer.Item = switch (arg / 12) % 3 {
        case 0: .picture(id: "x\(arg % 3)")
        case 1: chat.project.map { .file(project: $0, name: "a.md") } ?? .picture(id: "y")
        default: chat.project.map { .document(project: $0, ticket: ticket, path: "plan.md") } ?? .picture(id: "z")
        }
        world.wish = Wish(item: item, chat: chat)
        world.count(chat.project == nil ? "fromSession" : "fromProject")
        if case .document = item { world.count("document") }
        view(&world, .open(item, from: chat))
    }

    private static func next(_ item: ProjectViewer.Item, _ arg: Int) -> ProjectViewer.Item {
        switch item {
        case .file(let project, _): .file(project: project, name: ["a.md", "b.png"][arg % 2])
        case .document(let project, let ticket, _): .document(project: project, ticket: ticket, path: ["plan.md", "notes.md"][arg % 2])
        case .picture: .picture(id: "x\(arg % 3)")
        }
    }

    /// Escape is pressed while a comment box is open on what is read, on another document of a
    /// project, or on none.
    private func escape(_ world: inout World, project: String, _ arg: Int) throws(Sim.Violation) {
        let boxes = ["shared/a.md", "shared/b.png", "a/plan.md", "b/plan.md", "a/notes.md", "b/notes.md"]
        var open: [String: String] = [:]
        if arg % 4 != 0 { open[project] = boxes[(arg / 4) % boxes.count] }

        // The document that is read, as its comment box names it.
        let read: (project: String, box: String)? = switch world.wish?.item {
        case .file(let project, let name)?: (project, "shared/\(name)")
        case .document(let project, let ticket, let path)?: (project, "\(ticket)/\(path)")
        case .picture?, nil: nil
        }
        let wanted: ProjectViewer.Escape = if let read, open[read.project] == read.box { .comment(project: read.project) } else { .view }
        let found = world.core.viewer.escape { open[$0] }
        guard found == wanted else { throw Sim.Violation("V5", "Escape closes \(found) with \(open) open over \(String(describing: read))") }
        if case .comment = found { world.count("escapedBox"); return }
        if world.wish != nil { world.count(open.isEmpty ? "escapedView" : "escapedPastAnotherBox") }
        world.wish = nil
        view(&world, .close)
    }

    /// Something in the chat docked beside it, or on the page, is pressed.
    private func press(_ world: inout World, _ arg: Int, ticket: String) {
        guard let shown = world.wish?.chat.project else { return }
        let other = Self.projects.first { $0 != shown }!
        let event: ProjectWindow.Event
        switch arg % 9 {
        case 0, 1, 2:
            guard let board = world.boards[shown], board?.contains(ticket) != false else { return }
            event = .select(.ticket(project: shown, ticket: ticket))
            world.wish?.chat = .thread(project: shown, ticket: ticket)
            world.wish?.isChatOpen = true
            world.count("threadInChat")
        case 3, 4:
            event = .back
            world.wish?.chat = .project(shown)
        case 5:
            event = .select(.project(shown))
            world.wish = nil
        case 6:
            event = .select(.project(other))
            world.wish = nil
        case 7:
            event = arg % 2 == 0 ? .widen(.changes) : .widen(.thread)
            world.wish = nil
        default:
            event = [.search("retry"), .tab(.context), .pane(isOpen: false)][arg % 3]
        }
        _ = world.core.apply(.window(event))
    }

    // MARK: The shell

    private func view(_ world: inout World, _ event: ProjectViewer.Event) { _ = world.core.apply(.viewer(event)) }

    private func refresh(_ world: inout World) {
        world.now += 1_000
        var facts = AppCore.Facts()
        facts.isConnected = true
        facts.catalogue = world.isListed ? .listing(world.sessions) : .unread
        facts.projects = Self.projects.compactMap { project in
            guard let board = world.boards[project] else { return nil }
            let rows = board?.sorted().map { JSONValue.object(["id": .string($0), "title": .string($0), "stage": "working"]) }
            return ProjectState(summary: ProjectSummary(["id": .string(project)])!, page: rows.flatMap {
                ProjectPage(["project": .string(project), "revision": 1, "total": .int(Int64($0.count)), "tickets": .array($0)])
            })
        }

        // A window whose own page is gone is taken to Now, which is leaving.
        switch world.place {
        case .session(let id) where world.isListed && !world.sessions.contains(id): world.place = .inbox; world.wish = nil
        case .project(let id) where world.boards[id] == nil: world.place = .inbox; world.wish = nil
        default: break
        }
        switch world.wish?.chat {
        case .project(let id)? where world.boards[id] == nil: world.wish = nil; world.count("projectGone")
        case .thread(let id, _)? where world.boards[id] == nil: world.wish = nil; world.count("projectGone")
        case .thread(let id, let ticket)?:
            if let board = world.boards[id] ?? nil, !board.contains(ticket) { world.wish?.chat = .project(id); world.count("ticketGone") }
        case .session(let id)? where world.isListed && !world.sessions.contains(id): world.wish = nil; world.count("sessionGone")
        default: break
        }
        _ = world.core.apply(.facts(facts, now: world.now))
    }

    // MARK: Rules

    private func check(_ world: World) throws(Sim.Violation) {
        let shown = world.core.viewer.shown
        guard shown?.item == world.wish?.item else {
            throw Sim.Violation("V1", "\(String(describing: shown?.item)) is viewed and the person asked for \(String(describing: world.wish?.item))")
        }
        guard let shown, let wish = world.wish else { return }
        guard shown.chat == wish.chat else { throw Sim.Violation("V2", "\(shown.chat) is beside it and the person was in \(wish.chat)") }
        guard shown.isChatOpen == wish.isChatOpen else { throw Sim.Violation("V3", "the chat is open: \(shown.isChatOpen), and the person left it \(wish.isChatOpen)") }
        guard shown.zoom == wish.zoom, world.core.viewer.scale >= 1 else { throw Sim.Violation("V4", "the zoom is \(shown.zoom) and the person set \(wish.zoom)") }
    }
}

final class ProjectViewerModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheViewer() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectViewerModel(), runs: Sim.runs(default: 2_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesTheStatesTheRulesTalkAbout() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 17)
        for _ in 0..<2_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectViewerModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectViewerModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        let wanted = ["fromProject", "fromSession", "document", "turned", "closest", "left", "threadInChat", "ticketGone", "projectGone", "sessionGone", "boardUnread", "escapedBox", "escapedView", "escapedPastAnotherBox"]
        for key in wanted where (seen[key] ?? 0) == 0 { XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })") }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 29)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectViewerModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectViewerModel(), seeds: seeds), [])
    }
}
