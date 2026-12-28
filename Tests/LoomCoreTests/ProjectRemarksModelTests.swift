import XCTest
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The simulation of a person who comments on four documents while the connection fails.
///
/// The daemon's half keeps what `projects.post` and a worker's session would: a post by its id,
/// which a repeat does not change, and every message a session was sent, since those have no id.
/// Faults, one bit each: 0 the daemon refuses, 1 the answer is lost after the message arrived,
/// 2 it is lost before, 3 no daemon is connected.
///
/// Rules N1 to N5 are `ProjectRemarks`' own.
struct ProjectRemarksModel: SimSpec {
    static let modes = 1
    static let maxSteps = 48
    static let subjects = [
        RemarkSubject(name: "plan.md", ticket: "t1", version: 3), RemarkSubject(name: "notes.md", ticket: nil, version: nil),
        // The same path in two threads, and the first file again as another thread saved it.
        RemarkSubject(name: "plan.md", ticket: "t1", version: nil), RemarkSubject(name: "plan.md", ticket: "t2", version: nil),
        RemarkSubject(name: "plan.md", ticket: "t2", version: 4),
    ]

    struct Sent {
        let effect: ProjectRemarks.Effect
        var answer: Courier.Answer?
    }

    struct World {
        var remarks = ProjectRemarks(seed: "s")
        let faults: Sim.FaultMask
        var out: [Sent] = []
        /// What the daemon holds: posts by id, and messages to a worker in the order they came.
        var posts: [String: String] = [:]
        var told: [String] = []
        /// How often a person pressed for each comment, and the reader and words of the press.
        var pressed: [String: (count: Int, effect: ProjectRemarks.Effect)] = [:]
        var sends: [String: Int] = [:]
        /// The words typed about each document and not sent.
        var typed: [String: String] = [:]
        /// The words of each comment whose fate the person was not told, or who put it away.
        var owed: [String: String] = [:]
        var count = 0
        var census: [String: Int] = [:]
        mutating func tally(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World { World(faults: faults) }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let subject = Self.subjects[arg % Self.subjects.count]
        switch kind {
        case 0, 1:
            let kept = world.remarks.open == subject.place && !(world.typed[subject.place] ?? "").isEmpty ? world.remarks.draft : nil
            world.tally(kept != nil ? "selectedWhileWriting" : world.typed[subject.place] != nil ? "anotherPassage" : "passage")
            let passage = arg % 7 == 0 ? " \n " : "passage \(arg)"
            try tell(&world, .select(subject, passage: passage))
            if let kept {
                guard world.remarks.draft == kept else { throw Sim.Violation("N1", "a selection moved a comment that is being written") }
                return
            }
            guard passage.contains("p") else { return }
            guard world.remarks.draft?.quote == passage, world.remarks.draft?.subject == subject else { throw Sim.Violation("N1", "the box is on another passage") }
        case 2, 3, 4:
            guard let open = world.remarks.open else { return }
            world.count += 1
            world.typed[open] = arg % 5 == 0 ? "" : "words \(world.count)"
            try tell(&world, .typed(world.typed[open]!))
        case 5:
            if let open = world.remarks.open, world.typed[open] == "" { world.typed[open] = nil }
            try tell(&world, .close)
        case 6, 7, 8:
            try press(&world, to: arg % 2 == 0 ? .project("p") : .worker(project: "p", ticket: "t1", session: "s1"))
        case 9:
            guard let remark = world.remarks.remarks.first(where: { Self.isUnsettled($0) }) else { return }
            world.pressed[remark.id]?.count += 1
            try tell(&world, .retry(id: remark.id))
            world.tally("retried")
        case 10:
            guard arg % 3 == 0, let remark = world.remarks.remarks.first(where: { $0.state != .sending }) else { return }
            world.owed[remark.id] = nil
            try tell(&world, .dismiss(id: remark.id))
        case 11, 12: serve(&world, at: arg, isFaulty: true)
        case 13: serve(&world, at: arg, isFaulty: false)
        default: try deliver(&world, at: arg)
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        for _ in 0..<200 where !world.out.isEmpty {
            serve(&world, at: 0, isFaulty: false)
            try deliver(&world, at: 0)
        }

        // Every comment that did not go is sent again by the person, and then all of them arrived.
        for remark in world.remarks.remarks where Self.isUnsettled(remark) {
            world.pressed[remark.id]?.count += 1
            try tell(&world, .retry(id: remark.id))
        }
        for _ in 0..<200 where !world.out.isEmpty {
            serve(&world, at: 0, isFaulty: false)
            try deliver(&world, at: 0)
        }
        try invariants(world)
        guard world.remarks.remarks.allSatisfy({ $0.state == .sent }) else { throw Sim.Violation("N4", "a comment never arrived") }
    }

    func snapshot(_ world: World) -> String {
        "\(world.remarks.remarks.map { "\($0.id) \($0.state)" }) posts=\(world.posts.count) told=\(world.told.count) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    private static func isUnsettled(_ remark: ProjectRemarks.Remark) -> Bool { remark.state != .sending && remark.state != .sent }

    // MARK: The shell

    private func press(_ world: inout World, to recipient: Recipient) throws(Sim.Violation) {
        let before = world.remarks.remarks.count
        guard let draft = world.remarks.draft else { return try tell(&world, .send(to: recipient, name: "x")) }
        let effects = world.remarks.apply(.send(to: recipient, name: "x"))
        guard !draft.text.isEmpty else {
            guard effects.isEmpty else { throw Sim.Violation("N1", "an empty comment was sent") }
            return
        }
        guard effects.count == 1, world.remarks.remarks.count == before + 1, let remark = world.remarks.remarks.last else { throw Sim.Violation("N1", "a press sent \(effects.count) comments") }
        let words = ProjectRemarkRule.message(draft.text, on: draft.subject, quote: draft.quote, to: recipient)
        let meant: ProjectRemarks.Effect = switch recipient {
        case .project(let project): .post(id: remark.id, project: project, text: words)
        case .worker(_, _, let session): .tell(id: remark.id, session: session, text: words)
        }
        guard world.pressed[remark.id] == nil else { throw Sim.Violation("N3", "\(remark.id) names two comments") }
        world.pressed[remark.id] = (1, meant)
        world.owed[remark.id] = draft.text
        world.typed[draft.subject.place] = nil
        world.tally(recipient == .project("p") ? "toProject" : "toThread")
        try note(&world, effects)
    }

    private func tell(_ world: inout World, _ event: ProjectRemarks.Event) throws(Sim.Violation) { try note(&world, world.remarks.apply(event)) }

    private func note(_ world: inout World, _ effects: [ProjectRemarks.Effect]) throws(Sim.Violation) {
        for effect in effects {
            let id = Self.id(effect)
            guard let press = world.pressed[id], press.effect == effect else { throw Sim.Violation("N1", "\(effect) is not what was pressed") }
            world.sends[id, default: 0] += 1
            guard world.sends[id]! <= press.count else { throw Sim.Violation("N1", "\(id) went \(world.sends[id]!) times for \(press.count) presses") }
            world.out.append(Sent(effect: effect))
        }
    }

    private static func id(_ effect: ProjectRemarks.Effect) -> String {
        switch effect { case .post(let id, _, _), .tell(let id, _, _): id }
    }

    private func serve(_ world: inout World, at arg: Int, isFaulty: Bool) {
        let waiting = world.out.indices.filter { world.out[$0].answer == nil }
        guard !waiting.isEmpty else { return }
        let index = waiting[arg % waiting.count]
        let fault = isFaulty && world.faults.has(arg % 4) ? arg % 4 : nil
        if fault == nil || fault == 1 {
            switch world.out[index].effect {
            case .post(let id, _, let text): if world.posts[id] == nil { world.posts[id] = text }
            case .tell(_, _, let text): world.told.append(text)
            }
        }
        world.out[index].answer = switch fault {
        case 0: .refused(words: "no")
        case 1, 2: .lost
        case 3: .notSent
        default: .delivered
        }
        if let fault { world.tally(["refused", "lostAfter", "lostBefore", "notSent"][fault]) }
    }

    private func deliver(_ world: inout World, at arg: Int) throws(Sim.Violation) {
        let ready = world.out.indices.filter { world.out[$0].answer != nil }
        guard !ready.isEmpty else { return }
        let sent = world.out.remove(at: ready[arg % ready.count])
        if sent.answer == .delivered { world.owed[Self.id(sent.effect)] = nil }
        try tell(&world, .answered(id: Self.id(sent.effect), sent.answer!))
    }

    private func invariants(_ world: World) throws(Sim.Violation) {
        for (id, text) in world.owed where world.remarks.remarks.first(where: { $0.id == id })?.text != text {
            throw Sim.Violation("N2", "'\(text)' is nowhere")
        }
        for subject in Self.subjects {
            // What is typed is seen by selecting in the document again.
            var again = world.remarks
            _ = again.apply(.select(subject, passage: "p"))
            guard again.draft?.text ?? "" == world.typed[subject.place] ?? "" else {
                throw Sim.Violation(again.draft?.text.isEmpty == false ? "N5" : "N2", "\(subject.place) holds '\(again.draft?.text ?? "")' and '\(world.typed[subject.place] ?? "")' was typed")
            }
        }
        for remark in world.remarks.remarks {
            let effect = world.pressed[remark.id]!.effect
            let isHeld = switch effect {
            case .post(let id, _, _): world.posts[id] != nil
            case .tell(_, _, let text): world.told.contains(text)
            }
            switch remark.state {
            case .sent: guard isHeld else { throw Sim.Violation("N4", "\(remark.id) is said to be sent and is not") }
            case .refused: guard !isHeld else { throw Sim.Violation("N4", "\(remark.id) arrived and is said not to have") }
            case .sending, .unsure: break
            }
        }
    }
}

final class ProjectRemarksModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheComments() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectRemarksModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 101)
        for _ in 0..<2_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectRemarksModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectRemarksModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["anotherPassage", "selectedWhileWriting", "retried", "toProject", "toThread", "refused", "lostAfter", "lostBefore", "notSent"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 103)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectRemarksModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectRemarksModel(), seeds: seeds), [])
    }

    /// `SIM_REPLAY=<hex> swift test --filter ProjectRemarksModelTests/testReplay` prints one seed step by step.
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(ProjectRemarksModel(), seed: seed) { print($0) }
    }
}
