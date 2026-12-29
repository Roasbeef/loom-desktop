import XCTest
@testable import LoomKit
@testable import LoomCore

/// A project's ledger as `projects.conversation` reads it: entries at lines, several at one
/// line now and then, in pages that never split a line.
struct FakeTalk: Equatable {
    struct Entry: Equatable {
        let seq: Int
        let trigger: String
        var outcome: String
        /// The router's question rather than a post, and whether it waits for an answer.
        var isOpen: Bool?
        var reactions: [ProjectReaction] = []
    }

    static let pageSize = 3
    var revision = 0
    var entries: [Entry] = []

    mutating func post(_ count: Int) {
        revision += 1
        close()
        for index in 0..<count { entries.append(Entry(seq: revision, trigger: "t\(revision).\(index)", outcome: "waiting")) }
    }

    /// The router asks the owner something, which takes the place of what it asked before.
    mutating func ask() {
        revision += 1
        close()
        entries.append(Entry(seq: revision, trigger: "say-\(revision)", outcome: "", isOpen: true))
    }

    private mutating func close() {
        for index in entries.indices where entries[index].isOpen == true { entries[index].isOpen = false }
    }

    /// The router decides a post, however old it is.
    mutating func decide(_ index: Int) {
        guard !entries.isEmpty, entries[index % entries.count].isOpen == nil else { return }
        revision += 1
        entries[index % entries.count].outcome = "answered@\(revision)"
    }

    /// Somebody adds or takes back an emoji on the entries of a line. Only a change moves the
    /// ledger, and false says the line holds nothing to mark.
    mutating func react(line: Int, emoji: String, by actor: String, adding: Bool) -> Bool {
        let marked = entries.indices.filter { entries[$0].seq == line }
        guard !marked.isEmpty else { return false }
        for index in marked {
            var reactions = entries[index].reactions
            let at = reactions.firstIndex { $0.emoji == emoji }
            var by = at.map { reactions[$0].by } ?? []
            guard by.contains(actor) != adding else { continue }
            if adding { by.append(actor) } else { by.removeAll { $0 == actor } }
            let next = ProjectReaction(emoji: emoji, by: by)
            if let at { reactions[at] = next } else { reactions.append(next) }
            entries[index].reactions = reactions.filter { !$0.by.isEmpty }
            revision += 1
        }
        return true
    }

    /// Retention takes an entry from anywhere, since a post goes a while after it settles.
    mutating func forget(_ index: Int) {
        guard !entries.isEmpty else { return }
        revision += 1
        entries.remove(at: index % entries.count)
    }

    func page(before: Int?) -> JSONValue {
        var taken: [Entry] = []
        var next: Int?
        for entry in entries.reversed() where before.map({ entry.seq < $0 }) ?? true {
            let line = entries.filter { $0.seq == entry.seq }.count
            if taken.last?.seq != entry.seq, !taken.isEmpty, taken.count + line > Self.pageSize {
                next = taken.last?.seq
                break
            }
            taken.append(entry)
        }
        return [
            "project": "p", "revision": .int(Int64(revision)), "next": next.map { .int(Int64($0)) } ?? .null,
            "entries": .array(taken.reversed().map(Self.json)),
        ]
    }

    static func json(_ entry: Entry) -> JSONValue {
        var body = plain(entry).members ?? [:]
        if !entry.reactions.isEmpty {
            body["reactions"] = .array(entry.reactions.map { ["emoji": .string($0.emoji), "by": .array($0.by.map { .string($0) })] })
        }
        return .object(body)
    }

    private static func plain(_ entry: Entry) -> JSONValue {
        if let isOpen = entry.isOpen {
            return [
                "kind": "message", "seq": .int(Int64(entry.seq)), "at_ms": 1, "id": .string(entry.trigger), "text": "x",
                "asks": .bool(true), "open": .bool(isOpen), "options": ["Yes", "No"],
            ]
        }
        return ["kind": "post", "seq": .int(Int64(entry.seq)), "at_ms": 1, "trigger": .string(entry.trigger), "text": "x", "outcome": .string(entry.outcome)]
    }
}

/// The simulation of reading a conversation while it grows, is decided, and loses old entries.
/// The router asks things in it, and the next post or question closes the last one.
///
/// The production `ProjectTalk` runs against `FakeTalk`, whose pages the production decoder
/// reads. The ledger moves while a page is on its way. Faults, one bit each: 0 a read fails,
/// 1 the daemon is replaced by one that does not know the command, and later by one that does.
/// Now and then the board names a line that no page reaches, as another daemon's would.
///
/// Rules: Q1 entries are in the ledger's order and none is shown twice. Q2 one read is out at a
/// time, and none begins while the page is hidden. Q3 a read that fails takes nothing away and
/// is said until a read succeeds, which the board's next read brings. Q4 once the page is shown and the reads are done, it holds what the daemon holds,
/// outcomes included, from the oldest line it was asked for to the newest, with no gap. Q5 going
/// up reaches the start.
struct ProjectTalkModel: SimSpec {
    static let modes = 1
    static let maxSteps = 56

    struct World {
        var talk = ProjectTalk()
        let faults: Sim.FaultMask
        var daemon = FakeTalk()
        var isOld = false
        var isShown = false
        /// The read that is out, and its answer once the daemon has made one.
        var out: (before: Int?, answer: ProjectTalk.Answer?)?
        /// The oldest line the page has held since it last held nothing.
        var floor: Int?
        var census: [String: Int] = [:]
        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World { World(faults: faults) }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        switch kind {
        case 0, 1, 2: world.daemon.post(1 + arg % 3 / 2)
        case 3: world.daemon.decide(arg)
        case 4: if arg % 3 == 0 { world.daemon.ask() } else { world.daemon.decide(arg) }
        case 5:
            guard arg % 2 == 0 else { return }
            world.daemon.forget(arg)
            world.count("forgot")
        case 6: try tell(&world, .show)
        case 7:
            if arg % 4 == 0, world.out != nil { world.count("hiddenWhileReading") }
            try tell(&world, arg % 4 == 0 ? .hide : .show)
        case 8: try tell(&world, .board(revision: world.daemon.revision + (arg % 5 == 0 ? 1_000 : 0)))
        case 9, 10: try tell(&world, .older)
        case 11: serve(&world, fails: arg % 2 == 0 && world.faults.has(0))
        case 12: if arg % 4 == 0, world.faults.has(1) { world.isOld.toggle() }
        default:
            serve(&world, fails: false)
            try deliver(&world)
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        world.isOld = false
        try drain(&world)

        // A page that is shown again, or whose daemon came back newer, is told so. Everything
        // else, a failed read included, is put right by the board's next read alone.
        if !world.isShown || world.talk.phase == .unsupported {
            try tell(&world, .show)
            if world.faults.has(0) {
                serve(&world, fails: true)
                try deliver(&world)
                try tell(&world, .board(revision: world.daemon.revision))
            }
        }
        try drain(&world)
        try tell(&world, .board(revision: world.daemon.revision))
        try drain(&world)
        try agree(world)
        for _ in 0..<100 where world.talk.hasOlder {
            try tell(&world, .older)
            try drain(&world)
            try agree(world)
        }
        guard world.talk.entries.count == world.daemon.entries.count else {
            throw Sim.Violation("Q5", "going up ended at \(world.talk.entries.count) of \(world.daemon.entries.count)")
        }
    }

    func snapshot(_ world: World) -> String {
        "\(world.talk.phase) \(world.talk.entries.map(\.seq)) older=\(world.talk.hasOlder) problem=\(world.talk.problem ?? "-") at=\(world.daemon.revision) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    private func tell(_ world: inout World, _ event: ProjectTalk.Event) throws(Sim.Violation) {
        if event == .show { world.isShown = true }
        if event == .hide { world.isShown = false }
        for case .read(let before) in world.talk.apply(event) {
            guard world.out == nil else { throw Sim.Violation("Q2", "a second read went out at \(event)") }
            guard world.isShown else { throw Sim.Violation("Q2", "a hidden page read at \(event)") }
            world.out = (before, nil)
            world.count(before == nil ? "newest" : event == .older ? "older" : "walkedOn")
        }
    }

    private func serve(_ world: inout World, fails: Bool) {
        guard let out = world.out, out.answer == nil else { return }
        world.out?.answer = fails ? .failed(words: "no") : world.isOld ? .unsupported : .page(ProjectTalkPage(world.daemon.page(before: out.before))!)
    }

    private func deliver(_ world: inout World) throws(Sim.Violation) {
        guard let out = world.out, let answer = out.answer else { return }
        world.out = nil
        let before = world.talk.entries
        try tell(&world, .read(before: out.before, answer))
        switch answer {
        case .failed(let words):
            world.count("failed")
            guard world.talk.entries == before, world.talk.problem == words else { throw Sim.Violation("Q3", "a failed read left \(world.talk.entries.count) of \(before.count) entries") }
        case .unsupported:
            world.count("unsupported")
            world.floor = nil
            guard world.talk.phase == .unsupported, world.talk.entries.isEmpty else { throw Sim.Violation("Q3", "a daemon without conversations left one on the page") }
        case .page:
            world.floor = [world.floor, world.talk.entries.first?.seq].compactMap { $0 }.min()
            guard world.talk.problem == nil else { throw Sim.Violation("Q3", "a page that arrived is said to have failed") }
        }
    }

    private func drain(_ world: inout World) throws(Sim.Violation) {
        for _ in 0..<300 where world.out != nil {
            serve(&world, fails: false)
            try deliver(&world)
            try invariants(world)
        }
        guard world.out == nil else { throw Sim.Violation("Q2", "the reads never end") }
    }

    private func invariants(_ world: World) throws(Sim.Violation) {
        let lines = world.talk.entries.map(\.seq)
        guard lines == lines.sorted() else { throw Sim.Violation("Q1", "the entries are out of order: \(lines)") }
        let names = world.talk.entries.map(Self.trigger)
        guard Set(names).count == names.count else { throw Sim.Violation("Q1", "an entry is shown twice: \(names)") }
    }

    private static func trigger(_ entry: ProjectTalkEntry) -> String {
        switch entry.kind {
        case .post(let trigger, _, _, _, _): trigger
        case .message(let message): message.id
        case .answer, .ticket: ""
        }
    }

    private func agree(_ world: World) throws(Sim.Violation) {
        if let problem = world.talk.problem { throw Sim.Violation("Q3", "the page still says \(problem)") }
        let held = world.daemon.entries.compactMap { ProjectTalkEntry(FakeTalk.json($0)) }
        let reached = held.filter { $0.seq >= world.floor ?? .max }.count
        guard world.talk.entries.count >= reached else {
            throw Sim.Violation("Q4", "the page dropped older entries it had held: \(world.talk.entries.count) of \(reached)")
        }
        guard world.talk.phase == .held, world.talk.entries == Array(held.suffix(world.talk.entries.count)),
              world.talk.hasOlder == (world.talk.entries.count < held.count) else {
            throw Sim.Violation("Q4", "the page holds \(world.talk.entries.map(\.seq)) and the daemon \(held.map(\.seq))")
        }
    }
}

final class ProjectTalkModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheConversation() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectTalkModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 81)
        for _ in 0..<2_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectTalkModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectTalkModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["newest", "older", "walkedOn", "failed", "unsupported", "forgot", "hiddenWhileReading"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 83)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectTalkModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectTalkModel(), seeds: seeds), [])
    }

    /// `SIM_REPLAY=<hex> swift test --filter ProjectTalkModelTests/testReplay` prints one seed step by step.
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(ProjectTalkModel(), seed: seed) { print($0) }
    }
}
