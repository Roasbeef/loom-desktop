import LoomKit
import MissionKit

/// What the Agent feed reads from each daemon, when, and what the page shows of it.
///
/// The feed used to live in an observable class that held its decisions beside its awaits: which
/// read runs now, how a refused read merges with what the page already shows, when a mark counts
/// as saved. None of it could be simulated. This value takes events (the page opened, a daemon's
/// answer, a mark pressed) and a clock reading, and returns the commands to send. The host sends
/// them, reports each answer as an event, and arms one timer for `nextDue`.
///
/// ## What the page shows
///
/// `heads`, `rows` and `failedReads` are what `InsightsRule.board` is given. They are only ever
/// replaced by a read that finished whole. A read that ended early (refused, lost, the allowance
/// spent) keeps whatever the page already showed for the sessions it did not reach, and the
/// daemon reads heads first, so the usual refusal is of the heads and then nothing is replaced.
/// A daemon with the flag off is `off`, which the page says in words and never as an error.
///
/// ## Rules it keeps
///
/// - A daemon has at most one read in flight, and two reads to it are `readGapMs` apart, which
///   keeps this one feed under the daemon's allowance of 12 reads in 4,000 ms for a credential.
///   The allowance is counted per credential, across every socket it has, and each feed host
///   (the Agent feed, the inbox, and each open session panel) is a separate feed with its own
///   spacing. The spacing is therefore per host, and the hosts together are not held under the
///   allowance by this rule.
/// - Nothing is read while the page is closed.
/// - A mark is reported saved only once the daemon said it stored it. Every mark press gets
///   exactly one result, and a mark whose daemon went away is reported failed by the core.
/// - A card's records are read once for each time the card is opened. They share the daemon's one
///   read in flight and its spacing with the page's reads, and a whole read of the page goes
///   first. An answer or a refusal is kept for the card until the next opening replaces it, and a
///   refusal is kept in words and never retried by itself.
/// - A catch-up sends batches of at most 24 distinct sessions, one at a time, and then asks for
///   exactly one re-read.
/// - A quiet re-read comes `quietRefreshMs` after the last one ended. A daemon that said it is off
///   is read quietly too, once a minute, so a flag turned on later is found without a press.
public struct InsightsFeed: Sendable, Equatable {
    /// The least time between two reads sent to one daemon.
    public static let readGapMs = 400
    /// How long an open page waits after a read before it reads quietly again.
    public static let quietRefreshMs = 60_000

    public typealias DaemonID = String
    public typealias Token = Int

    // MARK: Events and effects

    public enum Cause: Sendable, Equatable {
        case opened, refresh, quiet, catchUp, reconcile, connected
    }

    /// One press of a card's mark. `kind` is nil for a cleared mark.
    public struct MarkPress: Sendable, Equatable {
        public let session: InsightSessionID
        public let card: String
        public let view: String
        public let kind: InsightMarkKind?

        public init(session: InsightSessionID, card: String, view: String, kind: InsightMarkKind?) {
            self.session = session
            self.card = card
            self.view = view
            self.kind = kind
        }
    }

    public enum Answer: Sendable, Equatable {
        case heads(InsightHeadsRead)
        case cards(InsightCardsRead)
        case marked
        case caughtUp(InsightsCaughtUpRead)
        case source(InsightSourcesRead)
        case error(InsightsError)
    }

    public enum Event: Sendable, Equatable {
        case opened
        case closed
        case refreshPressed
        case tick
        /// A daemon is connected, with the epoch its `hello` named and the sessions it lists. A
        /// daemon that was connected with another epoch is treated as having gone and returned.
        case daemonUp(DaemonID, epoch: String, sessions: [String])
        case daemonSessions(DaemonID, [String])
        case daemonDown(DaemonID)
        case answered(Token, Answer)
        case markPressed(MarkPress)
        case catchUpPressed([InsightCaughtUpEntry])
        /// A card was opened, so the records it rests on are wanted. One that is already being
        /// asked for is not asked for again.
        case sourceWanted(InsightCardRef)
        /// The daemon deleted this session's insights. Card ids can repeat when they are turned on
        /// again, so nothing kept or asked for under the old set may be shown for the new one.
        case insightsDeleted(InsightSessionID)
    }

    public enum MarkResult: Sendable, Equatable {
        case saved, failed
    }

    public enum Effect: Sendable, Equatable {
        case readHeads(Token, DaemonID, sessions: [String], cause: Cause)
        case readCards(Token, DaemonID, sessions: [String], cause: Cause)
        case sendMark(Token, DaemonID, MarkPress)
        case sendCaughtUp(Token, DaemonID, [InsightCaughtUpEntry])
        case readSource(Token, DaemonID, InsightCardRef)
        /// The one answer to a mark press, for the page's reducer.
        case markResult(session: InsightSessionID, card: String, MarkResult)
    }

    // MARK: State

    public enum Phase: Sendable, Equatable {
        case closed
        /// No daemon is connected yet, so nothing can be read.
        case waiting
        /// Every connected daemon holds no session, so there is nothing to read and nothing to show.
        case empty
        case loading
        case loaded
        /// Every daemon that was asked has Insights off.
        case off
        /// The first read failed and there is nothing to show, in one sentence.
        case failed(String)
    }

    private enum Stance: Sendable, Equatable {
        case unknown, served, off
    }

    /// One read of a daemon's whole list: heads in batches, then the cards of those that may have some.
    private struct Load: Sendable, Equatable {
        var cause: Cause
        var batches: [[String]]
        var index = 0
        var isCards = false
        /// The command this load sent and has not heard back from. An answer applies only to the load that sent it.
        var sent: Token?
        var heads: [InsightHead] = []
        var rows: [InsightRow] = []
    }

    private struct CatchUp: Sendable, Equatable {
        var chunks: [[InsightCaughtUpEntry]]
        var index = 0
        var inFlight: Token?
    }

    private struct Daemon: Sendable, Equatable {
        var epoch = ""
        var isUp = false
        var sessions: [String] = []
        var stance = Stance.unknown
        var heads: [InsightHead] = []
        var rows: [InsightRow] = []
        var failed: Set<InsightSessionID> = []
        /// Why the last read ended early, which is not the flag being off.
        var failure: InsightsError?
        var load: Load?
        /// The read command out to this daemon, whether or not a load still wants its answer.
        var outstanding: Token?
        var rerun: Cause?
        var nextRead = 0
        var lastEnd: Int?
        var catchUp: CatchUp?
        var skipped: [String] = []
        /// The cards whose records are wanted and not yet sent, in the order they were opened.
        var wanted: [InsightCardRef] = []
    }

    private enum Pending: Sendable, Equatable {
        case read(DaemonID)
        case mark(DaemonID, MarkPress)
        case catchUp(DaemonID)
        /// The card is nil once its session's insights were deleted: the answer only frees the place.
        case source(DaemonID, InsightCardRef?)
    }

    private var isOpen = false
    private var daemons: [DaemonID: Daemon] = [:]
    private var pending: [Token: Pending] = [:]
    private var sources: [InsightCardRef: InsightsSourceReading] = [:]
    private var nextToken = 1

    public init() {}

    // MARK: What the page reads

    public var phase: Phase {
        guard isOpen else { return .closed }
        let asked = daemons.values.filter { $0.isUp && !$0.sessions.isEmpty }
        if !daemons.values.contains(where: \.isUp) && !hasData { return .waiting }
        if asked.isEmpty && !hasData { return .empty }
        if !asked.isEmpty && asked.allSatisfy({ $0.stance == .off }) { return .off }
        if hasData { return .loaded }
        if asked.contains(where: { $0.load != nil || $0.rerun != nil }) { return .loading }
        if let failure = asked.compactMap(\.failure).first { return .failed(failure.errorDescription ?? "Insights could not be read.") }
        return .loaded
    }

    public var heads: [InsightHead] { ordered.flatMap(\.heads) }
    public var rows: [InsightRow] { ordered.flatMap(\.rows) }
    public var failedReads: Set<InsightSessionID> { ordered.reduce(into: []) { $0.formUnion($1.failed) } }

    /// Whether any daemon has a read out or waiting.
    public var isReading: Bool { daemons.values.contains { $0.load != nil } }

    /// A quiet line about a read that ended early, or a catch-up that skipped sessions. It is
    /// never the flag being off, and the next whole read clears it.
    public var note: String? {
        for daemon in ordered {
            if let failure = daemon.failure {
                if failure.refusal == .busy { return "Insights were read a moment ago. Some will be read again shortly." }
                return (failure.errorDescription ?? "Insights could not be read.") + " Some cards may be out of date."
            }
        }
        let skipped = ordered.reduce(0) { $0 + $1.skipped.count }
        if skipped > 0 { return skipped == 1 ? "One session could not be marked caught up." : "\(skipped) sessions could not be marked caught up." }
        return nil
    }

    /// What each opened card's records read as. A card asked about and not yet answered is
    /// `reading` unless an earlier answer is still held for it.
    public var sourceReadings: [InsightCardRef: InsightsSourceReading] {
        var all = sources
        for ref in asking where all[ref] == nil { all[ref] = .reading }
        return all
    }

    /// Whether the card's records are queued or out to a daemon.
    public func isReadingSource(_ card: InsightCardRef) -> Bool { asking.contains(card) }

    /// The cards whose records are queued or out to a daemon.
    private var asking: Set<InsightCardRef> {
        var refs = Set(daemons.values.flatMap(\.wanted))
        for case .source(_, let ref?) in pending.values { refs.insert(ref) }
        return refs
    }

    /// The reasons the last catch-up skipped sessions, which is an open set of words.
    public var skippedReasons: [String] { ordered.flatMap(\.skipped) }

    /// Whether a whole read of this daemon is under way.
    public func isReading(_ daemon: DaemonID) -> Bool { daemons[daemon]?.load != nil }

    /// Whether a catch-up is still sending batches to this daemon.
    public func isCatchingUp(_ daemon: DaemonID) -> Bool { daemons[daemon]?.catchUp != nil }

    /// Whether the re-read a catch-up promised is wanted or under way on this daemon, so that a
    /// catch-up is not over when its last batch is sent but when the page has read the result.
    public func isAwaitingCatchUpReread(_ daemon: DaemonID) -> Bool {
        guard let state = daemons[daemon] else { return false }
        return state.load?.cause == .catchUp || state.rerun == .catchUp
    }

    /// Whether any daemon is still sending the batches of a catch-up or has not yet re-read the
    /// result, which is the whole of what "Mark all caught up" does after its confirmation. The page
    /// says so, and takes no second press, until the new marks are on the page.
    public var isCatchingUpAny: Bool {
        daemons.values.contains { $0.catchUp != nil || $0.load?.cause == .catchUp || $0.rerun == .catchUp }
    }

    /// Whether the daemon said Insights are off.
    public func isOff(_ daemon: DaemonID) -> Bool { daemons[daemon]?.stance == .off }

    /// The instant a tick can next send a command, or nil when nothing is due.
    public var nextDue: Int? {
        guard isOpen else { return nil }
        var soonest: Int?
        for daemon in daemons.values where daemon.isUp {
            if daemon.load != nil, daemon.outstanding == nil {
                soonest = min(soonest ?? daemon.nextRead, daemon.nextRead)
            }
            if daemon.outstanding == nil, !daemon.wanted.isEmpty {
                soonest = min(soonest ?? daemon.nextRead, daemon.nextRead)
            }
            if daemon.load == nil, daemon.rerun == nil, !daemon.sessions.isEmpty, let end = daemon.lastEnd {
                soonest = min(soonest ?? end + Self.quietRefreshMs, end + Self.quietRefreshMs)
            }
        }
        return soonest
    }

    private var hasData: Bool { daemons.values.contains { !$0.heads.isEmpty || !$0.rows.isEmpty } }

    private var ordered: [Daemon] { daemons.keys.sorted().compactMap { daemons[$0] } }

    // MARK: Stepping

    public mutating func step(_ event: Event, now: Int) -> [Effect] {
        var effects: [Effect] = []
        switch event {
        case .opened:
            isOpen = true
            for id in daemons.keys.sorted() { begin(id, .opened, now: now) }
        case .closed:
            isOpen = false
            for id in daemons.keys {
                daemons[id]?.load = nil
                daemons[id]?.rerun = nil
                daemons[id]?.catchUp?.chunks = []
                daemons[id]?.wanted = []
            }
        case .refreshPressed:
            for id in daemons.keys.sorted() { begin(id, .refresh, now: now) }
        case .tick:
            for id in daemons.keys.sorted() where isOpen && daemons[id]?.isUp == true {
                if let daemon = daemons[id], daemon.load == nil, daemon.rerun == nil, !daemon.sessions.isEmpty,
                   let end = daemon.lastEnd, now >= end + Self.quietRefreshMs {
                    begin(id, .quiet, now: now)
                }
            }
        case .daemonUp(let id, let epoch, let sessions):
            let changed = daemons[id]?.isUp == true && daemons[id]?.epoch != epoch
            var daemon = daemons[id] ?? Daemon()
            let wasUp = daemon.isUp
            let previousEmpty = daemon.sessions.isEmpty
            daemon.isUp = true
            daemon.epoch = epoch
            daemon.sessions = sessions
            if changed || !wasUp { daemon.stance = .unknown }
            let gainedSessions = wasUp && previousEmpty && !sessions.isEmpty
            daemons[id] = daemon
            if !wasUp || changed || gainedSessions { begin(id, .connected, now: now) }
        case .daemonSessions(let id, let sessions):
            // A daemon that held none and now holds some has something to read, which nothing else would start.
            let gained = daemons[id]?.sessions.isEmpty == true && !sessions.isEmpty
            daemons[id]?.sessions = sessions
            if gained { begin(id, .connected, now: now) }
        case .daemonDown(let id):
            drop(id)
            daemons[id]?.isUp = false
        case .answered(let token, let answer):
            answered(token, answer, now: now, into: &effects)
        case .markPressed(let press):
            markPressed(press, into: &effects)
        case .catchUpPressed(let entries):
            catchUpPressed(entries, now: now)
        case .sourceWanted(let ref):
            sourceWanted(ref)
        case .insightsDeleted(let session):
            insightsDeleted(session)
        }
        for id in daemons.keys.sorted() { pump(id, now: now, into: &effects) }
        return effects
    }

    // MARK: Loads

    /// Starts a whole read of one daemon, or asks for one after the read that is out.
    private mutating func begin(_ id: DaemonID, _ cause: Cause, now: Int) {
        guard isOpen, var daemon = daemons[id], daemon.isUp, !daemon.sessions.isEmpty else { return }
        if var load = daemon.load {
            if load.sent == nil, load.index == 0, !load.isCards {
                // A read that has not sent anything yet will see whatever made this one wanted, so it
                // is the read. A catch-up's name is kept on it, because that re-read is promised.
                if cause == .catchUp { load.cause = .catchUp }
                daemon.load = load
            } else if daemon.rerun != .catchUp {
                // A re-read after a catch-up is the one the catch-up promised, so it is never replaced.
                daemon.rerun = cause
            }
            daemons[id] = daemon
            return
        }
        let batches = InsightsWire.batches(daemon.sessions, size: InsightsWire.headsBatch)
        daemon.load = Load(cause: cause, batches: batches)
        daemons[id] = daemon
    }

    /// Sends what is due for one daemon: the next read once the gap has passed and none is out,
    /// and the next catch-up chunk once the last was answered. A load with nothing left to ask
    /// ends here, at once, and not after another gap.
    private mutating func pump(_ id: DaemonID, now: Int, into effects: inout [Effect]) {
        guard let up = daemons[id], up.isUp else { return }
        if isOpen, let load = up.load, up.outstanding == nil, load.sent == nil, load.index >= load.batches.count {
            finish(id, stopped: nil, now: now)
        }
        guard var daemon = daemons[id] else { return }
        if isOpen, var load = daemon.load, daemon.outstanding == nil, load.index < load.batches.count, now >= daemon.nextRead {
            let token = take()
            let batch = load.batches[load.index]
            effects.append(load.isCards
                ? .readCards(token, id, sessions: batch, cause: load.cause)
                : .readHeads(token, id, sessions: batch, cause: load.cause))
            load.sent = token
            daemon.load = load
            daemon.outstanding = token
            daemon.nextRead = now + Self.readGapMs
            pending[token] = .read(id)
        }
        if isOpen, daemon.outstanding == nil, now >= daemon.nextRead, !daemon.wanted.isEmpty {
            // A card's records go out only when the page's own read has nothing to send, so a whole
            // read of the page is never held up by the cards a person opens.
            let ref = daemon.wanted.removeFirst()
            let token = take()
            effects.append(.readSource(token, id, ref))
            daemon.outstanding = token
            daemon.nextRead = now + Self.readGapMs
            pending[token] = .source(id, ref)
        }
        if var catchUp = daemon.catchUp, catchUp.inFlight == nil {
            if catchUp.index < catchUp.chunks.count {
                let token = take()
                effects.append(.sendCaughtUp(token, id, catchUp.chunks[catchUp.index]))
                catchUp.inFlight = token
                pending[token] = .catchUp(id)
                daemon.catchUp = catchUp
            } else {
                daemon.catchUp = nil
                daemons[id] = daemon
                begin(id, .catchUp, now: now)
                return
            }
        }
        daemons[id] = daemon
    }

    private mutating func take() -> Token {
        defer { nextToken += 1 }
        return nextToken
    }

    /// A read ended. `stopped` is why it ended early, or nil when it read everything it set out to.
    private mutating func finish(_ id: DaemonID, stopped: InsightsError?, now: Int) {
        guard var daemon = daemons[id], let load = daemon.load else { return }
        daemon.load = nil
        daemon.lastEnd = now
        if let stopped, stopped.refusal == .off {
            daemon.stance = .off
            daemon.heads = []
            daemon.rows = []
            daemon.failed = []
            daemon.failure = nil
        } else if let stopped {
            daemon.stance = .served
            daemon.failure = stopped

            // The page keeps what it had for every session this read did not reach.
            daemon.heads = Self.merging(old: daemon.heads, new: load.heads, key: \.session)
            daemon.rows = Self.merging(old: daemon.rows, new: load.rows, key: \.session)
            if load.isCards {
                daemon.failed = Set(load.batches[min(load.index, load.batches.count)...].joined().map(InsightSessionID.init))
            }
        } else {
            daemon.stance = .served
            daemon.failure = nil
            daemon.heads = load.heads
            daemon.rows = load.rows
            daemon.failed = []
        }
        let again = daemon.rerun
        daemon.rerun = nil
        daemons[id] = daemon
        if let again, stopped?.refusal != .off { begin(id, again, now: now) }
    }

    private static func merging<Item>(old: [Item], new: [Item], key: KeyPath<Item, InsightSessionID>) -> [Item] {
        let reached = Set(new.map { $0[keyPath: key] })
        return new + old.filter { !reached.contains($0[keyPath: key]) }
    }

    // MARK: Answers

    private mutating func answered(_ token: Token, _ answer: Answer, now: Int, into effects: inout [Effect]) {
        // An answer for a command the core no longer waits on (its daemon went away) changes nothing.
        guard let what = pending.removeValue(forKey: token) else { return }
        switch what {
        case .read(let id):
            guard var daemon = daemons[id], daemon.outstanding == token else { return }
            daemon.outstanding = nil
            guard var load = daemon.load, load.sent == token else {
                // The page closed or the load was replaced while this was out. Its answer is dropped.
                daemons[id] = daemon
                return
            }
            load.sent = nil
            switch answer {
            case .heads(let read) where !load.isCards:
                load.heads += read.heads
                load.index += 1
                if load.index >= load.batches.count {
                    // Heads are whole. The cards wanted are those whose head says it may have some.
                    let wanted = load.heads.filter(\.mayHaveCards).map(\.session.rawValue)
                    load.batches = InsightsWire.batches(wanted, size: InsightsWire.cardsBatch)
                    load.index = 0
                    load.isCards = true
                }
                daemon.load = load
                daemons[id] = daemon
            case .cards(let read) where load.isCards:
                load.rows += read.rows
                load.index += 1
                daemon.load = load
                daemons[id] = daemon
            case .error(let error):
                daemon.load = load
                daemons[id] = daemon
                finish(id, stopped: error, now: now)
            default:
                // An answer of another kind is not an answer to this read.
                daemon.load = load
                daemons[id] = daemon
                finish(id, stopped: .failed(.protocolViolation("an answer of the wrong kind")), now: now)
            }
        case .mark(let id, let press):
            switch answer {
            case .marked:
                if var daemon = daemons[id] {
                    daemon.rows = daemon.rows.map { $0.session == press.session ? $0.settingMark(press.kind, onCard: press.card) : $0 }
                    daemons[id] = daemon
                }
                effects.append(.markResult(session: press.session, card: press.card, .saved))
            case .error(let error):
                effects.append(.markResult(session: press.session, card: press.card, .failed))

                // A view that moved, or a reply that never came, leaves the page unsure what the daemon holds.
                if error.refusal == .staleView || error.refusal == nil { begin(id, .reconcile, now: now) }
            default:
                effects.append(.markResult(session: press.session, card: press.card, .failed))
            }
        case .source(let id, let ref):
            guard var daemon = daemons[id], daemon.outstanding == token else { return }
            daemon.outstanding = nil
            daemons[id] = daemon
            guard let ref else { return }
            switch answer {
            case .source(let read): sources[ref] = .read(read)
            case .error(let error): sources[ref] = .refused(SessionInsightsWords.sourceFailed(error))
            default: sources[ref] = .refused(SessionInsightsWords.sourceFailed(.failed(.protocolViolation("an answer of the wrong kind"))))
            }
        case .catchUp(let id):
            guard var daemon = daemons[id], var catchUp = daemon.catchUp, catchUp.inFlight == token else { return }
            catchUp.inFlight = nil
            catchUp.index += 1
            if case .caughtUp(let read) = answer {
                daemon.skipped += read.skipped.map(\.reason) + Array(repeating: "unreadable", count: read.unreadable)
            } else {
                // One failure ends the presses to this daemon, and the page is read once to see what stuck.
                catchUp.index = catchUp.chunks.count
            }
            daemon.catchUp = catchUp
            daemons[id] = daemon
        }
    }

    // MARK: Presses

    private mutating func markPressed(_ press: MarkPress, into effects: inout [Effect]) {
        let holder = daemons.keys.sorted().first { daemons[$0]?.isUp == true && daemons[$0]?.sessions.contains(press.session.rawValue) == true }
        guard let holder else {
            effects.append(.markResult(session: press.session, card: press.card, .failed))
            return
        }
        let token = take()
        pending[token] = .mark(holder, press)
        effects.append(.sendMark(token, holder, press))
    }

    /// Forgets every card row and record kept, queued or out for the session, so a refused follow-up
    /// read cannot merge the old cards back. A read already out still holds the
    /// daemon's place until it answers, and its answer is dropped.
    private mutating func insightsDeleted(_ session: InsightSessionID) {
        sources = sources.filter { $0.key.session != session }
        for id in daemons.keys {
            daemons[id]?.wanted.removeAll { $0.session == session }
            daemons[id]?.rows.removeAll { $0.session == session }
        }
        for (token, what) in pending {
            if case .source(let id, let ref?) = what, ref.session == session { pending[token] = .source(id, nil) }
        }
    }

    /// Queues one card's records for the daemon that holds its session. A session no connected
    /// daemon holds has no one to ask, and the card says so.
    private mutating func sourceWanted(_ ref: InsightCardRef) {
        guard isOpen, !asking.contains(ref) else { return }
        let holder = daemons.keys.sorted().first { daemons[$0]?.isUp == true && daemons[$0]?.sessions.contains(ref.session.rawValue) == true }
        guard let holder else {
            sources[ref] = .refused(SessionInsightsWords.noDaemonForSource)
            return
        }

        // A refusal kept from an earlier opening gives way to "Reading" for this one.
        sources[ref] = nil
        daemons[holder]?.wanted.append(ref)
    }

    private mutating func catchUpPressed(_ entries: [InsightCaughtUpEntry], now: Int) {
        for id in daemons.keys.sorted() {
            guard var daemon = daemons[id], daemon.isUp, daemon.catchUp == nil else { continue }
            let held = Set(daemon.sessions)
            var seen: Set<InsightSessionID> = []
            let mine = entries.filter { held.contains($0.session.rawValue) && seen.insert($0.session).inserted }
            guard !mine.isEmpty else { continue }
            daemon.skipped = []
            daemon.catchUp = CatchUp(chunks: stride(from: 0, to: mine.count, by: InsightsWire.caughtUpBatch).map {
                Array(mine[$0..<min($0 + InsightsWire.caughtUpBatch, mine.count)])
            })
            daemons[id] = daemon
        }
    }

    // MARK: Losing a daemon

    /// A daemon's socket is gone. What was planned for it is dropped: no new command goes to a daemon
    /// that is down, and a read or a catch-up begins again from the start when it comes back. Commands
    /// already sent are not forgotten. The host answers every command exactly once, with the daemon's
    /// reply or an error when the connection closed, so each mark still gets its one result and each
    /// read still releases its daemon's place.
    private mutating func drop(_ id: DaemonID) {
        guard var daemon = daemons[id] else { return }
        daemon.load = nil
        daemon.rerun = nil
        daemon.catchUp = nil
        daemon.wanted = []
        daemons[id] = daemon
    }
}

/// What one opened card's records read as. The records are kept apart from the page's cards,
/// because they are read when a card is opened and not with the page.
public enum InsightsSourceReading: Sendable, Equatable {
    /// The daemon has been asked and has not answered.
    case reading
    /// The records the daemon returned, which may be none.
    case read(InsightSourcesRead)
    /// The daemon refused or the read failed, in the words to show in the card.
    case refused(String)
}
