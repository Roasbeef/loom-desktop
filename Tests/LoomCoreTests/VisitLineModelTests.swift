import XCTest
@testable import LoomKit
@testable import LoomCore

/// The simulation of the line between seen and new: a person who comes and goes, in the app and
/// in each project, on a machine whose clock is set back and whose app is quit.
///
/// The production `Visits` runs. The model keeps its own account of every absence, and judges
/// each line against it. Faults, one bit each: 0 the clock is set back, 1 the app is quit, 2 the
/// app ends with no word of it, 3 a project is no longer listed.
///
/// Rules: V1 to V5, as listed on `VisitLine`.
struct VisitLineModel: SimSpec {
    static let modes = 1
    static let maxSteps = 48

    enum Fault: Int {
        case clockBack = 0, quit, crash, projectGone
    }

    /// One place a line is kept for, as the model accounts for it.
    struct Place: Equatable {
        var isHere = false
        /// When the person was last here, or nil when nobody wrote it down.
        var left: Int?
        var line: Int?
        /// The clock was set back since the person left, so no absence can be measured.
        var isUnsure = false
    }

    struct World {
        var visits = Visits()
        var stored: JSONValue?
        var now = 10_000_000
        var isFront = false
        var project: String?
        var places: [String: Place] = [:]
        var faults: Sim.FaultMask
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    static let app = "app"

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World { World(faults: faults) }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let mask = world.faults
        let faulty = { (fault: Fault) in mask.has(fault.rawValue) }
        switch kind {
        case 0...3: world.now += (arg + 1) * 30_000
        case 4, 5: world.now += VisitLine.gapMs + arg * 60_000
        case 6: world.now += VisitLine.gapMs - 1
        case 7...9: world.isFront.toggle()
        case 10, 11: world.project = [nil, "p1", "p2"][arg % 3]
        case 12:
            guard faulty(.clockBack) else { break }
            world.now -= (arg + 1) * 120_000
            for key in world.places.keys { world.places[key]?.isUnsure = true }
            world.count("clockBack")
        case 13:
            guard faulty(.quit) else { break }
            // Quitting takes the app off the screen first, which is an ordinary way to leave.
            world.isFront = false
            try move(&world)
            world.visits = Visits(stored: world.stored)
            world.count("quit")
        case 14:
            guard faulty(.crash) else { break }
            world.visits = Visits(stored: world.stored)
            world.isFront = false
            for key in world.places.keys where world.places[key]?.isHere == true {
                world.places[key]?.isHere = false
                world.places[key]?.left = nil
            }
            world.count("crash")
        default:
            guard faulty(.projectGone) else { break }
            let kept = "p\(arg % 2 + 1)"
            world.visits.keep([kept])
            world.places = world.places.filter { $0.key == Self.app || $0.key == kept || $0.value.isHere }
            world.stored = world.visits.stored
            world.count("projectGone")
        }
        try move(&world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        // The person comes, leaves for a day and comes back: what happened meanwhile is new.
        world.isFront = true
        try move(&world)
        world.isFront = false
        try move(&world)
        let left = world.now
        world.now += 86_400_000
        world.isFront = true
        try move(&world)
        guard world.visits.since == left else { throw Sim.Violation("V1", "back after a day, the line is \(String(describing: world.visits.since)) and the person left at \(left)") }
    }

    func snapshot(_ world: World) -> String {
        "app=\(String(describing: world.visits.app)) projects=\(world.visits.projects.sorted { $0.key < $1.key }) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: Moving

    private func move(_ world: inout World) throws(Sim.Violation) {
        let before = world.visits
        if world.visits.move(isHere: world.isFront, project: world.project, now: world.now) {
            world.stored = world.visits.stored
        } else if world.visits != before {
            throw Sim.Violation("V5", "a line moved and nothing said to store it")
        }
        try judge(&world, Self.app, isHere: world.isFront, visit: world.visits.app)
        for project in ["p1", "p2"] {
            try judge(&world, project, isHere: world.isFront && world.project == project, visit: world.visits.projects[project])
        }

        // V5: what is stored is what is held. Being here is not stored, since a new run finds out.
        let back = Visits(stored: world.stored)
        guard back.app?.line == world.visits.app?.line, back.projects.mapValues(\.line) == world.visits.projects.mapValues(\.line),
              back.app?.left == world.visits.app?.left else { throw Sim.Violation("V5", "stored \(back) for \(world.visits)") }
    }

    private func judge(_ world: inout World, _ key: String, isHere: Bool, visit: VisitLine?) throws(Sim.Violation) {
        guard var place = world.places[key] ?? (isHere || key == Self.app ? Place() : nil) else { return }
        guard let visit else { throw Sim.Violation("V1", "\(key) has no line") }
        guard visit.isHere == isHere else { throw Sim.Violation("V4", "\(key) says the person is \(visit.isHere ? "here" : "gone")") }
        guard visit.line <= world.now || !isHere else { throw Sim.Violation("V3", "the line of \(key) is \(visit.line - world.now) ms from now") }
        if isHere, !place.isHere {
            if let left = place.left, !place.isUnsure {
                if world.now - left >= VisitLine.gapMs {
                    guard visit.line == left else { throw Sim.Violation("V1", "\(key) was left at \(left) and its line is \(visit.line)") }
                    world.count("newVisit")
                } else {
                    guard visit.line == place.line else { throw Sim.Violation("V2", "a short absence moved the line of \(key)") }
                    world.count("glance")
                }
            }
            if place.left == nil, let line = place.line, !place.isUnsure, visit.line != line { throw Sim.Violation("V5", "a run that ended with no word moved the line of \(key)") }
        } else if let line = place.line, visit.line != line, !(place.isUnsure && visit.line < line) {
            throw Sim.Violation("V4", "the line of \(key) moved while the person was \(isHere ? "here" : "gone")")
        }
        if place.isHere, !isHere { place.left = world.now }
        if place.isHere != isHere { place.isUnsure = false }
        place.isHere = isHere
        place.line = visit.line
        world.places[key] = place
    }
}

final class VisitLineModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheLine() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(VisitLineModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesTheStatesTheRulesTalkAbout() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 71)
        for _ in 0..<1_000 {
            let length = 3 + Int(rng.next() % UInt64(VisitLineModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(VisitLineModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["newVisit", "glance", "clockBack", "quit", "crash", "projectGone"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 73)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(VisitLineModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(VisitLineModel(), seeds: seeds), [])
    }

    func testSomeoneWhoWasNeverHereSeesNothingAsNew() {
        var visits = Visits()
        XCTAssertNil(visits.since)
        XCTAssertTrue(visits.move(isHere: true, project: nil, now: 500))
        XCTAssertEqual(visits.since, 500)
    }
}
