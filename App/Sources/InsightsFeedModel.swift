import Foundation
import LoomKit
import MissionKit
import Observation

// What the Agent feed page holds between reads: the heads and rows the daemons last
// answered, and how the last read ended. The page owns one of these while it is open,
// so leaving the page drops the data and opening it reads again.
//
// Every decision about what a read means is in `LoomKit` (`ControlClient.loadInsights`,
// `InsightsRefusal`) and `MissionKit` (`InsightsSessions`, `InsightsRule`). This type only
// asks each connected daemon for the sessions it holds, keeps the answer, and sends a
// mark or a press to the daemon that holds the session.
//
// ## Flow
//
// `reload` reads each connected daemon in turn, one `loadInsights` at a time, and never
// starts a second read while one is out, so two triggers (an explicit refresh and the
// periodic one) cannot double the reads against one allowance. `save` sends one card's
// mark and, once the daemon says it is saved, puts the mark into the row the page holds,
// which is what `InsightsPage.reduce` expects of a host before it answers `saved`.
// `catchUp` sends the list the reader confirmed in batches of 24 and then reads again,
// since a press moves every count on the page.

@MainActor
@Observable
final class InsightsFeedModel {
    /// How the page stands. `off` is a daemon without the feature, which is not an error.
    enum Phase: Equatable {
        /// No read has started, or no daemon is connected yet.
        case waiting
        case loading
        case loaded
        case off
        /// The first read failed and there is nothing to show, with one sentence for a person.
        case failed(String)
    }

    private(set) var phase: Phase = .waiting
    private(set) var heads: [InsightHead] = []
    private(set) var rows: [InsightRow] = []
    private(set) var failedReads: Set<InsightSessionID> = []

    /// A quiet line about a read that ended early or a press that did not complete.
    /// It is never an error banner, and the next whole read clears it.
    private(set) var note: String?

    private var isReading = false

    /// Reads every connected daemon's sessions now, unless a read is already out.
    func reload(_ app: AppModel) async {
        guard !isReading else { return }
        isReading = true
        defer { isReading = false }
        if phase != .loaded { phase = .loading }

        var heads: [InsightHead] = []
        var rows: [InsightRow] = []
        var failed: Set<InsightSessionID> = []
        var stops: [InsightsError] = []
        var asked = 0
        var off = 0
        for daemon in app.daemons {
            guard let control = daemon.control else { continue }

            // A project's router and tickets are not conversations, so the daemon is not asked for them.
            let ids = daemon.sessions.filter { $0.standing == nil }.map(\.id)
            guard !ids.isEmpty else { continue }
            asked += 1
            let load = await control.loadInsights(sessions: ids)
            if load.isOff { off += 1; continue }
            heads += load.heads
            rows += load.rows
            failed.formUnion(load.failedReads)
            if let stopped = load.stopped { stops.append(stopped) }
        }
        guard asked > 0 else {
            if phase == .loading { phase = .waiting }
            return
        }
        if off == asked {
            self.heads = []
            self.rows = []
            failedReads = []
            note = nil
            phase = .off
            return
        }

        // A read that ended early keeps what the page already held for the sessions it did not reach.
        if stops.isEmpty {
            self.heads = heads
            self.rows = rows
        } else {
            self.heads = Self.merging(old: self.heads, new: heads, key: \.session)
            self.rows = Self.merging(old: self.rows, new: rows, key: \.session)
        }
        failedReads = failed
        note = stops.first.map { Self.noteWords($0) }
        if self.heads.isEmpty, self.rows.isEmpty, let first = stops.first {
            phase = .failed(first.errorDescription ?? "Insights could not be read.")
        } else {
            phase = .loaded
        }
    }

    /// Sends one card's mark to the daemon that holds the session. `saved` only after
    /// the daemon said so and the row holds the mark. A view that moved (`stale_view`)
    /// is read again, since the card the reader pressed may be gone.
    func save(_ mark: InsightsCardMark, app: AppModel) async -> InsightsMarkAnswer {
        guard let control = app.daemon(holding: mark.session.rawValue)?.control else { return .failed }
        let kind: InsightMarkKind?
        switch mark.change {
        case .set(let chosen): kind = chosen
        case .clear: kind = nil
        }
        do {
            try await control.markInsightCard(session: mark.session, card: mark.card, kind: kind, view: mark.view)
            rows = rows.map { $0.session == mark.session ? $0.settingMark(kind, onCard: mark.card) : $0 }
            return .saved
        } catch let error as InsightsError {
            if error.refusal == .staleView { Task { await reload(app) } }
            return .failed
        } catch {
            return .failed
        }
    }

    /// Presses "Mark all caught up" for the list the reader confirmed, then reads again.
    func catchUp(_ requests: [InsightsMarkRequest], app: AppModel) async {
        var skipped = 0
        var failure: InsightsError?

        // Each daemon is sent only the sessions it holds, and a request holds at most 24.
        for daemon in app.daemons {
            let held = Set(daemon.sessions.map(\.id))
            let entries = requests.filter { held.contains($0.session.rawValue) }
                .map { InsightCaughtUpEntry(session: $0.session, markTo: $0.markTo, view: $0.view) }
            guard !entries.isEmpty else { continue }
            guard let control = daemon.control else {
                skipped += entries.count
                continue
            }
            for start in stride(from: 0, to: entries.count, by: InsightsWire.caughtUpBatch) {
                let batch = Array(entries[start..<min(start + InsightsWire.caughtUpBatch, entries.count)])
                do {
                    let read = try await control.insightsCaughtUp(batch)
                    skipped += read.skipped.count + read.unreadable
                } catch {
                    failure = InsightsError(error)
                    break
                }
            }
        }
        await reload(app)
        if let failure {
            note = Self.noteWords(failure)
        } else if skipped > 0 {
            note = skipped == 1 ? "One session could not be marked caught up." : "\(skipped) sessions could not be marked caught up."
        }
    }

    /// What the page keeps when a read ends early: the new entries, and the old ones
    /// for every key the new read did not reach.
    static func merging<Item>(old: [Item], new: [Item], key: KeyPath<Item, InsightSessionID>) -> [Item] {
        let reached = Set(new.map { $0[keyPath: key] })
        return new + old.filter { !reached.contains($0[keyPath: key]) }
    }

    /// The quiet line for a read that stopped. A spent allowance is expected and says so.
    static func noteWords(_ error: InsightsError) -> String {
        if error.refusal == .busy { return "Insights were read a moment ago. Some will be read again shortly." }
        return (error.errorDescription ?? "Insights could not be read.") + " Some cards may be out of date."
    }
}
