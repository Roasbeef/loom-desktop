import XCTest
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The simulation of a project's page: a person who types, sends, changes their mind and walks
/// away, against a daemon that loses requests and replies.
///
/// The production `ProjectDesk` runs, and what it posts becomes tickets that the production
/// `ProjectPlaces` groups and counts, so a run goes from a keystroke to the numbers on the
/// project's card. The fake daemon is strict where the real one is: a request id it has seen
/// changes nothing, and it records a violation when an id arrives with another text, or a
/// create key with other parameters. Faults, one bit each: 0 the reply is lost after the post
/// was applied, 1 the request is lost before it arrives, 2 the daemon refuses, 3 no daemon is
/// connected, 4 a session is made and its first message is not acknowledged.
///
/// Rules: J1 an id names one text. J2 a request is posted once for each time the person meant
/// it, however often it was retried. J3 what is typed is the person's until the daemon holds
/// it. J4 one request, one dispatch and one requeue of a message are out at a time. J5 what
/// the page says of a request is true of the daemon. J6 a new session takes the window only
/// from the page it was started on. J7 the page lists every ticket once and its card counts
/// what the page lists.
struct ProjectDeskModel: SimSpec {
    static let modes = 1
    static let maxSteps = 48

    enum Fault: Int {
        case replyLost = 0, requestLost, refused, notSent, promptLost
    }

    struct Post: Equatable {
        let id: String
        let text: String
    }

    struct World {
        var desk = ProjectDesk(seed: "desk")
        var faults: Sim.FaultMask
        /// What the person typed and has not seen accepted.
        var typed = ""
        /// The daemon's triggers, in the order they arrived, and the ones the app has read.
        var triggers: [Post] = []
        var board: [Post] = []
        /// How many times the person meant each text to be posted.
        var meant: [String: Int] = [:]
        /// The last request, while nobody knows whether it arrived.
        var unsure: Post?
        var out: Post?
        var answered: [Post] = []
        var launch: DispatchForm.Request?
        var keys: [String: [String]] = [:]
        var sessions = 0
        var isShowing = true
        var opened: [String] = []
        var requeues: [String] = []
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
        func holds(_ id: String) -> Bool { triggers.contains { $0.id == id } }
    }

    static let texts = ["", "fix a", "fix b", " fix a\n", "  ", String(repeating: "x", count: ProjectPost.limit + 1)]

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World { World(faults: faults) }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let mask = world.faults
        let faulty = { (fault: Fault) in mask.has(fault.rawValue) }
        switch kind {
        case 0, 1: try type(&world, Self.texts[arg % Self.texts.count])
        case 2: try submit(&world)
        case 3: if arg % 2 == 0 { try submit(&world) } else { try choose(&world, Self.texts[(arg / 2) % Self.texts.count]) }
        case 4: try answer(&world, fault: nil)
        case 5:
            let fault = [Fault.replyLost, .requestLost, .refused, .notSent][arg % 4]
            try answer(&world, fault: faulty(fault) ? fault : nil)
        case 6:
            // An answer to a request that is settled changes nothing.
            guard let old = world.answered.last, old.id != world.out?.id else { break }
            let before = world.desk
            let effects = world.desk.apply(.answered(id: old.id, .refused(code: "forbidden", message: "")))
            guard effects.isEmpty, world.desk == before else { throw Sim.Violation("J5", "a stale answer to \(old.id) changed the page") }
        case 7: _ = world.desk.apply(.mode(arg % 2 == 0 ? .ask : .session))
        case 8:
            _ = world.desk.apply(.form([
                .daemon("local", disk: .elsewhere), .workspace("/w", folder: .ok("/w"), worktreeProblem: nil),
                .prompt(arg % 3 == 0 ? "" : "do \(arg)"),
            ]))
        case 9: try launch(&world)
        case 10: try finishLaunch(&world, promptLost: false)
        case 11: try finishLaunch(&world, promptLost: faulty(.promptLost))
        case 12: world.isShowing.toggle()
        case 13: try offer(&world, "t\(arg % 2)")
        case 14: try answerOffer(&world, refused: arg % 2 == 0 && faulty(.refused))
        default:
            let made = world.desk.form.createdID
            for effect in world.desk.apply(.openedUnsent) {
                guard effect == .open(session: made ?? "") else { throw Sim.Violation("J6", "\(effect) opens no session that was made") }
                world.count("openedUnsent")
            }
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        // The world finishes what is out, and a person who was told to try again does.
        try answer(&world, fault: nil)
        if let unsure = world.unsure {
            try type(&world, unsure.text)
            try submit(&world)
            try answer(&world, fault: nil)
        }
        try finishLaunch(&world, promptLost: false)
        while !world.requeues.isEmpty { try answerOffer(&world, refused: false) }
        guard !world.desk.isPosting, !world.desk.form.isSending, world.desk.offering.isEmpty else {
            throw Sim.Violation("J4", "something is still out once everything was answered")
        }
        guard world.board == world.triggers else { throw Sim.Violation("J7", "the page read \(world.board.count) of \(world.triggers.count) tickets") }
        try invariants(world)
    }

    func snapshot(_ world: World) -> String {
        "desk=\(world.desk.text.prefix(12))|\(world.desk.mode)|\(world.desk.notice.map { "\($0.kind)" } ?? "-")|\(world.desk.form.requestKey) triggers=\(world.triggers.map(\.id)) sessions=\(world.sessions) opened=\(world.opened) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The person

    private func type(_ world: inout World, _ text: String) throws(Sim.Violation) {
        world.typed = text
        guard world.desk.apply(.typed(text)).isEmpty else { throw Sim.Violation("J4", "typing sent something") }
    }

    private func submit(_ world: inout World) throws(Sim.Violation) {
        try sent(&world, ProjectPost.text(world.typed), world.desk.apply(.submit))
    }

    /// One of the answers a question suggests goes out in its own words, over whatever is typed.
    private func choose(_ world: inout World, _ answer: String) throws(Sim.Violation) {
        try sent(&world, ProjectPost.text(answer), world.desk.apply(.choose(answer)))
        world.count("choose")
    }

    private func sent(_ world: inout World, _ words: String?, _ effects: [ProjectDesk.Effect]) throws(Sim.Violation) {
        guard world.out == nil, let words else {
            guard effects.isEmpty else { throw Sim.Violation("J4", "a press that is not allowed sent \(effects)") }
            return
        }
        guard case .post(let id, let text)? = effects.first, effects.count == 1 else {
            throw Sim.Violation("J4", "a press on a request that can be sent did \(effects)")
        }
        guard text == words else { throw Sim.Violation("J3", "\(text.prefix(20)) was sent for \(words.prefix(20))") }

        // Pressing again on a text nobody answered is the same wish, and anything else is a new one.
        if world.unsure?.text != words { world.meant[words, default: 0] += 1 }
        world.unsure = nil
        world.out = Post(id: id, text: text)
        world.count("post")
    }

    private func launch(_ world: inout World) throws(Sim.Violation) {
        for effect in world.desk.apply(.launch) {
            guard case .dispatch(let request) = effect, world.launch == nil else { throw Sim.Violation("J4", "a launch did \(effect)") }
            world.launch = request
            world.count("launch")
        }
    }

    private func offer(_ world: inout World, _ trigger: String) throws(Sim.Violation) {
        for effect in world.desk.apply(.offerAgain(trigger: trigger)) {
            guard effect == .requeue(trigger: trigger), !world.requeues.contains(trigger) else {
                throw Sim.Violation("J4", "\(trigger) was queued again while a requeue of it was out")
            }
            world.requeues.append(trigger)
        }
    }

    // MARK: The daemon

    private func answer(_ world: inout World, fault: Fault?) throws(Sim.Violation) {
        guard let out = world.out else { return }
        world.out = nil
        world.answered.append(out)
        var answer: ProjectDesk.Answer
        switch fault {
        case .requestLost:
            answer = .lost
        case .notSent:
            answer = .notSent
        case .refused where !world.holds(out.id):
            answer = .refused(code: "bad_request", message: "no")
        default:
            let isRepeat = world.holds(out.id)
            if let known = world.triggers.first(where: { $0.id == out.id }), known.text != out.text {
                throw Sim.Violation("J1", "\(out.id) named \(known.text) and then \(out.text)")
            }
            if !isRepeat { world.triggers.append(out) }
            answer = .posted(ProjectPostReceipt(["trigger": .string("tr-\(out.id)"), "repeated": .bool(isRepeat)])!)
            if fault == .replyLost { answer = .lost }
        }
        world.count("\(answer)".split(separator: "(").first.map(String.init) ?? "")
        var isAccepted = false
        if case .posted = answer { isAccepted = true }
        if answer == .lost || answer == .notSent { world.unsure = out }
        if isAccepted, ProjectPost.text(world.typed) == out.text { world.typed = "" }

        let effects = world.desk.apply(.answered(id: out.id, answer))
        let mayHaveArrived = isAccepted || answer == .lost
        guard effects == (mayHaveArrived ? [.readBoard] : []) else { throw Sim.Violation("J7", "\(answer) led to \(effects)") }
        if mayHaveArrived {
            // The page changes only when the app has read the board, so it is checked then.
            world.board = world.triggers
            try page(world)
        }

        // The page says a request is posted only when the daemon holds it, says it failed only
        // when this attempt left nothing there, and otherwise says that it does not know.
        guard let kind = world.desk.notice?.kind else { throw Sim.Violation("J5", "the page says nothing of \(answer)") }
        let isTrue = switch kind {
        case .posted: isAccepted
        case .refused: answer != .lost && !isAccepted
        case .unknown: answer == .lost
        }
        guard isTrue else { throw Sim.Violation("J5", "the page says \(kind) of \(answer)") }
    }

    private func finishLaunch(_ world: inout World, promptLost: Bool) throws(Sim.Violation) {
        guard let request = world.launch else { return }
        world.launch = nil
        if let known = world.keys[request.requestKey] {
            throw Sim.Violation("O4", "key \(request.requestKey) was used for \(known) and again for \(request.createParameters)")
        }
        world.keys[request.requestKey] = request.createParameters
        world.sessions += 1
        let session = "s\(world.sessions)"
        let result: DispatchForm.Result = promptLost ? .createdButUnsent(session: session, words: "unsent") : .sent(session: session)
        let effects = world.desk.apply(.launched(result, isShowing: world.isShowing))
        let wanted: [ProjectDesk.Effect] = !promptLost && world.isShowing ? [.open(session: session)] : []
        guard effects == wanted else { throw Sim.Violation("J6", "\(result) with the page \(world.isShowing ? "shown" : "left") led to \(effects)") }
        if !wanted.isEmpty { world.opened.append(session) }
        world.count(promptLost ? "promptLost" : world.isShowing ? "opened" : "leftAlone")
    }

    private func answerOffer(_ world: inout World, refused: Bool) throws(Sim.Violation) {
        guard !world.requeues.isEmpty else { return }
        let trigger = world.requeues.removeFirst()
        _ = world.desk.apply(.offered(trigger: trigger, refused ? .refused(code: "bad_request", message: "") : .queued))
        guard (world.desk.offerProblems[trigger] != nil) == refused, !world.desk.offering.contains(trigger) else {
            throw Sim.Violation("J5", "the page does not say what came of \(trigger)")
        }
        world.count(refused ? "offerRefused" : "offered")
    }

    // MARK: Rules

    private func invariants(_ world: World) throws(Sim.Violation) {
        guard world.desk.text == world.typed else {
            throw Sim.Violation("J3", "the field holds '\(world.desk.text.prefix(20))' and the person typed '\(world.typed.prefix(20))'")
        }
        guard world.desk.isPosting == (world.out != nil) else { throw Sim.Violation("J4", "the page and the wire disagree about a request being out") }
        for text in Set(world.triggers.map(\.text)).sorted() {
            let posted = world.triggers.filter { $0.text == text }.count
            guard posted <= world.meant[text, default: 0] else {
                throw Sim.Violation("J2", "'\(text)' was posted \(posted) times and meant \(world.meant[text, default: 0])")
            }
        }
    }

    /// The page and the card the app draws from what it has read.
    private func page(_ world: World) throws(Sim.Violation) {
        let stages = ["person/answer", "person/check", "working", "ended/closed"]
        let tickets = world.board.enumerated().map { index, post -> JSONValue in
            ["id": .string(post.id), "title": .string(post.text), "stage": .string(stages[index % stages.count]), "opened_ms": .int(Int64(index))]
        }
        var counts: [String: JSONValue] = [:]
        for index in world.board.indices {
            let stage = stages[index % stages.count]
            counts[stage] = .int(Int64((counts[stage]?.int ?? 0) + 1))
        }

        // The board carries one page, so with more tickets than that the card counts past it.
        let carried = Array(tickets.prefix(3))
        let summary = ProjectSummary(["id": "p", "workspace": "/w", "counts": .object(counts)])!
        let state = ProjectState(summary: summary, page: ProjectPage([
            "project": "p", "revision": 1, "total": .int(Int64(tickets.count)), "tickets": .array(carried),
        ]))
        let work = ProjectPlaces.work(state, sessions: [], activity: [:], needing: [], projects: [summary])
        let card = ProjectPlaces.card(state, work: work)
        guard work.flatMap(\.items).map(\.id).sorted() == world.board.prefix(3).map({ "ticket/\($0.id)" }).sorted() else {
            throw Sim.Violation("J7", "the page lists \(work.flatMap(\.items).map(\.id)) for \(world.board.map(\.id))")
        }
        let waiting = world.board.indices.filter { $0 % stages.count == 0 }.count
        let reading = world.board.indices.filter { $0 % stages.count == 1 }.count
        guard card.needing == waiting, card.reviewing == reading, card.tickets == world.board.count else {
            throw Sim.Violation("J7", "the card counts \(card.needing), \(card.reviewing) and \(card.tickets) for \(waiting), \(reading) and \(world.board.count)")
        }
    }
}

final class ProjectDeskModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfThePage() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectDeskModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 61)
        for _ in 0..<3_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectDeskModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectDeskModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        let wanted = ["post", "posted", "refused", "lost", "notSent", "launch", "opened", "leftAlone", "promptLost", "openedUnsent", "offered", "offerRefused"]
        for key in wanted where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 63)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectDeskModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectDeskModel(), seeds: seeds), [])
    }

    /// The bug the view had: a word added and taken back dropped the id of a request that may
    /// have arrived, so pressing again could post it twice.
    func testATextTypedBackAfterALostReplyKeepsItsId() {
        var desk = ProjectDesk(seed: "d")
        _ = desk.apply(.typed("fix it"))
        let first = desk.apply(.submit)
        guard case .post(let id, _)? = first.first else { return XCTFail("nothing was sent") }
        _ = desk.apply(.answered(id: id, .lost))
        XCTAssertEqual(desk.notice?.kind, .unknown)
        _ = desk.apply(.typed("fix it now"))
        _ = desk.apply(.typed("fix it "))
        XCTAssertEqual(desk.apply(.submit), first)
    }

    func testIdsFitTheDaemonsAlphabetAndBound() {
        var desk = ProjectDesk(seed: "desktop-" + UUID().uuidString.lowercased())
        _ = desk.apply(.typed("x"))
        guard case .post(let id, _)? = desk.apply(.submit).first else { return XCTFail("nothing was sent") }
        XCTAssertLessThanOrEqual(id.count, 64)
        XCTAssertTrue(id.allSatisfy { $0.isLetter || $0.isNumber || "_-.".contains($0) })
    }
}
