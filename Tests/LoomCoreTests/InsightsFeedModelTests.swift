import XCTest
import LoomKit
import MissionKit
@testable import LoomKit
@testable import LoomCore

/// The simulation of the Agent feed: what it reads from two daemons, when, and what the page keeps
/// of the answers.
///
/// The production `InsightsFeed` runs. The world is a clock, a page that opens and closes, two
/// daemons that are `FakeControl`s with the feed's half (`FakeInsights`), and an outbox of commands
/// the core sent whose answers have not been delivered. An op delivers one answer, or moves time,
/// or presses something, or changes the daemon under the page. Answers come back per daemon in the
/// order sent, as the control lane delivers them.
///
/// Faults, one bit each: 0 the next read is refused, 1 the next read fails in transport, 2 a mark
/// is stored and its reply is lost, 3 a caught-up press is stored and its reply is lost, 4 the
/// flag is turned off, 5 the daemon restarts with a new epoch, 6 a rebuilt copy carries
/// `mark_reset: "rewind"`, 7 a caught-up mark is skipped with `unavailable`, 8 a card's records are
/// refused as `not_resident`.
///
/// Rules, checked after every step. G1 never two reads out to one daemon. G2 a refused or failed
/// read never removes a head or a row the page was showing. G3 a mark is reported saved only after
/// the daemon stored it. G4 a catch-up sends batches of at most 24 distinct sessions and then
/// asks for exactly one re-read. G5 no read is sent while the page is closed. G6 the flag being
/// off is never drawn as an error. G7 no read is refused for the allowance. G8 every list is
/// within the daemon's bound. G9 a quiet read comes a full period after the last read ended. G10
/// every mark press gets exactly one result. G13 no command goes to a daemon that is down. G14 once a daemon is up and no read is out, the page is never drawn as waiting or reading. S1 a
/// card's records are read once for each time it is opened, and never while the page is closed or for a
/// card nobody opened. G15 the page's "a catch-up is under way" holds exactly while some daemon is still sending batches or has not read the result, and never after the heal. S2 a read of records shares the daemon's one place in flight and its spacing
/// with the page's reads (G1). S3 a refusal of the records is words in the card and never an error
/// of the page. In the heal: G11 every daemon that is up and has the flag on is shown whole and equal to what it
/// holds, and every daemon with it off is said to be off.
struct InsightsFeedModel: SimSpec {
    static let modes = 4
    static let maxSteps = 80

    enum Fault: Int {
        case refuse = 0, fail, lostMark, lostCaughtUp, flagOff, restart, rewind, skipUnavailable, notResident
    }

    static let names = ["d1", "d2"]

    struct Sent {
        let token: Int
        let daemon: String
        let effect: InsightsFeed.Effect
        let epoch: String
        /// The connection this command went out on is gone, so its answer is a closed socket.
        var isDead = false
    }

    struct World {
        var core = InsightsFeed()
        var now = 0
        var daemons: [String: FakeControl] = [:]
        var isUp: [String: Bool] = [:]
        var outbox: [Sent] = []
        var isOpen = false
        var faults: Sim.FaultMask
        var refuseNext: Set<String> = []
        var failNext: Set<String> = []
        var owedReread: [String: Int] = [:]
        var markOwed: [String: Int] = [:]
        var census: [String: Int] = [:]
        var violations: [Sim.Violation] = []
        var presses = 0
        /// The daemon and the word of each mark press sent and not yet answered, by session and card.
        var sentMark: [String: [(daemon: String, word: String)]] = [:]
        /// The sessions the page was showing after the last step, which G2 holds the next one to.
        var shownBefore: Set<String> = []
        /// When each daemon's last whole read ended, from the core's own flip to not reading.
        var lastEnd: [String: Int] = [:]
        /// When each daemon was last sent a read, which two reads are held at least the gap apart from.
        var lastSend: [String: Int] = [:]
        /// How many reads of a card's records the page is owed: one for each press the core took.
        var sourceOwed: [InsightCardRef: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(faults: faults)

        // Mode 1 holds more sessions than one request can carry, so the batches show. Mode 2 has a
        // daemon that holds none, and mode 3 has two, which is a fresh install.
        let counts = [[5, 4], [30, 3], [0, 3], [0, 0]][mode]
        for (index, name) in Self.names.enumerated() {
            var fake = FakeControl()
            fake.epoch = "\(name)-e1"
            _ = fake.open()
            fake.insights.hold((0..<counts[index]).map { "\(name)s\($0 + 1)" })
            world.daemons[name] = fake
            world.isUp[name] = true
        }
        return world
    }

    // MARK: Steps

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let mask = world.faults
        let faulty = { (fault: Fault) in mask.has(fault.rawValue) }
        let name = Self.names[arg % 2]
        switch kind {
        case 0: connectAll(&world)
        case 1:
            if world.isOpen, arg % 3 != 0 {
                world.isOpen = false
                world.owedReread = [:]
                feed(&world, .closed)
            } else { deliver(&world, name, rng: &rng) }
        case 2: feed(&world, .refreshPressed)
        case 3, 4: deliver(&world, name, rng: &rng)
        case 5:
            if arg % 2 == 0 { pressSource(&world, arg) } else { deliver(&world, name, rng: &rng) }
        case 6:
            world.now += [50, 400, 1_000, 5_000, 60_000][arg % 5]
            feed(&world, .tick)
        case 7:
            if let due = world.core.nextDue { world.now = max(world.now, due) }
            feed(&world, .tick)
        case 8: pressMark(&world, arg)
        case 9: pressCatchUp(&world, arg)
        case 10: toggleDaemon(&world, name)
        case 11:
            if faulty(.flagOff) { world.daemons[name]?.insights.isOn.toggle() } else { deliver(&world, name, rng: &rng) }
        case 12:
            if faulty(.restart) { restart(&world, name, told: arg >= 8) } else { deliver(&world, name, rng: &rng) }
        case 13:
            if arg % 2 == 0, faulty(.refuse) { world.refuseNext.insert(name) }
            else if arg % 2 == 1, faulty(.fail) { world.failNext.insert(name) }
            else { deliver(&world, name, rng: &rng) }
        case 14: rebuild(&world, name, arg)
        default:
            while !world.outbox.isEmpty { deliver(&world, world.outbox[0].daemon, rng: &rng) }
        }
        try check(&world)
    }

    // MARK: Heal

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        world.faults = .none
        world.refuseNext = []
        world.failNext = []
        for name in Self.names { world.daemons[name]?.insights.skipsUnavailable = false }
        connectAll(&world)
        let end = world.now + 130_000
        for _ in 0..<2_000 where world.now < end {
            while !world.outbox.isEmpty { deliver(&world, world.outbox[0].daemon, rng: &rng) }
            try check(&world)
            let next = max(world.now + 1, min(world.core.nextDue ?? end, end))
            world.now = next
            feed(&world, .tick)
        }
        for _ in 0..<200 where !world.outbox.isEmpty || world.core.isReading {
            while !world.outbox.isEmpty { deliver(&world, world.outbox[0].daemon, rng: &rng) }
            if world.core.isReading { world.now = max(world.now + 1, world.core.nextDue ?? world.now + 1); feed(&world, .tick) }
        }
        try check(&world)
        try converge(world)
    }

    private func converge(_ world: World) throws(Sim.Violation) {
        guard world.isOpen else { return }
        for (key, owed) in world.markOwed.sorted(by: { $0.key < $1.key }) where owed != 0 {
            throw Sim.Violation("G10", "the mark press \(key) was left with \(owed) results owed")
        }
        for (name, owed) in world.owedReread.sorted(by: { $0.key < $1.key }) where owed != 0 {
            throw Sim.Violation("G4", "\(name) finished a catch-up and was not read again exactly once (\(owed) owed)")
        }
        guard !world.core.isReading else { throw Sim.Violation("G11", "the feed was still reading after the heal") }
        guard !world.core.isCatchingUpAny else { throw Sim.Violation("G15", "a catch-up was still under way after the heal") }
        for (ref, reading) in world.core.sourceReadings.sorted(by: { $0.key.session.rawValue + $0.key.id < $1.key.session.rawValue + $1.key.id }) {
            switch reading {
            case .reading: throw Sim.Violation("S1", "the records of \(ref.session.rawValue)/\(ref.id) were still being read after the heal")
            case .refused(let words) where words.isEmpty: throw Sim.Violation("S3", "a refusal of the records has no words")
            case .refused, .read: break
            }
        }
        let up = Self.names.filter { world.isUp[$0] == true }
        if !up.isEmpty, up.allSatisfy({ world.daemons[$0]?.insights.ids.isEmpty == true }), world.core.heads.isEmpty {
            guard world.core.phase == .empty else { throw Sim.Violation("G14", "every daemon that is up holds no session and the page says \(world.core.phase)") }
        }
        for name in Self.names where world.isUp[name] == true {
            guard let fake = world.daemons[name] else { continue }
            // A daemon that holds no session is never asked, so it cannot have told the core it is off.
            if !fake.insights.isOn, !fake.insights.ids.isEmpty {
                guard world.core.isOff(name) else { throw Sim.Violation("G6", "\(name) has Insights off and the page does not say so") }
                continue
            }
            for id in fake.insights.ids {
                guard let copy = fake.insights.copies[id] else { continue }
                guard let head = world.core.heads.first(where: { $0.session.rawValue == id }) else {
                    throw Sim.Violation("G11", "\(id) has no head after the heal")
                }
                guard head.mayHaveCards == !copy.isOff else { throw Sim.Violation("G11", "\(id) shows the wrong status") }
                guard !copy.isOff else { continue }
                guard let row = world.core.rows.first(where: { $0.session.rawValue == id }) else {
                    throw Sim.Violation("G11", "\(id) has no row after the heal")
                }
                guard row.view == fake.insights.view(id) else { throw Sim.Violation("G11", "\(id) shows an old view") }
                guard row.cards.map(\.id) == copy.cards else { throw Sim.Violation("G11", "\(id) shows cards \(row.cards.map(\.id)), the daemon holds \(copy.cards)") }
                for card in row.cards {
                    let mine = copy.marks[card.id].flatMap { InsightMarkKind(word: $0) }
                    guard card.myMark == mine else { throw Sim.Violation("G11", "\(id)/\(card.id) shows mark \(String(describing: card.myMark)), the daemon holds \(String(describing: mine))") }
                }
                guard row.isRewound == copy.isRewound else { throw Sim.Violation("G11", "\(id) disagrees about a rewind") }
            }
        }
    }

    func snapshot(_ world: World) -> String {
        let core = world.core
        let marks = world.daemons.keys.sorted().map { name in
            "\(name):" + (world.daemons[name]?.insights.copies.keys.sorted().map { id in
                (world.daemons[name]?.insights.copies[id]?.marks.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",") ?? "")
            }.joined(separator: "|") ?? "")
        }
        return "now=\(world.now) open=\(world.isOpen) phase=\(core.phase) heads=\(core.heads.map(\.session.rawValue)) rows=\(core.rows.map { $0.session.rawValue + ":" + ($0.view ?? "") + ":" + $0.cards.map { $0.id + String(describing: $0.myMark) }.joined() }) failed=\(core.failedReads.map(\.rawValue).sorted()) note=\(core.note ?? "") outbox=\(world.outbox.map { "\($0.token)\($0.daemon)\(Self.label($0.effect))\($0.isDead ? "x" : "")" }) sources=\(core.sourceReadings.map { "\($0.key.session.rawValue)/\($0.key.id)=\($0.value)" }.sorted()) owed=\(world.owedReread.sorted { $0.key < $1.key }) marks=\(marks) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: Performing

    /// One event to the core, then its effects performed.
    private func feed(_ world: inout World, _ event: InsightsFeed.Event) {
        let effects = world.core.step(event, now: world.now)
        absorb(&world, effects)
    }

    private func absorb(_ world: inout World, _ effects: [InsightsFeed.Effect]) {
        for effect in effects {
            switch effect {
            case .readHeads(let token, let name, let sessions, let cause), .readCards(let token, let name, let sessions, let cause):
                world.count("read")
                        if case .readHeads = effect { world.count("heads_\(cause)_\(name)") }
                if !world.isOpen { world.violations.append(Sim.Violation("G5", "a read of \(name) was sent while the page was closed")) }
                if world.isUp[name] != true { world.violations.append(Sim.Violation("G13", "a read was sent to \(name), which is down")) }
                if world.outbox.contains(where: { $0.daemon == name && !$0.isDead && Self.usesPlace($0.effect) }) {
                    world.violations.append(Sim.Violation("G1", "a second read was sent to \(name) while one was out"))
                }
                if let last = world.lastSend[name], world.now - last < InsightsFeed.readGapMs {
                    world.violations.append(Sim.Violation("G1", "two reads of \(name) were sent \(world.now - last) ms apart"))
                }
                world.lastSend[name] = world.now
                if cause == .quiet, let last = world.lastEnd[name], world.now - last < InsightsFeed.quietRefreshMs {
                    world.violations.append(Sim.Violation("G9", "a quiet read of \(name) came \(world.now - last) ms after its last read ended"))
                }
                // A whole read is several heads batches, and the first is the one that begins it.
                if cause == .catchUp, case .readHeads = effect, sessions.first == "\(name)s1" {
                    if (world.owedReread[name] ?? 0) <= 0 {
                        world.violations.append(Sim.Violation("G4", "a re-read of \(name) after a catch-up that was not owed"))
                    } else {
                        world.owedReread[name, default: 0] -= 1
                    }
                }
                send(&world, token, name, effect)
            case .sendMark(let token, let name, let press):
                world.count("mark")
                world.sentMark[Self.key(press.session, press.card), default: []].append((name, press.kind.map { InsightsWire.word($0) } ?? "clear"))
                if world.isUp[name] != true { world.violations.append(Sim.Violation("G13", "a mark was sent to \(name), which is down")) }
                send(&world, token, name, effect)
            case .sendCaughtUp(let token, let name, let entries):
                world.count("caught_up")
                if entries.count > 24 || Set(entries.map(\.session)).count != entries.count {
                    world.violations.append(Sim.Violation("G4", "a caught-up batch of \(entries.count) entries (\(Set(entries.map(\.session)).count) distinct)"))
                }
                if world.isUp[name] != true { world.violations.append(Sim.Violation("G13", "a catch-up was sent to \(name), which is down")) }
                send(&world, token, name, effect)
            case .readSource(let token, let name, let ref):
                world.count("source")
                if !world.isOpen { world.violations.append(Sim.Violation("S1", "the records of \(ref.id) were asked for while the page was closed")) }
                if world.isUp[name] != true { world.violations.append(Sim.Violation("G13", "a read of records was sent to \(name), which is down")) }
                // The press that asked for this read is counted after the step that sent it, so the debt is checked at the end of the step.
                world.sourceOwed[ref, default: 0] -= 1
                if world.outbox.contains(where: { $0.daemon == name && !$0.isDead && Self.usesPlace($0.effect) }) {
                    world.violations.append(Sim.Violation("G1", "a read of records was sent to \(name) while a read was out"))
                }
                if let last = world.lastSend[name], world.now - last < InsightsFeed.readGapMs {
                    world.violations.append(Sim.Violation("G1", "a read of records of \(name) was sent \(world.now - last) ms after a read"))
                }
                world.lastSend[name] = world.now
                send(&world, token, name, effect)
            case .markResult(let session, let card, let result):
                let key = Self.key(session, card)
                world.markOwed[key, default: 0] -= 1
                if world.markOwed[key] ?? 0 < 0 { world.violations.append(Sim.Violation("G10", "the mark press \(key) got a second result")) }
                if result == .failed, world.sentMark[key]?.isEmpty == false { world.sentMark[key]?.removeFirst() }
                if result == .saved {
                    let sent = world.sentMark[key]?.isEmpty == false ? world.sentMark[key]?.removeFirst() : nil
                    let stored = sent.map { world.daemons[$0.daemon]?.insights.stored.contains("\(session.rawValue)/\(card)/\($0.word)") ?? false } ?? false
                    if !stored { world.violations.append(Sim.Violation("G3", "the mark on \(key) was reported saved and the daemon never stored it")) }
                }
                world.count(result == .saved ? "saved" : "mark_failed")
            }
        }
    }

    private static func label(_ effect: InsightsFeed.Effect) -> String {
        switch effect {
        case .readHeads(_, _, _, let cause): return "H.\(cause)"
        case .readCards(_, _, _, let cause): return "C.\(cause)"
        case .sendMark: return "M"
        case .sendCaughtUp: return "U"
        case .readSource: return "S"
        case .markResult: return "R"
        }
    }

    /// Whether the command takes the daemon's one place in flight, which the page's reads and a card's records share.
    private static func usesPlace(_ effect: InsightsFeed.Effect) -> Bool {
        switch effect {
        case .readHeads, .readCards, .readSource: return true
        default: return false
        }
    }

    private static func isRead(_ effect: InsightsFeed.Effect) -> Bool {
        switch effect {
        case .readHeads, .readCards: return true
        default: return false
        }
    }

    private static func key(_ session: InsightSessionID, _ card: String) -> String { session.rawValue + "/" + card }

    private func send(_ world: inout World, _ token: Int, _ name: String, _ effect: InsightsFeed.Effect) {
        world.outbox.append(Sent(token: token, daemon: name, effect: effect, epoch: world.daemons[name]?.epoch ?? ""))
    }

    /// Delivers the oldest command out to one daemon, applying it there unless its connection is gone.
    private func deliver(_ world: inout World, _ name: String, rng: inout SimRandom) {
        guard let index = world.outbox.firstIndex(where: { $0.daemon == name }) ?? world.outbox.indices.first else { return }
        let sent = world.outbox.remove(at: index)
        let daemon = sent.daemon
        var answer: InsightsFeed.Answer
        if sent.isDead || world.isUp[daemon] != true {
            answer = .error(.failed(.closed("the connection is gone")))
        } else {
            answer = apply(&world, sent, rng: &rng)
        }
        let wasCatchingUp = world.core.isCatchingUp(daemon)
        let wasReading = world.core.isReading(daemon)
        let effects = world.core.step(.answered(sent.token, answer), now: world.now)
        if Self.isRead(sent.effect), wasReading, !world.core.isReading(daemon) { world.lastEnd[daemon] = world.now }
        if case .sendCaughtUp = sent.effect, wasCatchingUp, !world.core.isCatchingUp(daemon), world.isOpen, world.isUp[daemon] == true {
            // Two catch-ups that end before the read starts are served by that one read.
            world.owedReread[daemon] = 1
        }
        // A read that finds the flag off ends the daemon's pending re-read.
        if Self.isRead(sent.effect), world.core.isOff(daemon) { world.owedReread[daemon] = 0 }
        absorb(&world, effects)
    }

    /// What the daemon answers a command, over the real frames and the real decoders.
    private func apply(_ world: inout World, _ sent: Sent, rng: inout SimRandom) -> InsightsFeed.Answer {
        let name = sent.daemon
        guard var fake = world.daemons[name] else { return .error(.failed(.closed("no daemon"))) }
        fake.insights.now = world.now
        defer { world.daemons[name] = fake }

        let command: String
        let isRead = Self.isRead(sent.effect)
        switch sent.effect {
        case .readHeads(_, _, let sessions, _): command = Self.text(1, "sessions.insight_heads", InsightsWire.headsBody(sessions: sessions, epoch: sent.epoch))
        case .readCards(_, _, let sessions, _): command = Self.text(1, "sessions.insight_cards", InsightsWire.cardsBody(sessions: sessions, epoch: sent.epoch))
        case .sendMark(_, _, let press):
            command = Self.text(1, "insights.mark", InsightsWire.markBody(session: press.session.rawValue, card: press.card, kind: press.kind, view: press.view, epoch: sent.epoch))
        case .sendCaughtUp(_, _, let entries): command = Self.text(1, "insights.caught_up", InsightsWire.caughtUpBody(entries, epoch: sent.epoch))
        case .readSource(_, _, let ref): command = Self.text(1, "insights.source", InsightsWire.sourceBody(session: ref.session.rawValue, card: ref.id, epoch: sent.epoch))
        case .markResult: return .error(.failed(.closed("not a command")))
        }

        if isRead || sent.effect.isSource {
            if world.refuseNext.remove(name) != nil {
                world.count("refused")
                return .error(.refused(rng.oneIn(2) ? .busy : .forbidden))
            }
            if world.failNext.remove(name) != nil {
                world.count("read_failed")
                return .error(.failed(.closed("socket")))
            }
        }
        let lose = !isRead && !sent.effect.isSource && world.faults.has(sent.effect.isMark ? Fault.lostMark.rawValue : Fault.lostCaughtUp.rawValue) && rng.oneIn(2)
        fake.insights.skipsUnavailable = world.faults.has(Fault.skipUnavailable.rawValue)
        fake.insights.sourcesAreNotResident = world.faults.has(Fault.notResident.rawValue)
        let frames = fake.receive(command: command)
        guard let frame = frames.first, let value = try? JSONValue.parse(Data(frame.utf8)) else {
            return .error(.failed(.closed("no reply")))
        }
        if lose {
            world.count("lost_reply")
            return .error(.failed(.outcomeUnknown(command: "insights")))
        }
        let body = value["body"] ?? .object([:])
        if value["event"]?.string == "error" {
            let error = InsightsError(LoomError.server(code: body["code"]?.string ?? "", message: body["message"]?.string ?? "", details: nil))
            if error.refusal == .off { world.count("off_answer") }
            return .error(error)
        }
        switch sent.effect {
        case .readHeads: return .heads(InsightsFeedReader.heads(body))
        case .readCards: return .cards(InsightsFeedReader.cards(body))
        case .sendMark: return .marked
        case .sendCaughtUp: return InsightsCaughtUpRead(body).map { .caughtUp($0) } ?? .error(.failed(.protocolViolation("no caught_up")))
        case .readSource: return .source(InsightsFeedReader.sourceRecords(body["records"]))
        case .markResult: return .error(.failed(.closed("not a command")))
        }
    }

    private static func text(_ id: Int, _ cmd: String, _ body: JSONValue) -> String {
        Frames.text(.object(["v": 2, "id": .int(Int64(id)), "cmd": .string(cmd), "body": body]))
    }

    // MARK: Ops

    private func connectAll(_ world: inout World) {
        if !world.isOpen {
            world.isOpen = true
            for name in Self.names where world.isUp[name] == true { tell(&world, name) }
            feed(&world, .opened)
        }
    }

    /// Tells the core one daemon is up, with its epoch and sessions.
    private func tell(_ world: inout World, _ name: String) {
        guard let fake = world.daemons[name] else { return }
        feed(&world, .daemonUp(name, epoch: fake.epoch, sessions: fake.insights.ids))
    }

    private func toggleDaemon(_ world: inout World, _ name: String) {
        if world.isUp[name] == true {
            world.isUp[name] = false
            world.daemons[name]?.isUp = false
            world.daemons[name]?.socketOpen = false
            for index in world.outbox.indices where world.outbox[index].daemon == name { world.outbox[index].isDead = true }
            world.owedReread[name] = 0
            feed(&world, .daemonDown(name))
            world.count("down")
        } else {
            world.isUp[name] = true
            world.daemons[name]?.isUp = true
            _ = world.daemons[name]?.open()
            tell(&world, name)
        }
    }

    /// The daemon restarts: a new epoch, empty books, and the commands out to it are lost with the connection.
    /// A host that noticed tells the core, and one that did not leaves the core to learn from the errors.
    private func restart(_ world: inout World, _ name: String, told: Bool) {
        guard world.isUp[name] == true else { return }
        world.daemons[name]?.restart()
        _ = world.daemons[name]?.open()
        world.daemons[name]?.insights.readTimes = []
        world.daemons[name]?.insights.markTimes = []
        world.count("restart")

        // The connection closed with the daemon, so every command out on it is lost.
        for index in world.outbox.indices where world.outbox[index].daemon == name { world.outbox[index].isDead = true }
        if told { tell(&world, name) }
    }

    private func rebuild(_ world: inout World, _ name: String, _ arg: Int) {
        guard let ids = world.daemons[name]?.insights.ids, !ids.isEmpty else {
            // A daemon that held no session is given one, which the core is told of as the host would.
            world.daemons[name]?.insights.hold(["\(name)s1"])
            world.count("first_session")
            feed(&world, .daemonSessions(name, ["\(name)s1"]))
            return
        }
        let id = ids[(arg * 7 + world.presses) % ids.count]
        world.presses += 1
        let rewind = arg % 2 == 1 && world.faults.has(Fault.rewind.rawValue)
        world.daemons[name]?.insights.rebuild(id, rewind: rewind)
        if rewind { world.count("rewind") }
    }

    private func pressMark(_ world: inout World, _ arg: Int) {
        let rows = world.core.rows.filter { !$0.cards.isEmpty }
        guard !rows.isEmpty else { return }
        let row = rows[(arg + world.presses) % rows.count]
        let card = row.cards[(arg + world.presses / 2) % row.cards.count]
        world.presses += 1
        let kinds: [InsightMarkKind?] = [.useful, .noise, .wrong, nil]
        let press = InsightsFeed.MarkPress(session: row.session, card: card.id, view: row.view ?? "", kind: kinds[arg % 4])
        world.markOwed[Self.key(press.session, press.card), default: 0] += 1
        feed(&world, .markPressed(press))
    }

    /// Opens a card of a row the page shows. The core takes the press unless the card's records are
    /// already being asked for, or no connected daemon holds the session, and the model owes the
    /// page one read for each press it took.
    private func pressSource(_ world: inout World, _ arg: Int) {
        let rows = world.core.rows.filter { !$0.cards.isEmpty }
        guard !rows.isEmpty else { return }
        let row = rows[(arg + world.presses) % rows.count]
        let card = row.cards[(arg + world.presses / 2) % row.cards.count]
        world.presses += 1
        let ref = InsightCardRef(session: row.session, id: card.id)
        let alreadyAsking = world.core.isReadingSource(ref)
        feed(&world, .sourceWanted(ref))
        if !alreadyAsking, world.core.isReadingSource(ref) { world.sourceOwed[ref, default: 0] += 1 }
        world.count("source_press")
    }

    private func pressCatchUp(_ world: inout World, _ arg: Int) {
        let rows = world.core.rows.filter { $0.markTo != nil && $0.view != nil }
        guard !rows.isEmpty else { return }
        let chosen = arg % 2 == 0 ? rows : Array(rows.prefix(1 + arg))
        let entries = chosen.compactMap { row in row.markTo.map { InsightCaughtUpEntry(session: row.session, markTo: $0, view: row.view ?? "") } }
        world.count("catchup_press")
        feed(&world, .catchUpPressed(entries))
    }

    // MARK: Rules

    /// What the page was showing before the step, to hold G2 against.
    private func check(_ world: inout World) throws(Sim.Violation) {
        for name in Self.names {
            if let violation = world.daemons[name]?.insights.violations.first { throw violation }
        }
        if let violation = world.violations.first { throw violation }
        if let (ref, _) = world.sourceOwed.first(where: { $0.value < 0 }) {
            throw Sim.Violation("S1", "the records of \(ref.session.rawValue)/\(ref.id) were read for an opening nobody made")
        }
        for reading in world.core.sourceReadings.values {
            if case .refused(let words) = reading, words == InsightsRefusal.off.words {
                throw Sim.Violation("S3", "the flag being off is drawn as a refusal of the records: \(words)")
            }
        }
        if case .failed(let words) = world.core.phase, words.contains("not enabled") {
            throw Sim.Violation("G6", "the flag being off is drawn as an error: \(words)")
        }
        if let note = world.core.note, note.contains("not enabled") {
            throw Sim.Violation("G6", "the flag being off is drawn as a note: \(note)")
        }
        let anyUp = Self.names.contains { world.isUp[$0] == true } && world.isOpen
        if anyUp, !world.core.isReading {
            switch world.core.phase {
            case .waiting, .loading:
                throw Sim.Violation("G14", "a daemon is up, no read is out, and the page is drawn as \(world.core.phase)")
            default: break
            }
        }
        let catching = Self.names.contains { world.core.isCatchingUp($0) || world.core.isAwaitingCatchUpReread($0) }
        if world.core.isCatchingUpAny != catching {
            throw Sim.Violation("G15", "the page says a catch-up is \(world.core.isCatchingUpAny ? "under way" : "over") and the daemons say the opposite")
        }
        let shown = Set(world.core.heads.map(\.session.rawValue) + world.core.rows.map(\.session.rawValue))
        let lost = world.shownBefore.subtracting(shown).filter { id in !world.core.isOff(String(id.prefix(2))) }
        if let id = lost.sorted().first { throw Sim.Violation("G2", "\(id) was shown and a read that did not reach it removed it") }
        world.shownBefore = shown
    }
}

private extension InsightsFeed.Effect {
    var isSource: Bool {
        if case .readSource = self { return true }
        return false
    }

    var isMark: Bool {
        if case .sendMark = self { return true }
        return false
    }
}

final class InsightsFeedModelTests: XCTestCase {
    /// `SIM_REPLAY=<hex> swift test --filter InsightsFeedModelTests/testReplay` prints one seed step by step.
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(InsightsFeedModel(), seed: seed) { print($0) }
    }

    func testTheSwarmKeepsEveryRuleOfTheAgentFeed() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(InsightsFeedModel(), runs: Sim.runs(default: 500), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesTheStatesTheRulesTalkAbout() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 47)
        for _ in 0..<600 {
            let length = 3 + Int(rng.next() % UInt64(InsightsFeedModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(InsightsFeedModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["first_session", "read", "source", "source_press", "mark", "saved", "mark_failed", "caught_up", "catchup_press", "refused", "read_failed", "lost_reply", "off_answer", "restart", "rewind", "down"]
        where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key)")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 53)
        let seeds = (0..<100).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(InsightsFeedModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(InsightsFeedModel(), seeds: seeds), [])
    }
}
