import XCTest
@testable import LoomKit
@testable import LoomCore

/// The simulation of emoji on a project's conversation: a person who presses chips while the
/// router adds its own, against a daemon that loses requests and replies.
///
/// The production `ProjectDesk` decides what a press asks for, `FakeProjects` takes it as the
/// daemon does, and what the person sees is `FakeTalk`'s page read by the production decoder.
/// Faults, one bit each: 0 the reply is lost after the press was applied, 1 the request is lost
/// before it arrives, 2 the daemon refuses, 3 no daemon is connected.
///
/// Rules: J8 one press per line and emoji is out at a time. J9 a press asks for the opposite of
/// what the page shows of the person's own mark, whoever else left the same emoji. J10 the page
/// says why exactly when a press did not certainly take, and reads again after one that may
/// have. J11 once everything is answered and read, the page holds what the daemon holds.
struct ProjectReactionModel: SimSpec {
    static let modes = 1
    static let maxSteps = 40
    static let lines = 3
    static let emoji = ["👍", "🎉"]

    enum Fault: Int {
        case replyLost = 0, requestLost, refused, notSent
    }

    struct Press: Equatable {
        let line: Int
        let emoji: String
        let change: ProjectReaction.Change
    }

    struct World {
        var desk = ProjectDesk(seed: "react")
        var faults: Sim.FaultMask
        var daemon: FakeProjects
        /// The conversation as the app last read it.
        var shown: [Int: [ProjectReaction]] = [:]
        var out: [Press] = []
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var daemon = FakeProjects()
        daemon.projects = [.init(id: "p", words: ProjectWords(name: "P"))]
        for _ in 0..<Self.lines { daemon.talk!.post(1) }
        var world = World(faults: faults, daemon: daemon)
        read(&world)
        return world
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let line = 1 + arg % Self.lines
        let emoji = Self.emoji[(arg / Self.lines) % Self.emoji.count]
        switch kind {
        case 0, 1, 2, 3, 4: try press(&world, line: line, emoji: emoji)
        case 5, 6, 7: try answer(&world, at: arg, fault: nil)
        case 8, 9, 10:
            let fault = [Fault.replyLost, .requestLost, .refused, .notSent][arg % 4]
            try answer(&world, at: arg / 4, fault: world.faults.has(fault.rawValue) ? fault : nil)
        case 11, 12: read(&world)
        case 13, 14:
            _ = world.daemon.talk!.react(line: line, emoji: emoji, by: ProjectReaction.router, adding: kind == 13)
        default:
            // An answer to a press that is settled changes nothing.
            guard !world.desk.reacting.contains(.init(line: line, emoji: emoji)) else { break }
            let before = world.desk
            let effects = world.desk.apply(.reacted(line: line, emoji: emoji, .refused(code: "forbidden", message: "")))
            guard effects.isEmpty, world.desk == before else { throw Sim.Violation("J10", "a stale answer changed line \(line)") }
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        while !world.out.isEmpty { try answer(&world, at: 0, fault: nil) }
        read(&world)
        guard world.desk.reacting.isEmpty else { throw Sim.Violation("J11", "a press is still out once everything was answered") }
        let held = world.daemon.talk!.entries.reduce(into: [Int: [ProjectReaction]]()) { $0[$1.seq] = $1.reactions }
        guard world.shown == held else { throw Sim.Violation("J11", "the page shows \(world.shown) and the daemon holds \(held)") }

        // Two presses on a chip, each answered and read, put the person's mark on and take it off.
        for _ in 0..<2 {
            let had = isMine(world, line: 1, emoji: Self.emoji[0])
            try press(&world, line: 1, emoji: Self.emoji[0])
            try answer(&world, at: 0, fault: nil)
            read(&world)
            guard isMine(world, line: 1, emoji: Self.emoji[0]) != had else { throw Sim.Violation("J11", "a press on line 1 did not take") }
        }
        try invariants(world)
    }

    func snapshot(_ world: World) -> String {
        "shown=\(world.shown.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value.map { "\($0.emoji)\($0.by)" })" }) out=\(world.out) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    private func isMine(_ world: World, line: Int, emoji: String) -> Bool {
        (world.shown[line] ?? []).contains { $0.emoji == emoji && $0.isMine }
    }

    private func read(_ world: inout World) {
        let page = ProjectTalkPage(world.daemon.talk!.page(before: nil))!
        world.shown = page.entries.reduce(into: [:]) { $0[$1.seq] = $1.reactions }
    }

    private func press(_ world: inout World, line: Int, emoji: String) throws(Sim.Violation) {
        let isOut = world.out.contains { $0.line == line && $0.emoji == emoji }
        let change: ProjectReaction.Change = isMine(world, line: line, emoji: emoji) ? .remove : .add
        let effects = world.desk.apply(.press(line: line, emoji: emoji, shown: world.shown[line] ?? []))
        guard !isOut else {
            guard effects.isEmpty else { throw Sim.Violation("J8", "a second press on line \(line) sent \(effects)") }
            return
        }
        guard effects == [.react(line: line, emoji: emoji, change)] else {
            throw Sim.Violation("J9", "a press on line \(line) did \(effects) and not \(change)")
        }
        guard world.desk.reactionProblems[line] == nil else { throw Sim.Violation("J10", "line \(line) still says the last press failed") }
        world.out.append(Press(line: line, emoji: emoji, change: change))
        world.count("\(change)")
    }

    private func answer(_ world: inout World, at index: Int, fault: Fault?) throws(Sim.Violation) {
        guard !world.out.isEmpty else { return }
        let press = world.out.remove(at: index % world.out.count)
        let answer: ProjectDesk.ReactionAnswer
        switch fault {
        case .requestLost: answer = .lost
        case .notSent: answer = .notSent
        case .refused: answer = .refused(code: "bad_request", message: "no")
        default:
            let result = world.daemon.receive("projects.react", body: [
                "project": "p", "target": .string("line:\(press.line)"),
                "emoji": .string(press.emoji), "action": .string(press.change.rawValue),
            ])
            guard case .success = result else { throw Sim.Violation("J9", "the daemon did not take \(press)") }
            answer = fault == .replyLost ? .lost : .done
        }
        let effects = world.desk.apply(.reacted(line: press.line, emoji: press.emoji, answer))
        let mayHaveTaken = answer == .done || answer == .lost
        guard effects == (mayHaveTaken ? [.readBoard] : []) else { throw Sim.Violation("J10", "\(answer) led to \(effects)") }
        guard answer == .done || world.desk.reactionProblems[press.line] != nil else {
            throw Sim.Violation("J10", "the page says nothing of \(answer)")
        }
        world.count("\(answer)".split(separator: "(").first.map(String.init) ?? "")
    }

    private func invariants(_ world: World) throws(Sim.Violation) {
        let out = Set(world.out.map { ProjectDesk.ReactionKey(line: $0.line, emoji: $0.emoji) })
        guard out.count == world.out.count, world.desk.reacting == out else {
            throw Sim.Violation("J8", "the page holds \(world.desk.reacting.count) presses and \(world.out.count) are out")
        }
    }
}

final class ProjectReactionModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfAPress() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectReactionModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 67)
        for _ in 0..<2_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectReactionModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectReactionModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["add", "remove", "done", "refused", "lost", "notSent"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 69)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectReactionModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectReactionModel(), seeds: seeds), [])
    }
}
