import Foundation
import LoomKit

// The rule behind the Insights feed: which sessions get a card, in what order, why
// each of the others has none, how a card is grouped and worded, what the page's
// title counts, what "Open now" lists and who "Mark all caught up" would move. The
// web draws the same page from the same rules (loom protocol-change/135, and the
// contract both apps follow, version 5), so the two cannot differ in what they say.
//
// The rule is pure. It reads no clock and no preference, and it draws nothing: the
// caller hands it the instant and the zone (`InsightsClock`) and a remembered
// setting, so a test states every decision. Marking a card changes the page's own
// state and tells the host with one event. Nothing here sends a command to the
// daemon.
//
// ## Flow
//
// `InsightsRule.board` turns the sessions the app knows (`InsightsSession`, from its
// own activity and attention reads), the heads and the card rows into one
// `InsightsBoard`. Each session is first an `Entry`, which works out its one status,
// its one mark and its one new count, and every rule below reads those three and
// never a head's or a row's own. A page keeps an `InsightsPageState` beside the
// board. `InsightsPage.reduce` is the one function that handles what a person can
// do: it takes the state, an `InsightsAction` and the board, and returns the next
// state and, when the action is for the host, one `InsightsEvent`.
//
// ## Identity
//
// A card is named by its session and its card id (`InsightCardRef`), and a session
// by its id (`InsightSessionID`). Both come from the daemon, are opaque and are never
// drawn, so new data cannot move what the reader is using. A thing with no identity
// of its own, such as an ask's options inside their ask, is named by its position
// there. Nothing is named by a position in the whole page, and nothing a session
// wrote (a name, a quote, a text) is an identity.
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

    /// "Tue 13:40" within the last six days (today included), "3 Nov 13:40" for any
    /// other time, and the year as well when it is not this year's.
    public func words(_ ms: Int) -> String {
        guard (0...Self.latest).contains(ms) else { return "an unknown time" }
        let local = shifted(ms)
        let days = Self.floorDiv(local, Self.day)
        let minutes = (local - days * Self.day) / 60_000
        let time = Self.pad(minutes / 60) + ":" + Self.pad(minutes % 60)
        guard (0...Self.latest).contains(now) else { return time }
        let today = Self.floorDiv(shifted(now), Self.day)
        if (0...6).contains(today - days) {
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
    public let session: InsightSessionID
    public let name: String
    public let workspace: String
    public let run: InsightsRun
    public let runAt: Int?
    public let needs: InsightsNeedsCheck
    public let asks: [InsightsAsk]
    public let approvals: Int
    public let stuck: Int

    public init(
        session: InsightSessionID, name: String, workspace: String, run: InsightsRun, runAt: Int?, needs: InsightsNeedsCheck,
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
        return named.isEmpty ? "Session " + String(session.rawValue.prefix(8)) : named
    }

    /// "workspace <name>", or nil when the session has no workspace name.
    var workspaceWords: String? {
        let named = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        return named.isEmpty ? nil : "workspace " + workspace
    }
}

// MARK: What the board holds

/// A card named by its session and its identity. Two sessions can use one identity.
public struct InsightCardRef: Sendable, Hashable {
    public let session: InsightSessionID
    public let id: String

    public init(session: InsightSessionID, id: String) {
        self.session = session
        self.id = id
    }
}

/// Where a link on the page leads. The page has no navigation yet, so the host
/// decides what each does.
public enum InsightsOpen: Sendable, Equatable {
    case ask(session: InsightSessionID, id: String)
    case session(InsightSessionID)
}

/// One card, worded and ready to draw.
public struct InsightsCardModel: Sendable, Equatable, Identifiable {
    public var id: InsightCardRef { ref }
    public let ref: InsightCardRef
    public let kind: InsightKind
    public let kindWords: String
    /// When the card was written, in Unix milliseconds. Nil for a card that carries none.
    public let at: Int?
    /// Nil for a count, which has no time, and for a card that carries none.
    public let timeWords: String?
    /// The card is new since the reader's mark, and says "New".
    public let isNew: Bool
    /// A waiting card: its quote is drawn and its model text never is.
    public let isWaiting: Bool
    /// An open problem: a fact, a quote, a blocker, a caveat or any waiting card, and
    /// never a gap. It decides the fold, the open count and "Open now".
    public let isOpenProblem: Bool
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
    /// The row's `view`, which a mark carries. A card with none cannot be marked.
    public let view: String?
    public let storedMark: InsightMarkKind?
    public let source: InsightSource

    /// Whether the reader may mark the card at all.
    public var canMark: Bool { isMarkable && view != nil }
}

/// What a group is, for telling groups apart. It is never drawn.
public struct InsightsGroupID: Sendable, Hashable {
    let session: InsightSessionID
    let key: String
}

/// A group of cards under a title.
public struct InsightsGroup: Sendable, Equatable, Identifiable {
    public let id: InsightsGroupID
    public let title: String
    public let cards: [InsightsCardModel]
    /// "3 cards were left out, 1 of them open.", or nil when the row left none out.
    public let leftWords: String?

    /// Whether this is "Where it stands", the group an inbox thread opens with. The
    /// key starts with the group's rank, which `groupRank` fixes at 1 for it.
    public var isStanding: Bool { id.key.hasPrefix("1/") }
}

/// The cards from before the reader last caught up.
public struct InsightsFold: Sendable, Equatable {
    public let title: String
    /// "1 item, Mon 15:05".
    public let detail: String
    public let groups: [InsightsGroup]
}

/// What a callout is, which names it inside its session.
public enum InsightsCalloutKind: Sendable, Hashable {
    case ask(String)
    case approvals
    case stuck
    case stopped
}

/// A callout, named by its session and what it is.
public struct InsightsCalloutID: Sendable, Hashable {
    public let session: InsightSessionID
    public let kind: InsightsCalloutKind
}

/// What Loom's own records say needs the reader, which no card carries.
public struct InsightsCallout: Sendable, Equatable, Identifiable {
    public enum Tone: Sendable, Equatable { case needsYou, stopped }

    public let id: InsightsCalloutID
    public let tone: Tone
    public let tagWords: String
    /// Model text for an ask. Loom's own words otherwise.
    public let text: String
    public let sinceWords: String?
    public let options: [InsightsOption]
    public let controlTitle: String
    public let control: InsightsOpen
}

/// One option of an ask, drawn as text. Its position in its own ask is its identity.
public struct InsightsOption: Sendable, Equatable, Identifiable {
    public let id: Int
    public let label: String
    public let isRecommended: Bool
}

/// One session's card.
public struct InsightsSessionCard: Sendable, Equatable, Identifiable {
    public let id: InsightSessionID
    public let name: String
    /// Nil when the session has no workspace name.
    public let workspaceWords: String?
    public let stateWords: String
    public let run: InsightsRun
    /// "Covers up to Tue 14:06", or nil when the Insights cover nothing.
    public let coversWords: String?
    /// The newer records, in the words of what `newer` allows.
    public let newer: InsightsNewerNote?
    /// "5 new" or "Not marked by you yet". Nil for a session that is off or not read and
    /// has no cards, which shows only its reason.
    public let pillWords: String?
    public let callouts: [InsightsCallout]
    /// Why the Insights are not what they seem: the status reason, "Needs not
    /// checked" and "Its cards are not loaded", whichever are true.
    public let notes: [String]
    public let groups: [InsightsGroup]
    public let fold: InsightsFold?
    public let incompleteWords: String?
}

/// What a session's head line says about the records newer than its Insights. The
/// view colours a count of uncovered records and nothing else.
public enum InsightsNewerNote: Sendable, Equatable {
    /// "Covers everything": no record is newer, and it is not coloured.
    case coversEverything
    /// "14 newer records not covered" or "at least 14 newer records".
    case uncovered(String)

    public var words: String {
        switch self {
        case .coversEverything: return "Covers everything"
        case .uncovered(let words): return words
        }
    }
}

/// A session with no card of its own, listed with why.
public struct InsightsOther: Sendable, Equatable, Identifiable {
    public let id: InsightSessionID
    public let name: String
    public let run: InsightsRun
    public let reason: String
    /// The head line's parts, drawn when the session is opened.
    public let detailWords: [String]
}

/// What a filter choice is.
public enum InsightsFilterID: Sendable, Hashable {
    case all
    case session(InsightSessionID)
}

/// A choice in the session filter.
public struct InsightsFilterChoice: Sendable, Equatable, Identifiable {
    public let id: InsightsFilterID
    public let title: String

    public var session: InsightSessionID? {
        if case .session(let session) = id { return session }
        return nil
    }
}

/// Where a line of "Open now" leads.
public enum InsightsLineTarget: Sendable, Equatable {
    case session(InsightSessionID)
    case card(InsightCardRef)
}

/// What a line of "Open now" is, for telling lines apart.
public enum InsightsLineID: Sendable, Hashable {
    case record(InsightsCalloutID)
    case card(InsightCardRef)
}

/// One line of "Open now".
public struct InsightsOpenLine: Sendable, Equatable, Identifiable {
    public let id: InsightsLineID
    public let tagWords: String?
    /// What the tag is, so a line is coloured as the record it comes from is. Nil for
    /// a card, which has no tag.
    public let tone: InsightsCallout.Tone?
    public let text: String
    public let sessionName: String
    public let target: InsightsLineTarget

    /// What a screen reader says: the tag, the session, the words and what a press does.
    public var spoken: String {
        let what: String
        switch target {
        case .session: what = "Brings the session's card into view"
        case .card: what = "Opens the card"
        }
        return (tagWords.map { $0 + ", " } ?? "") + sessionName + ": " + text + ". " + what
    }
}

/// The three lists of "Open now". Loom's records are never cut. The other two are
/// model-written and show three lines before "Show all".
public struct InsightsOpenNow: Sendable, Equatable {
    public let records: [InsightsOpenLine]
    public let waiting: [InsightsOpenLine]
    public let problems: [InsightsOpenLine]
    /// How many open problems are not shown: the sum of `left[].open` of the sessions
    /// whose cards are drawn, and for each session whose cards are not drawn (one with
    /// no row, a `not_read` one, or one in the row of others) the larger of its head's
    /// known `open_rows` and its row's open problems (its open cards and what it left
    /// out). Each open problem counts once.
    public let notShown: Int

    /// The number on the button. It does not depend on what is shown.
    public var count: Int { records.count + waiting.count + problems.count }

    public var notShownWords: String? {
        guard notShown > 0 else { return nil }
        return notShown == 1 ? "1 open problem was left out" : "\(notShown) open problems were left out"
    }
}

/// What a press of a session's mark does to the new cards the page counts. A press moves
/// the reader's place only up to the row's `mark_to`, which is the brief's coverage
/// (protocol-change/135, section 8), and the daemon counts a card as new while its `seq` is
/// above the mark. So a card above `mark_to` stays new after a press, and the count drawn
/// beside the button can be larger than anything the press clears.
public enum InsightsMarkReach: Sendable, Equatable {
    /// The session offers no press: its row is missing, not read, damaged or has no
    /// `mark_to`.
    case noPress

    /// A press clears `cleared` of the row's new cards and leaves `left` new, the ones
    /// newer than `upTo`, the time of the record the mark reaches.
    case reach(cleared: Int, left: Int, upTo: Int)

    /// Whether a press would change nothing the page counts: it clears no new card and
    /// at least one stays new. Such a session is left out of the marks, so the page
    /// never offers a press that leaves the count where it was.
    public var clearsNothing: Bool {
        if case .reach(let cleared, let left, _) = self { return cleared == 0 && left > 0 }
        return false
    }
}

/// A session "Mark all caught up" would move, and to where.
public struct InsightsMarkTarget: Sendable, Equatable, Identifiable {
    public var id: InsightSessionID { session }
    public let session: InsightSessionID
    public let name: String
    public let markTo: InsightMark
    public let view: String
    public let toWords: String
    public let newerWords: String?
}

/// A session "Mark all caught up" would leave alone, and why.
public struct InsightsSkipped: Sendable, Equatable, Identifiable {
    public var id: InsightSessionID { session }
    public let session: InsightSessionID
    public let name: String
    public let reason: String
}

/// Who a press of "Mark all caught up" includes. It does not depend on the filter,
/// and a page fixes it when the confirmation opens.
public struct InsightsMarking: Sendable, Equatable {
    public let targets: [InsightsMarkTarget]
    public let skipped: [InsightsSkipped]

    /// Why "Mark all caught up" is unavailable, or nil when some session can be
    /// marked. On a page that lists no session it says so, and otherwise it lists
    /// each reason once, in the order the sessions are listed.
    public var disabledWords: String? {
        guard targets.isEmpty else { return nil }
        guard !skipped.isEmpty else { return "No sessions are listed, so none can be marked caught up." }
        var reasons: [String] = []
        for item in skipped where !reasons.contains(item.reason) { reasons.append(item.reason) }
        return "No session can be marked caught up. " + reasons.joined(separator: ". ") + "."
    }

    /// The event a confirmation sends: each target's `mark_to` and `view` exactly
    /// as they were received.
    public var requests: [InsightsMarkRequest] {
        targets.map { InsightsMarkRequest(session: $0.session, markTo: $0.markTo, view: $0.view) }
    }
}

/// One session's mark, with the place and view it was read with.
public struct InsightsMarkRequest: Sendable, Equatable {
    public let session: InsightSessionID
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
    /// "1 session's count of new cards is not known.", or nil.
    public let unknownWords: String?
    public let filterChoices: [InsightsFilterChoice]
    public let openNow: InsightsOpenNow
    public let marking: InsightsMarking
    /// The headline, the sentence of counts and the "Mark all caught up" block, which the
    /// feed's header draws. A session's own page has none.
    public let header: InsightsHeader

    init(
        cards: [InsightsSessionCard], others: [InsightsOther], title: String, uncountedWords: String?, unknownWords: String?,
        filterChoices: [InsightsFilterChoice], openNow: InsightsOpenNow, marking: InsightsMarking,
        header: InsightsHeader = .none
    ) {
        self.cards = cards
        self.others = others
        self.title = title
        self.uncountedWords = uncountedWords
        self.unknownWords = unknownWords
        self.filterChoices = filterChoices
        self.openNow = openNow
        self.marking = marking
        self.header = header
    }

    /// Whether the page lists any session at all.
    public var isEmpty: Bool { cards.isEmpty && others.isEmpty }

    /// The card with this reference, wherever it sits.
    public func card(_ ref: InsightCardRef) -> InsightsCardModel? {
        guard let session = sessionCard(ref.session) else { return nil }
        for group in session.groups + (session.fold?.groups ?? []) {
            if let found = group.cards.first(where: { $0.ref == ref }) { return found }
        }
        return nil
    }

    /// The session's card, if it has one.
    public func sessionCard(_ session: InsightSessionID) -> InsightsSessionCard? {
        cards.first { $0.id == session }
    }

    /// Whether the card is in its session's fold.
    public func isInFold(_ ref: InsightCardRef) -> Bool {
        guard let fold = sessionCard(ref.session)?.fold else { return false }
        return fold.groups.contains { $0.cards.contains { $0.ref == ref } }
    }

    /// The filter the page acts on: the stored one when the page still lists that
    /// session, and "All sessions" otherwise. The view and the reducer both use this,
    /// so a session that went away never leaves the page empty.
    public func filter(_ state: InsightsPageState) -> InsightSessionID? {
        guard let stored = state.filter, filterChoices.contains(where: { $0.session == stored }) else { return nil }
        return stored
    }

    /// The open card the page acts on: the stored one when the page still has it, the
    /// filter does not hide it, and, when it is in a fold, the fold is open.
    public func openCard(_ state: InsightsPageState) -> InsightCardRef? {
        guard let stored = state.openCard, card(stored) != nil else { return nil }
        if let shown = filter(state), shown != stored.session { return nil }
        if let filling = expandedCard(state), filling.id != stored.session { return nil }
        if isInFold(stored), !state.openFolds.contains(stored.session) { return nil }
        return stored
    }

    /// Whether the "Open now" strip shows: it is on and no filter hides it.
    public func showsStrip(_ state: InsightsPageState) -> Bool {
        state.showsOpenNow && filter(state) == nil && expandedCard(state) == nil
    }

    /// The session cards the filter leaves.
    public func shownCards(_ state: InsightsPageState) -> [InsightsSessionCard] {
        guard let shown = filter(state) else { return cards }
        return cards.filter { $0.id == shown }
    }

    /// The other sessions the filter leaves.
    public func shownOthers(_ state: InsightsPageState) -> [InsightsOther] {
        guard let shown = filter(state) else { return others }
        return others.filter { $0.id == shown }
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
    ///
    /// A second head for one session is a repeat, and a second row is damage, whether
    /// the two came in one reply or in different ones. The first is kept, marked as a
    /// repeat or as incomplete, so it is never lost in the join.
    ///
    /// `failedReads` names the sessions whose last read of cards failed. It matters
    /// only for a session with no row: a row that is already there stays after a later
    /// read fails, so the host keeps passing it in `rows`.
    public static func board(
        sessions: [InsightsSession], heads: [InsightHead], rows: [InsightRow], failedReads: Set<InsightSessionID>,
        clock: InsightsClock
    ) -> InsightsBoard {
        var seen: Set<InsightSessionID> = []
        let listed = sessions.filter { seen.insert($0.session).inserted }
        var headOf: [InsightSessionID: InsightHead] = [:]
        for head in heads {
            guard var first = headOf[head.session] else {
                headOf[head.session] = head
                continue
            }
            first.markRepeated()
            headOf[head.session] = first
        }
        var rowOf: [InsightSessionID: InsightRow] = [:]
        for row in rows {
            guard var first = rowOf[row.session] else {
                rowOf[row.session] = row
                continue
            }
            first.markIncomplete()
            rowOf[row.session] = first
        }

        let entries = listed.map {
            Entry(session: $0, head: headOf[$0.session], row: rowOf[$0.session], readFailed: failedReads.contains($0.session))
        }
        let carded = entries.filter(\.hasOwnCard).sorted(by: before)
        let others = entries.filter { !$0.hasOwnCard }.sorted { $0.session.session.rawValue < $1.session.session.rawValue }

        let cards = carded.map { sessionCard($0, clock: clock) }
        let (title, uncounted, unknown) = titleWords(entries: entries, clock: clock)

        var choices = [InsightsFilterChoice(id: .all, title: "All sessions")]
        for entry in carded + others {
            choices.append(InsightsFilterChoice(id: .session(entry.session.session), title: entry.session.shownName))
        }
        let marked = marking(carded: carded, others: others, clock: clock)
        return InsightsBoard(
            cards: cards, others: others.map { other($0, clock: clock) }, title: title, uncountedWords: uncounted,
            unknownWords: unknown, filterChoices: choices, openNow: openNow(cards: cards, entries: entries),
            marking: marked,
            header: header(entries: entries, headline: title, marking: marked, clock: clock)
        )
    }

    // MARK: One session, with one status, one mark and one count

    /// What a session's new count is. With no mark there is none, which is not zero.
    enum NewCount: Equatable {
        case none
        case known(Int)
        case unknown
    }

    /// One session with what was read about it. Its status, its mark and its new
    /// count are worked out here and nowhere else, and every rule reads these three.
    struct Entry {
        let session: InsightsSession
        let head: InsightHead?
        let row: InsightRow?

        /// The page was told the last read of this session's cards failed. It matters
        /// only when there is no row.
        let readFailed: Bool

        /// The row's mark when there is a row, and the head's when there is not.
        var mark: InsightMark? {
            if let row { return row.mark }
            return head?.mark
        }

        /// The first status, in the order of 135's reasons, that the head or the row
        /// gives. A session with neither is not read. When both are `current` or
        /// `behind`, the head's is used.
        var status: InsightStatus {
            let given = [head?.status, row?.status].compactMap { $0 }
            return given.min { InsightsRule.rank($0) < InsightsRule.rank($1) } ?? .notRead
        }

        /// The head's counts, which a repeated head does not have: they are not trusted.
        var headNew: Int? { head.flatMap { $0.isRepeated ? nil : $0.newCards } }
        var headOpen: Int? { head.flatMap { $0.isRepeated ? nil : $0.openRows } }
        var headGaps: Int? { head.flatMap { $0.isRepeated ? nil : $0.gaps } }
        var mayWait: InsightMayWait {
            guard let head, !head.isRepeated else { return .unknown }
            return head.mayWait
        }

        /// What places a session in the order, which is the one place that reads a
        /// repeated head's values without distrusting them: the first head's
        /// `may_wait`, `new_cards` and `newest_card_at`. Every other rule uses the
        /// trusted values above, which a repeated head does not have.
        struct Placement {
            let mayWait: InsightMayWait
            let newCards: Int
            let newest: Int?
        }

        var placement: Placement {
            guard let head else { return Placement(mayWait: .unknown, newCards: knownNew, newest: nil) }
            return Placement(
                mayWait: head.mayWait, newCards: head.isRepeated ? head.newCards ?? 0 : knownNew, newest: head.newestCardAt
            )
        }

        /// The row has a mark, left cards out and has no `mark_to`. The daemon sends
        /// `mark_to` only when no new card was left out, so a new card may not have been
        /// sent. This is the one place that answers it, and `hasNewCard`, the count, the
        /// reasons and the title all read it through those.
        var mayHaveUnsentNew: Bool {
            guard let row, row.mark != nil, row.markTo == nil else { return false }
            return left.contains { $0.cards > 0 }
        }

        /// With a mark, the larger of the head's `new_cards` and the number of `new`
        /// cards in the row. A missing or damaged `new_cards` makes it unknown, and
        /// nothing is added for it. A `not_read` session has no count, and a count of
        /// zero that may be missing a new card that was not sent is unknown too.
        var newCount: NewCount {
            guard status != .notRead, mark != nil else { return .none }
            guard let counted = headNew else { return .unknown }
            let known = max(counted, cards.filter { $0.age == .new }.count)
            return known == 0 && mayHaveUnsentNew ? .unknown : .known(known)
        }

        var knownNew: Int {
            if case .known(let count) = newCount { return count }
            return 0
        }

        /// The cards that count. A session whose combined status is `not_read` has
        /// none, whatever its row holds.
        var cards: [InsightCard] { status == .notRead ? [] : row?.cards ?? [] }

        /// What the row left out, which a `not_read` session does not have either.
        var left: [InsightLeft] { status == .notRead ? [] : row?.left ?? [] }

        /// A `new` card in the row, whatever the head says, or one that may not have
        /// been sent.
        var hasNewCard: Bool { mayHaveUnsentNew || cards.contains { $0.age == .new } }

        /// A waiting card in the row.
        var hasWaitingCard: Bool {
            cards.contains { InsightsRule.isWaiting(group: $0.group, kind: $0.kind, source: $0.source) }
        }

        /// A session has cards when its row has some or left some out. With no row, it
        /// has them when its head's `newest_card_at` is not null, a head count is above
        /// 0, or `may_wait` is "yes". A `not_read` session never has cards, and neither
        /// does an `off` session with no row. A session with a repeated head and no row
        /// has cards whatever its status is, because the head that was dropped may have
        /// said otherwise. It still draws none of them: its row is missing, and its
        /// counts are not known. This is the one place that answers it.
        var hasCards: Bool {
            if row == nil, head?.isRepeated == true { return true }
            if status == .notRead { return false }
            if let row { return !row.cards.isEmpty || row.left.contains { $0.cards > 0 } }
            if status == .off { return false }
            return head?.newestCardAt != nil || (headNew ?? 0) > 0 || (headOpen ?? 0) > 0 || (headGaps ?? 0) > 0
                || mayWait == .yes
        }

        /// The agent may be waiting on the reader, by the head or by a waiting card. This
        /// places a session in the order, so a repeated head still says what it first said.
        var waits: Bool { placement.mayWait == .yes || hasWaitingCard }

        /// Where the Insights cover to, in the head or the row.
        var covers: InsightPlace? { head?.coversTo ?? row?.coversTo }

        /// A row that lost part of itself, or a second head: the page says so.
        var isDamaged: Bool { row?.isComplete == false || head?.isRepeated == true }

        /// A session has its own card when it needs the reader, is stopped, has a
        /// repeated head, may be waiting (or has a waiting card), has new cards (or a
        /// `new` card in its row), or has cards and no mark. Apart from a repeated head,
        /// a `not_read` session has one only for the first two. Having cards and
        /// unchecked needs is not by itself a reason.
        var hasOwnCard: Bool {
            if session.needsReader || session.run == .stopped { return true }
            if head?.isRepeated == true { return true }
            if status == .notRead { return false }
            return waits || knownNew > 0 || hasNewCard || (hasCards && mark == nil)
        }

        /// The order of the cards: the reader's needs, then stopped, may be waiting,
        /// new cards, then the rest.
        var tier: Int {
            if session.needsReader { return 0 }
            if session.run == .stopped { return 1 }
            if waits { return 2 }
            if placement.newCards > 0 || hasNewCard { return 3 }
            return 4
        }

        /// What a session with no mark says. A row the daemon marked `mark_reset: "rewind"`
        /// says why: the reader's mark is from a copy that was rewound.
        var notCaughtUpWords: String {
            row?.isRewound == true ? "Not caught up yet: this session was rewound" : "Not marked by you yet"
        }

        /// The words on the pill: "5 new", "New count not known" or "Not marked by you
        /// yet", never 0 for a session with no mark. A session that is off or not read
        /// and has no cards has none, and shows its reason alone.
        var pill: String? {
            if !hasCards, status == .off || status == .notRead { return nil }
            guard mark != nil else { return notCaughtUpWords }
            if case .known(let count) = newCount { return "\(count) new" }
            return "New count not known"
        }

        /// What a session's own card says about its Insights: the status reason, "Needs
        /// not checked", and "The cards could not be read" or "Its cards are not
        /// loaded" for a session that has cards and no row, whichever are true.
        var notes: [String] {
            var found: [String] = []
            if let words = InsightsRule.statusWords(status) { found.append(words) }
            if session.needs == .notChecked { found.append("Needs not checked") }
            if row == nil, hasCards { found.append(readFailed ? "The cards could not be read" : "Its cards are not loaded") }
            return found
        }

        /// The session's cards are drawn on its own card: it has one, a row was given to
        /// the page and the session is read.
        var drawsCards: Bool { hasOwnCard && row != nil && status != .notRead }

        /// How many open problems the session has: the head's count, or the row's own
        /// open cards and what it left out, whichever is larger.
        var openCount: Int {
            let inRow = cards.filter { InsightsRule.isOpenProblem(group: $0.group, kind: $0.kind, source: $0.source) }.count
            let leftOut = left.reduce(0) { InsightsRule.add($0, $1.open) }
            return max(headOpen ?? 0, InsightsRule.add(inRow, leftOut))
        }

        var gapCount: Int {
            max(headGaps ?? 0, cards.filter { InsightsRule.isGap(source: $0.source, kind: $0.kind) }.count)
        }

        /// Why a session has no card of its own, or what is not as it seems. The first
        /// that is true is used. Only a session whose Insights are `current` or
        /// `behind`, with a mark, no new cards, no open problems, no gaps, `may_wait`
        /// "no", its needs checked and a row that is missing or complete is "Nothing
        /// new".
        var reason: String {
            if let words = InsightsRule.statusWords(status) { return words }
            if isDamaged { return InsightsRule.incompleteWords }
            if row == nil, readFailed { return "The cards could not be read" }
            if session.needs == .notChecked { return "Needs not checked" }
            guard mark != nil else { return notCaughtUpWords }
            guard case .known = newCount else { return "New count not known" }
            let open = openCount
            if open > 0 { return open == 1 ? "No new cards, 1 open problem" : "No new cards, \(open) open problems" }
            if gapCount > 0 { return "No new cards, some records were not summarized" }
            if headOpen == nil || headGaps == nil || mayWait == .unknown { return "Some counts could not be read" }

            // "Nothing new" says there is nothing to read, which is untrue beside records the
            // cards do not cover yet. It says only that no new card has been written.
            return (head?.newerRecords ?? 0) > 0 ? "No new cards yet" : "Nothing new"
        }
    }

    /// The order of 135's reasons, which picks the status when the head and the row
    /// disagree. A status with no reason comes last.
    static func rank(_ status: InsightStatus) -> Int {
        switch status {
        case .off: return 0
        case .notRead: return 1
        case .noRoute: return 2
        case .consent: return 3
        case .budget: return 4
        case .limit: return 5
        case .failed: return 6
        case .tooLarge: return 7
        case .working: return 8
        case .current, .behind: return 9
        }
    }

    /// The reason a status gives, or nil for `current` and `behind`.
    static func statusWords(_ status: InsightStatus) -> String? {
        switch status {
        case .off: return "Insights off"
        case .notRead: return "Not read yet"
        case .noRoute: return "No summarize model is set"
        case .consent: return "Needs approval again"
        case .budget: return "Budget reached"
        case .limit: return "Size limit reached"
        case .failed: return "Insights could not be updated"
        case .tooLarge: return "Too large to show"
        case .working: return "Catching up"
        case .current, .behind: return nil
        }
    }

    /// Needs the reader, stopped, may be waiting, new cards, the rest. Within a tier
    /// the newer `newest_card_at` first, none last, then the session's identity.
    static func before(_ lhs: Entry, _ rhs: Entry) -> Bool {
        if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
        switch (lhs.placement.newest, rhs.placement.newest) {
        case (let left?, let right?) where left != right: return left > right
        case (.some, .none): return true
        case (.none, .some): return false
        default: return lhs.session.session.rawValue < rhs.session.session.rawValue
        }
    }

    // MARK: A session's card

    static func sessionCard(_ entry: Entry, clock: InsightsClock) -> InsightsSessionCard {
        let session = entry.session
        let parts = headParts(entry, clock: clock)
        let id = session.session

        let kept = entry.cards
        let inGroups = kept.filter { staysInGroup($0) }
        let old = kept.filter { !staysInGroup($0) }
        let shown = groups(inGroups, left: entry.left, session: id, view: entry.row?.view, clock: clock)
        var fold: InsightsFold?
        if !old.isEmpty {
            let newest = old.compactMap(\.at).max()
            let count = old.count == 1 ? "1 item" : "\(old.count) items"
            fold = InsightsFold(
                title: foldTitle, detail: newest.map { "\(count), \(clock.words($0))" } ?? count,
                groups: groups(old, left: [], session: id, view: entry.row?.view, clock: clock)
            )
        }
        return InsightsSessionCard(
            id: id, name: session.shownName, workspaceWords: session.workspaceWords, stateWords: parts.state, run: session.run,
            coversWords: parts.covers, newer: parts.newer, pillWords: entry.pill, callouts: callouts(session, clock: clock),
            notes: entry.notes, groups: shown, fold: fold, incompleteWords: entry.isDamaged ? incompleteWords : nil
        )
    }

    /// The state, "Covers up to" and the newer records of a session's head line.
    static func headParts(_ entry: Entry, clock: InsightsClock) -> (state: String, covers: String?, newer: InsightsNewerNote?) {
        let session = entry.session
        let state: String
        switch session.run {
        case .running: state = "Running"
        case .idle: state = session.runAt.map { "Idle since \(clock.words($0))" } ?? "Idle"
        case .stopped: state = "Stopped"
        case .saved: state = "Saved"
        case .unknown: state = "State not known"
        }
        return (state, entry.covers.map { "Covers up to \(clock.words($0.at))" }, newerNote(entry))
    }

    /// The records newer than the Insights cover, as a number and its noun, in the
    /// words of what `newer` allows: "14 newer records" for an exact count and "at
    /// least 14 newer records" for a lower bound. Nil for none or an unreadable count.
    /// The head line and the confirmation both build on it, so they say the same.
    private static func newerCount(_ head: InsightHead) -> String? {
        guard let count = head.newerRecords, count > 0 else { return nil }
        let noun = count == 1 ? "newer record" : "newer records"
        return head.newer == .exact ? "\(count) \(noun)" : "at least \(count) \(noun)"
    }

    /// "14 newer records not covered" for an exact count and "at least 14 newer
    /// records" for a lower bound. Zero with `exact` is "Covers everything" only for
    /// `current` or `behind` with a `covers_to`, and zero with `at_least` says nothing.
    /// The value that was sent is followed, whatever the session's state.
    static func newerNote(_ entry: Entry) -> InsightsNewerNote? {
        guard let head = entry.head, head.newerRecords != nil else { return nil }
        if let words = newerCount(head) { return .uncovered(head.newer == .exact ? words + " not covered" : words) }
        guard head.newer == .exact else { return nil }
        switch entry.status {
        case .current, .behind: return entry.covers == nil ? nil : .coversEverything
        case .working, .off, .noRoute, .consent, .budget, .limit, .failed, .tooLarge, .notRead: return nil
        }
    }

    // MARK: Loom's records

    /// What Loom's own records say needs the reader. They come from the app's
    /// activity and attention reads and are not part of any card. Their only control
    /// is a link, since nothing in this feed decides anything.
    static func callouts(_ session: InsightsSession, clock: InsightsClock) -> [InsightsCallout] {
        let id = session.session
        var found: [InsightsCallout] = []
        for ask in session.asks {
            let options = ask.options.enumerated().map { position, label in
                InsightsOption(id: position, label: label, isRecommended: label == ask.recommended)
            }
            found.append(InsightsCallout(
                id: InsightsCalloutID(session: id, kind: .ask(ask.id)), tone: .needsYou, tagWords: "Needs you", text: ask.head,
                sinceWords: ask.at.map { "Waiting since \(clock.words($0))" }, options: options,
                controlTitle: "Open the ask", control: .ask(session: id, id: ask.id)
            ))
        }
        if session.approvals > 0 {
            found.append(InsightsCallout(
                id: InsightsCalloutID(session: id, kind: .approvals), tone: .needsYou, tagWords: "Needs you",
                text: session.approvals == 1 ? "1 approval is waiting." : "\(session.approvals) approvals are waiting.",
                sinceWords: nil, options: [], controlTitle: "Open the session", control: .session(id)
            ))
        }
        if session.stuck > 0 {
            found.append(InsightsCallout(
                id: InsightsCalloutID(session: id, kind: .stuck), tone: .needsYou, tagWords: "Needs you",
                text: session.stuck == 1 ? "1 strand is stuck." : "\(session.stuck) strands are stuck.",
                sinceWords: nil, options: [], controlTitle: "Open the session", control: .session(id)
            ))
        }
        if session.run == .stopped {
            found.append(InsightsCallout(
                id: InsightsCalloutID(session: id, kind: .stopped), tone: .stopped, tagWords: "Stopped", text: "The last run failed.",
                sinceWords: nil, options: [], controlTitle: "Open the session", control: .session(id)
            ))
        }
        return found
    }

    // MARK: Sessions with no card

    static func other(_ entry: Entry, clock: InsightsClock) -> InsightsOther {
        let parts = headParts(entry, clock: clock)
        return InsightsOther(
            id: entry.session.session, name: entry.session.shownName, run: entry.session.run, reason: entry.reason,
            detailWords: [entry.session.workspaceWords, parts.state, parts.covers, parts.newer?.words].compactMap { $0 }
        )
    }

    // MARK: Which cards stay in their group

    /// Whether a card is a gap: its source or its kind is `gap`.
    static func isGap(source: InsightSource, kind: InsightKind) -> Bool {
        source == .gap || kind == .gap
    }

    /// Whether a card is a count: its source is `harness` or its kind is `count`.
    static func isCount(source: InsightSource, kind: InsightKind) -> Bool {
        source == .harness || kind == .count
    }

    /// Whether a card is a waiting card: its group or kind is `waiting`, or its source
    /// is `quote`.
    static func isWaiting(group: InsightGroup, kind: InsightKind, source: InsightSource) -> Bool {
        group == .waiting || kind == .waiting || source == .quote
    }

    /// Whether a card is an open problem: from a fact or a quote, a blocker or a
    /// caveat, or any waiting card. A gap is not one, even when it is also a waiting
    /// card, and a settled line never is (135's addendum, rule 4). This is the one
    /// place that answers it, for the fold, the open count and "Open now".
    static func isOpenProblem(group: InsightGroup, kind: InsightKind, source: InsightSource) -> Bool {
        if isGap(source: source, kind: kind) || kind == .settled { return false }
        return source == .fact || kind == .blocker || kind == .caveat
            || isWaiting(group: group, kind: kind, source: source)
    }

    /// Whether a card stays in its group however old it is: a card that is not from
    /// before the reader's mark, an open problem, or a gap. This is the one place
    /// that answers it.
    static func staysInGroup(_ card: InsightCard) -> Bool {
        card.age != .before || isOpenProblem(group: card.group, kind: card.kind, source: card.source)
            || isGap(source: card.source, kind: card.kind)
    }

    // MARK: Groups and cards

    /// Who a card or a left-out entry of `people` is from. One function answers it for
    /// both, from the same `by`: the reader is always the reader, anyone with no
    /// principal is the one unnamed group, and anyone else is told apart by principal.
    enum Who: Hashable {
        case reader
        case principal(String)
        case unnamed
    }

    static func who(_ by: InsightBy?) -> Who {
        if by?.from == .reader { return .reader }
        if let principal = by?.principal, !principal.isEmpty { return .principal(principal) }
        return .unnamed
    }

    /// A group of one title. A `people` group is one for the reader, one for each other
    /// principal and one for those with none.
    struct GroupKey: Hashable {
        let rank: Int
        let who: Who?
    }

    private static func groupRank(_ group: InsightGroup) -> Int {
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

    private static let peopleRank = 5

    /// The group of a card or of a left-out entry.
    static func groupKey(_ group: InsightGroup, by: InsightBy?) -> GroupKey {
        GroupKey(rank: groupRank(group), who: group == .people ? who(by) : nil)
    }

    /// The groups of some cards, in the order the contract fixes: May be waiting on
    /// you, Where it stands, Results and caveats, The agent's choices, Corrections
    /// and changes, the reader's messages, each other principal's messages, Counted
    /// by Loom and Other. The daemon's card order stands inside a group. An empty
    /// group is left out unless the row left cards out of it.
    static func groups(
        _ cards: [InsightCard], left: [InsightLeft], session: InsightSessionID, view: String?, clock: InsightsClock
    ) -> [InsightsGroup] {
        var order: [GroupKey] = []
        var members: [GroupKey: [InsightCard]] = [:]
        var byOf: [GroupKey: InsightBy] = [:]
        for card in cards {
            let key = groupKey(card.group, by: card.by)
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(card)
            if byOf[key] == nil, let by = card.by { byOf[key] = by }
        }

        var leftOf: [GroupKey: (cards: Int, open: Int)] = [:]
        for entry in left {
            let key = groupKey(entry.group, by: entry.by)
            if members[key] == nil, leftOf[key] == nil { order.append(key) }
            if byOf[key] == nil, let by = entry.by { byOf[key] = by }
            let before = leftOf[key] ?? (0, 0)
            leftOf[key] = (add(before.cards, entry.cards), add(before.open, entry.open))
        }

        // `people` puts the reader first, and the rest keep the order they appeared in.
        let sorted = order.enumerated().sorted { first, second in
            let (a, b) = (first.element, second.element)
            if a.rank != b.rank { return a.rank < b.rank }
            if (a.who == .reader) != (b.who == .reader) { return a.who == .reader }
            return first.offset < second.offset
        }.map(\.element)

        return sorted.map { key in
            InsightsGroup(
                id: InsightsGroupID(session: session, key: "\(key.rank)/\(String(describing: key.who))"),
                title: title(of: key, by: byOf[key]),
                cards: (members[key] ?? []).map { cardModel($0, session: session, view: view, clock: clock) },
                leftWords: leftOf[key].map { leftWords(cards: $0.cards, open: $0.open) }
            )
        }
    }

    private static func title(of key: GroupKey, by: InsightBy?) -> String {
        switch key.rank {
        case 0: return "May be waiting on you"
        case 1: return "Where it stands"
        case 2: return "Results and caveats"
        case 3: return "The agent's choices"
        case 4: return "Corrections and changes"
        case peopleRank:
            switch key.who ?? .unnamed {
            case .reader: return "From your messages"
            case .unnamed: return "From another person's messages"
            case .principal:
                let suffix = by?.same.map { " (\($0.number) of \($0.of))" } ?? ""
                guard let name = givenName(by?.name) else { return "From another person's messages" + suffix }
                return "From \(personName(name))'s messages" + suffix
            }
        case 6: return "Counted by Loom"
        default: return "Other"
        }
    }

    /// "3 cards were left out, 1 of them an open problem.", "1 card was left out, and
    /// it is an open problem." and the forms without open problems.
    static func leftWords(cards: Int, open: Int) -> String {
        if cards == 1 { return open > 0 ? "1 card was left out, and it is an open problem." : "1 card was left out." }
        let count = "\(cards) cards were left out"
        guard open > 0 else { return count + "." }
        return count + (open == 1 ? ", 1 of them an open problem." : ", \(open) of them open problems.")
    }

    /// The name a person was given, or nil when there is none. A name made only of
    /// spaces is no name. This is the one place that answers it, for group titles,
    /// quotes and records.
    static func givenName(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    /// A name another person goes by. "You" is only for the reader, so a person named
    /// "You" is told apart. This is the one place that answers it, for group titles,
    /// quotes and records.
    static func personName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "you" ? name + " (another person)" : name
    }

    static func cardModel(_ card: InsightCard, session: InsightSessionID, view: String?, clock: InsightsClock) -> InsightsCardModel {
        let waiting = isWaiting(group: card.group, kind: card.kind, source: card.source)
        let showsQuote: Bool
        switch card.source {
        case .fact, .claim, .answer, .quote: showsQuote = true
        case .brief, .gap, .harness, .unknown: showsQuote = waiting
        }
        let quote = showsQuote ? card.quote.flatMap { $0.isEmpty ? nil : $0 } : nil
        return InsightsCardModel(
            ref: InsightCardRef(session: session, id: card.id), kind: card.kind, kindWords: kindWords(card.kind), at: card.at,
            timeWords: isCount(source: card.source, kind: card.kind) ? nil : card.at.map { clock.words($0) },
            isNew: card.age == .new, isWaiting: waiting,
            isOpenProblem: isOpenProblem(group: card.group, kind: card.kind, source: card.source),
            isSummary: card.source == .brief,

            // The text of a waiting card is never drawn, whatever it holds.
            text: waiting ? "" : card.text,
            quote: quote, quoteLabel: quote == nil ? nil : byWords(card.by), clippedWords: clippedWords(card.clipped),
            isMarkable: !isGap(source: card.source, kind: card.kind) && !isCount(source: card.source, kind: card.kind),
            view: view, storedMark: card.myMark, source: card.source
        )
    }

    /// The words on a card's kind, which are `card.kind_words` in Loom's
    /// `session_view/insight/card.gleam` (135's nineteen kinds and the
    /// addendum's `settled`). Unknown kinds are "Note".
    static func kindWords(_ kind: InsightKind) -> String {
        switch kind {
        case .status: return "Status"
        case .decision: return "Decision by the agent"
        case .result: return "Result"
        case .change: return "Change"
        case .milestone: return "Milestone"
        case .blocker: return "Blocker"
        case .caveat: return "Caveat"
        case .event: return "Event"
        case .progress: return "Progress"
        case .asked: return "Asked"
        case .chose: return "Chose"
        case .approved: return "Approved"
        case .limited: return "Limited"
        case .ruledOut: return "Ruled out"
        case .corrected: return "Corrected"
        case .answered: return "Answered"
        case .gap: return "Not summarized"
        case .count: return "Counted"
        case .waiting: return "May be waiting"
        case .settled: return "Settled"
        case .note: return "Note"
        }
    }

    /// The words above a quote. Only `from: "reader"` is "You wrote". A name or a role
    /// never is, so a person named "You" says "You (another person) wrote". A quote
    /// with no `by` has no author to name and says "Another source".
    static func byWords(_ by: InsightBy?) -> String {
        guard let by else { return "Another source" }
        if by.from == .reader { return "You wrote" }
        switch by.role {
        case .person:
            if let name = givenName(by.name) { return name + " (another person) wrote" }
            return "Another person wrote"
        case .agent: return "The agent wrote"
        case .subagent: return "A subagent wrote"
        case .tool: return "A tool wrote"
        case .attachment: return "From an attachment"
        case .harness: return "Loom's records"
        case .unknown: return "Another source"
        }
    }

    /// The label of a record under a card: its role, then its name if it has one, then
    /// its time. A person's name goes through `personName`, so no record calls
    /// another person "You".
    public static func recordLabel(_ record: InsightSourceRecord, clock: InsightsClock) -> String {
        var who = roleWords(record.by)
        if let name = givenName(record.name) { who += ", " + (record.by == .person ? personName(name) : name) }
        if let at = record.at { who += ", " + clock.words(at) }
        return who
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

    /// Which text of a card was cut short, each said once.
    static func clippedWords(_ clipped: InsightClipped) -> [String] {
        var words: [String] = []
        if clipped.quote { words.append("The quote was cut short.") }
        if clipped.text { words.append("The text was cut short.") }
        return words
    }

    // MARK: The title

    /// "<n> new since <time>" only when every session with a mark has one mark time
    /// and every session that has cards has a mark. Otherwise "<n> new since you
    /// last caught up", and "Not marked by you yet" when no session has a mark. `n` adds
    /// each session's new count that is known, and a filter never changes it. The
    /// lines under it say how many sessions with cards were not counted for want of a
    /// mark, and how many have a mark and no known count.
    static func titleWords(entries: [Entry], clock: InsightsClock) -> (title: String, uncounted: String?, unknown: String?) {
        let marks = entries.compactMap(\.mark)
        let uncounted = entries.filter { $0.hasCards && $0.mark == nil }.count
        let unknown = entries.filter { $0.newCount == .unknown }.count
        var total = 0
        for entry in entries { total = add(total, entry.knownNew) }

        var note: String?
        if uncounted == 1 {
            note = "1 session was not counted because it has no mark."
        } else if uncounted > 1 {
            note = "\(uncounted) sessions were not counted because they have no mark."
        }
        var unknownNote: String?
        if unknown == 1 {
            unknownNote = "1 session's new count is not known."
        } else if unknown > 1 {
            unknownNote = "\(unknown) sessions' new counts are not known."
        }
        guard let first = marks.first else { return ("Not marked by you yet", note, unknownNote) }
        if uncounted == 0, marks.allSatisfy({ $0.at == first.at }) {
            return ("\(total) new since \(clock.titleWords(first.at))", note, unknownNote)
        }
        return ("\(total) new since you last caught up", note, unknownNote)
    }

    // MARK: Open now

    /// The longest a model-written line of "Open now" is, counted in `Character`s as a
    /// reader sees them. A longer line is cut, and its last character is "…".
    static let lineLimit = 120

    /// A line cut to `lineLimit`, ending in "…" when it was cut.
    static func cut(_ text: String) -> String {
        guard text.count > lineLimit else { return text }
        return String(text.prefix(lineLimit - 1)) + "\u{2026}"
    }

    /// A line of a model-written list with the time of its card, for ordering.
    private typealias Timed = (line: InsightsOpenLine, at: Int?)

    /// Newest first by `at`, a card with none last, and ties in the order drawn. A
    /// `seq` is never used, since it can be compared only within one session.
    private static func newestFirst(_ items: [Timed]) -> [InsightsOpenLine] {
        items.enumerated().sorted { first, second in
            switch (first.element.at, second.element.at) {
            case (let left?, let right?) where left != right: return left > right
            case (.some, .none): return true
            case (.none, .some): return false
            default: return first.offset < second.offset
            }
        }.map(\.element.line)
    }

    /// The three lists of "Open now". Loom's records are each session's callouts, in
    /// page order and never cut. "May be waiting on you" lists the waiting cards, and
    /// the third list the other open blockers and caveats, from facts and from lines
    /// of the brief. Both model-written lists are newest first and cut. A gap is not a
    /// line.
    static func openNow(cards: [InsightsSessionCard], entries: [Entry]) -> InsightsOpenNow {
        var records: [InsightsOpenLine] = []
        var waiting: [Timed] = []
        var problems: [Timed] = []
        for session in cards {
            for callout in session.callouts {
                records.append(InsightsOpenLine(
                    id: .record(callout.id), tagWords: callout.tagWords, tone: callout.tone, text: callout.text,
                    sessionName: session.name, target: .session(session.id)
                ))
            }
            for group in session.groups {
                for card in group.cards where card.isOpenProblem {
                    let text = card.isWaiting ? card.quote ?? card.kindWords : card.text
                    let line = InsightsOpenLine(
                        id: .card(card.ref), tagWords: nil, tone: nil, text: cut(text), sessionName: session.name,
                        target: .card(card.ref)
                    )
                    if card.isWaiting { waiting.append((line, card.at)) } else { problems.append((line, card.at)) }
                }
            }
        }

        // What is not shown: the cards a row left out, for a session whose cards are
        // drawn. For every other session, the larger of its head's known `open_rows`
        // and its row's open problems, which already include what the row left out, so
        // each open problem counts once and none is lost.
        var notShown = 0
        for entry in entries {
            if entry.drawsCards {
                for left in entry.left { notShown = add(notShown, left.open) }
            } else {
                notShown = add(notShown, entry.openCount)
            }
        }
        return InsightsOpenNow(
            records: records, waiting: newestFirst(waiting), problems: newestFirst(problems), notShown: notShown
        )
    }

    // MARK: Mark all caught up

    /// Who "Mark all caught up" includes: a session with its own card whose row was
    /// given to the page, is complete, has a `view` and a `mark_to`, and whose head is
    /// not repeated. Every card that was sent is drawn, in a fold or not, and cards in
    /// `left` do not stop it. A session the filter hides is still included. A session
    /// in the row of others is skipped with its reason, and an own card with the
    /// reason for the first thing that stops it.
    static func marking(carded: [Entry], others: [Entry], clock: InsightsClock) -> InsightsMarking {
        var targets: [InsightsMarkTarget] = []
        var skipped: [InsightsSkipped] = []
        for entry in carded {
            let id = entry.session.session
            if let row = entry.row, entry.status != .notRead, !entry.isDamaged, let view = row.view, let markTo = row.markTo {
                // A press that clears none of the new cards would leave the count as it
                // was, so the session is left alone and says why.
                if markReach(entry).clearsNothing {
                    skipped.append(InsightsSkipped(session: id, name: entry.session.shownName, reason: newerThanBriefWords))
                    continue
                }

                targets.append(InsightsMarkTarget(
                    session: id, name: entry.session.shownName, markTo: markTo, view: view,
                    toWords: "to " + clock.words(markTo.at), newerWords: newerStays(entry)
                ))
                continue
            }
            skipped.append(InsightsSkipped(session: id, name: entry.session.shownName, reason: skipReason(entry)))
        }
        for entry in others {
            skipped.append(InsightsSkipped(session: entry.session.session, name: entry.session.shownName, reason: entry.reason))
        }
        return InsightsMarking(targets: targets, skipped: skipped)
    }

    /// Why a session with its own card is not marked, the first that is true: its row
    /// or head is damaged, then its status reason when it has no row and no cards,
    /// then that the cards could not be read (no row, and the read failed), then that
    /// they are not loaded (no row, and it has cards), then that there is nothing to
    /// mark (no row and no cards), then that it has no `mark_to`. A `not_read` session
    /// has no cards, so its row counts as none.
    static func skipReason(_ entry: Entry) -> String {
        if entry.isDamaged { return incompleteWords }
        if entry.row == nil || entry.status == .notRead {
            if !entry.hasCards, let words = statusWords(entry.status) { return words }
            if entry.row == nil, entry.readFailed { return "The cards could not be read" }
            return entry.hasCards ? "Its cards are not loaded" : "Nothing to mark yet"
        }
        return "It can't be marked yet"
    }

    /// How far a press of this session's mark reaches. `cleared` is the new cards of the
    /// row at or below `mark_to.seq` (a card the daemon sent with no `seq` is counted as
    /// reached, as the daemon sends none it did not place). `left` is the count the page
    /// draws, `newCount`, minus `cleared`: the head's count can be larger than the row's
    /// cards, and each card it counts beyond the ones the press reaches stays new. A count
    /// that is not known leaves none known, which is zero. A session whose row is missing,
    /// not read or damaged, or that has no `mark_to`, has no press.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// // A drawn count of 3, with none of the row's new cards at or below `mark_to`:
    /// InsightsRule.markReach(entry)  // .reach(cleared: 0, left: 3, upTo: at)
    /// ```
    static func markReach(_ entry: Entry) -> InsightsMarkReach {
        guard let row = entry.row, entry.status != .notRead, !entry.isDamaged, let markTo = row.markTo else { return .noPress }
        let cleared = entry.cards.filter { $0.age == .new && ($0.seq.map { $0 <= markTo.seq } ?? true) }.count

        // The drawn count is the only figure for cards the row did not deliver, so a count
        // that is not known leaves none known.
        var left = 0
        if case .known(let count) = entry.newCount { left = max(0, count - cleared) }
        return .reach(cleared: cleared, left: left, upTo: markTo.at)
    }

    /// The sentence that says what a press leaves new, or nil when a press clears every
    /// new card. It names the time the mark reaches, so the button's words and the count
    /// beside it agree.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InsightsRule.staysNewWords(.reach(cleared: 0, left: 1, upTo: at), clock: clock)
    /// // "1 newer than the brief (it covers up to Tue 14:06) stays new."
    /// ```
    public static func staysNewWords(_ reach: InsightsMarkReach, clock: InsightsClock) -> String? {
        guard case .reach(_, let left, let upTo) = reach, left > 0 else { return nil }
        return "\(left) newer than the brief (it covers up to \(clock.words(upTo))) \(left == 1 ? "stays" : "stay") new."
    }

    /// Why a session whose press would clear none of its new cards is left alone.
    static let newerThanBriefWords = "Its new cards are newer than the brief"

    /// The records that stay new after a mark, which a mark does not move past.
    static func newerStays(_ entry: Entry) -> String? {
        guard let head = entry.head, let words = newerCount(head) else { return nil }
        return words + (head.newerRecords == 1 ? " stays new" : " stay new")
    }

    /// A sum that stops at the largest number instead of overflowing.
    static func add(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflowed) = lhs.addingReportingOverflow(rhs)
        return overflowed ? Int.max : sum
    }

    // MARK: Marks and keys

    /// What a key does to a focused card.
    public enum Key: Sendable, Equatable {
        case mark(InsightMarkKind)
        case toggle
    }

    /// What a key does, in one place: U, N and W mark, and Return and Space open and
    /// close. Nothing happens with a modifier held, which is Shift, Control, Alt or
    /// Meta and never Caps Lock (the view decides that and passes the answer). The
    /// three mark keys do nothing on a card whose controls do not work (see
    /// `controlsWork`): a gap, a count, a card with no `view`, or a card with a mark
    /// being saved. The view sends only the first press of a key, so a held key does
    /// not repeat.
    public static func key(characters: String, hasModifier: Bool, card: InsightsCardModel, state: InsightsPageState) -> Key? {
        guard !hasModifier else { return nil }
        let works = controlsWork(card, in: state)
        switch characters {
        case "\r", " ": return .toggle
        case "u", "U": return works ? .mark(.useful) : nil
        case "n", "N": return works ? .mark(.noise) : nil
        case "w", "W": return works ? .mark(.wrong) : nil
        default: return nil
        }
    }

    /// The mark a card draws: the mark being saved for it when there is one, and the
    /// data's own mark when there is not. An answer removes the mark being saved, so
    /// an old mark can never be drawn again. The view and the reducer both ask this
    /// one function.
    public static func mark(of card: InsightsCardModel, in state: InsightsPageState) -> InsightMarkKind? {
        switch state.saving[card.ref] {
        case .set(let kind)?: return kind
        case .clear?: return nil
        case nil: return card.storedMark
        }
    }

    /// Whether the card's Useful, Noise and Wrong controls work: the card can be
    /// marked and has no mark being saved. The view, the keys and the reducer all ask
    /// this one function, so a second press cannot reach a card that is waiting for
    /// its answer.
    public static func controlsWork(_ card: InsightsCardModel, in state: InsightsPageState) -> Bool {
        card.canMark && state.saving[card.ref] == nil
    }

    /// What a disabled mark button says, as its help text and in its label, while the
    /// card's mark is being saved.
    public static let savingWords = "The mark is being saved."

    /// What a card says after the save of its mark failed, until the next press on
    /// that card. Nil when the last save of the card did not fail.
    public static func failureWords(of card: InsightsCardModel, in state: InsightsPageState) -> String? {
        state.failed.contains(card.ref) ? "The mark was not saved." : nil
    }

    /// The words on a mark.
    public static func markWords(_ kind: InsightMarkKind) -> String {
        switch kind {
        case .useful: return "Useful"
        case .noise: return "Noise"
        case .wrong: return "Wrong"
        }
    }

    // MARK: The Open now button

    /// The words of the "Open now" button, in the four cases of its setting (on or
    /// off) and the filter (one session chosen or not). The title says "hidden by the
    /// filter" only when the button is on and a filter hides the strip. The help text
    /// and the label say what the button does in the case it is in. This is the one
    /// place that words them.
    public static func openNowButton(board: InsightsBoard, state: InsightsPageState) -> InsightsOpenNowButton {
        let count = board.openNow.count
        let filtered = board.filter(state) != nil
        let help: String
        switch (state.showsOpenNow, filtered) {
        case (false, false): help = "Shows what is open now, above the cards."
        case (true, false): help = "Hides the Open now strip."
        case (false, true): help = "Open now is off. It shows only for All sessions."
        case (true, true): help = "A session filter is hiding Open now. Choose All sessions to see it."
        }
        let hidden = state.showsOpenNow && filtered

        // One session filling the page hides the strip as a filter does, and says so in
        // its own words, since no filter is set.
        if !filtered, board.expandedCard(state) != nil {
            let words = state.showsOpenNow
                ? "One session fills the page, so Open now is hidden. Go back to the board to see it."
                : "Open now is off. It shows on the board of all sessions."
            return InsightsOpenNowButton(
                title: state.showsOpenNow ? "Open now \(count), hidden" : "Open now \(count)",
                label: "Open now, \(count) lines. " + words, help: words
            )
        }
        return InsightsOpenNowButton(
            title: hidden ? "Open now \(count), hidden by the filter" : "Open now \(count)",
            label: "Open now, \(count) lines. " + help, help: help
        )
    }
}

/// What the "Open now" button says. See `InsightsRule.openNowButton`.
public struct InsightsOpenNowButton: Sendable, Equatable {
    /// "Open now 9", or "Open now 9, hidden by the filter".
    public let title: String
    /// What a screen reader says: the number of lines and what the button does.
    public let label: String
    /// The help text.
    public let help: String
}

// MARK: The page's own state

/// Which model-written list of "Open now" is long.
public enum InsightsList: Sendable, Hashable {
    case waiting, problems
}

/// How the host answered the event for one card's mark. Whoever sends the event must
/// answer it exactly once, and no reply at all is `failed`.
public enum InsightsMarkAnswer: Sendable, Equatable {
    case saved
    case failed
}

/// A request to bring a session's card into view. `count` changes with every
/// request, so asking twice for the same card is seen twice.
public struct InsightsReveal: Sendable, Equatable {
    public let session: InsightSessionID
    public let count: Int
}

/// What the page remembers while it is open. The remembered setting for "Open now"
/// is passed in by whatever creates the page: neither the rule nor the view reads a
/// preference. A filter or an open card the page no longer has is not cleared here,
/// and is ignored through `InsightsBoard.filter` and `InsightsBoard.openCard`.
public struct InsightsPageState: Sendable, Equatable {
    /// The session the page is filtered to, or nil for every session.
    public var filter: InsightSessionID?
    /// The one card that is open in the whole feed.
    public var openCard: InsightCardRef?
    public var showsOpenNow: Bool
    public var showingAll: Set<InsightsList> = []
    /// The mark being saved for each card. A card has at most one, so an answer can
    /// only be for the press that made it. An answer removes it, and new data neither
    /// ends it nor changes it, even for a card that has left the page.
    public var saving: [InsightCardRef: InsightsMarkChange] = [:]
    /// The cards whose last save failed. A card stays here until the next press on it.
    public var failed: Set<InsightCardRef> = []
    /// Who "Mark all caught up" would move, fixed when the confirmation opened. Nil
    /// when no confirmation is open. Confirming uses only this list.
    public var confirmation: InsightsMarking?
    public var openFolds: Set<InsightSessionID> = []
    public var openOthers: Set<InsightSessionID> = []
    public var reveal: InsightsReveal?
    /// The session whose cards fill the page, or nil for the board. It lives as long as
    /// the page does and is never stored. A session that is no longer a column, or that
    /// the filter hides, is ignored through `InsightsBoard.expandedCard`.
    public var expanded: InsightSessionID?

    public init(showsOpenNow: Bool = false) {
        self.showsOpenNow = showsOpenNow
    }
}

/// What a person can do on the page.
public enum InsightsAction: Sendable, Equatable {
    case filter(InsightSessionID?)
    case toggleCard(InsightCardRef)
    case setOpenNow(Bool)
    case showAll(InsightsList)
    case pressLine(InsightsLineTarget)
    case mark(InsightCardRef, InsightMarkKind)
    /// The host's answer to the event for a card's mark. On `saved`, the host has
    /// already put the saved mark into the data it gives the page. It does nothing
    /// when no mark is being saved for the card.
    case markAnswered(InsightCardRef, InsightsMarkAnswer)
    case key(InsightCardRef, characters: String, hasModifier: Bool)
    case toggleFold(InsightSessionID)
    case toggleOther(InsightSessionID)
    /// Fills the page with one session's cards. It does nothing for a session that is
    /// not a column.
    case expand(InsightSessionID)
    /// Goes back to the board.
    case collapse
    case askToConfirm
    case cancelConfirm
    case confirm
    case open(InsightsOpen)
}

/// A change to a card's mark: a kind, or `clear`.
public enum InsightsMarkChange: Sendable, Equatable {
    case set(InsightMarkKind)
    case clear
}

/// One card's mark, with the row's `view` it was read with.
public struct InsightsCardMark: Sendable, Equatable {
    public let session: InsightSessionID
    public let card: String
    public let view: String
    public let change: InsightsMarkChange
}

/// What the page tells whoever hosts it.
public enum InsightsEvent: Sendable, Equatable {
    /// The reader turned "Open now" on or off, for the host to remember.
    case openNowChanged(Bool)
    /// The reader confirmed "Mark all caught up", with each session's `mark_to` and
    /// `view` exactly as received. In this slice the host stores nothing, and a host
    /// that sends it splits the list for the daemon, which takes at most 24 sessions
    /// a request.
    case markAllCaughtUp([InsightsMarkRequest])
    /// The reader marked one card, or cleared its mark. The host must answer it
    /// exactly once with `InsightsAction.markAnswered`. On `saved` it first puts the
    /// saved mark into the data it gives the page. In this slice the host stores
    /// nothing.
    case cardMark(InsightsCardMark)
    /// The reader followed a link.
    case open(InsightsOpen)
    /// The reader opened a card that rests on records, so the host reads them once. Opening the
    /// card again after it was closed reads them again. A card that rests on none sends nothing.
    case cardOpened(InsightCardRef)
}

public struct InsightsOutcome: Sendable, Equatable {
    public let state: InsightsPageState
    public let event: InsightsEvent?
}

public enum InsightsPage {
    /// The one function that handles what a person can do. It changes the page's own
    /// state, and the one event it returns is for the host.
    public static func reduce(_ state: InsightsPageState, _ action: InsightsAction, board: InsightsBoard) -> InsightsOutcome {
        var next = state
        var event: InsightsEvent?
        switch action {
        case .filter(let session):
            next.filter = session.flatMap { wanted in board.filterChoices.contains { $0.session == wanted } ? wanted : nil }
            if let shown = board.filter(next), next.openCard?.session != shown { next.openCard = nil }

            // Choosing a session other than the expanded one, or all of them, leaves it.
            if next.expanded != board.filter(next) { next.expanded = nil }
        case .toggleCard(let ref):
            toggle(ref, in: &next, board: board)
        case .setOpenNow(let isOn):
            next.showsOpenNow = isOn
            if isOn != state.showsOpenNow { event = .openNowChanged(isOn) }
        case .showAll(let list):
            next.showingAll.insert(list)
        case .pressLine(let target):
            reveal(target, in: &next, board: board)
        case .mark(let ref, let kind):
            event = apply(kind, to: ref, in: &next, board: board)
        case .markAnswered(let ref, let answer):
            // An answer is for the one mark being saved, and it works whether or not
            // the card is on the board. With nothing waiting it does nothing. A failure
            // is said only on a card that is still on the board, because a later card
            // can have the same id.
            guard next.saving.removeValue(forKey: ref) != nil else { break }
            if answer == .failed, board.card(ref) != nil { next.failed.insert(ref) }
        case .key(let ref, let characters, let hasModifier):
            guard let card = board.card(ref) else { break }
            switch InsightsRule.key(characters: characters, hasModifier: hasModifier, card: card, state: state) {
            case .mark(let kind)?: event = apply(kind, to: ref, in: &next, board: board)
            case .toggle?: toggle(ref, in: &next, board: board)
            case nil: break
            }
        case .toggleFold(let session):
            if !next.openFolds.insert(session).inserted { next.openFolds.remove(session) }

            // Closing a fold closes an open card inside it.
            if let open = next.openCard, open.session == session, board.isInFold(open), !next.openFolds.contains(session) {
                next.openCard = nil
            }
        case .toggleOther(let session):
            if !next.openOthers.insert(session).inserted { next.openOthers.remove(session) }
        case .expand(let session):
            guard board.columnCards(next).contains(where: { $0.id == session }) else { break }
            next.expanded = session
            if next.openCard?.session != session { next.openCard = nil }
        case .collapse:
            next.expanded = nil
        case .askToConfirm:
            // With no session to mark the button is disabled, and the action does nothing.
            guard !board.marking.targets.isEmpty else { break }
            next.confirmation = board.marking
        case .cancelConfirm:
            next.confirmation = nil
        case .confirm:
            guard let list = state.confirmation, !list.targets.isEmpty else { break }
            next.confirmation = nil
            event = .markAllCaughtUp(list.requests)
        case .open(let target):
            event = .open(target)
        }

        // A session that stopped being a column sends the page back to the board.
        if next.expanded != nil, board.expandedCard(next) == nil { next.expanded = nil }

        // A card that has just become the open one, by any route, wants its records read.
        if event == nil, let opened = board.openCard(next), opened != board.openCard(state), board.card(opened)?.source.hasSources == true {
            event = .cardOpened(opened)
        }
        return InsightsOutcome(state: next, event: event)
    }

    /// Opens a card, or closes it when it is the one that is open.
    private static func toggle(_ ref: InsightCardRef, in state: inout InsightsPageState, board: InsightsBoard) {
        guard board.card(ref) != nil else { return }
        state.openCard = board.openCard(state) == ref ? nil : ref
    }

    /// Opens a card, with its fold if it sits in one, or brings a session's card into
    /// view. Pressing a line of "Open now" opens its card.
    private static func reveal(_ target: InsightsLineTarget, in state: inout InsightsPageState, board: InsightsBoard) {
        let session: InsightSessionID
        switch target {
        case .session(let id):
            session = id
        case .card(let ref):
            guard board.card(ref) != nil else { return }
            state.openCard = ref
            if board.isInFold(ref) { state.openFolds.insert(ref.session) }
            session = ref.session
        }
        guard board.sessionCard(session) != nil else { return }
        state.reveal = InsightsReveal(session: session, count: (state.reveal?.count ?? 0) + 1)
    }

    /// Draws a mark, or clears it when it is the one already drawn, and returns the one
    /// event for the host. The press also clears the card's failure words. A card
    /// whose controls do not work takes no press: a gap, a count, a card with no
    /// `view`, and a card that is waiting for the answer to an earlier press.
    private static func apply(
        _ kind: InsightMarkKind, to ref: InsightCardRef, in state: inout InsightsPageState, board: InsightsBoard
    ) -> InsightsEvent? {
        guard let card = board.card(ref), InsightsRule.controlsWork(card, in: state), let view = card.view else { return nil }
        let clears = InsightsRule.mark(of: card, in: state) == kind
        state.saving[ref] = clears ? .clear : .set(kind)
        state.failed.remove(ref)
        return .cardMark(InsightsCardMark(session: ref.session, card: ref.id, view: view, change: clears ? .clear : .set(kind)))
    }
}
