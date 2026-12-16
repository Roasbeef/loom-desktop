import LoomKit

// What the inbox says of a session's Insights (docs/design-notes/session-insights.md,
// section 9.3). A session row in Updates carries the number of cards that are new since
// the reader last caught up. That number is information and not a need: it is kept out
// of `InboxTally`, so it never reaches the dock badge, the sidebar badge or the
// "waiting" subtitle, and nothing here can add to `InboxBoard.needing`.

public enum InboxInsights {
    /// The new cards of each session whose head gives a count above zero, by session id.
    /// A head with no mark, no count or a repeated copy says nothing, and so has no entry.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InboxInsights.newCards(heads)["s-gateway"]  // 5
    /// ```
    public static func newCards(_ heads: [InsightHead]) -> [String: Int] {
        var found: [String: Int] = [:]
        for head in heads where !head.isRepeated && head.mark != nil {
            if let count = head.newCards, count > 0 { found[head.session.rawValue] = count }
        }
        return found
    }

    /// The words on a session's row: "5 new cards", or nil when there are none.
    public static func words(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return count == 1 ? "1 new card" : "\(count) new cards"
    }
}
