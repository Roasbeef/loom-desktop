import Foundation
import LoomKit

// The sessions the Insights page lists, built from what the app already reads: the
// catalogue, the activity poll, the attention feed and the catalogue's counts for saved
// sessions. `InsightsRule.board` takes them as `InsightsSession` and decodes nothing.
//
// What this does not know, it says it does not know. A session whose needs were not
// read is `notChecked`, which the board never words as "nothing new". An ask the feed
// read carries its first question's head and nothing of its options, which only
// `attention.read` returns, so the options are empty. A session is never `stopped` on a
// guess: only a session the daemon itself says failed to come up is.

public enum InsightsSessions {
    /// One `InsightsSession` for each listed session, in the order given. A project's
    /// router and its tickets' workers are not conversations, and are left out as the
    /// sidebar leaves them.
    public static func build(
        records: [SessionRecord], activity: [String: SessionActivity], feed: [String: AttentionRow], saved: SavedReading
    ) -> [InsightsSession] {
        records.filter { $0.standing == nil && !$0.hasMoved }.map { record in
            let row = feed[record.id]
            let counts = savedCounts(saved, record.id)
            let approvals = activity[record.id]?.approvals ?? counts?.pendingApprovals ?? 0
            return InsightsSession(
                session: InsightSessionID(record.id), name: record.name, workspace: record.workspaceName,
                run: run(of: record, activity: activity[record.id]), runAt: nil,
                needs: needs(of: record, row: row, counts: counts),
                asks: (row?.asks.items ?? []).map {
                    InsightsAsk(id: $0.id, at: $0.createdAt, head: $0.head, options: [], recommended: nil)
                },
                approvals: approvals, stuck: row?.stuck.count ?? 0
            )
        }
    }

    /// A resident session is running or idle by its activity. A saved session is saved.
    /// A session the daemon could not start, or that is blocked from recovery, is stopped,
    /// which is all the daemon says of it, and every other state is unknown.
    static func run(of record: SessionRecord, activity: SessionActivity?) -> InsightsRun {
        switch record.state {
        case .saved: return .saved
        case .reserved(let failure): return failure == nil ? .unknown : .stopped
        case .recoveryBlocked: return .stopped
        case .resident:
            switch activity?.state {
            case .working, .needsYou: return .running
            case .idle: return .idle
            case .unknown, nil: return .unknown
            }
        case .opening, .stopping, .unknown: return .unknown
        }
    }

    /// Resident: checked when the feed read the session. Saved: checked when the
    /// catalogue's counts read it and show no open ask, because the counts give no
    /// ask to name and a saved session with an open ask must not read as having none.
    static func needs(of record: SessionRecord, row: AttentionRow?, counts: SavedAttention?) -> InsightsNeedsCheck {
        switch record.state {
        case .resident: return row == nil ? .notChecked : .checked
        case .saved: return counts.map { $0.openAsks == 0 } == true ? .checked : .notChecked
        default: return .notChecked
        }
    }

    private static func savedCounts(_ saved: SavedReading, _ id: String) -> SavedAttention? {
        if case .read(let rows) = saved { return rows[id] }
        return nil
    }
}
