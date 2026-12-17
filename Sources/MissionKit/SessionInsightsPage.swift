import Foundation
import LoomKit

// The Insights tab of one session's panel and the thread above an inbox timeline
// (docs/design-notes/session-insights.md, sections 9.2 and 9.3 in Loom). Both are drawn
// from the same page value, which is worked out here from what the feed read for one
// session and never from a second read of its own. The words, the order of the groups
// and the fold are `InsightsRule`'s, so the tab and the Agent feed cannot disagree
// about the same card.
//
// ## Flow
//
// `SessionInsightsPage.make` builds the one session's entry, asks `InsightsRule` for its
// card, then adds what only a single session needs: the count and the mark to press,
// the "Settled" fold taken out of the older cards, and the words of an empty tab.
// `InspectorTab` says which tabs a panel offers and which one it opens on.
//
// ## What is left out, and why
//
// The model that wrote the brief, the facts folds ("Newer, not in the summary yet" and
// "All saved facts") and a card's source records are not here, because no read the
// daemon serves today carries them: `sessions.insights` and `insights.source` are in
// protocol-change/135 and not yet served. The page says nothing about them rather than
// showing an empty fold.

/// The tabs of a session's panel, in the order they are drawn. The raw value is the title.
public enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case insights = "Insights"
    case changes = "Changes"
    case agents = "Strands"
    case trace = "Programs"
    case details = "Session"

    public var id: Self { self }

    /// Where the panel remembers the last tab. The first release of Insights moved it from
    /// `inspectorTab`, so that a person who used the panel before still opens on Insights
    /// once, and the choice they make next is kept.
    public static let storageKey = "inspectorTab.v2"

    /// The tab a panel opens on when nothing is remembered.
    public static let opening = InspectorTab.insights

    /// Whether the daemon holding the session serves Insights.
    public enum Offer: Sendable, Equatable {
        /// Not asked yet, or no daemon connected. The tab is drawn and says it is reading. This is
        /// deliberate: the panel opens before the first read answers, and Insights stays first so the
        /// panel does not shift under the reader. A daemon that then says off removes the tab once.
        case unknown
        case present
        /// The daemon answered that Insights are off. There is no tab, and nothing about it.
        case absent
    }

    /// The tabs offered, in order. Without Insights the panel is what it was before.
    public static func shown(_ offer: Offer) -> [InspectorTab] {
        offer == .absent ? allCases.filter { $0 != .insights } : allCases
    }

    /// The tab to draw: the remembered one, or the first that is offered when that one is not.
    public static func effective(_ chosen: InspectorTab, _ offer: Offer) -> InspectorTab {
        shown(offer).contains(chosen) ? chosen : .changes
    }
}

/// One session's Insights as a tab and an inbox thread draw them.
public struct SessionInsightsPage: Sendable, Equatable {
    /// The label beside the title while the daemon serves Insights only behind its
    /// development flag, which is the only way it serves them today.
    public static let trialWords = "Trial"
    public static let settledTitle = "Settled"

    /// The board the page's reducer works on. It holds the one card.
    public let board: InsightsBoard
    public let card: InsightsSessionCard
    /// The new cards since the mark, or nil when there is no mark or the count is not known.
    public let newCards: Int?
    /// "since Mon 18:00", from the reader's mark.
    public let sinceWords: String?
    /// What a press of "Mark caught up" sends, or nil when there is nothing to mark.
    public let mark: InsightsMarkRequest?
    public let markWords: String?
    /// "2 newer than the brief (it covers up to Tue 14:06) stay new.", or nil when a press
    /// clears every new card or the session has no press.
    public let staysNewWords: String?
    /// The groups shown above the folds, with the settled cards taken out.
    public let groups: [InsightsGroup]
    /// "Before you last caught up", without the settled cards.
    public let fold: InsightsFold?
    public let settled: InsightsFold?
    /// Why the tab holds no cards, in words, or nil when it holds some.
    public let emptyWords: String?
    /// The session's Insights status, which decides whether the turn-on offer is made.
    public let status: InsightStatus

    /// "Where it stands" and the cards new since the mark, for the thread above an inbox
    /// timeline. Nil when the session has neither.
    public var thread: [InsightsGroup] {
        var found = card.groups.filter(\.isStanding)
        let fresh = card.groups.filter { !$0.isStanding }.flatMap { $0.cards.filter(\.isNew) }
        if !fresh.isEmpty {
            found.append(InsightsGroup(
                id: InsightsGroupID(session: card.id, key: "new"), title: "New since you last caught up", cards: fresh, leftWords: nil
            ))
        }
        return found.filter { !$0.cards.isEmpty }
    }

    public static func make(
        session: InsightsSession, head: InsightHead?, row: InsightRow?, readFailed: Bool, clock: InsightsClock
    ) -> SessionInsightsPage {
        let entry = InsightsRule.Entry(session: session, head: head, row: row, readFailed: readFailed)
        let card = InsightsRule.sessionCard(entry, clock: clock)
        let marking = InsightsRule.marking(carded: [entry], others: [], clock: clock)
        let count = newCards(head: head, row: row)
        let target = marking.targets.first
        let (groups, settled) = taking(settled: card.groups, session: card.id)
        let (older, oldSettled) = taking(settled: card.fold?.groups ?? [], session: card.id)
        let allSettled = settled + oldSettled

        let fold = card.fold.flatMap { original -> InsightsFold? in
            let cards = older.flatMap(\.cards)
            guard !cards.isEmpty else { return nil }
            return InsightsFold(title: original.title, detail: detail(cards, clock: clock), groups: older)
        }
        let settledFold = allSettled.isEmpty ? nil : InsightsFold(
            title: settledTitle, detail: detail(allSettled, clock: clock),
            groups: [InsightsGroup(id: InsightsGroupID(session: card.id, key: "settled"), title: "", cards: allSettled, leftWords: nil)]
        )

        // The board holds the card with the settled cards in a group of their own, so a press
        // finds them by the page's reducer, and not in a fold: the page opens that fold itself.
        let settledGroup = settledFold?.groups ?? []
        let boardCard = InsightsSessionCard(
            id: card.id, name: card.name, workspaceWords: card.workspaceWords, stateWords: card.stateWords, run: card.run,
            coversWords: card.coversWords, newer: card.newer, pillWords: card.pillWords, callouts: card.callouts,
            notes: card.notes, groups: groups + settledGroup, fold: fold, incompleteWords: card.incompleteWords
        )
        let board = InsightsBoard(
            cards: [boardCard], others: [], title: "", uncountedWords: nil, unknownWords: nil, filterChoices: [],
            openNow: InsightsRule.openNow(cards: [boardCard], entries: [entry]), marking: marking
        )
        let isBare = groups.allSatisfy { $0.cards.isEmpty } && fold == nil && settledFold == nil
        return SessionInsightsPage(
            board: board, card: card, newCards: count,
            sinceWords: entry.mark.map { "since " + clock.words($0.at) },
            mark: count == 0 ? nil : marking.requests.first,
            markWords: count == 0 ? nil : target.map { "Mark caught up " + $0.toWords },
            staysNewWords: InsightsRule.staysNewWords(InsightsRule.markReach(entry), clock: clock),
            groups: groups, fold: fold, settled: settledFold,
            emptyWords: isBare ? emptyWords(entry) : nil, status: entry.status
        )
    }

    /// The new cards since the reader's mark, or nil when there is no mark or the count is not
    /// known. This is the one count: the tab's "N new" and the Updates row's badge both read it,
    /// so the two cannot disagree about the same session.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// SessionInsightsPage.newCards(head: head, row: row)  // 8
    /// ```
    public static func newCards(head: InsightHead?, row: InsightRow?) -> Int? {
        let placeholder = InsightsSession(
            session: head?.session ?? row?.session ?? InsightSessionID(""), name: "", workspace: "", run: .unknown, runAt: nil,
            needs: .notChecked, asks: [], approvals: 0, stuck: 0
        )
        let entry = InsightsRule.Entry(session: placeholder, head: head, row: row, readFailed: false)
        if case .known(let known) = entry.newCount { return known }
        return nil
    }

    /// The cards of kind `settled` taken out of some groups, which keep the rest.
    private static func taking(settled groups: [InsightsGroup], session: InsightSessionID) -> ([InsightsGroup], [InsightsCardModel]) {
        var kept: [InsightsGroup] = []
        var taken: [InsightsCardModel] = []
        for group in groups {
            taken += group.cards.filter { $0.kind == .settled }
            let rest = group.cards.filter { $0.kind != .settled }
            if !rest.isEmpty || group.leftWords != nil {
                kept.append(InsightsGroup(id: group.id, title: group.title, cards: rest, leftWords: group.leftWords))
            }
        }
        return (kept, taken)
    }

    private static func detail(_ groups: [InsightsGroup], clock: InsightsClock) -> String {
        detail(groups.flatMap(\.cards), clock: clock)
    }

    private static func detail(_ cards: [InsightsCardModel], clock: InsightsClock) -> String {
        let count = cards.count == 1 ? "1 item" : "\(cards.count) items"
        guard let newest = cards.compactMap(\.at).max() else { return count }
        return "\(count), \(clock.words(newest))"
    }

    /// What the tab says when it holds no cards: the one reason, in the words of 135's section 9.
    static func emptyWords(_ entry: InsightsRule.Entry) -> String {
        switch entry.status {
        case .off: return "Insights are off for this session."
        case .notRead: return "Nothing has been read from this session yet."
        case .noRoute: return "No summarize model is set, so nothing can be written."
        case .consent: return "The model that would write these changed. It needs approval again."
        case .budget: return "The budget for this session's Insights is reached."
        case .limit: return "The size limit for this session's Insights is reached."
        case .failed: return "Insights could not be written for this session."
        case .tooLarge:
            return "This session's insights are too large to show. You can delete them to start again, or read the transcript."
        case .working:
            if let count = entry.head?.newerRecords, count > 0 { return "Catching up: \(count) records to read." }
            return "Catching up."
        case .current, .behind:
            // A copy with cards whose row could not be read is not an empty one.
            return entry.row == nil && entry.readFailed ? "The cards could not be read." : "Nothing to show yet."
        }
    }
}
