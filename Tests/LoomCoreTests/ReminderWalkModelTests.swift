import XCTest
import LoomKit
@testable import LoomCore

/// The simulation of a project's reminders being read a page at a time while they change.
///
/// The daemon's half pages as the real one does: twenty rows after the id named, and from the
/// first when that id has gone. Faults, one bit each: 0 the read fails, 1 the daemon does not
/// know the command.
///
/// Rules M1 to M5 are `ReminderWalk`'s own.
struct ReminderWalkModel: SimSpec {
    static let modes = 1
    static let maxSteps = 48

    struct World {
        var walk = ReminderWalk()
        let faults: Sim.FaultMask
        /// The daemon's list, oldest first.
        var list: [String]
        var next: Int
        var after: String?
        var asked = 0
        /// The rows that have been on the list since this reading began.
        var steady: Set<String> = []
        /// Whether the list changed since this reading began.
        var isMoved = false
        var census: [String: Int] = [:]
        mutating func tally(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        let count = Int(rng.next() % 70)
        return World(faults: faults, list: (0..<count).map { "r\($0)" }, next: count)
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        switch kind {
        case 0, 1:
            guard !world.list.isEmpty else { return }
            // The row the walk will name next is the one whose going matters.
            defer { world.steady.formIntersection(world.list) }
            if arg % 2 == 0, let after = world.after, let index = world.list.firstIndex(of: after) {
                world.list.remove(at: index)
            } else {
                world.list.remove(at: arg % world.list.count)
            }
            world.isMoved = true
            world.tally("dropped")
        case 2:
            world.list.append("r\(world.next)")
            world.next += 1
            world.isMoved = true
            world.tally("added")
        case 3: try read(&world, fault: world.faults.has(arg % 2) ? arg % 2 : nil)
        default: try read(&world, fault: nil)
        }
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        // Whatever is being read ends, and a reading of the list at rest finds it.
        for _ in 0..<ReminderWalk.mostPages where world.asked > 0 { try read(&world, fault: nil) }
        guard world.asked == 0 else { throw Sim.Violation("M3", "a reading never ended") }
        repeat { try read(&world, fault: nil) } while world.asked > 0
    }

    func snapshot(_ world: World) -> String {
        "\(world.list.count) asked=\(world.asked) after=\(world.after ?? "-") census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    private func read(_ world: inout World, fault: Int?) throws(Sim.Violation) {
        if world.asked == 0 { world.steady = Set(world.list) }
        let answer: ReminderWalk.Answer
        var page: [String] = []
        switch fault {
        case 0?: answer = .failed
        case 1?: answer = .unknownCommand
        default:
            let found = world.after.flatMap { world.list.firstIndex(of: $0) }
            if world.after != nil, found == nil { world.tally("cursorGone") }
            let start = found.map { $0 + 1 } ?? 0
            page = Array(world.list[start...].prefix(20))
            answer = .page(page.map(Self.row), more: start + page.count < world.list.count)
        }
        if let fault { world.tally("fault\(fault)") }
        world.asked += 1
        switch world.walk.apply(answer) {
        case .read(let after):
            guard after == page.last else { throw Sim.Violation("M2", "asked after \(after ?? "-"), the page ended at \(page.last ?? "-")") }
            guard world.asked < ReminderWalk.mostPages else { throw Sim.Violation("M3", "\(world.asked) pages and still reading") }
            world.after = after
        case .done(let found):
            if fault != nil {
                guard found == nil else { throw Sim.Violation("M4", "a failed read replaces what was shown") }
            } else {
                guard let found else { throw Sim.Violation("M5", "a reading that succeeded says nothing") }
                let ids = found.map(\.id)
                guard Set(ids).count == ids.count else { throw Sim.Violation("M1", "a reminder is held twice") }
                if world.asked < ReminderWalk.mostPages, !world.steady.isSubset(of: ids) {
                    throw Sim.Violation("M5", "a reminder that was there all along is missing")
                }
                if !world.isMoved, ids != world.list { throw Sim.Violation("M5", "found \(ids.count) of \(world.list.count)") }
                world.tally("finished")
            }
            world.walk = ReminderWalk()
            world.after = nil
            world.asked = 0
            world.isMoved = false
        }
    }

    private static func row(_ id: String) -> ProjectReminder {
        ProjectPage(["project": "p", "revision": 1, "tickets": [], "reminders": [["id": .string(id), "text": "t", "in_minutes": 9]]])!.reminders[0]
    }
}

final class ReminderWalkModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheReminderWalk() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ReminderWalkModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 141)
        for _ in 0..<2_000 {
            let length = 3 + Int(rng.next() % UInt64(ReminderWalkModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ReminderWalkModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["finished", "cursorGone", "dropped", "added", "fault0", "fault1"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 143)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ReminderWalkModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ReminderWalkModel(), seeds: seeds), [])
    }

    /// `SIM_REPLAY=<hex> swift test --filter ReminderWalkModelTests/testReplay` prints one seed step by step.
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(ReminderWalkModel(), seed: seed) { print($0) }
    }
}
