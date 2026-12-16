import LoomCore
import LoomKit
import MissionKit
import Observation

/// The shell around `LoomCore.InsightsFeed`: the one place the Agent feed's commands are sent.
///
/// The core decides which read goes out, when, and what the page shows of the answers. This host
/// does three things for it. It reports what happened as events: the page opened, a daemon came
/// or went, an answer arrived. It carries each effect out as a task over that daemon's control
/// connection and reports the answer. And it keeps one timer, armed from `nextDue`, whose firing
/// is a `tick` event. It holds no decision of its own, so a rule the simulation keeps is a rule
/// the app keeps.
///
/// ## Flow
///
/// `open` and `sync` report the page and the daemons, `run` performs the effects a step returned,
/// `arm` sets the one timer, `mark` and `catchUp` are the two presses, and `wantSources` reports an opened card. A mark's caller waits
/// for the core's `markResult` effect, which the core produces once, so a press is never left
/// without an answer.
@MainActor
@Observable
public final class InsightsHost {
    /// One connected daemon and the sessions the page should read from it.
    public struct Source {
        public let id: String
        public let control: any InsightsControl
        public let sessions: [String]

        public init(id: String, control: any InsightsControl, sessions: [String]) {
            self.id = id
            self.control = control
            self.sessions = sessions
        }
    }

    /// What the page draws from. Replaced whole by each step, so a view that reads it is redrawn.
    public private(set) var feed = InsightsFeed()

    @ObservationIgnored private var controls: [String: any InsightsControl] = [:]
    @ObservationIgnored private var waiters: [String: [CheckedContinuation<InsightsFeed.MarkResult, Never>]] = [:]
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let clock: HostClock

    public init(clock: HostClock = .real()) {
        self.clock = clock
    }

    public func open() { send(.opened) }

    public func close() {
        send(.closed)
    }

    public func refresh() { send(.refreshPressed) }

    /// Tells the core which daemons are connected and which sessions each holds. A daemon that is
    /// no longer listed is gone. One whose epoch moved is a new daemon to the core.
    public func sync(_ sources: [Source]) async {
        var epochs: [String: String] = [:]
        for source in sources { epochs[source.id] = await source.control.epoch() ?? "" }
        for gone in controls.keys.sorted() where !sources.contains(where: { $0.id == gone }) {
            controls[gone] = nil
            send(.daemonDown(gone))
        }
        for source in sources {
            controls[source.id] = source.control
            send(.daemonUp(source.id, epoch: epochs[source.id] ?? "", sessions: source.sessions))
        }
    }

    /// Sends one card's mark and answers once the core says whether it was saved.
    public func mark(_ press: InsightsFeed.MarkPress) async -> InsightsFeed.MarkResult {
        let key = Self.key(press.session, press.card)
        return await withCheckedContinuation { resume in
            waiters[key, default: []].append(resume)
            send(.markPressed(press))
        }
    }

    public func catchUp(_ entries: [InsightCaughtUpEntry]) { send(.catchUpPressed(entries)) }

    /// Reports that a session's insights were deleted, so records kept for its cards are dropped.
    public func insightsDeleted(_ session: InsightSessionID) { send(.insightsDeleted(session)) }

    /// Reports that a card was opened, so its records are read. The answer is in `feed.sourceReadings`.
    public func wantSources(_ card: InsightCardRef) { send(.sourceWanted(card)) }

    private static func key(_ session: InsightSessionID, _ card: String) -> String { session.rawValue + "\u{0}" + card }

    private func send(_ event: InsightsFeed.Event) {
        var next = feed
        let effects = next.step(event, now: clock.now())
        feed = next
        run(effects)
    }

    private func run(_ effects: [InsightsFeed.Effect]) {
        for effect in effects {
            switch effect {
            case .readHeads(let token, let id, let sessions, _):
                perform(token, id) { .heads(try await $0.insightHeads(sessions: sessions)) }
            case .readCards(let token, let id, let sessions, _):
                perform(token, id) { .cards(try await $0.insightCards(sessions: sessions)) }
            case .sendMark(let token, let id, let press):
                perform(token, id) {
                    try await $0.markInsightCard(session: press.session, card: press.card, kind: press.kind, view: press.view)
                    return .marked
                }
            case .sendCaughtUp(let token, let id, let entries):
                perform(token, id) { .caughtUp(try await $0.insightsCaughtUp(entries)) }
            case .readSource(let token, let id, let card):
                perform(token, id) { .source(try await $0.insightSource(session: card.session, card: card.id)) }
            case .markResult(let session, let card, let result):
                let key = Self.key(session, card)
                if var queue = waiters[key], !queue.isEmpty {
                    queue.removeFirst().resume(returning: result)
                    waiters[key] = queue.isEmpty ? nil : queue
                }
            }
        }
        arm()
    }

    private func perform(_ token: Int, _ id: String, _ work: @escaping @Sendable (any InsightsControl) async throws -> InsightsFeed.Answer) {
        let control = controls[id]
        Task { @MainActor in
            let answer: InsightsFeed.Answer
            if let control {
                do { answer = try await work(control) } catch { answer = .error(InsightsError(error)) }
            } else {
                answer = .error(.failed(.closed("the daemon is not connected")))
            }
            send(.answered(token, answer))
        }
    }

    private func arm() {
        timer?.cancel()
        timer = nil
        guard let due = feed.nextDue else { return }
        let wait = max(1, due - clock.now())
        let clock = self.clock
        timer = Task { [weak self] in
            await clock.sleep(wait)
            guard !Task.isCancelled, let self else { return }
            self.send(.tick)
        }
    }
}
