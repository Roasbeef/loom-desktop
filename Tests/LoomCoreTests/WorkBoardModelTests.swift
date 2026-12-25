import XCTest
@testable import LoomKit
@testable import MissionKit
@testable import LoomCore

/// The simulation of Now: a person who reads, decides, types and narrows the list, while
/// sessions and tickets change under them.
///
/// The production `WorkBoard`, `WorkRule` and `InboxRule.board` run. The world states what each
/// session and ticket is doing in its own words, so what must be on the list is worked out here
/// and never read back from the rule. Faults, one bit each: 0 a decision is taken by the daemon
/// and the next read does not show it yet, 1 someone else decides, 2 a session vanishes, 3 the
/// feed of a session is not read, 4 a decision raises another approval on the same session.
///
/// Rules: W1 to W8, as listed on `WorkBoard`.
struct WorkBoardModel: SimSpec {
    static let modes = 2
    static let maxSteps = 64

    enum Fault: Int {
        case slowRead = 0, someoneElse, vanish, feedGone, another
    }

    struct Agent: Equatable {
        let id: String
        /// The ticket it works on, when it is a worker.
        let ticket: String?
        var isResident = true
        var approvals = 0
        var raised: Int?
        var asks: [String] = []
        var finds: [String] = []
        var isWorking = false
        var saidAt: Int?
        var isFeedRead = true
    }

    struct Ticket: Equatable {
        let id: String
        var stage: String
        let openedMs: Int
    }

    struct World {
        var board = WorkBoard()
        var inbox = InboxBoard.empty
        var agents: [Agent]
        var tickets: [Ticket]
        var faults: Sim.FaultMask
        var now = 1_000_000
        var since: Int?
        var isHere = false
        var isTyping = false
        var isRead = false
        /// The person came and nothing was read to open for them yet.
        var isArriving = false
        /// What a person asked to see, by their own act.
        var asked: Set<InboxSubject> = []
        /// What the person settled last, while it is open.
        var settled: InboxSubject?
        var items = 0
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    static let stages = ["person/answer", "person/review", "person/check", "person/failed", "working", "queued", "idle", "ended/closed"]

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(
            agents: [Agent(id: "s1", ticket: nil), Agent(id: "s2", ticket: nil), Agent(id: "s3", ticket: nil), Agent(id: "w1", ticket: "t1"), Agent(id: "w2", ticket: "t2")],
            tickets: [Ticket(id: "t1", stage: "working", openedMs: 10), Ticket(id: "t2", stage: "queued", openedMs: 20), Ticket(id: "t3", stage: "idle", openedMs: 30)],
            faults: faults
        )
        if mode == 1 {
            // The app opens on Now with an approval already waiting.
            world.agents[0].approvals = 1
            world.agents[0].raised = 5
            world.isHere = true
            world.isArriving = true
            world.board.apply(.arrived)
        }
        return world
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let mask = world.faults
        let faulty = { (fault: Fault) in mask.has(fault.rawValue) }
        world.now += 1_000
        let at = arg % world.agents.count
        switch kind {
        case 0:
            world.agents[at].approvals += 1
            if world.agents[at].raised == nil { world.agents[at].raised = arg % 4 == 0 ? nil : world.now }
        case 1:
            world.items += 1
            world.agents[at].asks.append("a\(world.items)")
        case 2:
            world.items += 1
            world.agents[at].finds.append("f\(world.items)")
        case 3:
            world.agents[at].isWorking.toggle()
            world.agents[at].saidAt = world.now
        case 4: world.tickets[arg % 3].stage = Self.stages[(arg + world.now / 1_000) % Self.stages.count]
        case 5:
            if faulty(.vanish) { world.agents[at].isResident.toggle(); world.count("vanish") }
        case 6:
            if faulty(.feedGone) { world.agents[at].isFeedRead.toggle(); world.count("feedGone") }
        case 7:
            if faulty(.someoneElse), let open = world.board.opening.selection { settle(&world, open); world.count("someoneElse") }
        case 8: try decide(&world, isSlow: arg % 2 == 0 && faulty(.slowRead), raisesAnother: arg % 3 == 0 && faulty(.another))
        case 9: try choose(&world, arg)
        case 10: try openNext(&world)
        case 11:
            world.isTyping.toggle()
            world.board.apply(.typing(world.isTyping))
        case 12:
            let before = world.board.opening
            if arg % 2 == 0 { world.board.apply(.filter(WorkFilter.allCases[arg / 2 % WorkFilter.allCases.count])) } else { world.board.apply(.search(["", "s1", "approval", "zzz"][arg / 2 % 4])) }
            guard world.board.opening == before else { throw Sim.Violation("W3", "narrowing the list moved what is open") }
        case 13:
            if world.isHere {
                world.board.apply(.left)
            } else if arg % 3 == 0 {
                // What the window showed is gone, and it is moved here with the person's hands elsewhere.
                world.board.apply(.brought)
                world.count("brought")
            } else {
                world.board.apply(.arrived)
                world.isArriving = true
            }
            world.isHere.toggle()
            if !world.isHere { world.isArriving = false; world.settled = nil }
        case 14:
            world.since = arg % 2 == 0 ? world.now : world.since
            world.board.apply(.unfold(WorkBand.allCases[arg % 4], arg % 3 == 0))
        default: break
        }

        // The app reads most changes at once, and sometimes only after the next one.
        if arg != 15 { try read(&world) }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        // A person comes back, stops typing and works through the list. Everything that can be
        // settled is, and the pane never leaves them with nothing to do while something waits.
        world.isTyping = false
        world.board.apply(.typing(false))
        world.board.apply(.filter(.everything))
        world.board.apply(.search(""))
        for index in world.agents.indices { world.agents[index].isFeedRead = true }
        if !world.isHere { world.isHere = true; world.isArriving = true; world.board.apply(.arrived) }
        try read(&world)
        for _ in 0..<400 {
            guard world.board.rows.contains(where: \.isWaiting) else { break }
            if world.board.openRow?.isWaiting != true {
                guard world.board.next != nil else { throw Sim.Violation("W7", "something waits, and the pane neither shows it nor offers it") }
                try openNext(&world)
            }
            try decide(&world, isSlow: false, raisesAnother: false)
            try read(&world)
            try invariants(world)
        }
        guard !world.board.rows.contains(where: \.isWaiting), world.board.next == nil else {
            throw Sim.Violation("W1", "a person who settled everything offered still has \(world.board.rows.filter(\.isWaiting).map(\.id))")
        }
        let before = world.board
        try read(&world)
        guard world.board == before else { throw Sim.Violation("W3", "reading the same facts twice changed the list") }
    }

    func snapshot(_ world: World) -> String {
        "rows=\(world.board.rows.map { "\($0.band)/\($0.id)" }) open=\(String(describing: world.board.opening.selection)) resolved=\(world.board.opening.isResolved) next=\(String(describing: world.board.next)) drawn=\(world.board.drawn) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The person

    private func choose(_ world: inout World, _ arg: Int) throws(Sim.Violation) {
        guard !world.board.rows.isEmpty else { return }
        let subject = world.board.rows[arg % world.board.rows.count].subject
        world.asked.insert(subject)
        world.settled = nil
        world.isArriving = false
        world.board.apply(.choose(.thread(subject)))
        guard world.board.opening.selection == .thread(subject) else { throw Sim.Violation("W3", "a click on \(subject) opened \(String(describing: world.board.opening.selection))") }
    }

    private func openNext(_ world: inout World) throws(Sim.Violation) {
        guard let next = world.board.next else { return }
        world.asked.insert(next)
        world.settled = nil
        world.isArriving = false
        world.board.apply(.openNext)
        guard world.board.opening.selection == .thread(next) else { throw Sim.Violation("W7", "what was offered, \(next), did not open") }
        world.count("openNext")
    }

    /// The person settles what is open, and the daemon takes it.
    private func decide(_ world: inout World, isSlow: Bool, raisesAnother: Bool) throws(Sim.Violation) {
        guard world.isHere, let row = world.board.openRow, row.isWaiting else { return }
        world.board.apply(.decided(row.subject))
        world.settled = row.subject
        if isSlow {
            // The next read is made before the daemon's own list has caught up.
            try read(&world)
            try invariants(world)
            guard !owed(world).contains(row.subject) || world.board.opening.selection == .thread(row.subject) else { throw Sim.Violation("W3", "\(row.id) is still listed and the pane left it") }
            world.count("slowRead")
        }
        settle(&world, .thread(row.subject))
        if raisesAnother, case .session(let id) = row.subject, let index = world.agents.firstIndex(where: { $0.id == id }) {
            world.agents[index].approvals += 1
            world.count("another")
        }
        world.count("decided")
    }

    /// Takes one thing off what waits, whoever decided it.
    private func settle(_ world: inout World, _ selection: InboxSelection) {
        guard case .thread(let subject) = selection else { return }
        switch subject {
        case .session(let id):
            guard let index = world.agents.firstIndex(where: { $0.id == id }) else { return }

            // A saved session is one row for all it holds, and resuming it answers them in turn.
            if world.agents[index].approvals == 0, !world.agents[index].isResident, !world.agents[index].asks.isEmpty { world.agents[index].asks.removeFirst() }
            guard world.agents[index].approvals > 0 else { return }
            world.agents[index].approvals -= 1
            if world.agents[index].approvals == 0 { world.agents[index].raised = nil }
        case .ask(let session, let ask):
            if let index = world.agents.firstIndex(where: { $0.id == session }) { world.agents[index].asks.removeAll { $0 == ask } }
        case .ticket(_, let id):
            if let index = world.tickets.firstIndex(where: { $0.id == id }), world.tickets[index].stage.hasPrefix("person/") { world.tickets[index].stage = "working" }
        case .stuck, .find: break
        }
    }

    // MARK: The daemon

    private func read(_ world: inout World) throws(Sim.Violation) {
        let before = world.board
        var activity: [String: SessionActivity] = [:]
        var feed: [String: AttentionRow] = [:]
        var raised: [String: Int] = [:]
        for agent in world.agents where agent.isResident {
            var body: [String: JSONValue] = [
                "session_id": .string(agent.id), "state": .string(agent.approvals > 0 ? "needs_you" : agent.isWorking ? "working" : "idle"),
                "approvals": .int(Int64(agent.approvals)),
            ]
            if let at = agent.saidAt { body["last_message"] = "said"; body["last_message_at"] = .int(Int64(at)) }
            activity[agent.id] = SessionActivity(.object(body))
            if agent.approvals > 0 { raised[agent.id] = agent.raised }
            if agent.isFeedRead {
                feed[agent.id] = AttentionRow(
                    sessionID: agent.id,
                    asks: .init(count: agent.asks.count, items: agent.asks.map { AttentionAsk(id: $0, strand: "main", createdAt: Int($0.dropFirst())!, head: "Which \($0)?", questions: 1) }),
                    finds: .init(count: agent.finds.count, items: agent.finds.map { AttentionFind(id: $0, strand: "main", kind: .risk, createdAt: 1_000_000 + Int($0.dropFirst())! * 1_000, head: $0, path: nil, line: nil) })
                )
            }
        }
        let summary = ProjectSummary(["id": "p", "workspace": "/w/p"])!
        let tickets = world.tickets.enumerated().map { index, ticket -> JSONValue in
            var body: [String: JSONValue] = ["id": .string(ticket.id), "title": .string("Ticket \(ticket.id)"), "stage": .string(ticket.stage), "opened_ms": .int(Int64(ticket.openedMs))]
            if let worker = world.agents.first(where: { $0.ticket == ticket.id }) { body["session"] = .string(worker.id) }
            return .object(body)
        }
        let project = ProjectState(summary: summary, page: ProjectPage(["project": "p", "revision": 1, "tickets": .array(tickets)]))
        let sessions = world.agents.map { agent in
            WorkSession(
                id: agent.id, name: agent.id, project: nil,
                standing: agent.ticket.flatMap { ProjectStanding(["kind": "worker", "project": "p", "ticket": .string($0)]) }, isResident: agent.isResident, createdMs: 1
            )
        }
        let threads = world.agents.filter(\.isResident).compactMap { agent -> InboxThread? in
            let standing = agent.ticket.flatMap { ProjectStanding(["kind": "worker", "project": "p", "ticket": .string($0)]) }
            guard ProjectRule.listsThread(standing: standing, activity: activity[agent.id], feed: feed[agent.id]) else { return nil }
            return InboxThread(id: agent.id, name: agent.id, activity: activity[agent.id])
        }
        let saved = world.agents.filter { !$0.isResident }.map {
            SavedAttention(sessionID: $0.id, pendingApprovals: $0.approvals, openAsks: $0.asks.count, openFinds: $0.finds.count, updatedAt: 1)
        }
        world.inbox = InboxRule.board(
            threads: threads, feed: feed, raised: raised, saved: .read(listed: saved.map(\.sessionID), rows: Dictionary(uniqueKeysWithValues: saved.map { ($0.sessionID, $0) })),
            tickets: ProjectRule.waiting([project]), now: world.now, clock: { "\($0)" }
        )
        let rows = WorkRule.rows(board: world.inbox, projects: [project], sessions: sessions, activity: activity, since: world.since)
        world.board.settle(rows, machines: [], isRead: true)
        try opened(&world, before: before)
        try complete(world)
        world.isRead = true
        world.isArriving = false
    }

    /// What a refresh did to the pane, judged by what the person had done.
    private func opened(_ world: inout World, before: WorkBoard) throws(Sim.Violation) {
        let was = before.opening.selection
        guard let selection = world.board.opening.selection, selection != was, case .thread(let subject) = selection else {
            if world.board.opening.selection == nil, case .thread(let old)? = was, world.isHere { throw Sim.Violation("W3", "the pane dropped \(old)") }
            return
        }
        guard let row = world.board.openRow else { throw Sim.Violation("W3", "\(subject) opened and is not listed") }
        world.count("openedItself")
        if !world.isArriving {
            if row.kind.isApproval { throw Sim.Violation("W2", "the approval \(row.id) opened by itself") }
            if world.isTyping { throw Sim.Violation("W4", "\(row.id) opened while the person typed") }
        }
        guard case .thread(let old)? = was, let held = world.board.rows.first(where: { $0.subject == old }) else { return }
        guard world.settled == old, !held.isWaiting else { throw Sim.Violation("W3", "a refresh moved the pane from \(old), which is listed, to \(subject)") }
        world.settled = nil
    }

    // MARK: Rules

    /// What waits, worked out from the world and not from the rule under test.
    private func owed(_ world: World) -> Set<InboxSubject> {
        var owed: Set<InboxSubject> = []
        for agent in world.agents where agent.isResident {
            if agent.approvals > 0 { owed.insert(.session(agent.id)) }
            if agent.isFeedRead { for ask in agent.asks { owed.insert(.ask(session: agent.id, id: ask)) } }
        }
        for agent in world.agents where !agent.isResident && agent.approvals + agent.asks.count > 0 { owed.insert(.session(agent.id)) }
        for ticket in world.tickets where ticket.stage.hasPrefix("person/") { owed.insert(.ticket(project: "p", ticket: ticket.id)) }
        return owed
    }

    private func invariants(_ world: World) throws(Sim.Violation) {
        let board = world.board
        let waiting = board.rows.filter(\.isWaiting)
        let drawn = Set(board.drawn)
        let shown = waiting.filter { drawn.contains(.thread($0.subject)) }
        guard shown.count + board.hiddenWaiting == waiting.count else {
            throw Sim.Violation("W1", "\(waiting.count) wait, \(shown.count) are drawn and \(board.hiddenWaiting) are said to be hidden")
        }
        guard Set(board.rows.map(\.subject)).count == board.rows.count else { throw Sim.Violation("W5", "a row is listed twice") }
        for agent in world.agents {
            guard let ticket = agent.ticket else { continue }
            let parts = board.rows.filter { $0.subject == .session(agent.id) || $0.subject == .ticket(project: "p", ticket: ticket) }
            if parts.count > 1, !parts.allSatisfy(\.isWaiting) { throw Sim.Violation("W5", "\(ticket) and its worker are two rows: \(parts.map(\.id))") }
        }
        let order = board.rows.map(\.band.rawValue)
        guard order == order.sorted() else { throw Sim.Violation("W6", "the bands are out of order: \(order)") }
        for (above, below) in zip(waiting, waiting.dropFirst()) {
            guard above.kind.rank <= below.kind.rank else { throw Sim.Violation("W6", "\(below.id) stops more than \(above.id) and is under it") }
            if above.kind.rank == below.kind.rank, let a = above.atMs, let b = below.atMs, a > b { throw Sim.Violation("W6", "\(below.id) has waited longer than \(above.id) and is under it") }
        }
        if let next = board.next {
            guard waiting.contains(where: { $0.subject == next }), board.opening.selection != .thread(next) else { throw Sim.Violation("W7", "\(next) is offered and does not wait") }
        }

        if let open = board.openRow, board.shown.contains(where: { $0.subject == open.subject }) {
            guard drawn.contains(.thread(open.subject)) else { throw Sim.Violation("W8", "\(open.id) is open and no row is drawn for it") }
        }

        // The number the Dock shows is the number of rows a person can count.
        let counted = board.sections.first { $0.band == .waiting }?.needs ?? 0
        let isWhole = board.hiddenWaiting == 0
        guard !isWhole || world.inbox.needing == counted, WorkRule.unlisted(world.inbox, rows: board.rows) == 0 else {
            throw Sim.Violation("W1", "the Dock says \(world.inbox.needing), and the rows add up to \(counted)")
        }
    }

    /// Whether everything that waits is listed, checked on a list that has just been read.
    private func complete(_ world: World) throws(Sim.Violation) {
        let missing = owed(world).subtracting(world.board.rows.filter(\.isWaiting).map(\.subject))
        guard missing.isEmpty else { throw Sim.Violation("W1", "not listed: \(missing.map(\.key).sorted())") }
    }
}

final class WorkBoardModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfNow() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(WorkBoardModel(), runs: Sim.runs(default: 400), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesTheStatesTheRulesTalkAbout() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 17)
        for _ in 0..<300 {
            let length = 3 + Int(rng.next() % UInt64(WorkBoardModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(WorkBoardModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["vanish", "feedGone", "someoneElse", "slowRead", "another", "decided", "openNext", "openedItself"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 29)
        let seeds = (0..<200).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(WorkBoardModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(WorkBoardModel(), seeds: seeds), [])
    }
}
