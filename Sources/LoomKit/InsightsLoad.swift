import Foundation

// One whole read of the Insights feed from one daemon: the heads of every session the
// app lists, then the cards of those whose head says they may have some.
//
// The daemon allows 12 reads in 4,000 ms for a credential and answers a thirteenth
// `unavailable`. A request holds at most 24 sessions for heads and 8 for cards, so a
// list of sessions is several reads, and `InsightsLoad.readGap` keeps them apart. The
// gap is 400 ms, which allows 10 reads in any 4,000 ms window and so stays under the
// allowance even when two loads overlap by a read. A whole read of 60 sessions with
// cards in 20 of them is 3 reads of heads and 3 of cards, about 2.4 seconds.
//
// ## Flow
//
// `ControlClient.loadInsights` reads the heads in batches, picks the sessions whose
// heads `mayHaveCards`, reads their cards in batches and returns what it has. The first
// refusal or failure ends the read: the sessions not yet read are named in
// `failedReads`, so the board says their cards could not be read and never that they
// have none, and `stopped` says why. A load that stopped is still a load: the rows
// and heads it did read are good.

/// What one read of the feed returned.
public struct InsightsLoad: Sendable, Equatable {
    /// How far apart two reads are sent. See the header for the arithmetic.
    public static let readGap: Duration = .milliseconds(400)

    public var heads: [InsightHead] = []
    public var rows: [InsightRow] = []
    /// Sessions whose cards were wanted and not read. The board needs it only for a
    /// session with no row.
    public var failedReads: Set<InsightSessionID> = []
    /// Why the read ended early, or nil when it read everything it set out to read.
    public var stopped: InsightsError?

    public init() {}

    /// Insights are off on this daemon: the first read was refused as such.
    public var isOff: Bool { stopped?.refusal == .off }
}

extension ControlClient {
    /// Reads the heads and then the cards of `sessions`, never faster than
    /// `InsightsLoad.readGap`. `pause` is how it waits, which a test replaces.
    ///
    /// It never throws: a failure is `stopped`, with whatever was read before it.
    public func loadInsights(
        sessions: [String], pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> InsightsLoad {
        var load = InsightsLoad()
        var reads = 0

        // Heads first. A failure here leaves nothing to ask cards for.
        for batch in InsightsWire.batches(sessions, size: InsightsWire.headsBatch) {
            if reads > 0 { await pause(InsightsLoad.readGap) }
            reads += 1
            do {
                load.heads += try await insightHeads(sessions: batch).heads
            } catch {
                load.stopped = InsightsError(error)
                return load
            }
        }

        // Then the cards of the sessions that may have some, in the order they were listed.
        let wanted = load.heads.filter(\.mayHaveCards).map(\.session.rawValue)
        let batches = InsightsWire.batches(wanted, size: InsightsWire.cardsBatch)
        for (index, batch) in batches.enumerated() {
            if reads > 0 { await pause(InsightsLoad.readGap) }
            reads += 1
            do {
                load.rows += try await insightCards(sessions: batch).rows
            } catch {
                load.stopped = InsightsError(error)
                load.failedReads.formUnion(batches[index...].joined().map(InsightSessionID.init))
                return load
            }
        }
        return load
    }
}
