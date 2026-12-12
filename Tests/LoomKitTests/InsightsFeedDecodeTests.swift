import Foundation
import XCTest
@testable import LoomKit

/// The Insights feed decoders (loom protocol-change/135 and the contract, version 6).
/// Every decoder is total: damage costs only the card, row or head that holds it, and
/// a row that lost part of itself says so. The fixtures are the contract sample's own
/// JSON (`InsightsSampleJSON`) and small replies written for one damage each.
final class InsightsFeedDecodeTests: XCTestCase {
    // MARK: The words the protocol fixes

    /// The eleven statuses of 135, and the unknown word, which reads as `notRead`.
    /// Contract lines 47-48 and 58-59.
    func testStatusWordsReadAsTheirCases() {
        let table: [(String, InsightStatus)] = [
            ("current", .current), ("behind", .behind), ("working", .working), ("off", .off), ("no_route", .noRoute),
            ("consent", .consent), ("budget", .budget), ("limit", .limit), ("failed", .failed), ("too_large", .tooLarge),
            ("not_read", .notRead),
        ]
        for (word, status) in table {
            XCTAssertEqual(InsightStatus(word: word), status, word)
        }

        // An unknown word, an empty one and no word at all are all "not read".
        XCTAssertEqual(InsightStatus(word: "a-later-status"), .notRead)
        XCTAssertEqual(InsightStatus(word: ""), .notRead)
        XCTAssertEqual(InsightStatus(word: nil), .notRead)
    }

    /// The nineteen kinds of 135, the twentieth that its addendum adds (`settled`),
    /// and the unknown word, which reads as `note`.
    /// Contract lines 50-52 and 103-108.
    func testKindWordsReadAsTheirCases() {
        let table: [(String, InsightKind)] = [
            ("status", .status), ("decision", .decision), ("result", .result), ("change", .change),
            ("milestone", .milestone), ("blocker", .blocker), ("caveat", .caveat), ("event", .event),
            ("progress", .progress), ("asked", .asked), ("chose", .chose), ("approved", .approved),
            ("limited", .limited), ("ruled_out", .ruledOut), ("corrected", .corrected), ("answered", .answered),
            ("gap", .gap), ("count", .count), ("waiting", .waiting),
        ]
        XCTAssertEqual(table.count, 19)
        for (word, kind) in table {
            XCTAssertEqual(InsightKind(word: word), kind, word)
        }

        // "settled" is the twentieth kind (135's addendum, rule 4), and no longer a note.
        XCTAssertEqual(InsightKind(word: "settled"), .settled)
        XCTAssertEqual(InsightKind(word: "a-later-kind"), .note)
    }

    // MARK: The sample

    /// The whole sample reads without loss: ten heads, five rows, and every card the
    /// sample holds, including the card of a later daemon, which reads as the values
    /// the protocol names for an unknown word. Contract lines 55-61 and 368-369.
    func testSampleDecodesWhole() throws {
        let heads = try InsightsSample.sampleHeads()
        XCTAssertEqual(heads.heads.count, 10)
        XCTAssertEqual(heads.skipped, 0)
        XCTAssertFalse(heads.heads.contains { $0.isRepeated })

        let rows = try InsightsSample.sampleRows()
        XCTAssertEqual(rows.rows.count, 5)
        XCTAssertEqual(rows.skipped, 0)
        XCTAssertTrue(rows.rows.allSatisfy(\.isComplete))
        XCTAssertEqual(rows.rows.map { $0.cards.count }, [9, 4, 6, 5, 3])

        // The card of a later daemon has a group, a kind, an age and a source that no
        // version of the contract names.
        let parser = try XCTUnwrap(rows.rows.first { $0.session == InsightsSample.id("s-parser") })
        let later = try XCTUnwrap(parser.cards.first { $0.id == "x9" })
        XCTAssertEqual(later.group, .other)
        XCTAssertEqual(later.kind, .note)
        XCTAssertEqual(later.age, .unmarked)
        XCTAssertEqual(later.source, .unknown)
        XCTAssertFalse(later.source.hasSources)

        // The text of a card that holds markup is the text, byte for byte. It is drawn
        // as plain text, so nothing here may change it.
        let markup = try XCTUnwrap(parser.cards.first { $0.id == "b1795529160000.r0" })
        XCTAssertEqual(
            markup.text,
            #"<img src=x onerror=alert(1)> **This must be drawn as plain text**, [not a link](https://example.com)."#
        )
    }

    /// The records one card rests on read from the `records` of `insights.source`.
    /// Fixture: the sample's source answer for `f60` of `s-gateway`.
    func testSampleSourceRecordsRead() throws {
        let read = InsightsFeedReader.sourceRecords(try InsightsSample.json(InsightsSampleJSON.sourcesOfGatewayF60))
        XCTAssertEqual(read.records.count, 1)
        XCTAssertEqual(read.skipped, 0)
        let record = try XCTUnwrap(read.records.first)
        XCTAssertEqual(record.by, .agent)
        XCTAssertFalse(record.isClipped)
        XCTAssertEqual(record.text, "the scripted provider returns 429 twice, then succeeds")
    }

    // MARK: Damage costs only itself

    /// A card of the damaged kinds the contract names. `kind` is a member of the card
    /// object and is left out to make a card with none.
    private func card(_ id: String, kind: String = #""kind":"result","#, by: String = "null") -> String {
        #"{"id":"\#(id)","group":"results",\#(kind)"at":1,"age":"new","source":"brief","text":"x","quote":null,"by":\#(by),"my_mark":null,"clipped":[]}"#
    }

    private var good: String { card("good") }

    /// A row of one session. `cards` and `view` are left out when nil.
    private func row(
        _ session: String = "s-t", status: String = "current", view: String? = "v1", mark: String = "null",
        cards: [String]? = nil, left: String = "[]"
    ) -> String {
        var members = [#""session":"\#(session)""#, #""status":"\#(status)""#, #""mark":\#(mark)"#, #""left":\#(left)"#]
        if let view { members.append(#""view":"\#(view)""#) }
        if let cards { members.append(#""cards":[\#(cards.joined(separator: ","))]"#) }
        return "{" + members.joined(separator: ",") + "}"
    }

    /// Reads one damaged row beside a good row of another session, and says that the
    /// good row was read whole. The damaged row is returned for the test to check.
    private func readBesideNeighbour(_ damaged: String) throws -> InsightRow {
        let read = try InsightsSample.rowsRead(damaged, row("s-neighbour", cards: [good]))
        XCTAssertEqual(read.rows.count, 2)
        XCTAssertEqual(read.skipped, 0)
        let neighbour = try XCTUnwrap(read.rows.first { $0.session == InsightsSample.id("s-neighbour") })
        XCTAssertTrue(neighbour.isComplete)
        XCTAssertEqual(neighbour.cards.map(\.id), ["good"])
        return try XCTUnwrap(read.rows.first { $0.session == InsightsSample.id("s-t") })
    }

    /// The control: a row with nothing wrong with it is complete, so that a row that
    /// reads incomplete below is incomplete for the damage and for no other reason.
    func testARowWithNoDamageIsComplete() throws {
        let whole = try readBesideNeighbour(row(cards: [good]))
        XCTAssertTrue(whole.isComplete)
        XCTAssertEqual(whole.cards.map(\.id), ["good"])
    }

    /// A card with no kind is no card, and its neighbour is still read.
    func testACardWithNoKindCostsOnlyItself() throws {
        let damaged = try readBesideNeighbour(row(cards: [good, card("nokind", kind: "")]))
        XCTAssertEqual(damaged.cards.map(\.id), ["good"])
        XCTAssertFalse(damaged.isComplete)
    }

    /// A card id of 65 characters, or one that holds "/", is damage. The limit is 64.
    func testACardIdOutOfRangeCostsOnlyItself() throws {
        let long = try readBesideNeighbour(row(cards: [good, card(String(repeating: "a", count: 65))]))
        XCTAssertEqual(long.cards.map(\.id), ["good"])
        XCTAssertFalse(long.isComplete)

        let slash = try readBesideNeighbour(row(cards: [good, card("a/b")]))
        XCTAssertEqual(slash.cards.map(\.id), ["good"])
        XCTAssertFalse(slash.isComplete)

        // An id of exactly 64 characters is not damage.
        let edge = try readBesideNeighbour(row(cards: [good, card(String(repeating: "a", count: 64))]))
        XCTAssertEqual(edge.cards.count, 2)
        XCTAssertTrue(edge.isComplete)
    }

    /// A `by` that is present and is not an object is damage to its card.
    func testAByThatIsNotAnObjectCostsOnlyItsCard() throws {
        let damaged = try readBesideNeighbour(row(cards: [good, card("badby", by: #""x""#)]))
        XCTAssertEqual(damaged.cards.map(\.id), ["good"])
        XCTAssertFalse(damaged.isComplete)
    }

    /// A `by` that is an object with no text `from`, or no text `role`, is damage to its
    /// card (135's addendum, rule 1). The control is a `by` with both.
    func testAByWithNoTextFromOrRoleCostsOnlyItsCard() throws {
        let bys = [
            #"{"role":"person","principal":null,"name":null,"same":null}"#,
            #"{"from":"reader","principal":null,"name":null,"same":null}"#,
            #"{"from":1,"role":"person"}"#,
            #"{"from":"reader","role":null}"#,
            "{}",
        ]
        for by in bys {
            let damaged = try readBesideNeighbour(row(cards: [good, card("badby", by: by)]))
            XCTAssertEqual(damaged.cards.map(\.id), ["good"], by)
            XCTAssertFalse(damaged.isComplete, by)
        }

        let whole = try readBesideNeighbour(row(cards: [good, card("okby", by: #"{"from":"other","role":"agent"}"#)]))
        XCTAssertEqual(whole.cards.map(\.id), ["good", "okby"])
        XCTAssertTrue(whole.isComplete)
    }

    /// An empty `principal` is no principal, and so is one that is null or missing. A
    /// principal with text is kept (135's addendum, rule 1).
    func testAnEmptyPrincipalIsNoPrincipal() throws {
        let read = try readBesideNeighbour(row(cards: [
            good,
            card("empty", by: #"{"from":"other","role":"person","principal":""}"#),
            card("full", by: #"{"from":"other","role":"person","principal":"p-7"}"#),
        ]))
        XCTAssertEqual(read.cards.map(\.id), ["good", "empty", "full"])
        XCTAssertNil(read.cards[1].by?.principal)
        XCTAssertEqual(read.cards[2].by?.principal, "p-7")
    }

    /// Two cards with one id: the first is kept, and the row says it lost one.
    func testTwoCardsWithOneIdKeepOne() throws {
        let damaged = try readBesideNeighbour(row(cards: [good, good]))
        XCTAssertEqual(damaged.cards.map(\.id), ["good"])
        XCTAssertFalse(damaged.isComplete)
    }

    /// A `left` entry whose `open` is above its `cards` is damage, and the row's cards
    /// are still read.
    func testALeftEntryWithMoreOpenThanCardsCostsOnlyItself() throws {
        let damaged = try readBesideNeighbour(
            row(cards: [good], left: #"[{"group":"results","by":null,"cards":1,"open":2}]"#)
        )
        XCTAssertEqual(damaged.cards.map(\.id), ["good"])
        XCTAssertTrue(damaged.left.isEmpty)
        XCTAssertFalse(damaged.isComplete)
    }

    /// A row with no list of cards holds no cards and says it is not whole.
    func testARowWithNoCardsListIsIncomplete() throws {
        let damaged = try readBesideNeighbour(row(cards: nil))
        XCTAssertTrue(damaged.cards.isEmpty)
        XCTAssertFalse(damaged.isComplete)
    }

    /// A row with no `view`, or an empty one, has none and is incomplete. A view is
    /// never made up.
    func testARowWithNoViewIsIncompleteAndHasNone() throws {
        let empty = try readBesideNeighbour(row(view: "", cards: [good]))
        XCTAssertNil(empty.view)
        XCTAssertFalse(empty.isComplete)
        XCTAssertEqual(empty.cards.map(\.id), ["good"])

        let missing = try readBesideNeighbour(row(view: nil, cards: [good]))
        XCTAssertNil(missing.view)
        XCTAssertFalse(missing.isComplete)
        XCTAssertEqual(missing.cards.map(\.id), ["good"])
    }

    /// A mark whose `brief` is 0 is damage: the row has no mark, and says so.
    func testAMarkWithBriefZeroIsDamage() throws {
        let damaged = try readBesideNeighbour(row(mark: #"{"seq":1,"brief":0,"at":1}"#, cards: [good]))
        XCTAssertNil(damaged.mark)
        XCTAssertFalse(damaged.isComplete)
        XCTAssertEqual(damaged.cards.map(\.id), ["good"])
    }

    /// A second row for one session is dropped and counted, and the first row says it
    /// cannot be trusted to be whole.
    func testASecondRowForASessionIsDropped() throws {
        let read = try InsightsSample.rowsRead(row(cards: [good]), row(cards: [good]))
        XCTAssertEqual(read.rows.count, 1)
        XCTAssertEqual(read.skipped, 1)
        XCTAssertFalse(try XCTUnwrap(read.rows.first).isComplete)
    }

    /// A row of a status that no version names reads as "not read", and a row of that
    /// status holds no cards, whatever the daemon put in it.
    func testARowOfALaterStatusHasNoCards() throws {
        let later = try readBesideNeighbour(row(status: "a-later-status", cards: [good]))
        XCTAssertEqual(later.status, .notRead)
        XCTAssertTrue(later.cards.isEmpty)
    }

    // MARK: Heads

    /// A count that is negative, fractional or not a number is absent, and the control
    /// shows the same field read when it is a natural number.
    func testAnUnreadableNewCardsCountIsAbsent() throws {
        let read = try InsightsSample.headsRead(
            #"{"session":"h1","status":"current","new_cards":-1}"#,
            #"{"session":"h2","status":"current","new_cards":1.5}"#,
            #"{"session":"h3","status":"current","new_cards":"3"}"#,
            #"{"session":"h4","status":"current","new_cards":3}"#
        )
        XCTAssertEqual(read.heads.count, 4)
        XCTAssertEqual(read.skipped, 0)
        XCTAssertEqual(read.heads.map(\.newCards), [nil, nil, nil, 3])
    }

    /// A `may_wait` that no version names is "unknown", which is never "no".
    func testAnUnknownMayWaitIsUnknown() throws {
        let read = try InsightsSample.headsRead(#"{"session":"h1","status":"current","may_wait":"maybe"}"#)
        XCTAssertEqual(read.heads.first?.mayWait, .unknown)
    }

    /// Two heads for one session keep the first, mark it as repeated and count the other.
    func testASecondHeadForASessionIsARepeat() throws {
        let read = try InsightsSample.headsRead(
            #"{"session":"h1","status":"current","new_cards":2}"#,
            #"{"session":"h1","status":"current","new_cards":5}"#
        )
        XCTAssertEqual(read.heads.count, 1)
        XCTAssertTrue(try XCTUnwrap(read.heads.first).isRepeated)
        XCTAssertEqual(read.heads.first?.newCards, 2)
        XCTAssertEqual(read.skipped, 1)
    }

    // MARK: The author of an open problem (135's addendum of 2026-12-03)

    /// An open problem's card, as the daemon writes it once the copy records an author
    /// (loom PR 1459): the stored `author` member of the copy is not on the wire, and
    /// the card's `by` carries it, with `from` `other`, the role of the author and, for
    /// a person, the name and principal. Each `by` below is what `reply.author_by`
    /// builds for one author of `session_view/insight/fact.gleam`.
    func testAnOpenProblemsAuthorIsItsCardsBy() throws {
        let authors: [(String, String, InsightRole, String?, String?)] = [
            ("agent", #"{"from":"other","role":"agent","principal":null,"name":null,"same":null}"#, .agent, nil, nil),
            ("subagent", #"{"from":"other","role":"subagent","principal":null,"name":null,"same":null}"#, .subagent, nil, nil),
            ("tool", #"{"from":"other","role":"tool","principal":null,"name":null,"same":null}"#, .tool, nil, nil),
            ("attachment", #"{"from":"other","role":"attachment","principal":null,"name":null,"same":null}"#, .attachment, nil, nil),
            ("other", #"{"from":"other","role":"harness","principal":null,"name":null,"same":null}"#, .harness, nil, nil),
            ("person", #"{"from":"other","role":"person","principal":"p-7","name":"Ana","same":null}"#, .person, "p-7", "Ana"),
        ]
        for (name, by, role, principal, person) in authors {
            let open = #"{"id":"f41","group":"results","kind":"caveat","seq":7120,"at":1795518900000,"age":"new","source":"fact","text":"Not run live.","quote":"it passed in the stub","by":\#(by),"refs":[],"changed":"no","my_mark":null,"clipped":[]}"#
            let read = try readBesideNeighbour(row(cards: [good, open]))
            let card = try XCTUnwrap(read.cards.first { $0.id == "f41" }, name)
            XCTAssertTrue(read.isComplete, name)
            XCTAssertEqual(card.source, .fact, name)
            XCTAssertEqual(card.quote, "it passed in the stub", name)
            XCTAssertEqual(card.by?.from, .other, name)
            XCTAssertEqual(card.by?.role, role, name)
            XCTAssertEqual(card.by?.principal, principal, name)
            XCTAssertEqual(card.by?.name, person, name)
            XCTAssertNil(card.by?.same, name)
        }
    }

    /// A daemon older than the addendum sends an open problem with `by` null, which stays
    /// no author ("Another source"), and a card that holds an `author` member of its own
    /// (a member no reply names) is read as it was and the member is ignored.
    func testAnOpenProblemWithNoAuthorOrAStrayAuthorMemberReads() throws {
        let bare = #"{"id":"f1","group":"results","kind":"caveat","at":1,"age":"new","source":"fact","text":"x","quote":"q","by":null,"my_mark":null,"clipped":[]}"#
        let stray = #"{"id":"f2","group":"results","kind":"caveat","at":1,"age":"new","source":"fact","text":"x","quote":"q","by":null,"author":{"kind":"tool","tool":"bash"},"my_mark":null,"clipped":[]}"#
        let read = try readBesideNeighbour(row(cards: [good, bare, stray]))
        XCTAssertEqual(read.cards.map(\.id), ["good", "f1", "f2"])
        XCTAssertTrue(read.isComplete)
        XCTAssertNil(read.cards[1].by)
        XCTAssertNil(read.cards[2].by)
    }

    /// `mark_reset: "rewind"` says why a row has no mark. Any other word, a missing member and
    /// a member no version names are not damage: the row is read whole.
    func testMarkResetIsAnOpenSet() throws {
        func read(_ extra: String) throws -> InsightRow {
            try XCTUnwrap(InsightsSample.rowsRead(
                #"{"session":"s-t","status":"current","view":"v1","mark":null,"left":[],"cards":[]\#(extra)}"#
            ).rows.first)
        }
        XCTAssertTrue(try read(#","mark_reset":"rewind""#).isRewound)
        for extra in [#","mark_reset":"later_word""#, #","mark_reset":null"#, #","mark_reset":3"#, "", #","from_a_later_daemon":{"x":1}"#] {
            let row = try read(extra)
            XCTAssertFalse(row.isRewound, extra)
            XCTAssertTrue(row.isComplete, extra)
        }
    }
}
