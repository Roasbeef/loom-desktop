import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// The rule behind the Insights feed and the page's own state (loom
/// protocol-change/135 and the contract, version 6). The shared fixture is the
/// contract sample: ten sessions built by hand in `InsightsSample`, and the heads and
/// the card rows read by the app's own readers. Each expected value is the contract's
/// own worked answer for the sample, and the comment above a test says which lines.
final class InsightsRuleTests: XCTestCase {
    private let gateway = InsightsSample.id("s-gateway")

    private func ids(_ board: InsightsBoard) -> [String] {
        board.cards.map(\.id.rawValue)
    }

    // MARK: The order and the others

    /// Which sessions have a card, and in what order: the reader's needs, stopped, may
    /// be waiting, new cards, then the rest. The other four have none, each with its
    /// reason. Contract lines 156-160, 350-352 and 356-357.
    func testSampleOrdersTheSessionCards() throws {
        let board = try InsightsSample.board()
        XCTAssertEqual(ids(board), ["s-gateway", "s-hidden", "s-index", "s-review", "s-budget", "s-parser"])
        XCTAssertEqual(
            board.others.map { "\($0.id.rawValue): \($0.reason)" },
            ["s-docs: Nothing new", "s-play: Insights off", "s-saved: Needs not checked", "s-unread: Not read yet"]
        )
    }

    // MARK: Opening a card asks for its records

    /// A card that rests on records sends one event each time it becomes the open card, whether a person
    /// pressed it, a key opened it or a line of "Open now" revealed it, and closing it sends nothing.
    /// A card with no records behind it (a count or a gap) sends none.
    func testOpeningACardWithRecordsSendsOneEventAndClosingSendsNone() throws {
        let board = try InsightsSample.board()
        let cards = board.cards.flatMap { $0.groups + ($0.fold?.groups ?? []) }.flatMap(\.cards)
        let withRecords = try XCTUnwrap(cards.first { $0.source.hasSources })
        let ref = withRecords.ref

        let opened = InsightsPage.reduce(InsightsPageState(), .toggleCard(ref), board: board)
        XCTAssertEqual(opened.event, .cardOpened(ref))
        let closed = InsightsPage.reduce(opened.state, .toggleCard(ref), board: board)
        XCTAssertNil(closed.event)
        let again = InsightsPage.reduce(closed.state, .toggleCard(ref), board: board)
        XCTAssertEqual(again.event, .cardOpened(ref), "opening it again is a new opening")
        let revealed = InsightsPage.reduce(InsightsPageState(), .pressLine(.card(ref)), board: board)
        XCTAssertEqual(revealed.event, .cardOpened(ref))

        if let bare = cards.first(where: { !$0.source.hasSources }) {
            XCTAssertNil(InsightsPage.reduce(InsightsPageState(), .toggleCard(bare.ref), board: board).event)
        }
    }

    // MARK: The title

    /// The page counts 8 + 2 + 6 + 5 new cards, and says which session was left out
    /// of the count for want of a mark. Contract lines 161-166, 235-242 and 358-359.
    func testSampleCountsTwentyOneNew() throws {
        let board = try InsightsSample.board()
        XCTAssertEqual(board.title, "21 new since you last caught up")
        XCTAssertEqual(board.uncountedWords, "1 session was not counted because it has no mark.")
        XCTAssertNil(board.unknownWords)
        XCTAssertEqual(board.cards.map(\.pillWords), ["8 new", nil, "2 new", "6 new", "5 new", "Not marked by you yet"])

        // A filter never changes what the title counts.
        for choice in board.filterChoices {
            let outcome = InsightsPage.reduce(InsightsPageState(), .filter(choice.session), board: board)
            XCTAssertEqual(outcome.state.filter, choice.session)
            XCTAssertEqual(board.title, "21 new since you last caught up", choice.title)
        }
    }

    // MARK: Open now

    /// Nine lines are open now: three of Loom's records, one waiting card and five
    /// open problems, newest first, and one open problem the page left out. Contract
    /// lines 246-270 and 362-366.
    func testSampleOpenNowSaysNine() throws {
        let board = try InsightsSample.board()
        let open = board.openNow
        XCTAssertEqual(open.count, 9)

        XCTAssertEqual(
            open.records.map(\.text),
            ["Which retry limit should the gateway use?", "1 approval is waiting.", "The last run failed."]
        )
        XCTAssertEqual(open.records.map(\.tagWords), ["Needs you", "Needs you", "Stopped"])

        // The waiting line is the quote of the card, because the text of a waiting card
        // is never drawn.
        XCTAssertEqual(open.waiting.map(\.id), [.card(InsightsSample.ref("s-index", "f12"))])
        XCTAssertEqual(open.waiting.map(\.text), ["blocked pending the owner's approval for the write grant"])

        XCTAssertEqual(open.problems.map(\.id), [
            .card(InsightsSample.ref("s-gateway", "b1795529160000.o0")),
            .card(InsightsSample.ref("s-review", "b1795529160000.o0")),
            .card(InsightsSample.ref("s-gateway", "f60")),
            .card(InsightsSample.ref("s-parser", "f5")),
            .card(InsightsSample.ref("s-index", "f13")),
        ])
        XCTAssertEqual(open.notShown, 1)
        XCTAssertEqual(open.notShownWords, "1 open problem was left out")
        XCTAssertEqual(InsightsRule.shownLines, 3)
    }

    // MARK: Mark all caught up

    /// Five sessions would be moved, each to the place and the view the daemon sent,
    /// and the other five are left alone with a reason. Contract lines 271-290 and 360-361.
    func testSampleMarkAllSet() throws {
        let marking = try InsightsSample.board().marking
        XCTAssertEqual(marking.targets.map(\.session.rawValue), ["s-gateway", "s-index", "s-review", "s-budget", "s-parser"])
        XCTAssertTrue(marking.targets.allSatisfy { $0.view == "1.1.5.sample" })
        XCTAssertEqual(marking.targets.map { [$0.markTo.seq, $0.markTo.brief, $0.markTo.at] }, [
            [7312, 5, 1_795_529_160_000],
            [2100, 5, 1_795_528_200_000],
            [990, 5, 1_795_522_800_000],
            [450, 5, 1_795_509_600_000],
            [640, 2, 1_795_512_600_000],
        ])
        XCTAssertEqual(marking.targets.map(\.toWords), ["to Tue 14:06", "to Tue 13:50", "to Tue 12:20", "to Tue 08:40", "to Tue 09:30"])
        XCTAssertEqual(marking.targets.map(\.newerWords), [
            "at least 14 newer records stay new", "3 newer records stay new", nil, "25 newer records stay new", nil,
        ])
        XCTAssertEqual(
            marking.skipped.map { "\($0.session.rawValue): \($0.reason)" },
            [
                "s-hidden: Insights off", "s-docs: Nothing new", "s-play: Insights off", "s-saved: Needs not checked",
                "s-unread: Not read yet",
            ]
        )
        XCTAssertNil(marking.disabledWords)
    }

    // MARK: Marking a card

    /// A card has one save at a time. The press is held until the host answers, a
    /// second press and the mark keys do nothing meanwhile, and an answer of `saved`
    /// frees the card again. Contract lines 312-316, 321-324 and 329.
    func testOneSaveAtATimePerCard() throws {
        let board = try InsightsSample.board()
        let ref = InsightsSample.ref("s-gateway", "f60")
        let card = try XCTUnwrap(board.card(ref))

        let first = InsightsPage.reduce(InsightsPageState(), .mark(ref, .noise), board: board)
        XCTAssertEqual(first.event, .cardMark(InsightsCardMark(
            session: gateway, card: "f60", view: "1.1.5.sample", change: .set(.noise)
        )))
        XCTAssertEqual(first.state.saving[ref], .set(.noise))
        XCTAssertEqual(InsightsRule.mark(of: card, in: first.state), .noise)
        XCTAssertFalse(InsightsRule.controlsWork(card, in: first.state))

        // The second press, while the first waits for its answer, changes nothing.
        let second = InsightsPage.reduce(first.state, .mark(ref, .useful), board: board)
        XCTAssertEqual(second.state, first.state)
        XCTAssertNil(second.event)

        // The mark keys are dead on a card that is saving. Return still opens it.
        XCTAssertNil(InsightsRule.key(characters: "u", hasModifier: false, card: card, state: first.state))
        XCTAssertEqual(InsightsRule.key(characters: "\r", hasModifier: false, card: card, state: first.state), .toggle)

        // The host's answer frees the card, and leaves no mark of the old press behind.
        let saved = InsightsPage.reduce(first.state, .markAnswered(ref, .saved), board: board)
        XCTAssertTrue(saved.state.saving.isEmpty)
        XCTAssertTrue(saved.state.failed.isEmpty)
        XCTAssertNil(InsightsRule.mark(of: card, in: saved.state))
        XCTAssertTrue(InsightsRule.controlsWork(card, in: saved.state))

        // A second answer is for no press, so it changes nothing.
        let again = InsightsPage.reduce(saved.state, .markAnswered(ref, .failed), board: board)
        XCTAssertEqual(again.state, saved.state)
    }

    /// A failed save is said only on a card that is still on the page, because a later
    /// card can have the same id, and the next press on the card clears it. Contract
    /// lines 323-328.
    func testFailedSaveIsSaidOnlyOnACardStillThere() throws {
        let board = try InsightsSample.board()
        let ref = InsightsSample.ref("s-gateway", "f60")
        let card = try XCTUnwrap(board.card(ref))
        let saving = InsightsPage.reduce(InsightsPageState(), .mark(ref, .noise), board: board).state

        let failed = InsightsPage.reduce(saving, .markAnswered(ref, .failed), board: board)
        XCTAssertEqual(failed.state.failed, [ref])
        XCTAssertEqual(InsightsRule.failureWords(of: card, in: failed.state), "The mark was not saved.")

        // The next press on the card clears the words and sends one event.
        let pressed = InsightsPage.reduce(failed.state, .mark(ref, .wrong), board: board)
        XCTAssertTrue(pressed.state.failed.isEmpty)
        XCTAssertEqual(pressed.event, .cardMark(InsightsCardMark(
            session: gateway, card: "f60", view: "1.1.5.sample", change: .set(.wrong)
        )))

        // A failure for a card that has left the page is not said: the answer ends the
        // save and nothing more.
        let bare = try InsightsSample.board(rows: [])
        XCTAssertNil(bare.card(ref))
        let gone = InsightsPage.reduce(saving, .markAnswered(ref, .failed), board: bare)
        XCTAssertTrue(gone.state.saving.isEmpty)
        XCTAssertTrue(gone.state.failed.isEmpty)

        // New data does not end a save. The card of a rebuilt board still draws the
        // mark that is being saved.
        let rebuilt = try InsightsSample.board()
        let again = try XCTUnwrap(rebuilt.card(ref))
        XCTAssertEqual(InsightsRule.mark(of: again, in: saving), .noise)
    }

    /// Pressing the mark a card already shows clears it. Contract lines 145-146.
    func testPressingTheSetMarkClearsIt() throws {
        let board = try InsightsSample.board()
        let ref = InsightsSample.ref("s-gateway", "b1795529160000.r0")
        let card = try XCTUnwrap(board.card(ref))
        XCTAssertEqual(card.storedMark, .useful)

        let outcome = InsightsPage.reduce(InsightsPageState(), .mark(ref, .useful), board: board)
        XCTAssertEqual(outcome.event, .cardMark(InsightsCardMark(
            session: gateway, card: "b1795529160000.r0", view: "1.1.5.sample", change: .clear
        )))
        XCTAssertEqual(outcome.state.saving[ref], .clear)
        XCTAssertNil(InsightsRule.mark(of: card, in: outcome.state))
    }

    /// A gap and a count take no mark and no mark key, though they still open and
    /// close. A modifier held takes the key away from every card. Contract lines 140-145.
    func testGapsAndCountsTakeNoMark() throws {
        let board = try InsightsSample.board()
        for name in ["g2050", "h:failed"] {
            let ref = InsightsSample.ref("s-index", name)
            let card = try XCTUnwrap(board.card(ref), name)
            let outcome = InsightsPage.reduce(InsightsPageState(), .mark(ref, .useful), board: board)
            XCTAssertNil(outcome.event, name)
            XCTAssertEqual(outcome.state, InsightsPageState(), name)
            XCTAssertNil(InsightsRule.key(characters: "n", hasModifier: false, card: card, state: InsightsPageState()), name)
            XCTAssertEqual(InsightsRule.key(characters: " ", hasModifier: false, card: card, state: InsightsPageState()), .toggle, name)
        }

        let marked = try XCTUnwrap(board.card(InsightsSample.ref("s-gateway", "f60")))
        XCTAssertNil(InsightsRule.key(characters: "U", hasModifier: true, card: marked, state: InsightsPageState()))
        XCTAssertEqual(InsightsRule.key(characters: "U", hasModifier: false, card: marked, state: InsightsPageState()), .mark(.useful))
    }

    // MARK: The confirmation

    /// The list a confirmation sends is the one that was fixed when it opened, not the
    /// one the page holds when the reader presses Confirm. Contract lines 283-285 and 288-289.
    func testConfirmationListIsFixedWhenItOpens() throws {
        let board = try InsightsSample.board()
        let asked = InsightsPage.reduce(InsightsPageState(), .askToConfirm, board: board)
        XCTAssertEqual(asked.state.confirmation, board.marking)
        XCTAssertNil(asked.event)

        // New data arrives with no card loaded, and the reader confirms.
        let bare = try InsightsSample.board(rows: [])
        let confirmed = InsightsPage.reduce(asked.state, .confirm, board: bare)
        XCTAssertEqual(confirmed.event, .markAllCaughtUp(board.marking.requests))
        XCTAssertNil(confirmed.state.confirmation)

        let requests = board.marking.requests
        XCTAssertEqual(requests.map(\.session.rawValue), ["s-gateway", "s-index", "s-review", "s-budget", "s-parser"])
        XCTAssertTrue(requests.allSatisfy { $0.view == "1.1.5.sample" })
        XCTAssertEqual(requests.map { [$0.markTo.seq, $0.markTo.brief, $0.markTo.at] }, [
            [7312, 5, 1_795_529_160_000],
            [2100, 5, 1_795_528_200_000],
            [990, 5, 1_795_522_800_000],
            [450, 5, 1_795_509_600_000],
            [640, 2, 1_795_512_600_000],
        ])

        // With no row loaded no session can be marked, and the button does nothing.
        XCTAssertTrue(bare.marking.targets.isEmpty)
        let none = InsightsPage.reduce(InsightsPageState(), .askToConfirm, board: bare)
        XCTAssertNil(none.state.confirmation)
        XCTAssertNil(none.event)
        XCTAssertTrue(try XCTUnwrap(bare.marking.disabledWords).hasPrefix("No session can be marked caught up."))
    }

    // MARK: The words of a status and a kind

    /// The reason each status gives, in 135's words. Contract lines 195-200 and 47-48.
    func testStatusTableReasons() {
        let table: [(InsightStatus, String?)] = [
            (.current, nil), (.behind, nil), (.working, "Catching up"), (.off, "Insights off"),
            (.noRoute, "No summarize model is set"), (.consent, "Needs approval again"), (.budget, "Budget reached"),
            (.limit, "Size limit reached"), (.failed, "Insights could not be updated"), (.tooLarge, "Too large to show"),
            (.notRead, "Not read yet"),
        ]
        for (status, words) in table {
            XCTAssertEqual(InsightsRule.statusWords(status), words, "\(status)")
        }
    }

    /// The words on each of the nineteen kinds, on `settled`, the twentieth, and on a
    /// kind no version names. Contract
    /// lines 103-108.
    func testKindTableWords() {
        let table: [(InsightKind, String)] = [
            (.status, "Status"), (.decision, "Decision by the agent"), (.result, "Result"), (.change, "Change"),
            (.milestone, "Milestone"), (.blocker, "Blocker"), (.caveat, "Caveat"), (.event, "Event"),
            (.progress, "Progress"), (.asked, "Asked"), (.chose, "Chose"), (.approved, "Approved"),
            (.limited, "Limited"), (.ruledOut, "Ruled out"), (.corrected, "Corrected"), (.answered, "Answered"),
            (.gap, "Not summarized"), (.count, "Counted"), (.waiting, "May be waiting"), (.settled, "Settled"),
        ]
        for (kind, words) in table {
            XCTAssertEqual(InsightsRule.kindWords(kind), words, "\(kind)")
        }
        XCTAssertEqual(InsightsRule.kindWords(InsightKind(word: "settled")), "Settled")
        XCTAssertEqual(InsightsRule.kindWords(InsightKind(word: "a-later-kind")), "Note")
    }

    // MARK: Small boards

    /// A head for `s-1` with a mark and no new cards, one field at a time varied. A
    /// nil count is a member left out of the head.
    private func head(
        status: String = "current", newCards: String? = "0", openRows: String? = "0", gaps: String = "0"
    ) -> String {
        var members = [
            #""session":"s-1""#, #""status":"\#(status)""#, #""mark":\#(InsightsSample.loneMark)"#, #""may_wait":"no""#,
            #""gaps":\#(gaps)"#,
        ]
        if let newCards { members.append(#""new_cards":\#(newCards)"#) }
        if let openRows { members.append(#""open_rows":\#(openRows)"#) }
        return "{" + members.joined(separator: ",") + "}"
    }

    /// A row for `s-1` with no card, whose mark, `mark_to` and `left` the caller sets.
    private func row(
        status: String = "current", mark: String = "null", markTo: String = "null", left: String = "[]"
    ) -> String {
        #"{"session":"s-1","status":"\#(status)","view":"v","mark":\#(mark),"mark_to":\#(markTo),"cards":[],"left":\#(left)}"#
    }

    /// A repeated head is untrustworthy, so its session gets a card of its own, and
    /// the card says why. A repeat of heads that were not read is the same. Contract
    /// lines 170-181 and 215.
    func testRepeatedHeadGetsItsOwnCard() throws {
        let twice = [head(), head()]
        let board = try InsightsSample.loneBoard(heads: twice)
        XCTAssertEqual(ids(board), ["s-1"])
        let card = try XCTUnwrap(board.cards.first)
        XCTAssertEqual(card.pillWords, "New count not known")
        XCTAssertEqual(card.incompleteWords, "Some cards could not be read")
        XCTAssertTrue(card.notes.contains("Its cards are not loaded"))
        XCTAssertEqual(board.marking.skipped.map(\.reason), ["Some cards could not be read"])

        let unread = [head(status: "not_read"), head(status: "not_read")]
        XCTAssertEqual(ids(try InsightsSample.loneBoard(heads: unread)), ["s-1"])
    }

    /// A session whose count of new cards is zero but whose row left cards out and has
    /// no `mark_to` may be missing a new card that was not sent, so its count is not
    /// known, and it is never "Nothing new". Contract lines 172-175.
    func testUnsentNewCardIsNeverNothingNew() throws {
        let left = #"[{"group":"results","by":null,"cards":2,"open":0}]"#
        let board = try InsightsSample.loneBoard(
            heads: [head()], rows: [row(mark: InsightsSample.loneMark, left: left)]
        )
        XCTAssertEqual(ids(board), ["s-1"])
        XCTAssertEqual(board.cards.first?.pillWords, "New count not known")
        XCTAssertEqual(board.unknownWords, "1 session's new count is not known.")
        XCTAssertEqual(board.title, "0 new since Mon 18:00 UTC")
        XCTAssertEqual(board.marking.skipped.map(\.reason), ["It can't be marked yet"])
    }

    // MARK: The reason a session has no card

    /// The first reason that is true is the one said, in 135's order. Contract lines
    /// 195-208 and the reasons of the sample.
    func testReasonsInOrder() throws {
        func reason(_ board: InsightsBoard, line: UInt = #line) throws -> String? {
            XCTAssertTrue(board.cards.isEmpty, "a session with no card of its own", line: line)
            return board.others.first?.reason
        }

        let budgetRow = row(status: "budget")
        XCTAssertEqual(try reason(InsightsSample.loneBoard(heads: [head()], rows: [budgetRow])), "Budget reached")
        XCTAssertEqual(
            try reason(InsightsSample.loneBoard(heads: [head()], failedReads: [InsightsSample.id("s-1")])),
            "The cards could not be read"
        )
        let unchecked = InsightsSample.session("s-1", "alpha", "ws", .idle, needs: .notChecked)
        XCTAssertEqual(try reason(InsightsSample.loneBoard(session: unchecked, heads: [head()])), "Needs not checked")
        XCTAssertEqual(try reason(InsightsSample.loneBoard(heads: [head(newCards: nil)])), "New count not known")
        XCTAssertEqual(
            try reason(InsightsSample.loneBoard(heads: [head(gaps: "1")])), "No new cards, some records were not summarized"
        )
        XCTAssertEqual(try reason(InsightsSample.loneBoard(heads: [head(openRows: nil)])), "Some counts could not be read")
        XCTAssertEqual(try reason(InsightsSample.loneBoard(heads: [head()])), "Nothing new")
    }

    /// A marked session with a complete row of no cards, a `mark_to` and open problems
    /// the row left out says how many. Contract lines 195-208.
    func testOpenProblemsLeftOutAreTheReason() throws {
        let markTo = #"{"seq":10,"brief":3,"at":1795456800000}"#
        for (count, words) in [(1, "No new cards, 1 open problem"), (2, "No new cards, 2 open problems")] {
            let left = #"[{"group":"results","by":null,"cards":\#(count),"open":\#(count)}]"#
            let board = try InsightsSample.loneBoard(
                heads: [head()], rows: [row(mark: InsightsSample.loneMark, markTo: markTo, left: left)]
            )
            XCTAssertTrue(board.cards.isEmpty, words)
            XCTAssertEqual(board.others.map(\.reason), [words])
        }
    }

    // MARK: Which cards stay in their group

    /// A gap is never an open problem, even in the group of waiting cards, and it stays
    /// in its group however old it is. A brief milestone from before the mark goes to
    /// the fold, and an open problem from before it stays in its group. Contract lines
    /// 81-85 and 130-135.
    func testGapIsNotAnOpenProblem() throws {
        XCTAssertFalse(InsightsRule.isOpenProblem(group: .waiting, kind: .gap, source: .gap))
        XCTAssertTrue(InsightsRule.isOpenProblem(group: .results, kind: .milestone, source: .quote))

        let old = try InsightsSample.json(#"{"id":"g1","group":"waiting","kind":"gap","age":"before","source":"gap","text":"t"}"#)
        let gap = try XCTUnwrap(InsightCard(old))
        XCTAssertEqual(gap.age, .before)
        XCTAssertTrue(InsightsRule.staysInGroup(gap))

        let board = try InsightsSample.board()
        let fold = try XCTUnwrap(board.cards.first?.fold)
        XCTAssertEqual(board.cards.first?.id, gateway)
        XCTAssertEqual(fold.detail, "1 item, Mon 15:05")
        XCTAssertTrue(board.isInFold(InsightsSample.ref("s-gateway", "b1795529160000.r1")))

        // The blocker from before the mark is an open problem, so it stays in its group.
        let blocker = InsightsSample.ref("s-index", "f13")
        XCTAssertFalse(board.isInFold(blocker))
        let index = try XCTUnwrap(board.sessionCard(InsightsSample.id("s-index")))
        let home = index.groups.first { $0.cards.contains { $0.ref == blocker } }
        XCTAssertEqual(home?.title, "Results and caveats")
    }

    /// A settled line (135's addendum, rule 4) is a card of kind `settled`, group
    /// `results` and source `brief`. It reads as "Settled", is never an open problem,
    /// and from before the mark it goes to the fold. The control is an old caveat from
    /// the same brief, which is an open problem and stays.
    func testSettledIsNotAnOpenProblemAndFolds() throws {
        XCTAssertFalse(InsightsRule.isOpenProblem(group: .results, kind: .settled, source: .brief))
        XCTAssertTrue(InsightsRule.isOpenProblem(group: .results, kind: .caveat, source: .brief))

        func card(_ kind: String) throws -> InsightCard {
            try XCTUnwrap(InsightCard(InsightsSample.json(
                #"{"id":"l1","group":"results","kind":"\#(kind)","age":"before","source":"brief","text":"t"}"#
            )))
        }
        let settled = try card("settled")
        XCTAssertEqual(settled.kind, .settled)
        XCTAssertEqual(settled.group, .results)
        XCTAssertFalse(InsightsRule.staysInGroup(settled))
        XCTAssertTrue(InsightsRule.staysInGroup(try card("caveat")))

        let groups = InsightsRule.groups(
            [settled], left: [], session: InsightsSample.id("s-1"), view: nil, clock: InsightsSample.clock
        )
        let drawn = try XCTUnwrap(groups.first?.cards.first)
        XCTAssertEqual(drawn.kindWords, "Settled")
        XCTAssertFalse(drawn.isOpenProblem)
    }

    // MARK: Groups and words

    /// The groups and the words of the sample's cards. Contract lines 97-124 and 353-354.
    func testSampleGroupsAndWords() throws {
        let board = try InsightsSample.board()
        func session(_ name: String) throws -> InsightsSessionCard {
            try XCTUnwrap(board.sessionCard(InsightsSample.id(name)), name)
        }

        let budget = try session("s-budget")
        XCTAssertEqual(budget.groups.map(\.title), ["Results and caveats", "From your messages"])
        XCTAssertEqual(budget.groups.flatMap(\.cards).map(\.kind), [.result, .event, .progress, .chose, .corrected])
        XCTAssertEqual(budget.groups.last?.leftWords, "1 card was left out.")

        let review = try session("s-review")
        XCTAssertEqual(review.groups.map(\.title), [
            "Results and caveats", "The agent's choices", "From your messages", "From Alex's messages (1 of 2)",
            "From Alex's messages (2 of 2)",
        ])

        let index = try session("s-index")
        let results = try XCTUnwrap(index.groups.first { $0.title == "Results and caveats" })
        XCTAssertEqual(results.leftWords, "3 cards were left out, 1 of them an open problem.")

        // The text of a waiting card is never drawn, and its quote says who wrote it.
        let waiting = try XCTUnwrap(board.card(InsightsSample.ref("s-index", "f12")))
        XCTAssertEqual(waiting.text, "")
        XCTAssertEqual(waiting.quoteLabel, "The agent wrote")

        // A count has no time.
        let count = try XCTUnwrap(board.card(InsightsSample.ref("s-index", "h:failed")))
        XCTAssertNil(count.timeWords)

        let parser = try session("s-parser")
        XCTAssertEqual(parser.groups.map(\.title), ["Results and caveats", "Other"])
        let cut = try XCTUnwrap(board.card(InsightsSample.ref("s-parser", "f5")))
        XCTAssertEqual(cut.clippedWords, ["The text was cut short."])
    }

    // MARK: A person named "You"

    /// Only the reader is "you". A person who goes by "You" is told apart in a group
    /// title, in the words above a quote and in the label of a record. Contract lines
    /// 113-120.
    func testAPersonNamedYouIsToldApart() throws {
        XCTAssertEqual(InsightsRule.personName(" you "), " you  (another person)")

        let other = InsightBy(from: .other, role: .person, principal: "p-1", name: "You", same: nil)
        XCTAssertEqual(InsightsRule.byWords(other), "You (another person) wrote")
        let reader = InsightBy(from: .reader, role: .person, principal: "p-r", name: "You", same: nil)
        XCTAssertEqual(InsightsRule.byWords(reader), "You wrote")
        XCTAssertEqual(InsightsRule.byWords(nil), "Another source")

        let said = try XCTUnwrap(InsightCard(InsightsSample.json(
            #"{"id":"c1","group":"people","kind":"asked","age":"new","source":"claim","text":"x","quote":"q","by":{"from":"other","role":"person","principal":"p-1","name":"You","same":null}}"#
        )))
        let groups = InsightsRule.groups(
            [said], left: [], session: InsightsSample.id("s-1"), view: nil, clock: InsightsSample.clock
        )
        XCTAssertEqual(groups.map(\.title), ["From You (another person)'s messages"])

        let person = try XCTUnwrap(InsightsFeedReader.sourceRecords(InsightsSample.json(
            #"[{"entry":"e","at":1795456800000,"by":"person","name":"You","text":"t","clipped":"no"}]"#
        )).records.first)
        XCTAssertEqual(InsightsRule.recordLabel(person, clock: InsightsSample.clock), "A person, You (another person), Mon 18:00")

        let agent = try XCTUnwrap(InsightsFeedReader.sourceRecords(InsightsSample.json(InsightsSampleJSON.sourcesOfGatewayF60)).records.first)
        XCTAssertEqual(InsightsRule.recordLabel(agent, clock: InsightsSample.clock), "The agent, Tue 11:15")
    }

    // MARK: Open problems left out

    /// A session whose cards are not drawn adds the larger of its head's open count and
    /// its row's open problems, once. Contract lines 262-268.
    func testNotShownCountsUndrawnSessionsOnce() throws {
        let docsHead = #"{"session":"s-docs","status":"current","covers_to":{"seq":300,"at":1795435200000},"newer_records":0,"newer":"at_least","mark":{"seq":300,"brief":2,"at":1795456800000},"new_cards":0,"newest_card_at":1795431600000,"open_rows":1,"may_wait":"no","gaps":0}"#
        let docsRow = #"{"session":"s-docs","status":"current","view":"1.1.5.sample","covers_to":{"seq":300,"at":1795435200000},"mark":{"seq":300,"brief":2,"at":1795456800000},"mark_to":{"seq":300,"brief":2,"at":1795456800000},"cards":[],"left":[{"group":"results","by":null,"cards":2,"open":2}]}"#

        let docs = InsightsSample.id("s-docs")
        let heads = try InsightsSample.sampleHeads().heads.filter { $0.session != docs }
            + InsightsSample.headsRead(docsHead).heads
        let rows = try InsightsSample.sampleRows().rows + InsightsSample.rowsRead(docsRow).rows

        let board = try InsightsSample.board(heads: heads, rows: rows)
        XCTAssertEqual(board.others.first { $0.id == docs }?.reason, "No new cards, 2 open problems")
        XCTAssertEqual(board.openNow.notShown, 3)
    }

    // MARK: Long lines

    /// A line of 120 characters is shown whole, and a longer one is cut to 120, the
    /// last of them "…". Contract lines 250-251.
    func testLongLinesAreCut() {
        let exact = String(repeating: "a", count: 120)
        XCTAssertEqual(InsightsRule.cut(exact), exact)

        let cut = InsightsRule.cut(String(repeating: "a", count: 121))
        XCTAssertEqual(cut.count, 120)
        XCTAssertTrue(cut.hasSuffix("\u{2026}"))
        XCTAssertEqual(cut, String(repeating: "a", count: 119) + "\u{2026}")
    }
}
