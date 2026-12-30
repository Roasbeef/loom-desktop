import XCTest
import LoomKit
@testable import LoomCore

/// The simulation of an owner who rules on what a project's router holds for them while the
/// connection fails.
///
/// The daemon's half keeps what waits and refuses a ruling on what no longer does, as the real one
/// does. A board read lists what waited when it was served, so it can arrive late.
/// Faults, one bit each: 0 the daemon refuses, 1 the answer is lost after the ruling was taken,
/// 2 it is lost before, 3 no daemon is connected.
///
/// Rules W1 to W5 are `ProjectRulings`' own.
struct ProjectRulingsModel: SimSpec {
    static let modes = 1
    static let maxSteps = 48
    static let items: [ProjectRulings.Item] = [
        .held("h1"), .held("h2"), .proposal("s1"), .proposal("s2"), .reminder("r1"), .reminder("r2"),
    ]

    struct Out {
        let item: ProjectRulings.Item
        let ruling: ProjectRulings.Ruling
        var answer: ProjectRulings.Answer?
    }

    struct World {
        var rulings = ProjectRulings()
        let faults: Sim.FaultMask
        var out: [Out] = []
        /// What the daemon holds, and the ruling it took about each thing that no longer waits.
        var waiting: Set<ProjectRulings.Item> = []
        var taken: [ProjectRulings.Item: ProjectRulings.Ruling] = [:]
        /// Boards that are on their way.
        var boards: [Set<ProjectRulings.Item>] = []
        var listed: Set<ProjectRulings.Item> = []
        /// Rows the person's side was told are ruled on, while a board may still list them.
        var done: Set<ProjectRulings.Item> = []
        /// The reason each shown row should carry.
        var reasons: [ProjectRulings.Item: String] = [:]
        var reads = 0
        var census: [String: Int] = [:]
        mutating func tally(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World { World(faults: faults) }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let item = Self.items[arg % Self.items.count]
        switch kind {
        case 0, 1:
            // The router holds something new. A thing once ruled on never comes back.
            if world.taken[item] == nil { world.waiting.insert(item) }
        case 2, 3: world.boards.append(world.waiting)
        case 4, 5:
            guard !world.boards.isEmpty else { return }
            try tell(&world, .board(world.boards.removeFirst()))
        case 6, 7, 8, 9:
            try press(&world, item, arg % 2 == 0 ? .accept : .reject)
        case 10, 11: serve(&world, at: arg, isFaulty: true)
        case 12: serve(&world, at: arg, isFaulty: false)
        default: try deliver(&world, at: arg)
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        try drain(&world)

        // The person rules once more on everything still shown, over a working connection.
        for item in Self.items where world.listed.contains(item) && world.rulings.isShown(item) {
            try press(&world, item, .reject)
        }
        try drain(&world)
        guard world.waiting.isEmpty else { throw Sim.Violation("W3", "a ruling never reached the daemon") }
        guard Self.items.allSatisfy({ world.rulings.problem($0) == nil && !world.rulings.isOut($0) }) else {
            throw Sim.Violation("W5", "something is kept about a row that is gone")
        }
    }

    private func drain(_ world: inout World) throws(Sim.Violation) {
        world.boards = []
        for _ in 0..<200 where !world.out.isEmpty {
            serve(&world, at: 0, isFaulty: false)
            try deliver(&world, at: 0)
        }
        try tell(&world, .board(world.waiting))
        try invariants(world)
    }

    func snapshot(_ world: World) -> String {
        "\(Self.items.map { "\(world.rulings.isShown($0)) \(world.rulings.problem($0) ?? "-")" }) taken=\(world.taken.count) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The person

    private func press(_ world: inout World, _ item: ProjectRulings.Item, _ ruling: ProjectRulings.Ruling) throws(Sim.Violation) {
        var allowed = world.listed.contains(item) && world.rulings.isShown(item) && !world.out.contains { $0.item == item }
        if case .reminder = item, ruling == .accept { allowed = false }
        let sent = try tell(&world, .rule(item, ruling))
        guard sent == (allowed ? [.rule(item, ruling)] : []) else {
            throw Sim.Violation("W2", "\(item) \(ruling) sent \(sent) when \(allowed)")
        }
        if allowed {
            world.reasons[item] = nil
            world.tally("ruled")
        }
    }

    // MARK: The shell

    @discardableResult
    private func tell(_ world: inout World, _ event: ProjectRulings.Event) throws(Sim.Violation) -> [ProjectRulings.Effect] {
        let effects = world.rulings.apply(event)
        if case .board(let items) = event {
            world.listed = items
            world.reasons = world.reasons.filter { items.contains($0.key) }
            world.done.formIntersection(items)
        }
        for effect in effects {
            switch effect {
            case .rule(let item, let ruling):
                guard !world.out.contains(where: { $0.item == item }) else { throw Sim.Violation("W1", "two rulings about \(item) are out") }
                world.out.append(Out(item: item, ruling: ruling))
            case .readBoard:
                world.reads += 1
                world.boards.append(world.waiting)
            }
        }
        return effects
    }

    // MARK: The daemon and the connection

    private func serve(_ world: inout World, at arg: Int, isFaulty: Bool) {
        let unserved = world.out.indices.filter { world.out[$0].answer == nil }
        guard !unserved.isEmpty else { return }
        let index = unserved[arg % unserved.count]
        let sent = world.out[index]
        let fault = isFaulty && world.faults.has(arg % 4) ? arg % 4 : nil

        func take() -> ProjectRulings.Answer {
            guard world.waiting.remove(sent.item) != nil else { return .refused("nothing waits under that key") }
            world.taken[sent.item] = sent.ruling
            return .done
        }

        switch fault {
        case 0?: world.out[index].answer = .refused("the daemon says no")
        case 1?:
            _ = take()
            world.out[index].answer = .lost
        case 2?: world.out[index].answer = .lost
        case 3?: world.out[index].answer = .notSent
        default: world.out[index].answer = take()
        }
        if let fault { world.tally("fault\(fault)") }
    }

    private func deliver(_ world: inout World, at arg: Int) throws(Sim.Violation) {
        let served = world.out.indices.filter { world.out[$0].answer != nil }
        guard !served.isEmpty else { return }
        let sent = world.out.remove(at: served[arg % served.count])
        let answer = sent.answer!
        if world.listed.contains(sent.item) {
            switch answer {
            case .done: world.done.insert(sent.item)
            case .refused(let words): world.reasons[sent.item] = words
            case .lost: world.reasons[sent.item] = ProjectRulings.lostWords
            case .notSent: world.reasons[sent.item] = ProjectRulings.notSentWords
            }
        }
        let reads = world.reads
        try tell(&world, .answered(sent.item, answer))
        if answer != .notSent, world.reads == reads { throw Sim.Violation("W4", "the board is not read after \(answer)") }
    }

    private func invariants(_ world: World) throws(Sim.Violation) {
        for item in Self.items {
            if world.done.contains(item), world.rulings.isShown(item) {
                throw Sim.Violation("W3", "\(item) was taken and is still offered")
            }
            if !world.rulings.isShown(item), world.taken[item] == nil {
                throw Sim.Violation("W3", "\(item) is hidden and the daemon still holds it")
            }
            if world.rulings.problem(item) != world.reasons[item] {
                throw Sim.Violation("W4", "\(item) says \(world.rulings.problem(item) ?? "nothing"), should say \(world.reasons[item] ?? "nothing")")
            }
            if world.rulings.isOut(item) != world.out.contains(where: { $0.item == item }) {
                throw Sim.Violation("W1", "what is out about \(item) is wrong")
            }
            if !world.listed.contains(item), !world.rulings.isShown(item) {
                throw Sim.Violation("W5", "\(item) is remembered after it left the board")
            }
        }
    }
}

final class ProjectRulingsModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheRulings() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectRulingsModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 131)
        for _ in 0..<2_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectRulingsModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectRulingsModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["ruled", "fault0", "fault1", "fault2", "fault3"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 133)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectRulingsModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectRulingsModel(), seeds: seeds), [])
    }

    /// `SIM_REPLAY=<hex> swift test --filter ProjectRulingsModelTests/testReplay` prints one seed step by step.
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(ProjectRulingsModel(), seed: seed) { print($0) }
    }
}
