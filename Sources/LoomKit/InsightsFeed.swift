import Foundation

// What the daemon says a session's Insights hold, as the Insights feed reads it
// (loom protocol-change/135, and the contract both apps follow). Three reads carry
// it: `sessions.insight_heads` (one head per session: how far its Insights cover and
// how many cards are new), `sessions.insight_cards` (the cards of each session, in
// groups) and `insights.source` (the records one card rests on). The commands
// are sent by `ControlClient+Insights.swift`, which hands each reply to a decoder
// here; `insights.source` is read once for each time a card is opened. This
// file is the typed values and the decoders.
//
// Every decoder here is total. A field that is missing, null or of the wrong type
// reads as absent, a number that is negative, fractional or too large for a
// 64-bit integer reads as absent, and an unknown word reads as the value the
// protocol names for it. One card, one row or one head that cannot be read costs
// only itself, and a row that lost part of itself says so (`isComplete`), so a
// person is never told a row is whole when it is not. Text a session wrote travels
// as a plain `String` that a view draws with `Text(verbatim:)`. Nothing here is
// parsed as markup.
//
// ## Flow
//
// `InsightsFeedReader.heads`, `cards` and `sourceRecords` each take one reply and
// return what they could read. The rule that orders and words the page is
// `MissionKit.InsightsRule`.
//
// ## Drafts
//
// Three shapes are not fixed by 135 yet and are read by one small function each, so
// that a change to any of them is a change to one place: who wrote a quote
// (`InsightsFeedReader.readBy`), the cards a row left out
// (`InsightsFeedReader.readLeft`, with the name of the top-level list) and the
// names of the texts the daemon cut short (`InsightsFeedReader.readClipped`).

// MARK: Words the protocol fixes

/// How a session's Insights stand. All eleven of 135's values are known, in the
/// order of 135's reasons. An unknown word reads as `notRead`, and its row then
/// holds no cards.
public enum InsightStatus: Sendable, Equatable {
    case current, behind, working, off, noRoute, consent, budget, limit, failed, tooLarge, notRead

    init(word: String?) {
        switch word ?? "" {
        case "current": self = .current
        case "behind": self = .behind
        case "working": self = .working
        case "off": self = .off
        case "no_route": self = .noRoute
        case "consent": self = .consent
        case "budget": self = .budget
        case "limit": self = .limit
        case "failed": self = .failed
        case "too_large": self = .tooLarge
        default: self = .notRead
        }
    }
}

/// Whether the number of records newer than the Insights is exact. An unknown word
/// reads as `atLeast`, the claim that says less.
public enum InsightNewer: Sendable, Equatable {
    case exact, atLeast

    init(word: String?) {
        self = word == "exact" ? .exact : .atLeast
    }
}

/// Whether the agent may be waiting on the reader. An unknown word is `unknown`,
/// which is never read as "no".
public enum InsightMayWait: Sendable, Equatable {
    case yes, no, unknown

    init(word: String?) {
        switch word ?? "" {
        case "yes": self = .yes
        case "no": self = .no
        default: self = .unknown
        }
    }
}

/// The group a card sits in. An unknown word reads as `other`, which sorts after
/// the known groups.
public enum InsightGroup: Sendable, Equatable {
    case waiting, standing, results, choices, changes, people, counted, other

    init(word: String?) {
        switch word ?? "" {
        case "waiting": self = .waiting
        case "where": self = .standing
        case "results": self = .results
        case "choices": self = .choices
        case "changes": self = .changes
        case "people": self = .people
        case "counted": self = .counted
        default: self = .other
        }
    }
}

/// What a card is: 135's nineteen kinds and the twentieth, `settled`, that its
/// 2026-12-01 addendum adds, in 135's order. An unknown word reads as `note`.
public enum InsightKind: Sendable, Equatable {
    case status, decision, result, change, milestone, blocker, caveat, event, progress
    case asked, chose, approved, limited, ruledOut, corrected, answered
    case gap, count, waiting, settled
    case note

    init(word: String?) {
        switch word ?? "" {
        case "status": self = .status
        case "decision": self = .decision
        case "result": self = .result
        case "change": self = .change
        case "milestone": self = .milestone
        case "blocker": self = .blocker
        case "caveat": self = .caveat
        case "event": self = .event
        case "progress": self = .progress
        case "asked": self = .asked
        case "chose": self = .chose
        case "approved": self = .approved
        case "limited": self = .limited
        case "ruled_out": self = .ruledOut
        case "corrected": self = .corrected
        case "answered": self = .answered
        case "gap": self = .gap
        case "count": self = .count
        case "waiting": self = .waiting
        case "settled": self = .settled
        default: self = .note
        }
    }
}

/// Where a card stands against the reader's mark. An unknown word reads as `unmarked`.
public enum InsightAge: Sendable, Equatable {
    case new, before, unmarked

    init(word: String?) {
        switch word ?? "" {
        case "new": self = .new
        case "before": self = .before
        default: self = .unmarked
        }
    }
}

/// What a card was built from. An unknown word reads as `unknown`, which has no
/// sources to open.
public enum InsightSource: Sendable, Equatable {
    case brief, fact, claim, answer, quote, gap, harness, unknown

    init(word: String?) {
        switch word ?? "" {
        case "brief": self = .brief
        case "fact": self = .fact
        case "claim": self = .claim
        case "answer": self = .answer
        case "quote": self = .quote
        case "gap": self = .gap
        case "harness": self = .harness
        default: self = .unknown
        }
    }

    /// Whether the daemon can be asked for records behind a card of this source.
    public var hasSources: Bool {
        switch self {
        case .brief, .fact, .claim, .answer, .quote: return true
        case .gap, .harness, .unknown: return false
        }
    }
}

/// The reader's own judgement of a card.
public enum InsightMarkKind: Sendable, Equatable {
    case useful, noise, wrong

    init?(word: String?) {
        switch word ?? "" {
        case "useful": self = .useful
        case "noise": self = .noise
        case "wrong": self = .wrong
        default: return nil
        }
    }
}

/// What wrote a record or a quote. An unknown word reads as `unknown`, which is
/// drawn as "Another source".
public enum InsightRole: Sendable, Equatable {
    case person, agent, subagent, tool, attachment, harness, unknown

    init(word: String?) {
        switch word ?? "" {
        case "person": self = .person
        case "agent": self = .agent
        case "subagent": self = .subagent
        case "tool": self = .tool
        case "attachment": self = .attachment
        case "harness": self = .harness
        default: self = .unknown
        }
    }
}

// MARK: Places and marks

/// A session's identity, which the daemon chose and no person reads. A page uses it
/// to tell sessions apart and never draws it.
public struct InsightSessionID: Sendable, Hashable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// A place in a session's records: a sequence number and when it was written.
public struct InsightPlace: Sendable, Equatable {
    public let seq: Int
    public let at: Int

    init?(_ value: JSONValue?) {
        guard let value, let seq = value["seq"]?.natural, let at = value["at"]?.natural else { return nil }
        self.seq = seq
        self.at = at
    }
}

/// A reader's place in a session: how far they have caught up. `mark_to` is the
/// place a press of "Mark all caught up" would move to, and it is echoed exactly.
/// `brief` below 1 is damage.
public struct InsightMark: Sendable, Equatable {
    public let seq: Int
    public let brief: Int
    public let at: Int

    init?(_ value: JSONValue?) {
        guard let value, let seq = value["seq"]?.natural, let brief = value["brief"]?.natural, brief >= 1,
              let at = value["at"]?.natural
        else { return nil }
        self.seq = seq
        self.brief = brief
        self.at = at
    }
}

/// Whether a value that is present and not null could not be read, which is damage.
/// A missing or null value is not.
private func isDamaged<Read>(_ raw: JSONValue?, _ read: Read?) -> Bool {
    guard let raw, raw != .null else { return false }
    return read == nil
}

// MARK: Heads

/// One session's head from `sessions.insight_heads`.
public struct InsightHead: Sendable, Equatable {
    public let session: InsightSessionID
    public let status: InsightStatus
    public let coversTo: InsightPlace?
    /// How many records are newer than the Insights cover, or nil when unreadable.
    public let newerRecords: Int?
    public let newer: InsightNewer
    public let mark: InsightMark?
    /// How many cards are new since the mark, or nil when missing or unreadable.
    public let newCards: Int?
    public let newestCardAt: Int?
    public let openRows: Int?
    public let mayWait: InsightMayWait
    public let gaps: Int?

    /// True when the reply held a second head for this session. The first is used,
    /// its counts are not trusted, and the session is never "Nothing new" or marked.
    public internal(set) var isRepeated = false

    /// Says that a second head for this session was seen. The reader calls it for two
    /// heads in one reply, and the board calls it for two heads that arrive in
    /// different replies, so a repeat means the same thing wherever it is found.
    public mutating func markRepeated() {
        isRepeated = true
    }

    /// Whether the session's saved copy can hold cards. A copy that is `off`, `failed`
    /// or `too_large` holds none by the catalogue's own rule, and a session that was not
    /// read has no copy, so asking for the cards of those costs a read and finds nothing.
    /// A repeated head says nothing it can be trusted on, so its cards are asked for.
    public var mayHaveCards: Bool {
        if isRepeated { return true }
        switch status {
        case .current, .behind, .working, .noRoute, .consent, .budget, .limit: return true
        case .off, .failed, .tooLarge, .notRead: return false
        }
    }

    init?(_ value: JSONValue) {
        guard let session = value["session"]?.string else { return nil }
        self.session = InsightSessionID(session)
        status = InsightStatus(word: value["status"]?.string)
        coversTo = InsightPlace(value["covers_to"])
        newerRecords = value["newer_records"]?.natural
        newer = InsightNewer(word: value["newer"]?.string)
        mark = InsightMark(value["mark"])
        newCards = value["new_cards"]?.natural
        newestCardAt = value["newest_card_at"]?.natural
        openRows = value["open_rows"]?.natural
        mayWait = InsightMayWait(word: value["may_wait"]?.string)
        gaps = value["gaps"]?.natural
    }
}

/// What `sessions.insight_heads` held that could be read.
public struct InsightHeadsRead: Sendable, Equatable {
    public let heads: [InsightHead]
    /// How many heads were dropped because they could not be read, or were a
    /// session's second.
    public let skipped: Int
}

// MARK: Cards

/// Who wrote a quote. Only `reader` is ever drawn as "you". The principal tells
/// people apart and is never drawn.
public struct InsightBy: Sendable, Equatable {
    public enum From: Sendable, Equatable { case reader, other }

    /// Which of several people of one name this is, "1 of 2".
    public struct Same: Sendable, Equatable {
        public let number: Int
        public let of: Int
    }

    public let from: From
    public let role: InsightRole
    public let principal: String?
    public let name: String?
    public let same: Same?
}

/// Which texts of a card the daemon cut short.
public struct InsightClipped: Sendable, Equatable {
    /// The quote was cut (`quote_text`).
    public let quote: Bool
    /// Any other text was cut, named or not.
    public let text: Bool
}

/// What a row left out of its cards, by group. `by` is nil except in `people`.
public struct InsightLeft: Sendable, Equatable {
    public let group: InsightGroup
    public let by: InsightBy?
    public let cards: Int
    /// How many of the cards left out were open problems, at most `cards`.
    public let open: Int
}

/// One card.
public struct InsightCard: Sendable, Equatable {
    /// The daemon's identity for the card, unique within its row. Another row can
    /// use the same one, so a card is named by its session and its identity.
    public let id: String
    public let group: InsightGroup
    public let kind: InsightKind
    /// The sequence number of the record the card was written from. A press of "Mark
    /// caught up" reaches a card only when this is at or below the row's `mark_to.seq`.
    /// Nil when the daemon sent none.
    public let seq: Int?
    public let at: Int?
    public let age: InsightAge
    public let source: InsightSource
    /// Model text, except on a card from a `quote` source, whose text is not drawn.
    public let text: String
    public let quote: String?
    public let by: InsightBy?
    /// Changed only by `InsightRow.settingMark`, after the daemon saved the reader's mark.
    public internal(set) var myMark: InsightMarkKind?
    public let clipped: InsightClipped

    /// A card with no valid identity or no text field is no card, and neither is one
    /// whose `group`, `kind`, `source` or `age` is missing or not a string, or whose
    /// `by` is present and cannot be read. An unknown word is not damage: it reads as
    /// the value 135 names for it.
    init?(_ value: JSONValue) {
        guard let id = value["id"]?.string, InsightsFeedReader.isCardID(id), let text = value["text"]?.string else { return nil }
        guard let group = value["group"]?.string, let kind = value["kind"]?.string, let age = value["age"]?.string,
              let source = value["source"]?.string
        else { return nil }
        let by = InsightsFeedReader.readBy(value["by"])
        guard !by.isDamaged else { return nil }
        self.id = id
        self.text = text
        self.by = by.by
        self.group = InsightGroup(word: group)
        self.kind = InsightKind(word: kind)
        seq = value["seq"]?.natural
        at = value["at"]?.natural
        self.age = InsightAge(word: age)
        self.source = InsightSource(word: source)
        quote = value["quote"]?.string
        myMark = InsightMarkKind(word: value["my_mark"]?.string)
        clipped = InsightsFeedReader.readClipped(value["clipped"])
    }
}

/// One session's row from `sessions.insight_cards`.
public struct InsightRow: Sendable, Equatable {
    public let session: InsightSessionID
    public let status: InsightStatus
    /// The daemon's name for the view the cards were built for, echoed with a mark.
    /// Nil when it is missing or empty, and one is never made up.
    public let view: String?
    public let coversTo: InsightPlace?
    public let mark: InsightMark?
    public let markTo: InsightMark?
    /// The daemon said the reader's stored mark is of this session's earlier lineage
    /// (`mark_reset: "rewind"`), so "Not caught up yet" has a reason. Any other word, or
    /// none, is false: the member is an open set.
    public let isRewound: Bool
    public internal(set) var cards: [InsightCard]
    public let left: [InsightLeft]

    /// False when a card, a `left` entry, a list, a mark, the `view` or a repeated
    /// card id could not be used, or when the reply held a second row for this
    /// session. An incomplete row says so and cannot be marked caught up.
    public internal(set) var isComplete: Bool

    /// Says that the row cannot be trusted to be whole. The reader calls it for a
    /// second row in one reply, and the board calls it for rows that arrive in
    /// different replies.
    public mutating func markIncomplete() {
        isComplete = false
    }

    init?(_ value: JSONValue) {
        guard let session = value["session"]?.string else { return nil }
        self.session = InsightSessionID(session)
        let status = InsightStatus(word: value["status"]?.string)
        self.status = status
        coversTo = InsightPlace(value["covers_to"])
        mark = InsightMark(value["mark"])
        markTo = InsightMark(value["mark_to"])
        isRewound = value["mark_reset"]?.string == "rewind"

        // A mark that is present and unreadable is damage, and it would otherwise
        // read as "not caught up". A null or missing one is not.
        var complete = !isDamaged(value["mark"], mark) && !isDamaged(value["mark_to"], markTo)
        if let word = value["view"]?.string, !word.isEmpty { view = word } else { view = nil; complete = false }

        // A row of `not_read` has no cards by 135's table, which is a rule and not damage.
        var cards: [InsightCard] = []
        var left: [InsightLeft] = []
        if status != .notRead {
            var seen: Set<String> = []
            if let list = value["cards"]?.array {
                for item in list {
                    if let card = InsightCard(item), seen.insert(card.id).inserted { cards.append(card) } else { complete = false }
                }
            } else {
                complete = false
            }
            if let list = value["left"]?.array {
                for item in list {
                    if let entry = InsightsFeedReader.readLeft(item) { left.append(entry) } else { complete = false }
                }
            } else {
                complete = false
            }
        }
        self.cards = cards
        self.left = left
        isComplete = complete
    }
}

extension InsightRow {
    /// This row with the reader's mark on one card changed, once the daemon has
    /// saved the mark. `nil` is a cleared mark. A card the row does not hold leaves it
    /// as it was, since the daemon's own answer then refers to a view that moved.
    public func settingMark(_ kind: InsightMarkKind?, onCard id: String) -> InsightRow {
        var next = self
        guard let index = next.cards.firstIndex(where: { $0.id == id }) else { return self }
        next.cards[index].myMark = kind
        return next
    }
}

/// What `sessions.insight_cards` held that could be read.
public struct InsightCardsRead: Sendable, Equatable {
    public let rows: [InsightRow]
    /// How many rows were dropped because they could not be read, or were a
    /// session's second.
    public let skipped: Int
}

// MARK: Sources

/// One record a card rests on, from `insights.source`.
public struct InsightSourceRecord: Sendable, Equatable {
    public let entry: String
    public let at: Int?
    public let by: InsightRole
    public let name: String?
    public let text: String
    /// True unless the daemon said `no`, so an unknown word is read as cut.
    public let isClipped: Bool

    init?(_ value: JSONValue) {
        guard let entry = value["entry"]?.string, let text = value["text"]?.string else { return nil }
        self.entry = entry
        self.text = text
        at = value["at"]?.natural
        by = InsightRole(word: value["by"]?.string)
        name = value["name"]?.string
        isClipped = value["clipped"]?.string != "no"
    }
}

/// The records of one card that could be read.
public struct InsightSourcesRead: Sendable, Equatable {
    public let records: [InsightSourceRecord]
    public let skipped: Int
}

// MARK: The readers

public enum InsightsFeedReader {
    /// Reads the reply of `sessions.insight_heads`: `{heads: [...]}`. A second head
    /// for one session is damage: the first is kept and marked as repeated.
    public static func heads(_ body: JSONValue) -> InsightHeadsRead {
        let list = body["heads"]?.array ?? []
        var heads: [InsightHead] = []
        var index: [InsightSessionID: Int] = [:]
        for item in list {
            guard let head = InsightHead(item) else { continue }
            if let first = index[head.session] {
                heads[first].markRepeated()
            } else {
                index[head.session] = heads.count
                heads.append(head)
            }
        }
        return InsightHeadsRead(heads: heads, skipped: list.count - heads.count)
    }

    /// Reads the reply of `sessions.insight_cards`. The top-level list is named
    /// `rows`, which is part of draft 2 and so is named only here. A second row for
    /// one session is damage: the first is kept and marked incomplete.
    public static func cards(_ body: JSONValue) -> InsightCardsRead {
        let list = body["rows"]?.array ?? []
        var rows: [InsightRow] = []
        var index: [InsightSessionID: Int] = [:]
        for item in list {
            guard let row = InsightRow(item) else { continue }
            if let first = index[row.session] {
                rows[first].markIncomplete()
            } else {
                index[row.session] = rows.count
                rows.append(row)
            }
        }
        return InsightCardsRead(rows: rows, skipped: list.count - rows.count)
    }

    /// Reads the `records` of one `insights.source` answer.
    public static func sourceRecords(_ records: JSONValue?) -> InsightSourcesRead {
        let list = records?.array ?? []
        let read = list.compactMap(InsightSourceRecord.init)
        return InsightSourcesRead(records: read, skipped: list.count - read.count)
    }

    /// Whether a card id is 1 to 64 ASCII letters, digits, `.`, `:` or `-`. Any other
    /// id makes a damaged card. An id is an identity and is never drawn.
    static func isCardID(_ id: String) -> Bool {
        guard (1...64).contains(id.utf8.count) else { return false }
        return id.utf8.allSatisfy { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2E, 0x3A, 0x2D: return true
            default: return false
            }
        }
    }

    /// Who wrote a quote, under rule 1 of 135's addendum of 2026-12-01. A card's `by`
    /// is null or `{from, role, principal, name, same}`. An unknown `from` is `other`
    /// and an unknown role is `unknown`. A value that is present, not null and not an
    /// object with a text `from` and a text `role` is damage. An empty `principal` is
    /// no principal.
    static func readBy(_ value: JSONValue?) -> (by: InsightBy?, isDamaged: Bool) {
        guard let value, value != .null else { return (nil, false) }
        guard value.members != nil, let from = value["from"]?.string, let role = value["role"]?.string else {
            return (nil, true)
        }
        var same: InsightBy.Same?
        if let number = value["same"]?["number"]?.natural, let of = value["same"]?["of"]?.natural {
            same = InsightBy.Same(number: number, of: of)
        }
        let by = InsightBy(
            from: from == "reader" ? .reader : .other,
            role: InsightRole(word: role),
            principal: value["principal"]?.string.flatMap { $0.isEmpty ? nil : $0 },
            name: value["name"]?.string,
            same: same
        )
        return (by, false)
    }

    /// DRAFT 2 of the three shapes 135 does not fix yet: the cards a row left out. An
    /// entry is `{group, by, cards, open}`. `open` above `cards` is damage, and so is a
    /// `group` that is missing or not a string. An unknown group word is not damage.
    static func readLeft(_ value: JSONValue) -> InsightLeft? {
        guard let group = value["group"]?.string, let cards = value["cards"]?.natural, let open = value["open"]?.natural,
              open <= cards
        else { return nil }
        let by = readBy(value["by"])
        guard !by.isDamaged else { return nil }
        return InsightLeft(group: InsightGroup(word: group), by: by.by, cards: cards, open: open)
    }

    /// DRAFT 3 of the three shapes 135 does not fix yet: the names of the texts the
    /// daemon cut short. `quote_text` is the quote. Any other name, known
    /// (`line_text`, `open_text`, `open_why`, `claim_text`, `proposal_text`,
    /// `question_text`, `answer_text`) or not, is the card's text.
    static func readClipped(_ value: JSONValue?) -> InsightClipped {
        let names = (value?.array ?? []).compactMap(\.string)
        return InsightClipped(quote: names.contains("quote_text"), text: names.contains { $0 != "quote_text" })
    }
}
