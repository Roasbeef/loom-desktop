import Foundation
import LoomKit

// How a page of every session's Insights is laid out and what its header says. The page draws what this
// file decides, so a test states each choice without a screen: how many columns fit a
// width, which sessions are columns and which go in the strip at the bottom, how the
// groups of one session flow into columns when that session fills the page, and what
// the header's headline, sentence and "Mark all caught up" block say.
//
// ## Flow
//
// `InsightsRule.board` builds the header with `InsightsRule.header`, from the same
// entries the title reads, so the two cannot disagree. `InsightsBoard.columnCards`
// and `InsightsBoard.stripRows` split the sessions the filter leaves: a session with
// cards to read is a column, and every other session is one row of the strip, with
// its need beside it when Loom's records say it needs the reader. `InsightsFeedLayout`
// holds the two pure functions the view calls with a measured width: `columnCount`
// and `masonry`. `InsightsBoard.expandedCard` says which session fills the page, if
// any, from `InsightsPageState.expanded`, which only the reducer changes.
//
// ## Where this departs from the mockup
//
// The mockup's strip row opens inline. So does this one, and a row that has a need
// also carries a link to the session, so a need is never reachable only by opening it.

// MARK: The header

/// What the "Mark all caught up" button is, and why when it is not available.
public enum InsightsMarkControl: Sendable, Equatable {
    /// At least one session would move, and a press opens the confirmation.
    case available(sessions: Int)
    /// No session can move. `reason` is one sentence, drawn beside the button.
    case unavailable(reason: String)

    /// Whether a press does anything.
    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

/// The feed's header: one headline, one block of counts and the place the reader last
/// caught up with the control that moves it.
public struct InsightsHeader: Sendable, Equatable {
    /// "10 new since Mon 18:00", or "Not marked by you yet" when no session has a mark.
    public let headline: String
    /// What the counts are, such as "In 3 of 5 sessions. 1 open ask for you."
    public let summary: String
    /// "Last caught up Mon 18:00", or nil when no session has a mark.
    public let caughtUp: String?
    public let mark: InsightsMarkControl

    /// The header of a page that has none, which is a session's own page.
    static let none = InsightsHeader(headline: "", summary: "", caughtUp: nil, mark: .unavailable(reason: ""))
}

extension InsightsMarking {
    /// The button's state. With no session to move it is unavailable, with one sentence
    /// that names the sessions left alone and why, and nothing else.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// marking.control
    /// // .unavailable(reason: "Nothing to mark yet: first-look (not read yet).")
    /// ```
    public var control: InsightsMarkControl {
        guard targets.isEmpty else { return .available(sessions: targets.count) }
        guard !skipped.isEmpty else { return .unavailable(reason: "Nothing to mark yet: no sessions are listed.") }
        let shown = skipped.prefix(2).map { "\($0.name) (\(Self.reasonWords($0.reason)))" }
        let more = skipped.count - shown.count
        var list = shown.joined(separator: " and ")
        if more > 0 { list += " and \(more) more" }
        return .unavailable(reason: "Nothing to mark yet: " + list + ".")
    }

    /// A reason as it reads inside the sentence. "Nothing to mark yet" is the sentence's own
    /// opening, so it says "has no cards" there and is not repeated.
    private static func reasonWords(_ words: String) -> String {
        if words == "Nothing to mark yet" { return "no cards to mark" }
        guard let first = words.first else { return words }
        return first.lowercased() + words.dropFirst()
    }
}

extension InsightsRule {
    /// The header for these entries. `headline` is the title the board already worked out.
    static func header(entries: [Entry], headline: String, marking: InsightsMarking, clock: InsightsClock) -> InsightsHeader {
        InsightsHeader(
            headline: headline, summary: summaryWords(entries), caughtUp: caughtUpWords(entries, clock: clock),
            mark: marking.control
        )
    }

    /// The sentence of counts: how many sessions have something new, what needs the
    /// reader, and what is not counted for want of a mark or a known count.
    static func summaryWords(_ entries: [Entry]) -> String {
        guard !entries.isEmpty else { return "No sessions are listed yet." }
        var pieces: [String] = []
        if entries.contains(where: { $0.mark != nil }) {
            let some = entries.filter { $0.knownNew > 0 }.count
            let noun = entries.count == 1 ? "session" : "sessions"
            pieces.append(some == 0 ? "Nothing new in \(entries.count) \(noun)." : "In \(some) of \(entries.count) \(noun).")
        }
        let needs = needWords(entries)
        if !needs.isEmpty { pieces.append(needs.joined(separator: ", ") + ".") }

        let uncounted = entries.filter { $0.hasCards && $0.mark == nil }.count
        if uncounted == 1 {
            pieces.append("1 session has no mark, so its new cards are not counted.")
        } else if uncounted > 1 {
            pieces.append("\(uncounted) sessions have no mark, so their new cards are not counted.")
        }
        let unknown = entries.filter { $0.newCount == .unknown }.count
        if unknown == 1 {
            pieces.append("1 session's new count is not known.")
        } else if unknown > 1 {
            pieces.append("\(unknown) sessions' new counts are not known.")
        }
        return pieces.isEmpty ? "Nothing needs you." : pieces.joined(separator: " ")
    }

    /// What Loom's records say waits on the reader, each part with its count.
    private static func needWords(_ entries: [Entry]) -> [String] {
        let sessions = entries.map(\.session)
        let asks = sessions.reduce(0) { $0 + $1.asks.count }
        let approvals = sessions.reduce(0) { $0 + $1.approvals }
        let stuck = sessions.reduce(0) { $0 + $1.stuck }
        let stopped = sessions.filter { $0.run == .stopped }.count
        var words: [String] = []
        if asks > 0 { words.append(asks == 1 ? "1 open ask for you" : "\(asks) open asks for you") }
        if approvals > 0 { words.append(approvals == 1 ? "1 approval is waiting" : "\(approvals) approvals are waiting") }
        if stuck > 0 { words.append(stuck == 1 ? "1 stuck strand" : "\(stuck) stuck strands") }
        if stopped > 0 { words.append(stopped == 1 ? "1 stopped session" : "\(stopped) stopped sessions") }
        return words
    }

    /// "Last caught up Mon 18:00", or the span when the sessions were marked at
    /// different times, or nil when none has a mark.
    static func caughtUpWords(_ entries: [Entry], clock: InsightsClock) -> String? {
        let times = entries.compactMap(\.mark?.at)
        guard let first = times.min(), let last = times.max() else { return nil }
        if first == last { return "Last caught up " + clock.words(first) }
        return "Last caught up " + clock.words(first) + " to " + clock.words(last)
    }
}

// MARK: Columns and the strip

/// One session in the strip at the bottom of the feed: a session with no cards to read.
/// Its need, when Loom's records say it needs the reader, is part of the row, so a
/// session whose only content is a need is never hidden.
public struct InsightsStripRow: Sendable, Equatable, Identifiable {
    public let id: InsightSessionID
    public let name: String
    public let run: InsightsRun
    /// The one-line state, such as "Running · Not read yet".
    public let stateWords: String
    /// What Loom's records say waits on the reader, each with its link.
    public let needs: [InsightsCallout]
    /// The head line's parts, drawn when the row is opened.
    public let detailWords: [String]

    init(card: InsightsSessionCard) {
        id = card.id
        name = card.name
        run = card.run
        stateWords = ([card.stateWords] + card.notes + [card.incompleteWords].compactMap { $0 }).joined(separator: " \u{00B7} ")
        needs = card.callouts
        detailWords = [card.workspaceWords, card.stateWords, card.coversWords, card.newer?.words].compactMap { $0 }
    }

    init(other: InsightsOther) {
        id = other.id
        name = other.name
        run = other.run
        stateWords = other.reason
        needs = []
        detailWords = other.detailWords
    }
}

extension InsightsSessionCard {
    /// The session has cards to read, and so is a column. One with only Loom's records
    /// or a reason has nothing a column would hold, and is a row of the strip.
    public var hasContent: Bool {
        !groups.isEmpty || fold != nil
    }

    /// How much the column holds, for placing it under the column with the least: its
    /// cards, a group heading and a record each count about one, and the fold one.
    public var weight: Int {
        groups.reduce(0) { $0 + $1.cards.count + 1 } + callouts.count * 2 + (fold == nil ? 0 : 1) + 2
    }
}

extension InsightsBoard {
    /// The sessions drawn as columns, most pressing first: those the filter leaves that
    /// have cards to read.
    public func columnCards(_ state: InsightsPageState) -> [InsightsSessionCard] {
        shownCards(state).filter(\.hasContent)
    }

    /// The rows of the strip: the sessions the filter leaves that have no cards to read,
    /// most pressing first, then the sessions with no card of their own.
    public func stripRows(_ state: InsightsPageState) -> [InsightsStripRow] {
        let bare = shownCards(state).filter { !$0.hasContent }.map { InsightsStripRow(card: $0) }
        return bare + shownOthers(state).map { InsightsStripRow(other: $0) }
    }

    /// The session that fills the page: the stored one when it is still a column the
    /// filter leaves, and nil otherwise, so a session that went away or lost its cards
    /// sends the page back to the board.
    public func expandedCard(_ state: InsightsPageState) -> InsightsSessionCard? {
        guard let stored = state.expanded else { return nil }
        return columnCards(state).first { $0.id == stored }
    }
}

// MARK: Measured layout

/// The two sums the view makes from a measured width.
public enum InsightsFeedLayout {
    /// The narrowest a column is drawn.
    public static let minColumnWidth = 360.0

    /// The narrowest a column of groups is drawn when one session fills the page. It is
    /// wider than a session's column because it holds several groups side by side.
    public static let minGroupColumnWidth = 420.0

    /// The widest a column of text is drawn, so that a group never stretches across the
    /// window and a line stays readable.
    public static let maxTextColumnWidth = 720.0

    /// The page's padding on each side, which the width it is given includes.
    public static let pagePadding = 20.0

    /// The padding inside a session's column on each side, which its groups sit within.
    public static let cardPadding = 12.0

    /// The narrowest a row of the Other sessions strip is drawn.
    public static let minStripRowWidth = 320.0

    /// The narrowest a list of the Open now strip is drawn.
    public static let minOpenNowListWidth = 260.0

    /// The padding of the Other sessions panel on each side.
    public static let stripPadding = 10.0

    /// The space between columns.
    public static let gap = 14.0

    /// How many columns fit: as many as `width` holds at `minColumn` each with `gap`
    /// between them, never more than there are `items` and never fewer than one. The
    /// columns share the width equally, so the page has no empty band.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InsightsFeedLayout.columnCount(items: 2, width: 1760)  // 2
    /// InsightsFeedLayout.columnCount(items: 5, width: 1240)  // 3
    /// ```
    public static func columnCount(
        items: Int, width: Double, minColumn: Double = minColumnWidth, gap: Double = gap
    ) -> Int {
        guard items > 0, width.isFinite, width > 0 else { return 1 }
        let fit = Int(((width + gap) / (minColumn + gap)).rounded(.down))
        return max(1, min(items, fit))
    }

    /// The width the content has inside a page of this width.
    public static func contentWidth(pageWidth: Double) -> Double {
        max(0, pageWidth - 2 * pagePadding)
    }

    /// How wide each session's column is when `sessions` sessions with cards are drawn on a
    /// page of this width: the content width less the gaps, shared equally.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InsightsFeedLayout.sessionColumnWidth(sessions: 2, pageWidth: 2000)  // 973
    /// ```
    public static func sessionColumnWidth(sessions: Int, pageWidth: Double) -> Double {
        let content = contentWidth(pageWidth: pageWidth)
        let columns = columnCount(items: sessions, width: content)
        return (content - gap * Double(columns - 1)) / Double(columns)
    }

    /// How many columns a session's groups flow into inside its own column, from that
    /// column's width less the card's padding: as many as hold `minGroupColumnWidth` each, never more than there
    /// are groups and never fewer than one. One session on a wide page gets several, so
    /// its cards do not run across the whole window, and a narrow column gets one.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InsightsFeedLayout.groupColumnCount(groups: 6, columnWidth: 1960)  // 4
    /// ```
    public static func groupColumnCount(groups: Int, columnWidth: Double) -> Int {
        columnCount(items: groups, width: max(0, columnWidth - 2 * cardPadding), minColumn: minGroupColumnWidth)
    }

    /// How many columns the Other sessions strip has for this content width, inside its padding.
    public static func stripColumnCount(rows: Int, contentWidth: Double) -> Int {
        columnCount(items: rows, width: contentWidth - 2 * stripPadding, minColumn: minStripRowWidth)
    }

    /// How many lists of the Open now strip sit side by side, inside its padding of 12.
    public static func openNowColumnCount(lists: Int, contentWidth: Double) -> Int {
        columnCount(items: lists, width: contentWidth - 24, minColumn: minOpenNowListWidth)
    }

    /// Splits items into `columns` lists of positions, each in ascending order, by
    /// placing each next item at the end of the column with the least weight so far,
    /// the first such column when they tie. Reading down the columns in turn gives the
    /// items back in their order within each column, and no item is lost or repeated.
    /// A weight below one counts as one.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InsightsFeedLayout.masonry(weights: [5, 2, 2, 2], columns: 2)  // [[0], [1, 2, 3]]
    /// ```
    public static func masonry(weights: [Int], columns: Int) -> [[Int]] {
        let count = max(1, columns)
        var lists = [[Int]](repeating: [], count: count)
        var loads = [Int](repeating: 0, count: count)
        for (position, weight) in weights.enumerated() {
            let target = loads.indices.min { loads[$0] < loads[$1] } ?? 0
            lists[target].append(position)
            loads[target] += max(1, weight)
        }
        return lists
    }
}
