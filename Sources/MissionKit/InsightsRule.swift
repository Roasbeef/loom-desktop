import Foundation
import LoomKit

// The rule behind the Insights feed: which sessions get a card, in what order, why
// each of the others has none, how a card is grouped and worded, what the page's
// title counts, what "Open now" lists and who "Mark all caught up" would move. The
// web draws the same page from the same rules (loom protocol-change/135, and the
// contract both apps follow), so the two cannot differ in what they say.
//
// The rule is pure. It reads no clock and no preference, and it draws nothing: the
// caller hands it the instant and the zone (`InsightsClock`) and a remembered
// setting, so a test states every decision. Marking a card changes the page's own
// state and nothing else. Nothing here sends a command to the daemon.
//
// ## Flow
//
// `InsightsRule.board` turns the sessions the app knows (`InsightsSession`, from its
// own activity and attention reads), the heads and the card rows into one
// `InsightsBoard`. A page keeps an `InsightsPageState` beside it. `InsightsPage.reduce`
// is the one function that handles what a person can do: it takes the state, an
// `InsightsAction` and the board, and returns the next state and, when the action
// is for the host, one `InsightsEvent`.
//
// ## Where this departs from the mockup
//
// The spec wins over the mockup where they differ. The mockup draws "Open in
// transcript" on a card and a time on a stopped session. Nothing can supply the
// first yet, and the contract says a stopped session says only that its last run
// failed.

// MARK: Time

/// The instant a page is drawn at and the zone its times are worded in.
public struct InsightsClock: Sendable, Equatable {
    public let now: Int
    public let zone: TimeZone

    public init(now: Int, zone: TimeZone = .current) {
        self.now = now
        self.zone = zone
    }

    /// The last instant worded, in Unix milliseconds (the year 2100). A time outside
    /// the range is damage and is worded as unknown, so no input reaches arithmetic
    /// that could overflow.
    static let latest = 4_102_444_800_000

    private static let day = 86_400_000
    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Tue 13:40" within a week of now, "3 Nov 13:40" beyond it, and the year as well
    /// when it is not this year's.
    public func words(_ ms: Int) -> String {
        guard (0...Self.latest).contains(ms) else { return "an unknown time" }
        let local = shifted(ms)
        let days = Self.floorDiv(local, Self.day)
        let minutes = (local - days * Self.day) / 60_000
        let time = Self.pad(minutes / 60) + ":" + Self.pad(minutes % 60)
        guard (0...Self.latest).contains(now) else { return time }
        let today = Self.floorDiv(shifted(now), Self.day)
        if abs(days - today) <= 6 {
            return Self.weekdays[((days % 7) + 7 + 4) % 7] + " " + time
        }
        let date = Self.civil(days: days)
        let year = Self.civil(days: today).year == date.year ? "" : " \(date.year)"
        return "\(date.day) \(Self.months[date.month - 1])\(year) \(time)"
    }

    /// The time in the page's title, which names the zone when it is UTC.
    public func titleWords(_ ms: Int) -> String {
        let id = zone.identifier
        return words(ms) + (id == "UTC" || id == "GMT" ? " UTC" : "")
    }

    private func shifted(_ ms: Int) -> Int {
        ms + zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ms) / 1000)) * 1000
    }

    private static func floorDiv(_ value: Int, _ by: Int) -> Int {
        let quotient = value / by
        return value % by != 0 && value < 0 ? quotient - 1 : quotient
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    /// The calendar date of a day count from 1970-01-01.
    private static func civil(days: Int) -> (year: Int, month: Int, day: Int) {
        let shifted = days + 719_468
        let era = floorDiv(shifted, 146_097)
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}

// MARK: What the app already knows about each session

/// A session's run state, from the app's activity read.
public enum InsightsRun: Sendable, Equatable {
    case running, idle, stopped, saved, unknown
}

/// Whether the app read what needs the reader for a session. A session whose needs
/// were not checked is never said to have nothing new.
public enum InsightsNeedsCheck: Sendable, Equatable {
    case checked, notChecked
}

/// An open ask routed to the reader, as the attention feed gives it.
public struct InsightsAsk: Sendable, Equatable {
    public let id: String
    public let at: Int?
    /// Model text.
    public let head: String
    /// Model text. Drawn as plain text and never as a control.
    public let options: [String]
    public let recommended: String?

    public init(id: String, at: Int?, head: String, options: [String], recommended: String?) {
        self.id = id
        self.at = at
        self.head = head
        self.options = options
        self.recommended = recommended
    }
}

/// One session as the app knows it before Insights: the input the app builds from
/// its own activity and attention reads. The rule does not decode `needs`.
public struct InsightsSession: Sendable, Equatable {
    public let session: String
    public let name: String
    public let workspace: String
    public let run: InsightsRun
    public let runAt: Int?
    public let needs: InsightsNeedsCheck
    public let asks: [InsightsAsk]
    public let approvals: Int
    public let stuck: Int

    public init(
        session: String, name: String, workspace: String, run: InsightsRun, runAt: Int?, needs: InsightsNeedsCheck,
        asks: [InsightsAsk], approvals: Int, stuck: Int
    ) {
        self.session = session
        self.name = name
        self.workspace = workspace
        self.run = run
        self.runAt = runAt
        self.needs = needs
        self.asks = asks
        self.approvals = approvals
        self.stuck = stuck
    }

    /// An open ask, an approval or a stuck strand waits on the reader.
    var needsReader: Bool { !asks.isEmpty || approvals > 0 || stuck > 0 }

    /// The name the session is drawn under: its own, or "Session " and the first
    /// eight characters of its identity when it has none.
    var shownName: String {
        let named = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return named.isEmpty ? "Session " + String(session.prefix(8)) : named
    }
}

// MARK: What the board holds

/// A card named by its session and its identity. Two sessions can use one identity.
public struct InsightCardRef: Sendable, Hashable {
    public let session: String
    public let id: String

    public init(session: String, id: String) {
        self.session = session
        self.id = id
    }
}

/// Where a link on the page leads. The page has no navigation yet, so the host
/// decides what each does.
public enum InsightsOpen: Sendable, Equatable {
    case ask(session: String, id: String)
    case session(String)
}

/// One card, worded and ready to draw.
public struct InsightsCardModel: Sendable, Equatable, Identifiable {
    /// A position on the page, which is what a view identifies the card by. Nothing
    /// a session wrote is an identity.
    public let slot: Int
    public var id: Int { slot }
    public let ref: InsightCardRef
    public let kind: InsightKind
    public let kindWords: String
    /// Nil for a count, which has no time, and for a card that carries none.
    public let timeWords: String?
    /// A line of the brief, which is labelled "Summary".
    public let isSummary: Bool
    /// Empty for a card from a `quote` source, whose model text is never drawn.
    public let text: String
    public let quote: String?
    /// Who wrote the quote, in words that never call anyone but the reader "you".
    public let quoteLabel: String?
    public let clippedWords: [String]
    /// Useful, Noise and Wrong are offered on every card but a gap and a count.
    public let isMarkable: Bool
    public let storedMark: InsightMarkKind?
    public let source: InsightSource
    /// An open blocker or caveat, which stays in its group however old it is.
    public let isOpenProblem: Bool
}

/// A group of cards under a title.
public struct InsightsGroup: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    public let title: String
    public let cards: [InsightsCardModel]
    /// "3 cards were left out, 1 of them open.", or nil when the row left none out.
    public let leftWords: String?
}

/// The cards from before the reader last caught up.
public struct InsightsFold: Sendable, Equatable {
    public let title: String
    /// "1 item, Mon 15:05".
    public let detail: String
    public let groups: [InsightsGroup]
}

/// What Loom's own records say needs the reader, which no card carries.
public struct InsightsCallout: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case needsYou, stopped }

    public let slot: Int
    public var id: Int { slot }
    public let kind: Kind
    public let tagWords: String
    /// Model text for an ask. Loom's own words otherwise.
    public let text: String
    public let sinceWords: String?
    public let options: [InsightsOption]
    public let controlTitle: String
    public let control: InsightsOpen
}

/// One option of an ask, drawn as text.
public struct InsightsOption: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    public let label: String
    public let isRecommended: Bool
}

/// One session's card.
public struct InsightsSessionCard: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    public let session: String
    public let name: String
    public let workspaceWords: String
    public let stateWords: String
    public let run: InsightsRun
    /// "Covers up to Tue 14:06", or nil when the Insights cover nothing.
    public let coversWords: String?
    /// The newer records, in the words of what `newer` allows.
    public let newerWords: String?
    /// "5 new", or "Not caught up yet" when the reader has no mark.
    public let countWords: String
    public let callouts: [InsightsCallout]
    /// Why the session has no usable Insights, in one phrase.
    public let reasonWords: String?
    public let groups: [InsightsGroup]
    public let fold: InsightsFold?
    public let incompleteWords: String?
}

/// A session with no card of its own, listed with why.
public struct InsightsOther: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    public let session: String
    public let name: String
    public let reason: String
    /// The head line's parts, drawn when the session is opened.
    public let detailWords: [String]
}

/// A choice in the session filter.
public struct InsightsFilterChoice: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    /// Nil for "All sessions".
    public let session: String?
    public let title: String
}

/// Where a line of "Open now" leads.
public enum InsightsLineTarget: Sendable, Equatable {
    case session(String)
    case card(InsightCardRef)
}

/// One line of "Open now".
public struct InsightsOpenLine: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    public let tagWords: String?
    public let text: String
    public let sessionName: String
    public let target: InsightsLineTarget
}

/// The three lists of "Open now". Loom's records are never cut. The other two are
/// model-written and show three lines before "Show all".
public struct InsightsOpenNow: Sendable, Equatable {
    public let records: [InsightsOpenLine]
    public let waiting: [InsightsOpenLine]
    public let problems: [InsightsOpenLine]
    /// How many open problems the rows left out, from `left[].open`.
    public let leftOpen: Int

    /// The number on the button. It does not depend on what is shown.
    public var count: Int { records.count + waiting.count + problems.count }

    public var leftWords: String? {
        guard leftOpen > 0 else { return nil }
        return leftOpen == 1 ? "1 more open problem was left out of the cards." : "\(leftOpen) more open problems were left out of the cards."
    }
}

/// A session "Mark all caught up" would move, and to where.
public struct InsightsMarkTarget: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    public let session: String
    public let name: String
    public let markTo: InsightMark
    public let view: String
    public let toWords: String
    public let newerWords: String?
}

/// A session "Mark all caught up" would leave alone, and why.
public struct InsightsSkipped: Sendable, Equatable, Identifiable {
    public let slot: Int
    public var id: Int { slot }
    public let name: String
    public let reason: String
}

/// Who a press of "Mark all caught up" includes. It does not depend on the filter.
public struct InsightsMarking: Sendable, Equatable {
    public let targets: [InsightsMarkTarget]
    public let skipped: [InsightsSkipped]

    /// The event a confirmation sends: each target's `mark_to` and `view` exactly
    /// as they were received.
    public var requests: [InsightsMarkRequest] {
        targets.map { InsightsMarkRequest(session: $0.session, markTo: $0.markTo, view: $0.view) }
    }
}

/// One session's mark, with the place and view it was read with.
public struct InsightsMarkRequest: Sendable, Equatable {
    public let session: String
    public let markTo: InsightMark
    public let view: String
}

/// Everything the page draws, decided once.
public struct InsightsBoard: Sendable, Equatable {
    /// The sessions that have a card, most pressing first.
    public let cards: [InsightsSessionCard]
    /// The sessions with no card, in the one row at the end.
    public let others: [InsightsOther]
    public let title: String
    /// "1 session was not counted because it has no mark.", or nil.
    public let uncountedWords: String?
    public let filterChoices: [InsightsFilterChoice]
    public let openNow: InsightsOpenNow
    public let marking: InsightsMarking

    /// Whether the page lists any session at all.
    public var isEmpty: Bool { cards.isEmpty && others.isEmpty }

    /// The card with this reference, wherever it sits.
    public func card(_ ref: InsightCardRef) -> InsightsCardModel? {
        for session in cards where session.session == ref.session {
            for group in session.groups + (session.fold?.groups ?? []) {
                if let found = group.cards.first(where: { $0.ref == ref }) { return found }
            }
        }
        return nil
    }

    /// The session's card, if it has one.
    public func sessionCard(_ session: String) -> InsightsSessionCard? {
        cards.first { $0.session == session }
    }

    /// Whether the card is in its session's fold.
    public func isInFold(_ ref: InsightCardRef) -> Bool {
        guard let session = sessionCard(ref.session), let fold = session.fold else { return false }
        return fold.groups.contains { $0.cards.contains { $0.ref == ref } }
    }

    /// Every session a filter can pick, which is each one the page lists.
    func knows(_ session: String) -> Bool {
        filterChoices.contains { $0.session == session }
    }
}

// MARK: The rule

public enum InsightsRule {
    /// The lines a model-written list of "Open now" shows before "Show all".
    public static let shownLines = 3

    /// The fold's title.
    public static let foldTitle = "Before you last caught up"

    /// What the page says when a row lost part of itself.
    public static let incompleteWords = "Some cards could not be read"

    // MARK: The board

    /// The board for the sessions the app lists and what the daemon said about them.
    ///
    /// A head or a row for a session the app does not list is not drawn, since the
    /// app has no name for it. A session listed twice is listed once, the first
    /// listing winning. The order is total: ties end in the session's identity.
    public static func board(
        sessions: [InsightsSession], heads: [InsightHead], rows: [InsightRow], clock: InsightsClock
    ) -> InsightsBoard {
        var seen: Set<String> = []
        let listed = sessions.filter { seen.insert($0.session).inserted }
        var headOf: [String: InsightHead] = [:]
        for head in heads where headOf[head.session] == nil { headOf[head.session] = head }
        var rowOf: [String: InsightRow] = [:]
        for row in rows where rowOf[row.session] == nil { rowOf[row.session] = row }

        let entries = listed.map { Entry(session: $0, head: headOf[$0.session], row: rowOf[$0.session]) }
        let carded = entries.filter(\.hasOwnCard).sorted(by: before)
        let others = entries.filter { !$0.hasOwnCard }.sorted { $0.session.session < $1.session.session }

        var slots = Slots()
        let cards = carded.map { sessionCard($0, clock: clock, slots: &slots) }
        let otherRows = others.map { other($0, clock: clock, slots: &slots) }
        let (title, uncounted) = titleWords(heads: listed.compactMap { headOf[$0.session] }, clock: clock)

        var choices = [InsightsFilterChoice(slot: 0, session: nil, title: "All sessions")]
        for entry in carded + others {
            choices.append(InsightsFilterChoice(slot: choices.count, session: entry.session.session, title: entry.session.shownName))
        }
        return InsightsBoard(
            cards: cards, others: otherRows, title: title, uncountedWords: uncounted, filterChoices: choices,
            openNow: openNow(carded: carded, cards: cards, rows: rowOf, slots: &slots),
            marking: marking(carded + others, clock: clock, slots: &slots)
        )
    }

    /// One session with what was read about it.
    struct Entry {
        let session: InsightsSession
        let head: InsightHead?
        let row: InsightRow?

        var mark: InsightMark? { head?.mark ?? row?.mark }
        var hasCards: Bool { !(row?.cards.isEmpty ?? true) }

        /// A session has its own card when it needs the reader, is stopped, may be
        /// waiting, has new cards, or has cards and no mark. A session with cards
        /// whose needs were not checked keeps its card as well.
        var hasOwnCard: Bool {
            session.needsReader || session.run == .stopped || head?.mayWait == .yes || (head?.newCards ?? 0) > 0
                || (hasCards && mark == nil) || (hasCards && session.needs == .notChecked)
        }

        /// The order of the cards: the reader's needs, then stopped, may be waiting,
        /// new cards, then the rest.
        var tier: Int {
            if session.needsReader { return 0 }
            if session.run == .stopped { return 1 }
            if head?.mayWait == .yes { return 2 }
            if (head?.newCards ?? 0) > 0 { return 3 }
            return 4
        }
    }

    /// Needs the reader, stopped, may be waiting, new cards, the rest. Within a tier
    /// the newer `newest_card_at` first, none last, then the session's identity.
    static func before(_ lhs: Entry, _ rhs: Entry) -> Bool {
        if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
        switch (lhs.head?.newestCardAt, rhs.head?.newestCardAt) {
        case (let left?, let right?) where left != right: return left > right
        case (.some, .none): return true
        case (.none, .some): return false
        default: return lhs.session.session < rhs.session.session
        }
    }

    /// A counter for positions, so every drawn thing has a place that is not text.
    struct Slots {
        private var next = 0

        mutating func take() -> Int {
            defer { next += 1 }
            return next
        }
    }

    // MARK: Why a session has no card

    /// The reason a session has no card of its own, or why its Insights are not
    /// usable. Only a session whose Insights cover it, with a mark, no new cards,
    /// no open rows, no gaps, `may_wait` "no" and its needs checked is "Nothing
    /// new", and never one that is off or not read.
    static func reason(_ entry: Entry) -> String {
        guard let head = entry.head else { return "Not read yet" }
        switch head.status {
        case .off: return "Insights off"
        case .notRead: return "Not read yet"
        case .failed: return "Insights could not be updated"
        case .current, .behind: break
        }
        if entry.session.needs == .notChecked { return "Needs not checked" }
        guard head.mark != nil else { return "Not caught up yet" }
        guard let new = head.newCards else { return "The count of new cards could not be read" }
        guard let open = head.openRows, let gaps = head.gaps, head.mayWait != .unknown else {
            return "Some counts could not be read"
        }
        if new > 0 || head.mayWait == .yes { return "Its cards were not read" }
        if open > 0 { return open == 1 ? "No new cards, 1 open problem" : "No new cards, \(open) open problems" }
        if gaps > 0 { return "No new cards, some records could not be read" }
        return "Nothing new"
    }

    // MARK: A session's card

    static func sessionCard(_ entry: Entry, clock: InsightsClock, slots: inout Slots) -> InsightsSessionCard {
        let session = entry.session
        let slot = slots.take()
        let head = entry.head
        let parts = headParts(entry, clock: clock)

        // A card says why when the session's Insights are not usable, or when its
        // needs were not checked, since both change what the card can promise.
        var why: String?
        if head == nil || head?.status == .off || head?.status == .notRead {
            why = reason(entry)
        } else if session.needs == .notChecked {
            why = "Needs not checked"
        }

        let kept = entry.row?.cards ?? []
        let open = kept.filter { $0.age != .before || isOpenProblem($0) }
        let old = kept.filter { $0.age == .before && !isOpenProblem($0) }

        let shown = groups(open, left: entry.row?.left ?? [], session: session.session, clock: clock, slots: &slots)
        var fold: InsightsFold?
        if !old.isEmpty {
            let newest = old.compactMap(\.at).max()
            let count = old.count == 1 ? "1 item" : "\(old.count) items"
            fold = InsightsFold(
                title: foldTitle, detail: newest.map { "\(count), \(clock.words($0))" } ?? count,
                groups: groups(old, left: [], session: session.session, clock: clock, slots: &slots)
            )
        }
        let incomplete: String? = entry.row?.isComplete == false ? incompleteWords : nil

        return InsightsSessionCard(
            slot: slot, session: session.session, name: session.shownName, workspaceWords: "workspace " + session.workspace,
            stateWords: parts.state, run: session.run, coversWords: parts.covers, newerWords: parts.newer,
            countWords: countWords(head), callouts: callouts(session, clock: clock, slots: &slots), reasonWords: why,
            groups: shown, fold: fold, incompleteWords: incomplete
        )
    }

    static func countWords(_ head: InsightHead?) -> String {
        guard let head, head.mark != nil else { return "Not caught up yet" }
        return head.newCards.map { "\($0) new" } ?? "New count not known"
    }

    /// The state, "Covers up to" and the newer records of a session's head line.
    static func headParts(_ entry: Entry, clock: InsightsClock) -> (state: String, covers: String?, newer: String?) {
        let session = entry.session
        let state: String
        switch session.run {
        case .running: state = "Running"
        case .idle: state = session.runAt.map { "Idle since \(clock.words($0))" } ?? "Idle"
        case .stopped: state = "Stopped"
        case .saved: state = "Saved"
        case .unknown: state = "State not known"
        }
        guard let head = entry.head, head.status.covers || head.coversTo != nil else { return (state, nil, nil) }
        return (state, head.coversTo.map { "Covers up to \(clock.words($0.at))" }, newerWords(head))
    }

    /// "14 newer records not covered" for an exact count and "at least 14 newer
    /// records" for a lower bound. Zero with `exact` is "Covers everything", and zero
    /// with `at_least` says nothing. The value that was sent is followed, whatever the
    /// session's state.
    static func newerWords(_ head: InsightHead) -> String? {
        guard let count = head.newerRecords else { return nil }
        switch (head.newer, count) {
        case (.exact, 0): return "Covers everything"
        case (.atLeast, 0): return nil
        case (.exact, 1): return "1 newer record not covered"
        case (.exact, _): return "\(count) newer records not covered"
        case (.atLeast, 1): return "at least 1 newer record"
        case (.atLeast, _): return "at least \(count) newer records"
        }
    }

    // MARK: Loom's records

    /// What Loom's own records say needs the reader. They come from the app's
    /// activity and attention reads and are not part of any card. Their only control
    /// is a link, since nothing in this feed decides anything.
    static func callouts(_ session: InsightsSession, clock: InsightsClock, slots: inout Slots) -> [InsightsCallout] {
        var found: [InsightsCallout] = []
        for ask in session.asks {
            var options: [InsightsOption] = []
            for label in ask.options {
                options.append(InsightsOption(slot: slots.take(), label: label, isRecommended: label == ask.recommended))
            }
            found.append(InsightsCallout(
                slot: slots.take(), kind: .needsYou, tagWords: "Needs you", text: ask.head,
                sinceWords: ask.at.map { "Waiting since \(clock.words($0))" }, options: options,
                controlTitle: "Open the ask", control: .ask(session: session.session, id: ask.id)
            ))
        }
        if session.approvals > 0 {
            found.append(InsightsCallout(
                slot: slots.take(), kind: .needsYou, tagWords: "Needs you",
                text: session.approvals == 1 ? "1 approval is waiting." : "\(session.approvals) approvals are waiting.",
                sinceWords: nil, options: [], controlTitle: "Open the session", control: .session(session.session)
            ))
        }
        if session.stuck > 0 {
            found.append(InsightsCallout(
                slot: slots.take(), kind: .needsYou, tagWords: "Needs you",
                text: session.stuck == 1 ? "1 strand is stuck." : "\(session.stuck) strands are stuck.",
                sinceWords: nil, options: [], controlTitle: "Open the session", control: .session(session.session)
            ))
        }
        if session.run == .stopped {
            found.append(InsightsCallout(
                slot: slots.take(), kind: .stopped, tagWords: "Stopped", text: "The last run failed.",
                sinceWords: nil, options: [], controlTitle: "Open the session", control: .session(session.session)
            ))
        }
        return found
    }

    // MARK: Sessions with no card

    static func other(_ entry: Entry, clock: InsightsClock, slots: inout Slots) -> InsightsOther {
        let parts = headParts(entry, clock: clock)
        return InsightsOther(
            slot: slots.take(), session: entry.session.session, name: entry.session.shownName, reason: reason(entry),
            detailWords: [entry.session.workspace.isEmpty ? nil : "workspace " + entry.session.workspace, parts.state, parts.covers, parts.newer]
                .compactMap { $0 }
        )
    }

    // MARK: Groups and cards

    /// Whether a card is an open problem: from a fact or a quote, or a blocker or a
    /// caveat. An open problem stays in its group however old it is.
    static func isOpenProblem(_ card: InsightCard) -> Bool {
        card.source == .fact || card.source == .quote || card.kind == .blocker || card.kind == .caveat
    }

    /// A group of one title. People are one group for the reader and one for each
    /// other principal, so the key says which.
    private struct GroupKey: Hashable {
        let group: InsightGroup
        /// "reader", "other:<principal>", or empty outside `people`.
        let who: String
    }

    private static func rank(_ group: InsightGroup) -> Int {
        switch group {
        case .waiting: return 0
        case .standing: return 1
        case .results: return 2
        case .choices: return 3
        case .changes: return 4
        case .people: return 5
        case .counted: return 6
        case .other: return 7
        }
    }

    private static func groupKey(of card: InsightCard) -> GroupKey {
        guard card.group == .people else { return GroupKey(group: card.group, who: "") }
        return GroupKey(group: .people, who: card.by?.from == .reader ? "reader" : "other:" + (card.by?.principal ?? ""))
    }

    /// The groups of some cards, in the order the contract fixes: May be waiting on
    /// you, Where it stands, Results and caveats, The agent's choices, Corrections
    /// and changes, the reader's messages, each other principal's messages, Counted
    /// by Loom and Other. The daemon's card order stands inside a group. An empty
    /// group is left out unless the row left cards out of it.
    static func groups(
        _ cards: [InsightCard], left: [InsightLeft], session: String, clock: InsightsClock, slots: inout Slots
    ) -> [InsightsGroup] {
        var order: [GroupKey] = []
        var members: [GroupKey: [InsightCard]] = [:]
        for card in cards {
            let key = groupKey(of: card)
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(card)
        }

        // The reader's principal, so a left-out entry that names it joins the
        // reader's group.
        let readerPrincipal = cards.first { $0.by?.from == .reader }?.by?.principal
        var leftOf: [GroupKey: (cards: Int, open: Int)] = [:]
        for entry in left {
            var key = GroupKey(group: entry.group, who: "")
            if entry.group == .people {
                key = GroupKey(group: .people, who: entry.principal != nil && entry.principal == readerPrincipal ? "reader" : "other:" + (entry.principal ?? ""))
            }
            if members[key] == nil, leftOf[key] == nil { order.append(key) }
            let before = leftOf[key] ?? (0, 0)
            leftOf[key] = (add(before.cards, entry.cards), add(before.open, entry.open))
        }

        // `people` puts the reader first, and the rest keep the order they appeared in.
        let sorted = order.enumerated().sorted { first, second in
            let (a, b) = (first.element, second.element)
            if a.group != b.group { return rank(a.group) < rank(b.group) }
            if (a.who == "reader") != (b.who == "reader") { return a.who == "reader" }
            return first.offset < second.offset
        }.map(\.element)

        var built: [InsightsGroup] = []
        for key in sorted {
            let slot = slots.take()
            let inGroup = members[key] ?? []
            var models: [InsightsCardModel] = []
            for card in inGroup { models.append(cardModel(card, session: session, clock: clock, slots: &slots)) }
            built.append(InsightsGroup(
                slot: slot, title: title(of: key, cards: inGroup), cards: models,
                leftWords: leftOf[key].map { leftWords(cards: $0.cards, open: $0.open) }
            ))
        }
        return built
    }

    private static func title(of key: GroupKey, cards: [InsightCard]) -> String {
        switch key.group {
        case .waiting: return "May be waiting on you"
        case .standing: return "Where it stands"
        case .results: return "Results and caveats"
        case .choices: return "The agent's choices"
        case .changes: return "Corrections and changes"
        case .counted: return "Counted by Loom"
        case .other: return "Other"
        case .people:
            if key.who == "reader" { return "From your messages" }
            let by = cards.first?.by
            let name = by?.name.flatMap { $0.isEmpty ? nil : $0 }
            let suffix = by?.same.map { " (\($0.number) of \($0.of))" } ?? ""
            return (name.map { "From \($0)'s messages" } ?? "From another person's messages") + suffix
        }
    }

    static func leftWords(cards: Int, open: Int) -> String {
        let count = cards == 1 ? "1 card was left out" : "\(cards) cards were left out"
        guard open > 0 else { return count + "." }
        return count + (open == 1 ? ", 1 of them open." : ", \(open) of them open.")
    }

    static func cardModel(_ card: InsightCard, session: String, clock: InsightsClock, slots: inout Slots) -> InsightsCardModel {
        let showsQuote: Bool
        switch card.source {
        case .fact, .claim, .answer, .quote: showsQuote = true
        case .brief, .gap, .harness, .unknown: showsQuote = false
        }
        let quote = showsQuote ? card.quote.flatMap { $0.isEmpty ? nil : $0 } : nil
        return InsightsCardModel(
            slot: slots.take(), ref: InsightCardRef(session: session, id: card.id), kind: card.kind, kindWords: kindWords(card.kind),
            timeWords: card.kind == .count ? nil : card.at.map { clock.words($0) },
            isSummary: card.source == .brief,

            // The text of a card from a `quote` source is never drawn, whatever it holds.
            text: card.source == .quote ? "" : card.text,
            quote: quote, quoteLabel: quote == nil ? nil : byWords(card.by), clippedWords: clippedWords(card.clipped),
            isMarkable: card.kind != .gap && card.kind != .count && card.source != .gap && card.source != .harness,
            storedMark: card.myMark, source: card.source, isOpenProblem: isOpenProblem(card)
        )
    }

    /// The words on a card's kind. Unknown kinds are "Note".
    ///
    /// Draft: the daemon's own table is `card.kind_words` in Loom's
    /// `session_view/insight/card.gleam`, which this slice could not read in full.
    /// These words follow the chosen mockup, and the kinds the mockup has no word for
    /// are named plainly. Compare this table with the daemon's before relying on it.
    static func kindWords(_ kind: InsightKind) -> String {
        switch kind {
        case .status: return "Status"
        case .milestone: return "Milestone"
        case .caveat: return "Caveat"
        case .blocker: return "Blocker, still open"
        case .decision: return "Decision by the agent"
        case .change: return "Change"
        case .limited: return "Limited"
        case .asked: return "Asked"
        case .approved: return "Approved"
        case .ruledOut: return "Ruled out"
        case .answered: return "Answered"
        case .waiting: return "May be waiting"
        case .gap: return "Could not be read"
        case .count: return "Counted"
        case .note: return "Note"
        }
    }

    /// Who wrote a quote. Only the reader is "you". A name or a role never is.
    static func byWords(_ by: InsightBy?) -> String {
        guard let by else { return "Quoted text" }
        if by.from == .reader { return "From your message" }
        switch by.role {
        case .person:
            if let name = by.name, !name.isEmpty { return "From \(name)'s message" }
            return "From another person"
        case .agent: return "The agent wrote"
        case .subagent: return "A subagent wrote"
        case .tool: return "A tool wrote"
        case .attachment: return "From an attachment"
        case .harness: return "Loom's records"
        case .unknown: return "Another source"
        }
    }

    /// Who wrote a record under a card, drawn as the role.
    public static func roleWords(_ role: InsightRole) -> String {
        switch role {
        case .person: return "A person"
        case .agent: return "The agent"
        case .subagent: return "A subagent"
        case .tool: return "A tool"
        case .attachment: return "An attachment"
        case .harness: return "Loom's records"
        case .unknown: return "Another source"
        }
    }

    /// Which text of a card was cut short. A name that mentions the quote is the
    /// quote, and any other name is the card's text.
    static func clippedWords(_ clipped: [String]) -> [String] {
        var words: [String] = []
        if clipped.contains(where: { $0.lowercased().contains("quote") }) { words.append("The quote was cut short.") }
        if clipped.contains(where: { !$0.lowercased().contains("quote") }) { words.append("The text was cut short.") }
        return words
    }

    // MARK: The title

    /// "<n> new since <time>" only when every session with a mark has one mark time
    /// and no session the Insights cover lacks a mark. Otherwise "<n> new since you
    /// last caught up", and "Not caught up yet" when no session has a mark. `n` adds
    /// the new counts that are not null, and a filter never changes it.
    static func titleWords(heads: [InsightHead], clock: InsightsClock) -> (title: String, uncounted: String?) {
        let marks = heads.compactMap(\.mark)
        let uncounted = heads.filter { $0.status.covers && $0.mark == nil }.count
        var total = 0
        for head in heads { total = add(total, head.newCards ?? 0) }

        var note: String?
        if uncounted == 1 {
            note = "1 session was not counted because it has no mark."
        } else if uncounted > 1 {
            note = "\(uncounted) sessions were not counted because they have no mark."
        }
        guard let first = marks.first else { return ("Not caught up yet", note) }
        if uncounted == 0, marks.allSatisfy({ $0.at == first.at }) {
            return ("\(total) new since \(clock.titleWords(first.at))", note)
        }
        return ("\(total) new since you last caught up", note)
    }

    // MARK: Open now

    /// The three lists of "Open now", in the order of the cards. Loom's records are
    /// each session's callouts. "May be waiting on you" lists the cards from a quote
    /// source, and the third list the open blockers and caveats, from facts and from
    /// lines of the brief.
    static func openNow(
        carded: [Entry], cards: [InsightsSessionCard], rows: [String: InsightRow], slots: inout Slots
    ) -> InsightsOpenNow {
        var records: [InsightsOpenLine] = []
        var waiting: [InsightsOpenLine] = []
        var problems: [InsightsOpenLine] = []
        for session in cards {
            for callout in session.callouts {
                records.append(InsightsOpenLine(
                    slot: slots.take(), tagWords: callout.tagWords, text: callout.text, sessionName: session.name,
                    target: .session(session.session)
                ))
            }
            for group in session.groups {
                for card in group.cards {
                    if card.source == .quote {
                        waiting.append(InsightsOpenLine(
                            slot: slots.take(), tagWords: nil, text: card.quote ?? card.kindWords, sessionName: session.name,
                            target: .card(card.ref)
                        ))
                    } else if card.source == .fact || card.kind == .caveat || card.kind == .blocker {
                        problems.append(InsightsOpenLine(
                            slot: slots.take(), tagWords: nil, text: card.text, sessionName: session.name, target: .card(card.ref)
                        ))
                    }
                }
            }
        }
        var leftOpen = 0
        for entry in carded { for left in rows[entry.session.session]?.left ?? [] { leftOpen = add(leftOpen, left.open) } }
        return InsightsOpenNow(records: records, waiting: waiting, problems: problems, leftOpen: leftOpen)
    }

    // MARK: Mark all caught up

    /// Who "Mark all caught up" includes: each session whose row is complete and has
    /// a `mark_to`, whether the filter shows it or not. Each other session is skipped
    /// with its reason.
    static func marking(_ entries: [Entry], clock: InsightsClock, slots: inout Slots) -> InsightsMarking {
        var targets: [InsightsMarkTarget] = []
        var skipped: [InsightsSkipped] = []
        for entry in entries {
            if let row = entry.row, row.isComplete, row.status.covers, let markTo = row.markTo {
                targets.append(InsightsMarkTarget(
                    slot: slots.take(), session: entry.session.session, name: entry.session.shownName, markTo: markTo, view: row.view,
                    toWords: "to " + clock.words(markTo.at), newerWords: entry.head.flatMap(newerStays)
                ))
            } else {
                var why = reason(entry)
                if let row = entry.row {
                    if !row.isComplete { why = incompleteWords } else if row.status.covers { why = "No place to mark yet" }
                }
                skipped.append(InsightsSkipped(slot: slots.take(), name: entry.session.shownName, reason: why))
            }
        }
        return InsightsMarking(targets: targets, skipped: skipped)
    }

    /// The records that stay new after a mark, which a mark does not move past.
    static func newerStays(_ head: InsightHead) -> String? {
        guard let count = head.newerRecords, count > 0 else { return nil }
        let noun = count == 1 ? "newer record stays" : "newer records stay"
        return head.newer == .exact ? "\(count) \(noun) new" : "at least \(count) \(noun) new"
    }

    /// A sum that stops at the largest number instead of overflowing.
    static func add(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflowed) = lhs.addingReportingOverflow(rhs)
        return overflowed ? Int.max : sum
    }

    // MARK: Marks and keys

    /// The mark a key sets: U, N or W, with no modifier held. Any other key, and any
    /// key with a modifier, sets nothing.
    public static func markKey(characters: String, hasModifier: Bool) -> InsightMarkKind? {
        guard !hasModifier, characters.count == 1 else { return nil }
        switch characters.lowercased() {
        case "u": return .useful
        case "n": return .noise
        case "w": return .wrong
        default: return nil
        }
    }

    /// The mark a card shows: the reader's own change on this page, else the one the
    /// daemon stored.
    public static func mark(of card: InsightsCardModel, in state: InsightsPageState) -> InsightMarkKind? {
        switch state.marks[card.ref] {
        case .set(let kind)?: return kind
        case .cleared?: return nil
        case nil: return card.storedMark
        }
    }

    /// The words on a mark.
    public static func markWords(_ kind: InsightMarkKind) -> String {
        switch kind {
        case .useful: return "Useful"
        case .noise: return "Noise"
        case .wrong: return "Wrong"
        }
    }
}

// MARK: The page's own state

/// Which model-written list of "Open now" is long.
public enum InsightsList: Sendable, Hashable {
    case waiting, problems
}

/// A mark the reader changed on this page.
public enum InsightsMarkChoice: Sendable, Equatable {
    case set(InsightMarkKind)
    case cleared
}

/// A request to bring a session's card into view. `count` changes with every
/// request, so asking twice for the same card is seen twice.
public struct InsightsReveal: Sendable, Equatable {
    public let slot: Int
    public let count: Int
}

/// What the page remembers while it is open. The remembered setting for "Open now"
/// is passed in by whatever creates the page: neither the rule nor the view reads a
/// preference.
public struct InsightsPageState: Sendable, Equatable {
    /// The session the page is filtered to, or nil for every session.
    public var filter: String?
    /// The one card that is open in the whole feed.
    public var openCard: InsightCardRef?
    public var showsOpenNow: Bool
    public var showingAll: Set<InsightsList> = []
    public var marks: [InsightCardRef: InsightsMarkChoice] = [:]
    public var isConfirming = false
    public var openFolds: Set<String> = []
    public var openOthers: Set<String> = []
    public var reveal: InsightsReveal?

    public init(showsOpenNow: Bool = false) {
        self.showsOpenNow = showsOpenNow
    }

    /// The strip shows when it is on and no filter hides it.
    public var showsStrip: Bool { showsOpenNow && filter == nil }
}

/// What a person can do on the page.
public enum InsightsAction: Sendable, Equatable {
    case filter(String?)
    case toggleCard(InsightCardRef)
    case setOpenNow(Bool)
    case showAll(InsightsList)
    case pressLine(InsightsLineTarget)
    case mark(InsightCardRef, InsightMarkKind)
    case markKey(InsightCardRef, characters: String, hasModifier: Bool)
    case toggleFold(String)
    case toggleOther(String)
    case askToConfirm
    case cancelConfirm
    case confirm
    case open(InsightsOpen)
}

/// What the page tells whoever hosts it.
public enum InsightsEvent: Sendable, Equatable {
    /// The reader turned "Open now" on or off, for the host to remember.
    case openNowChanged(Bool)
    /// The reader confirmed "Mark all caught up", with each session's `mark_to` and
    /// `view` exactly as received. In this slice the host stores nothing.
    case markAllCaughtUp([InsightsMarkRequest])
    /// The reader followed a link.
    case open(InsightsOpen)
}

public struct InsightsOutcome: Sendable, Equatable {
    public let state: InsightsPageState
    public let event: InsightsEvent?
}

public enum InsightsPage {
    /// The one function that handles what a person can do. It changes the page's own
    /// state only: marking a card, opening one and filtering send nothing. The one
    /// event it returns is for the host.
    public static func reduce(_ state: InsightsPageState, _ action: InsightsAction, board: InsightsBoard) -> InsightsOutcome {
        var next = state
        var event: InsightsEvent?
        switch action {
        case .filter(let session):
            // A session the page does not list is no filter, and a filter that hides
            // the open card closes it.
            next.filter = session.flatMap { board.knows($0) ? $0 : nil }
            if let filter = next.filter, next.openCard?.session != filter { next.openCard = nil }
        case .toggleCard(let ref):
            guard board.card(ref) != nil else { break }
            next.openCard = next.openCard == ref ? nil : ref
        case .setOpenNow(let isOn):
            next.showsOpenNow = isOn
            if isOn != state.showsOpenNow { event = .openNowChanged(isOn) }
        case .showAll(let list):
            next.showingAll.insert(list)
        case .pressLine(let target):
            reveal(target, in: &next, board: board)
        case .mark(let ref, let kind):
            apply(kind, to: ref, in: &next, board: board)
        case .markKey(let ref, let characters, let hasModifier):
            if let kind = InsightsRule.markKey(characters: characters, hasModifier: hasModifier) {
                apply(kind, to: ref, in: &next, board: board)
            }
        case .toggleFold(let session):
            if !next.openFolds.insert(session).inserted { next.openFolds.remove(session) }
        case .toggleOther(let session):
            if !next.openOthers.insert(session).inserted { next.openOthers.remove(session) }
        case .askToConfirm:
            next.isConfirming = true
        case .cancelConfirm:
            next.isConfirming = false
        case .confirm:
            guard state.isConfirming else { break }
            next.isConfirming = false
            event = .markAllCaughtUp(board.marking.requests)
        case .open(let target):
            event = .open(target)
        }
        return InsightsOutcome(state: next, event: event)
    }

    /// Opens a card, with its fold if it sits in one, or brings a session's card into
    /// view. Pressing a line of "Open now" opens its card.
    private static func reveal(_ target: InsightsLineTarget, in state: inout InsightsPageState, board: InsightsBoard) {
        let session: String
        switch target {
        case .session(let id):
            session = id
        case .card(let ref):
            guard board.card(ref) != nil else { return }
            state.openCard = ref
            if board.isInFold(ref) { state.openFolds.insert(ref.session) }
            session = ref.session
        }
        guard let card = board.sessionCard(session) else { return }
        state.reveal = InsightsReveal(slot: card.slot, count: (state.reveal?.count ?? 0) + 1)
    }

    /// Sets a mark, or clears it when it is the one already set. A gap and a count
    /// take no mark.
    private static func apply(_ kind: InsightMarkKind, to ref: InsightCardRef, in state: inout InsightsPageState, board: InsightsBoard) {
        guard let card = board.card(ref), card.isMarkable else { return }
        state.marks[ref] = InsightsRule.mark(of: card, in: state) == kind ? .cleared : .set(kind)
    }
}
