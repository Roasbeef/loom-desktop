import Foundation

// What the daemon says a session's Insights hold, as the Insights feed reads it
// (loom protocol-change/135). Three reads carry it: `sessions.insight_heads` (one
// head per session: how far its Insights cover and how many cards are new),
// `sessions.insight_cards` (the cards of each session, in groups) and
// `insights.source` (the records one card rests on). The commands themselves are
// not wired here; this file is the typed values and the decoders.
//
// Every decoder here is total. A field that is missing, null or of the wrong type
// reads as absent, a number that is negative, fractional or too large for a
// 64-bit integer reads as absent, and an unknown word reads as the value the
// protocol names for it. One card, one row or one head that cannot be read costs
// only itself, and the row that lost a card says so (`isComplete`), so a person is
// never told a row is whole when part of it was dropped. Text a session wrote
// travels as a plain `String` that a view draws with `Text(verbatim:)`. Nothing
// here is parsed as markup.
//
// ## Flow
//
// `InsightsFeedReader.heads`, `cards` and `sourceRecords` each take one reply and
// return what they could read. The rule that orders and words the page is
// `MissionKit.InsightsRule`.
//
// ## Drafts
//
// Two shapes are not fixed by 135 yet and are read by one small function each, so
// that a change to either is a change to one place: who wrote a quote
// (`InsightsFeedReader.readBy`) and the cards a row left out
// (`InsightsFeedReader.readLeft`, with the name of the top-level list).

// MARK: Words the protocol fixes

/// How far a session's Insights are from the session. An unknown word reads as
/// `notRead`, and its row then holds no cards.
public enum InsightStatus: Sendable, Equatable {
    case current, behind, failed, off, notRead

    init(word: String?) {
        switch word ?? "" {
        case "current": self = .current
        case "behind": self = .behind
        case "failed": self = .failed
        case "off": self = .off
        default: self = .notRead
        }
    }

    /// Whether the Insights cover the session, which is what a person reads a card from.
    public var covers: Bool {
        switch self {
        case .current, .behind, .failed: return true
        case .off, .notRead: return false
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

/// What a card is. An unknown word reads as `note`.
public enum InsightKind: Sendable, Equatable {
    case status, milestone, caveat, blocker, decision, change
    case limited, asked, approved, ruledOut, answered
    case waiting, gap, count, note

    init(word: String?) {
        switch word ?? "" {
        case "status": self = .status
        case "milestone": self = .milestone
        case "caveat": self = .caveat
        case "blocker": self = .blocker
        case "decision": self = .decision
        case "change": self = .change
        case "limited": self = .limited
        case "asked": self = .asked
        case "approved": self = .approved
        case "ruled_out": self = .ruledOut
        case "answered": self = .answered
        case "waiting": self = .waiting
        case "gap": self = .gap
        case "count": self = .count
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
public struct InsightMark: Sendable, Equatable {
    public let seq: Int
    public let brief: Int
    public let at: Int

    public init(seq: Int, brief: Int, at: Int) {
        self.seq = seq
        self.brief = brief
        self.at = at
    }

    init?(_ value: JSONValue?) {
        guard let value, let seq = value["seq"]?.natural, let brief = value["brief"]?.natural,
              let at = value["at"]?.natural
        else { return nil }
        self.init(seq: seq, brief: brief, at: at)
    }
}

// MARK: Heads

/// One session's head from `sessions.insight_heads`.
public struct InsightHead: Sendable, Equatable {
    public let session: String
    public let status: InsightStatus
    public let coversTo: InsightPlace?
    /// How many records are newer than the Insights cover, or nil when unreadable.
    public let newerRecords: Int?
    public let newer: InsightNewer
    public let mark: InsightMark?
    /// How many cards are new since the mark. Nil with no mark, which is not zero.
    public let newCards: Int?
    public let newestCardAt: Int?
    public let openRows: Int?
    public let mayWait: InsightMayWait
    public let gaps: Int?

    init?(_ value: JSONValue) {
        guard let session = value["session"]?.string else { return nil }
        self.session = session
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
    /// How many heads were dropped because they could not be read.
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

/// What a row left out of its cards, by group. `principal` is nil except in `people`.
public struct InsightLeft: Sendable, Equatable {
    public let group: InsightGroup
    public let principal: String?
    public let cards: Int
    /// How many of the cards left out were open problems.
    public let open: Int
}

/// One card.
public struct InsightCard: Sendable, Equatable {
    /// The daemon's identity for the card, unique within its row. Another row can
    /// use the same one, so a card is named by its session and its identity.
    public let id: String
    public let group: InsightGroup
    public let kind: InsightKind
    public let seq: Int?
    public let at: Int?
    public let age: InsightAge
    public let source: InsightSource
    /// Model text, except on a card from a `quote` source, whose text is not drawn.
    public let text: String
    public let quote: String?
    public let by: InsightBy?
    public let refs: [String]
    public let myMark: InsightMarkKind?
    /// The names of the texts the daemon cut short.
    public let clipped: [String]

    /// A card with no identity or no text field is no card.
    init?(_ value: JSONValue) {
        guard let id = value["id"]?.string, let text = value["text"]?.string else { return nil }
        self.id = id
        self.text = text
        group = InsightGroup(word: value["group"]?.string)
        kind = InsightKind(word: value["kind"]?.string)
        seq = value["seq"]?.natural
        at = value["at"]?.natural
        age = InsightAge(word: value["age"]?.string)
        source = InsightSource(word: value["source"]?.string)
        quote = value["quote"]?.string
        by = InsightsFeedReader.readBy(value["by"])
        refs = (value["refs"]?.array ?? []).compactMap(\.string)
        myMark = InsightMarkKind(word: value["my_mark"]?.string)
        clipped = (value["clipped"]?.array ?? []).compactMap(\.string)
    }
}

/// One session's row from `sessions.insight_cards`.
public struct InsightRow: Sendable, Equatable {
    public let session: String
    public let status: InsightStatus
    /// The daemon's name for the view the cards were built for, echoed with a mark.
    public let view: String
    public let coversTo: InsightPlace?
    public let mark: InsightMark?
    public let markTo: InsightMark?
    public let cards: [InsightCard]
    public let left: [InsightLeft]
    /// False when a card, a `left` entry, a mark or the lists themselves could not be
    /// read. An incomplete row says so and cannot be marked caught up.
    public let isComplete: Bool

    init?(_ value: JSONValue) {
        guard let session = value["session"]?.string else { return nil }
        self.session = session
        let status = InsightStatus(word: value["status"]?.string)
        self.status = status
        view = value["view"]?.string ?? ""
        coversTo = InsightPlace(value["covers_to"])
        mark = InsightMark(value["mark"])
        markTo = InsightMark(value["mark_to"])

        // A mark that is present and unreadable is damage, and it would otherwise
        // read as "not caught up".
        var complete = !(Self.isDamaged(value["mark"], read: mark) || Self.isDamaged(value["mark_to"], read: markTo))

        // A row of an unknown status has no cards by the protocol's table, which is
        // a rule and not damage.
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

    private static func isDamaged(_ raw: JSONValue?, read: InsightMark?) -> Bool {
        guard let raw, raw != .null else { return false }
        return read == nil
    }
}

/// What `sessions.insight_cards` held that could be read.
public struct InsightCardsRead: Sendable, Equatable {
    public let rows: [InsightRow]
    /// How many rows were dropped because they could not be read.
    public let skipped: Int
}

// MARK: Sources

/// One record a card rests on, from `insights.source`.
public struct InsightSourceRecord: Sendable, Equatable {
    public let entry: String
    public let seq: Int?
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
        seq = value["seq"]?.natural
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
    /// Reads the reply of `sessions.insight_heads`: `{heads: [...]}`.
    public static func heads(_ body: JSONValue) -> InsightHeadsRead {
        let list = body["heads"]?.array ?? []
        let heads = list.compactMap(InsightHead.init)
        return InsightHeadsRead(heads: heads, skipped: list.count - heads.count)
    }

    /// Reads the reply of `sessions.insight_cards`. The top-level list is named
    /// `rows`, which is part of draft 2 and so is named only here.
    public static func cards(_ body: JSONValue) -> InsightCardsRead {
        let list = body["rows"]?.array ?? []
        let rows = list.compactMap(InsightRow.init)
        return InsightCardsRead(rows: rows, skipped: list.count - rows.count)
    }

    /// Reads the `records` of one `insights.source` answer.
    public static func sourceRecords(_ records: JSONValue?) -> InsightSourcesRead {
        let list = records?.array ?? []
        let read = list.compactMap(InsightSourceRecord.init)
        return InsightSourcesRead(records: read, skipped: list.count - read.count)
    }

    /// DRAFT 1 of the two shapes 135 does not fix yet: who wrote a quote. A card's
    /// `by` is null or `{from, role, principal, name, same}`. An unknown `from` is
    /// `other` and an unknown role is `unknown`.
    static func readBy(_ value: JSONValue?) -> InsightBy? {
        guard let value, value.members != nil else { return nil }
        var same: InsightBy.Same?
        if let number = value["same"]?["number"]?.natural, let of = value["same"]?["of"]?.natural {
            same = InsightBy.Same(number: number, of: of)
        }
        return InsightBy(
            from: value["from"]?.string == "reader" ? .reader : .other,
            role: InsightRole(word: value["role"]?.string),
            principal: value["principal"]?.string,
            name: value["name"]?.string,
            same: same
        )
    }

    /// DRAFT 2 of the two shapes 135 does not fix yet: the cards a row left out. An
    /// entry is `{group, principal, cards, open}`.
    static func readLeft(_ value: JSONValue) -> InsightLeft? {
        guard let cards = value["cards"]?.natural, let open = value["open"]?.natural else { return nil }
        return InsightLeft(
            group: InsightGroup(word: value["group"]?.string),
            principal: value["principal"]?.string,
            cards: cards,
            open: open
        )
    }
}
