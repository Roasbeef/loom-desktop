import LoomKit

// What the inbox says of a session's Insights (docs/design-notes/session-insights.md,
// section 9.3). A session row in Updates carries the number of cards that are new since
// the reader last caught up. That number is information and not a need: it is kept out
// of `InboxTally`, so it never reaches the dock badge, the sidebar badge or the
// "waiting" subtitle, and nothing here can add to `InboxBoard.needing`.

public enum InboxInsights {
    /// The new cards of each session that has a count above zero, by session id, from the heads
    /// and rows a host read. It is `SessionInsightsPage.newCards`, the count the tab's pill shows, so
    /// a session's badge and its tab say the same number. A session with no mark or no known
    /// count says nothing, and so has no entry.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InboxInsights.newCards(heads: heads, rows: rows)["s-gateway"]  // 8
    /// ```
    public static func newCards(heads: [InsightHead], rows: [InsightRow]) -> [String: Int] {
        var found: [String: Int] = [:]
        for head in heads {
            let row = rows.first { $0.session == head.session }
            if let count = SessionInsightsPage.newCards(head: head, row: row), count > 0 { found[head.session.rawValue] = count }
        }
        return found
    }

    /// The words on a session's row: "5 new cards", or nil when there are none.
    public static func words(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return count == 1 ? "1 new card" : "\(count) new cards"
    }
}
