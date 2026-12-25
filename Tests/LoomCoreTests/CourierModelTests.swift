import XCTest
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The simulation of the composer that reaches every project: a person who types, picks,
/// sends, tries again and stops, while tickets come and go and the daemon loses what is sent.
///
/// The production `Courier` and `AddressRule` run. The fake daemon keeps what arrived, by id for
/// a project and in order for a worker, as the real one does. Faults, one bit each: 0 the reply
/// is lost after the message arrived, 1 the message is lost, 2 the daemon refuses, 3 no daemon
/// is connected, 4 a ticket goes between two keystrokes, 5 a stop fails.
///
/// Rules: D1 to D7, as listed on `Courier`.
struct CourierModel: SimSpec {
    static let modes = 2
    static let maxSteps = 56

    enum Fault: Int {
        case replyLost = 0, messageLost, refused, notSent, ticketGone, stopFails
    }

    struct Message: Equatable {
        let id: String
        let text: String
        let recipient: Recipient
    }

    struct World {
        var courier = Courier(seed: "c")
        var faults: Sim.FaultMask
        var tickets: [AddressBook.Ticket] = []
        var projects: [AddressBook.Project] = []
        /// What is out, and what the daemon holds.
        var out: [Message] = []
        var held: [Message] = []
        /// How many times the person meant each text for each recipient.
        var meant: [Message] = []
        var ids: [String: Message] = [:]
        var lost: Set<String> = []
        /// The attempts before each one, as the person tried a message to a worker again.
        var earlier: [String: [String]] = [:]
        var stops: [String] = []
        var stopsMeant = 0
        var stopsSent = 0
        var typed = ""
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
        func holds(_ id: String) -> Bool { held.contains { $0.id == id } }
        /// Whether any attempt at this message was never answered.
        func isInDoubt(_ id: String) -> Bool { ((earlier[id] ?? []) + [id]).contains(where: lost.contains) }
    }

    static let drafts = [
        "", "fix the 880 layout", "the peer dial retry is unbounded", "the 880 layout clips, and can we ship tonight?",
        "ask loom desktop about the layout", "what is left in loom?", "hello", "dial", "loom and btcd disagree",
        String(repeating: "x", count: ProjectPost.limit + 1),
    ]

    static let all: [AddressBook.Ticket] = [
        .init(id: "t1", project: "a", title: "Fit project page at 880pt", session: "s1"),
        .init(id: "t2", project: "b", title: "Bound the peer dial retry", session: "s2"),
        .init(id: "t3", project: "b", title: "Dial timeout docs", session: nil),
        .init(id: "t4", project: "c", title: "Layout of the 880 docs", session: "s4"),
    ]

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(faults: faults)
        world.projects = mode == 0
            ? [.init(id: "a", name: "loom-desktop"), .init(id: "b", name: "btcd"), .init(id: "c", name: "loom")] : [.init(id: "b", name: "btcd")]
        world.tickets = Self.all.filter { ticket in ticket.id != "t4" && world.projects.contains { $0.id == ticket.project } }
        _ = world.courier.apply(.book(book(world)))
        return world
    }

    private func book(_ world: World) -> AddressBook { AddressBook(projects: world.projects, tickets: world.tickets) }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let mask = world.faults
        let faulty = { (fault: Fault) in mask.has(fault.rawValue) }
        switch kind {
        case 0, 1: try type(&world, Self.drafts[arg % Self.drafts.count])
        case 2, 3, 4: try send(&world)
        case 5:
            guard !world.courier.parts.isEmpty else { break }
            let index = arg % world.courier.parts.count
            let choices = world.courier.choices(for: world.courier.parts[index])
            guard !choices.isEmpty else { break }
            let choice = choices[arg / 2 % choices.count]
            try perform(&world, world.courier.apply(.choose(part: index, choice)))
            guard world.courier.parts[index].address.recipient == choice else { throw Sim.Violation("D2", "a pick was not taken") }
            world.count("choose")
        case 6, 7: try answer(&world, arg, fault: nil)
        case 8, 9:
            let fault = [Fault.replyLost, .messageLost, .refused, .notSent][arg % 4]
            try answer(&world, arg / 4, fault: faulty(fault) ? fault : nil)
        case 10: try change(&world, arg, mayGo: faulty(.ticketGone))
        case 11: try retry(&world, arg)
        case 12:
            guard let receipt = pick(world, arg) else { break }
            let gives = if case .refused = receipt.state { true } else { false }
            let before = world.typed
            try perform(&world, world.courier.apply(.edit(id: receipt.id)))
            if gives {
                world.typed = before.isEmpty ? receipt.text : receipt.text + "\n" + before
                world.count("edit")
            }
        case 13: try stop(&world, arg, fails: faulty(.stopFails))
        case 14:
            guard let receipt = pick(world, arg), let project = world.projects.first(where: { .project($0.id) != receipt.recipient }) else { break }
            world.meant.append(Message(id: "", text: receipt.text, recipient: .project(project.id)))
            world.count("alsoAsk")
            try perform(&world, world.courier.apply(.alsoAsk(id: receipt.id, project: project.id)))
        default: try perform(&world, world.courier.apply(.keepAsOne(arg % 2 == 0)))
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        while !world.out.isEmpty { try answer(&world, 0, fault: nil) }
        while !world.stops.isEmpty { try stop(&world, 1, fails: false) }

        // A person tries again what did not go, and everything they wrote is delivered.
        for _ in 0..<100 {
            guard let receipt = world.courier.receipts.first(where: \.holdsText) else { break }
            try press(&world, retry: receipt)
            while !world.out.isEmpty { try answer(&world, 0, fault: nil) }
        }
        guard world.courier.receipts.allSatisfy({ $0.state == .delivered }) else { throw Sim.Violation("D4", "a message is still not delivered after every try was answered") }
        try invariants(world)
    }

    func snapshot(_ world: World) -> String {
        "text=\(world.courier.text.prefix(12)) parts=\(world.courier.parts.map { "\($0.address)" }) receipts=\(world.courier.receipts.map { "\($0.id) \($0.state) \(String(describing: $0.stop))" }) held=\(world.held.map(\.id)) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The person

    private func type(_ world: inout World, _ text: String) throws(Sim.Violation) {
        world.typed = text
        try perform(&world, world.courier.apply(.typed(text)))
        for part in world.courier.parts {
            guard text.contains(part.text) else { throw Sim.Violation("D4", "'\(part.text.prefix(20))' is not what was typed") }
        }
    }

    private func send(_ world: inout World) throws(Sim.Violation) {
        let shown = world.courier.parts
        let isReady = !shown.isEmpty && shown.allSatisfy { $0.address.recipient != nil } && world.typed.count <= ProjectPost.limit
        let before = world.out.count
        if isReady {
            for part in shown { world.meant.append(Message(id: "", text: part.text, recipient: part.address.recipient!)) }
        }
        try perform(&world, world.courier.apply(.send))
        let sent = world.out.dropFirst(before)
        guard isReady else {
            guard sent.isEmpty else { throw Sim.Violation("D3", "sent \(sent.map(\.id)) while a part had no recipient") }
            return
        }
        guard sent.map(\.text) == shown.map(\.text), sent.map(\.recipient) == shown.map({ $0.address.recipient! }) else {
            throw Sim.Violation("D1", "the composer showed \(shown.map(\.address)) and sent \(sent.map(\.recipient))")
        }
        world.typed = ""
        world.count(sent.count > 1 ? "split" : "send")
    }

    private func pick(_ world: World, _ arg: Int) -> Courier.Receipt? {
        world.courier.receipts.isEmpty ? nil : world.courier.receipts[arg % world.courier.receipts.count]
    }

    private func retry(_ world: inout World, _ arg: Int) throws(Sim.Violation) {
        guard let receipt = pick(world, arg) else { return }
        try press(&world, retry: receipt)
    }

    private func press(_ world: inout World, retry receipt: Courier.Receipt) throws(Sim.Violation) {
        let mayGo = switch receipt.state {
        case .refused, .unsure: true
        case .sending, .delivered: false
        }
        let before = world.out.count

        // Trying a worker again is meant as one more message, since the receipt said it may
        // have arrived. Trying a project again is the same wish.
        if mayGo, case .worker = receipt.recipient, receipt.state == .unsure { world.meant.append(Message(id: "", text: receipt.text, recipient: receipt.recipient)) }
        try perform(&world, world.courier.apply(.retry(id: receipt.id)))
        guard (world.out.count > before) == mayGo else { throw Sim.Violation("D1", "a retry of a message that is \(receipt.state) sent \(world.out.count - before)") }
        if mayGo {
            world.count("retry")
            if let sent = world.out.last, sent.id != receipt.id {
                world.earlier[sent.id] = (world.earlier[receipt.id] ?? []) + [receipt.id]
                world.count("sendAgain")
            }
        }
    }

    private func stop(_ world: inout World, _ arg: Int, fails: Bool) throws(Sim.Violation) {
        if arg % 2 == 1, !world.stops.isEmpty {
            let id = world.stops.removeFirst()
            try perform(&world, world.courier.apply(.stopped(id: id, problem: fails ? "no" : nil)))
            world.count(fails ? "stopFailed" : "stopped")
            return
        }
        guard let receipt = pick(world, arg / 2) else { return }
        let sent = world.stopsSent
        let mayStop = switch receipt.stop {
        case .offered?, .failed?: true
        case .stopping?, .stopped?, nil: false
        }
        try perform(&world, world.courier.apply(.stop(id: receipt.id)))
        guard world.stopsSent - sent == (mayStop ? 1 : 0) else { throw Sim.Violation("D7", "a press on Stop sent \(world.stopsSent - sent) while it was \(String(describing: receipt.stop))") }
        if mayStop { world.stopsMeant += 1 }
    }

    // MARK: The world

    private func change(_ world: inout World, _ arg: Int, mayGo: Bool) throws(Sim.Violation) {
        let ticket = Self.all[arg % Self.all.count]
        if world.tickets.contains(ticket) {
            guard mayGo else { return }
            world.tickets.removeAll { $0 == ticket }
            world.count("ticketGone")
        } else if world.projects.contains(where: { $0.id == ticket.project }) {
            world.tickets.append(ticket)
        }
        let before = world.courier.parts
        try perform(&world, world.courier.apply(.book(book(world))))
        for (old, new) in zip(before, world.courier.parts) where old.address.recipient != new.address.recipient {
            guard new.address.recipient == nil, book(world).name(of: old.address.recipient!) == nil else {
                throw Sim.Violation("D2", "a read moved '\(old.text)' from \(String(describing: old.address.recipient)) to \(String(describing: new.address.recipient))")
            }
            world.count("recipientGone")
        }
    }

    private func perform(_ world: inout World, _ effects: [Courier.Effect]) throws(Sim.Violation) {
        for effect in effects {
            let message: Message
            switch effect {
            case .post(let id, let project, let text): message = Message(id: id, text: text, recipient: .project(project))
            case .tell(let id, let session, let text):
                guard let receipt = world.courier.receipts.first(where: { $0.id == id }), case .worker(_, _, session) = receipt.recipient else { throw Sim.Violation("D1", "\(id) went to \(session), which no receipt names") }
                message = Message(id: id, text: text, recipient: receipt.recipient)
            case .interrupt(let id, _):
                world.stops.append(id)
                world.stopsSent += 1
                continue
            case .readBoard: continue
            case .readPublishing(let project):
                // A read that fails leaves the setting unknown, and it is asked for again.
                if world.faults.has(Fault.notSent.rawValue), world.out.isEmpty {
                    _ = world.courier.apply(.publishingUnread(project: project))
                    world.count("publishingUnread")
                } else {
                    _ = world.courier.apply(.publishes(project: project, true))
                    world.count("readPublishing")
                }
                continue
            }
            if let known = world.ids[message.id], known != message { throw Sim.Violation("D6", "\(message.id) named \(known) and then \(message)") }
            guard !world.out.contains(where: { $0.id == message.id }) else { throw Sim.Violation("D1", "\(message.id) was sent while it was out") }
            world.ids[message.id] = message
            world.out.append(message)
        }
    }

    private func answer(_ world: inout World, _ arg: Int, fault: Fault?) throws(Sim.Violation) {
        guard !world.out.isEmpty else { return }
        let message = world.out.remove(at: arg % world.out.count)
        var answer = Courier.Answer.delivered
        switch fault {
        case .messageLost: answer = .lost
        case .notSent: answer = .notSent
        case .refused where !world.holds(message.id): answer = .refused(words: "no")
        default:
            // A project knows an id it has seen. A worker takes whatever comes.
            if case .project = message.recipient, world.holds(message.id) {} else { world.held.append(message) }
            if fault == .replyLost { answer = .lost }
        }
        if answer == .lost { world.lost.insert(message.id) }
        world.count("\(answer)".split(separator: "(").first.map(String.init) ?? "")
        try perform(&world, world.courier.apply(.answered(id: message.id, answer)))
        guard let receipt = world.courier.receipts.first(where: { $0.id == message.id }) else {
            guard answer == .delivered else { throw Sim.Violation("D4", "\(message.id) was not delivered and its receipt is gone") }
            return
        }
        let isTrue = switch receipt.state {
        case .delivered: world.holds(message.id)
        case .refused: !world.holds(message.id) && !world.isInDoubt(message.id)
        case .unsure: world.isInDoubt(message.id)
        case .sending: false
        }
        guard isTrue else { throw Sim.Violation("D5", "\(message.id) is \(receipt.state) after \(answer), and the daemon \(world.holds(message.id) ? "holds" : "does not hold") it") }
    }

    // MARK: Rules

    private func invariants(_ world: World) throws(Sim.Violation) {
        guard world.courier.text == world.typed else { throw Sim.Violation("D4", "the field holds '\(world.courier.text.prefix(20))' and the person typed '\(world.typed.prefix(20))'") }
        for message in world.held {
            let arrived = world.held.filter { $0.text == message.text && $0.recipient == message.recipient }.count
            let meant = world.meant.filter { $0.text == message.text && $0.recipient == message.recipient }.count
            guard arrived <= meant else { throw Sim.Violation("D1", "'\(message.text.prefix(20))' reached \(message.recipient) \(arrived) times and was meant \(meant) times") }
        }
        for message in world.out where !world.courier.receipts.contains(where: { $0.id == message.id && $0.state == .sending }) {
            throw Sim.Violation("D4", "\(message.id) is out and no receipt says so")
        }
        guard world.stopsSent == world.stopsMeant else { throw Sim.Violation("D7", "\(world.stopsSent) stops went out for \(world.stopsMeant) presses") }
    }
}

final class CourierModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheComposer() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(CourierModel(), runs: Sim.runs(default: 1_500), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 81)
        for _ in 0..<800 {
            let length = 3 + Int(rng.next() % UInt64(CourierModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(CourierModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        let wanted = [
            "send", "split", "choose", "delivered", "refused", "lost", "notSent", "retry", "edit", "stopped", "stopFailed", "alsoAsk",
            "ticketGone", "recipientGone", "readPublishing", "publishingUnread", "sendAgain",
        ]
        for key in wanted where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 83)
        let seeds = (0..<200).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(CourierModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(CourierModel(), seeds: seeds), [])
    }
}
