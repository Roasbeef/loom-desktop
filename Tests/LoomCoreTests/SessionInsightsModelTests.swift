import XCTest
import LoomKit
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The simulation of a session panel's Insights tab: the production `InsightsFeed` reading one
/// session from a simulated daemon, and the page and the tab list that `SessionInsightsPage` and
/// `InspectorTab` make from what it holds.
///
/// The world is a clock, a panel that opens and closes, one daemon with a flag and saved copies
/// (`FakeInsights`), and the commands the feed sent that are not yet answered. An op delivers an
/// answer, moves time, presses Refresh or "Mark caught up" (the page's own request, when it has
/// one), turns the daemon's flag off or on, or rebuilds the copy.
///
/// Faults, one bit each: 0 the flag is turned off, 1 the copy is rebuilt with a rewind, 2 the copy is
/// rebuilt with a card newer than the brief, which the row's `mark_to` does not reach.
///
/// Rules, checked after every step. T1 the panel offers no Insights tab exactly when the feed
/// says the daemon has Insights off, and offers it in every other state. T2 opening, reading and
/// time never move the reader's mark: it changes only when a caught-up press was delivered or the
/// copy was rewound. T3 the Updates badge and the tab's new pill are one count.
/// T4 a "Mark caught up" press exists only when new cards are not known to be zero, and it names
/// the session the tab is for. T5 an empty tab has words, and a tab with cards has none.
/// T6 a press is offered exactly when it would clear a new card (a new card at or below the row's
/// `mark_to`, which the model knows from the card's name and not from the page), so a count of cards
/// all newer than the brief never sits beside a press that leaves it where it was. T7 the tab says
/// what stays new exactly when some new card is beyond the press, with that number.
struct SessionInsightsModel: SimSpec {
    static let modes = 3
    static let maxSteps = 60

    enum Fault: Int { case flagOff = 0, rewind, newerCard }

    struct World {
        var core = InsightsFeed()
        var now = 0
        var fake = FakeControl()
        var isOpen = false
        var target = "s1"
        var outbox: [(token: Int, effect: InsightsFeed.Effect, epoch: String)] = []
        var faults: Sim.FaultMask
        var census: [String: Int] = [:]
        /// The reader's stored mark after the last step, and whether it may have moved since.
        var markBefore: Int?
        var mayMove = false

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(faults: faults)
        _ = world.fake.open()
        world.fake.insights.hold((1...7).map { "s\($0)" })
        world.fake.insights.isOn = mode != 2
        world.target = mode == 1 ? "s7" : "s1"
        return world
    }

    private static func session(_ id: String) -> InsightsSession {
        let ask = InsightsAsk(id: "ask-1", at: 1, head: "Which?", options: ["a", "b"], recommended: nil)
        return InsightsSession(
            session: InsightSessionID(id), name: "alpha", workspace: "ws", run: .running, runAt: nil, needs: .checked,
            asks: [ask], approvals: 1, stuck: 0
        )
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        switch kind {
        case 0:
            if !world.isOpen {
                world.isOpen = true
                feed(&world, .daemonUp("d", epoch: world.fake.epoch, sessions: world.fake.insights.ids))
                feed(&world, .opened)
            }
        case 1:
            if world.isOpen, arg % 4 == 0 {
                world.isOpen = false
                feed(&world, .closed)
            } else { deliver(&world) }
        case 2: feed(&world, .refreshPressed)
        case 3, 4, 5: deliver(&world)
        case 6:
            world.now += [50, 400, 1_000, 5_000, 60_000][arg % 5]
            feed(&world, .tick)
        case 7:
            if let due = world.core.nextDue { world.now = max(world.now, due) }
            feed(&world, .tick)
        case 8: pressMark(&world)
        case 9:
            if world.faults.has(Fault.flagOff.rawValue) { world.fake.insights.isOn.toggle() } else { deliver(&world) }
        case 10:
            if world.faults.has(Fault.rewind.rawValue) || world.faults.has(Fault.newerCard.rawValue) {
                world.fake.insights.rebuild(
                    world.target, rewind: arg % 2 == 0 && world.faults.has(Fault.rewind.rawValue),
                    ahead: arg / 2 % 2 == 0 && world.faults.has(Fault.newerCard.rawValue)
                )
                world.mayMove = true
            } else { deliver(&world) }
        default:
            while !world.outbox.isEmpty { deliver(&world) }
        }
        try check(&world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        world.faults = .none
        if world.isOpen {
            let end = world.now + 130_000
            for _ in 0..<2_000 where world.now < end {
                while !world.outbox.isEmpty { deliver(&world) }
                world.now = max(world.now + 1, min(world.core.nextDue ?? end, end))
                feed(&world, .tick)
            }
            for _ in 0..<200 where !world.outbox.isEmpty || world.core.isReading {
                while !world.outbox.isEmpty { deliver(&world) }
                if world.core.isReading { world.now = max(world.now + 1, world.core.nextDue ?? world.now + 1); feed(&world, .tick) }
            }
            try check(&world)
            guard !world.core.isReading else { throw Sim.Violation("T1", "the feed was still reading after the heal") }
            if world.fake.insights.isOn {
                guard world.core.phase == .loaded else { throw Sim.Violation("T1", "the daemon has Insights on and the phase is \(world.core.phase)") }
                guard InspectorTab.Offer(world.core.phase) == .present else { throw Sim.Violation("T1", "the tab is not offered for a daemon that has Insights") }
            } else {
                guard InspectorTab.Offer(world.core.phase) == .absent else { throw Sim.Violation("T1", "the tab is offered for a daemon that has Insights off") }
            }
        }
    }

    func snapshot(_ world: World) -> String {
        "\(world.now)|\(world.core.phase)|\(world.core.heads.count)|\(world.core.rows.count)|\(world.fake.insights.copies[world.target]?.caught ?? -1)|\(world.outbox.count)"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: Performing

    private func feed(_ world: inout World, _ event: InsightsFeed.Event) {
        let effects = world.core.step(event, now: world.now)
        for effect in effects {
            switch effect {
            case .readHeads(let token, _, _, _), .readCards(let token, _, _, _), .sendCaughtUp(let token, _, _), .sendMark(let token, _, _):
                world.outbox.append((token, effect, world.fake.epoch))
            case .markResult, .readSource:
                // This model never opens a card, so the core sends no read of records.
                break
            }
        }
    }

    private func deliver(_ world: inout World) {
        guard !world.outbox.isEmpty else { return }
        let sent = world.outbox.removeFirst()
        world.fake.insights.now = world.now
        let text: String
        switch sent.effect {
        case .readHeads(_, _, let sessions, _): text = Self.text("sessions.insight_heads", InsightsWire.headsBody(sessions: sessions, epoch: sent.epoch))
        case .readCards(_, _, let sessions, _): text = Self.text("sessions.insight_cards", InsightsWire.cardsBody(sessions: sessions, epoch: sent.epoch))
        case .sendCaughtUp(_, _, let entries):
            text = Self.text("insights.caught_up", InsightsWire.caughtUpBody(entries, epoch: sent.epoch))
            world.mayMove = true
        default: return
        }
        let answer: InsightsFeed.Answer
        if let frame = world.fake.receive(command: text).first, let value = try? JSONValue.parse(Data(frame.utf8)) {
            let body = value["body"] ?? .object([:])
            if value["event"]?.string == "error" {
                let error = InsightsError(LoomError.server(code: body["code"]?.string ?? "", message: body["message"]?.string ?? "", details: nil))
                if error.refusal == .off { world.count("off_answer") }
                answer = .error(error)
            } else {
                switch sent.effect {
                case .readHeads: answer = .heads(InsightsFeedReader.heads(body))
                case .readCards: answer = .cards(InsightsFeedReader.cards(body))
                default: answer = InsightsCaughtUpRead(body).map { .caughtUp($0) } ?? .error(.failed(.protocolViolation("no caught_up")))
                }
            }
        } else {
            answer = .error(.failed(.closed("no reply")))
        }
        feed(&world, .answered(sent.token, answer))
    }

    private static func text(_ cmd: String, _ body: JSONValue) -> String {
        Frames.text(.object(["v": 2, "id": 1, "cmd": .string(cmd), "body": body]))
    }

    /// The press the tab offers, if it offers one: it is the page's own request, as the view sends it.
    private func pressMark(_ world: inout World) {
        guard let page = page(world), let request = page.mark else { return }
        world.count("press")
        feed(&world, .catchUpPressed([InsightCaughtUpEntry(session: request.session, markTo: request.markTo, view: request.view)]))
    }

    private func page(_ world: World) -> SessionInsightsPage? {
        guard world.core.phase == .loaded else { return nil }
        let id = InsightSessionID(world.target)
        return SessionInsightsPage.make(
            session: Self.session(world.target), head: world.core.heads.first { $0.session == id },
            row: world.core.rows.first { $0.session == id }, readFailed: world.core.failedReads.contains(id),
            clock: InsightsClock(now: world.now)
        )
    }

    // MARK: Rules

    private func check(_ world: inout World) throws(Sim.Violation) {
        let offer = InspectorTab.Offer(world.core.phase)
        if (offer == .absent) != (world.core.phase == .off) {
            throw Sim.Violation("T1", "the offer is \(offer) for the phase \(world.core.phase)")
        }
        if offer == .absent, InspectorTab.shown(offer).contains(.insights) {
            throw Sim.Violation("T1", "the tab list holds Insights for a daemon that has them off")
        }
        if offer != .absent, InspectorTab.shown(offer).first != .insights {
            throw Sim.Violation("T1", "Insights is not the first tab")
        }
        world.count("phase_\(world.core.phase)")

        let caught = world.fake.insights.copies[world.target]?.caught
        if let before = world.markBefore, caught != before, !world.mayMove {
            throw Sim.Violation("T2", "the reader's mark moved from \(before) to \(caught.map(String.init) ?? "none") with no press or rewind")
        }
        world.markBefore = caught
        world.mayMove = false

        guard let page = page(world) else { return }
        world.count("page")

        // The Updates row's badge and the tab's pill are one count, read from the same heads and rows.
        let badge = InboxInsights.newCards(heads: world.core.heads, rows: world.core.rows)[world.target]
        let pill = (page.newCards ?? 0) > 0 ? page.newCards : nil
        if badge != pill {
            throw Sim.Violation("T3", "the badge says \(badge.map(String.init) ?? "nothing") and the tab says \(pill.map(String.init) ?? "nothing")")
        }
        if let request = page.mark {
            world.count("mark_offered")
            if page.newCards == 0 { throw Sim.Violation("T4", "a press is offered with no new cards") }
            if request.session.rawValue != world.target { throw Sim.Violation("T4", "the press names \(request.session.rawValue), not \(world.target)") }
        }
        try checkReach(page, world: &world)
        let hasCards = !page.groups.allSatisfy { $0.cards.isEmpty } || page.fold != nil || page.settled != nil
        if hasCards, page.emptyWords != nil { throw Sim.Violation("T5", "a tab with cards says it is empty") }
        if !hasCards, page.emptyWords == nil { throw Sim.Violation("T5", "an empty tab has no words") }
    }
}

extension SessionInsightsModel {
    /// T6 and T7, against an oracle that reads the row's own view and the cards' names: a copy at
    /// version V covers up to record 10 V, and the card `nV` is the one past it. Nothing here calls
    /// the rule under test.
    fileprivate func checkReach(_ page: SessionInsightsPage, world: inout World) throws(Sim.Violation) {
        let id = InsightSessionID(world.target)
        guard let row = world.core.rows.first(where: { $0.session == id }), row.status == .current, row.markTo != nil,
              let known = page.newCards, known > 0,
              let version = row.view.flatMap({ Int($0.dropFirst().prefix { $0 != "." }) })
        else { return }
        let cleared = row.cards.filter { $0.age == .new && $0.id != "n\(version)" }.count
        let left = max(0, known - cleared)
        world.count(left > 0 ? "newer_card_page" : "covered_page")
        let offered = page.mark != nil
        if offered == (cleared == 0 && left > 0) {
            throw Sim.Violation("T6", "a press is \(offered ? "offered" : "hidden") with \(cleared) new cards it clears and \(left) beyond it")
        }
        let said = page.staysNewWords
        if (said == nil) != (left == 0) || (left > 0 && said?.hasPrefix("\(left) newer than the brief") != true) {
            throw Sim.Violation("T7", "the tab says \(said ?? "nothing") with \(left) new cards beyond the press")
        }
    }
}

final class SessionInsightsModelTests: XCTestCase {
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(SessionInsightsModel(), seed: seed) { print($0) }
    }

    func testTheSwarmKeepsEveryRuleOfTheSessionTab() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(SessionInsightsModel(), runs: Sim.runs(default: 400), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesTheStatesTheRulesTalkAbout() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 61)
        for _ in 0..<600 {
            let length = 3 + Int(rng.next() % UInt64(SessionInsightsModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(SessionInsightsModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["page", "press", "mark_offered", "off_answer", "phase_off", "phase_loaded", "newer_card_page", "covered_page"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key)")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 67)
        let seeds = (0..<100).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(SessionInsightsModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(SessionInsightsModel(), seeds: seeds), [])
    }
}

final class SessionInsightsOfferTests: XCTestCase {
    func testOnlyAnOffAnswerRemovesTheTab() {
        XCTAssertEqual(InspectorTab.Offer(.off), .absent)
        for phase in [InsightsFeed.Phase.loaded, .failed("x")] { XCTAssertEqual(InspectorTab.Offer(phase), .present) }
        for phase in [InsightsFeed.Phase.closed, .waiting, .empty, .loading] { XCTAssertEqual(InspectorTab.Offer(phase), .unknown) }
    }
}
