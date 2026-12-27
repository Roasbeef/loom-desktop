import XCTest
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The simulation of what a project's page shows and where: a person who opens threads, widens
/// them, searches and turns the pane, while a daemon's boards change under them.
///
/// The production `AppCore` runs with the production `ProjectWindow` in it, so a run goes from a
/// press to what is drawn and to what is stored. The harness keeps its own account of what the
/// person last asked to see. Faults, one bit each: 0 a ticket leaves its board, 1 a project is
/// gone, 2 a board does not read, 3 the app is quit and started again from what it stored.
///
/// Rules: E1 to E4, as `ProjectWindow` lists them, B5, and P1 for what is stored.
struct ProjectWindowModel: SimSpec {
    static let modes = 1
    static let maxSteps = 48

    enum Fault: Int {
        case ticketGone = 0, projectGone, boardUnread, restart
    }

    static let projects = ["p1", "p2"]
    static let tickets = ["a", "b"]

    /// What the person asked to see last, which only they change while it exists.
    struct Wish: Equatable {
        var project: String?
        var ticket: String?
        var wide: ProjectWindow.Wide?
        var tab = ProjectWindow.Tab.threads
        var isPaneOpen = true
        var query = ""
        var isFile: Bool { if case .file? = wide { true } else { false } }
    }

    struct World {
        var core = AppCore()
        var boards: [String: Set<String>?] = ["p1": ["a", "b"], "p2": ["a"]]
        var wish = Wish()
        var stored: JSONValue?
        var now = 1_000
        var faults: Sim.FaultMask
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(faults: faults)
        refresh(&world)
        return world
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let mask = world.faults
        let faulty = { (fault: Fault) in mask.has(fault.rawValue) }
        let project = Self.projects[arg % 2]
        let ticket = Self.tickets[(arg / 2) % 2]
        switch kind {
        case 0, 1, 2:
            // A row is pressed only while it is drawn.
            guard let board = world.boards[project], board?.contains(ticket) != false else { break }
            let isOther = world.wish.ticket != ticket || world.wish.project != project
            if world.wish.project != project { world.wish.query = ""; world.wish.wide = nil }
            if world.wish.isFile || (isOther && world.wish.wide != .thread) { world.wish.wide = nil }
            world.wish.project = project
            world.wish.ticket = ticket
            if world.wish.wide == nil { world.wish.tab = .threads; world.wish.isPaneOpen = true }
            send(&world, .select(.ticket(project: project, ticket: ticket)))
            world.count("thread")
        case 3:
            guard world.boards[project] != nil else { break }
            if world.wish.project != project { world.wish.query = "" }
            world.wish.project = project
            world.wish.ticket = nil
            world.wish.wide = nil
            send(&world, .select(.project(project)))
        case 4:
            if world.wish.ticket != nil { world.count("back") }
            world.wish.ticket = nil
            world.wish.wide = nil
            send(&world, .back)
        case 5:
            world.wish.tab = arg % 2 == 0 ? .context : .threads
            world.wish.isPaneOpen = true
            send(&world, .tab(world.wish.tab))
        case 6:
            world.wish.isPaneOpen = arg % 2 == 0
            send(&world, .pane(isOpen: world.wish.isPaneOpen))
        case 7, 8:
            let wide: ProjectWindow.Wide = [.thread, .changes, .document("plan.md"), .file("a.md")][arg % 4]
            if case .file = wide {
                if world.wish.project != nil { world.wish.wide = wide; world.count("file") }
            } else if world.wish.ticket != nil {
                world.wish.wide = wide
                if wide != .thread { world.wish.tab = .threads; world.wish.isPaneOpen = true }
                world.count("wide")
            }
            send(&world, .widen(wide))
        case 9:
            if case .file? = world.wish.wide {
                world.wish.wide = nil
            } else if world.wish.wide != nil {
                world.wish.wide = nil
                world.wish.tab = .threads
                world.wish.isPaneOpen = true
            }
            send(&world, .narrow)
        case 10:
            world.wish.query = arg % 2 == 0 ? "retry" : ""
            send(&world, .search(world.wish.query))
        case 11:
            if faulty(.ticketGone), let board = world.boards[project] ?? nil {
                world.boards[project] = .some(board.subtracting([ticket]))
                world.count("ticketGone")
            }
            refresh(&world)
        case 12:
            if faulty(.projectGone) { world.boards[project] = nil; world.count("projectGone") }
            refresh(&world)
        case 13:
            if faulty(.boardUnread), world.boards[project] != nil { world.boards[project] = .some(nil); world.count("boardUnread") }
            refresh(&world)
        case 14:
            world.boards[project] = .some(Set(Self.tickets))
            refresh(&world)
        default:
            if faulty(.restart) { restart(&world) }
        }
        try check(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        // Every board reads again, and what the person asked to see is still what is drawn.
        for project in Self.projects where world.boards[project] != nil { world.boards[project] = .some(Set(Self.tickets)) }
        refresh(&world)
        try check(world)
    }

    func snapshot(_ world: World) -> String {
        let window = world.core.window
        return "at=\(String(describing: window.selection)) middle=\(window.middle) pane=\(window.pane) query=\(window.query) stored=\(world.stored?.compactText ?? "-") census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The shell

    private func send(_ world: inout World, _ event: ProjectWindow.Event) { perform(&world, world.core.apply(.window(event))) }

    private func perform(_ world: inout World, _ effects: [AppCore.Effect]) {
        for case .persist(ProjectWindow.key, let value) in effects { world.stored = value }
    }

    private func refresh(_ world: inout World) {
        world.now += 1_000
        var facts = AppCore.Facts()
        facts.isConnected = true
        facts.projects = Self.projects.compactMap { project in
            guard let board = world.boards[project] else { return nil }
            let rows = board?.sorted().map { JSONValue.object(["id": .string($0), "title": .string($0), "stage": "working"]) }
            return ProjectState(summary: ProjectSummary(["id": .string(project)])!, page: rows.flatMap {
                ProjectPage(["project": .string(project), "revision": 1, "total": .int(Int64($0.count)), "tickets": .array($0)])
            })
        }

        // What is gone takes the person's wish for it along, and nothing else does.
        if let project = world.wish.project {
            if world.boards[project] == nil {
                world.wish.project = nil
                world.wish.ticket = nil
                world.wish.wide = nil
                world.wish.query = ""
            } else if let ticket = world.wish.ticket, let board = world.boards[project] ?? nil, !board.contains(ticket) {
                world.wish.ticket = nil

                // A file is the project's, so it stays when the thread beside it goes.
                if !world.wish.isFile { world.wish.wide = nil }
            }
        }
        perform(&world, world.core.apply(.facts(facts, now: world.now)))
    }

    private func restart(_ world: inout World) {
        var kept: [String: String] = [:]
        if case .object(let fields)? = world.stored { kept = fields.compactMapValues(\.string) }
        world.core = AppCore(window: ProjectWindow(stored: kept))
        world.wish = Wish(tab: world.wish.tab, isPaneOpen: world.wish.isPaneOpen)
        world.count("restart")
        refresh(&world)
    }

    // MARK: Rules

    private func check(_ world: World) throws(Sim.Violation) {
        let window = world.core.window
        let wish = world.wish
        guard window.selection?.project == wish.project, window.ticket == wish.ticket else {
            throw Sim.Violation("E2", "the page is at \(String(describing: window.selection)) and the person is at \(wish)")
        }
        guard window.isPaneOpen == wish.isPaneOpen, window.tab == wish.tab else {
            throw Sim.Violation(world.census["restart"] == nil ? "E2" : "P1", "the pane is \(window.isPaneOpen) at \(window.tab), and the person left it \(wish.isPaneOpen) at \(wish.tab)")
        }
        guard window.wide == wish.wide else { throw Sim.Violation("E3", "\(String(describing: window.wide)) is wide and the person asked for \(String(describing: wish.wide))") }
        guard window.query == wish.query else { throw Sim.Violation("E4", "the search is '\(window.query)' and the person typed '\(wish.query)'") }

        // E1, from what is drawn: the thread is in one place, unless the person covered it.
        let inMiddle = wish.ticket.map { window.middle == .thread($0) } ?? false
        let inPane = wish.ticket.map { window.pane == .thread($0) } ?? false
        guard !(inMiddle && inPane) else { throw Sim.Violation("E1", "the thread is drawn twice") }
        if wish.ticket != nil, wish.isPaneOpen, wish.tab == .threads {
            guard inMiddle || inPane else { throw Sim.Violation("E1", "the thread is open and drawn nowhere") }
        }
        if wish.isFile {
            guard window.middle == .file("a.md") else { throw Sim.Violation("E3", "\(window.middle) is drawn over the open file") }
        } else if wish.ticket == nil {
            guard window.middle == .conversation else { throw Sim.Violation("E3", "\(window.middle) is drawn with no thread open") }
        }

        // The list is beside a thread that took the middle, so another can be opened from it.
        if inMiddle, window.pane != .closed, window.pane != .context, window.pane != .threads {
            throw Sim.Violation("E1", "\(window.pane) is beside the wide thread")
        }
    }
}

final class ProjectWindowModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfAProjectsPage() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectWindowModel(), runs: Sim.runs(default: 2_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesTheStatesTheRulesTalkAbout() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 17)
        for _ in 0..<1_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectWindowModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectWindowModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["thread", "back", "wide", "file", "ticketGone", "projectGone", "boardUnread", "restart"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 29)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectWindowModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectWindowModel(), seeds: seeds), [])
    }
}
