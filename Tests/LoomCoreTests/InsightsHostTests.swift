import XCTest
import LoomCore
import LoomKit
import LoomShell
import MissionKit

/// The app's real `InsightsHost`, run over a real `ControlClient` and `DaemonHost`, a fake control
/// socket whose far end is a `FakeControl` with the Insights half, and a virtual clock. The
/// simulation drives `InsightsFeed` itself; these tests drive the host that carries its effects out,
/// which is where the tasks, the answers and the one timer live.
@MainActor
final class InsightsHostTests: XCTestCase {
    private func seeded(_ count: Int = 3) -> FakeControl {
        var fake = FakeControl()
        fake.insights.hold((1...count).map { "a\($0)" })
        return fake
    }

    private struct Setup {
        let time: VirtualClock
        let socket: FakeControlSocket
        let daemon: DaemonHost
        let host: InsightsHost
        let control: ControlClient
    }

    /// A host with one connected daemon, the page not yet open.
    private func setup(_ fake: FakeControl) async -> Setup {
        let time = VirtualClock()
        let socket = FakeControlSocket(daemon: fake)
        let daemon = DaemonHost(clock: time.clock) {
            socket.greet()
            return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
        }
        await daemon.start()
        await time.settle()
        let control = ControlClient(exchange: daemon)
        let host = InsightsHost(clock: time.clock)
        let ids = fake.insights.ids
        await host.sync([.init(id: "d1", control: control, sessions: ids)])
        return Setup(time: time, socket: socket, daemon: daemon, host: host, control: control)
    }

    private func count(_ setup: Setup, _ command: String) -> Int {
        setup.socket.commands.filter { $0 == command }.count
    }

    /// Lets the host's tasks run, in real time, until `done` holds. The virtual clock does not
    /// move, so a wait here is only for the tasks the last step started.
    private func until(_ s: Setup, _ done: () -> Bool) async {
        for _ in 0..<200 where !done() { await s.time.settle() }
    }

    // MARK: The session panel's host

    /// The panel reads one session through a host of its own, which is the same host with one
    /// source holding one session: the daemon is asked for that session alone, and its page is
    /// the one `SessionInsightsPage` is made from.
    func testAPanelHostReadsOnlyItsOwnSession() async {
        let fake = seeded(3)
        let time = VirtualClock()
        let socket = FakeControlSocket(daemon: fake)
        let daemon = DaemonHost(clock: time.clock) {
            socket.greet()
            return (DaemonEndpoint(host: "127.0.0.1", port: 1, token: "t"), socket)
        }
        await daemon.start()
        await time.settle()
        let host = InsightsHost(clock: time.clock)
        await host.sync([.init(id: "a2", control: ControlClient(exchange: daemon), sessions: ["a2"])])
        host.open()
        await time.settle()
        await time.advance(by: InsightsFeed.readGapMs)
        XCTAssertEqual(host.feed.heads.map(\.session.rawValue), ["a2"])
        XCTAssertEqual(host.feed.rows.map(\.session.rawValue), ["a2"])
        XCTAssertEqual(InspectorTab.Offer(host.feed.phase), .present)
        await daemon.stop()
    }

    /// A daemon that has Insights off answers the first read `unavailable`, and the panel's host
    /// then says so, which removes the tab and shows nothing about it.
    func testAPanelHostOfADaemonWithInsightsOffOffersNoTab() async {
        var fake = seeded(1)
        fake.insights.isOn = false
        let s = await setup(fake)
        s.host.open()
        await s.time.settle()
        XCTAssertEqual(s.host.feed.phase, .off)
        XCTAssertEqual(InspectorTab.Offer(s.host.feed.phase), .absent)
        XCTAssertFalse(InspectorTab.shown(InspectorTab.Offer(s.host.feed.phase)).contains(.insights))
        await s.daemon.stop()
    }

    // MARK: Turning on

    /// The probe never turns Insights on, and approving sends exactly the recipient the daemon
    /// named. The fake holds its own copy of the daemon's `insights.switch`, so what was sent is read
    /// from it, and turning off and on again goes round the same flow.
    func testTheProbeNeverTurnsInsightsOnAndApprovingSendsTheNamedRecipient() async {
        var fake = seeded(1)
        fake.insights.copies["a1"]?.isOff = true
        let s = await setup(fake)
        let turnOn = InsightsTurnOnHost()
        var turnedOn = 0
        turnOn.turnedOn = { turnedOn += 1 }
        let id = InsightSessionID("a1")

        turnOn.ask(session: id, control: s.control)
        await until(s) { turnOn.core.phase != .probing }
        XCTAssertEqual(turnOn.core.phase, .offering(InsightsRecipient(json: FakeInsights.route, words: FakeInsights.routeWords)))
        XCTAssertEqual(turnedOn, 0, "the probe turned nothing on")

        turnOn.approve(session: id, control: s.control)
        await until(s) { turnOn.core.phase == .done }
        XCTAssertEqual(turnOn.core.phase, .done)
        XCTAssertEqual(turnedOn, 1)

        // Off again, then on again by the same two presses.
        try? await s.control.switchInsightsOff(session: id)
        turnOn.dismiss(session: id, control: s.control)
        turnOn.ask(session: id, control: s.control)
        await until(s) { turnOn.core.phase != .probing && turnOn.core.phase != .idle }
        turnOn.approve(session: id, control: s.control)
        await until(s) { turnOn.core.phase == .done && turnedOn == 2 }
        XCTAssertEqual(turnedOn, 2)
        await s.daemon.stop()
    }

    func testAFlagThatIsOffIsAFailureOfTheTurnOnPressAndNotAnOffer() async {
        var fake = seeded(1)
        fake.insights.isOn = false
        let s = await setup(fake)
        let turnOn = InsightsTurnOnHost()
        turnOn.ask(session: InsightSessionID("a1"), control: s.control)
        await until(s) { turnOn.core.phase != .probing }
        if case .failed = turnOn.core.phase {} else { XCTFail("\(turnOn.core.phase)") }
        await s.daemon.stop()
    }

    func testOpeningReadsHeadsThenCardsAndShowsTheRows() async {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        XCTAssertEqual(count(s, "sessions.insight_heads"), 1, "the first read is at once")
        XCTAssertEqual(count(s, "sessions.insight_cards"), 0, "the cards wait the gap after the heads")
        await s.time.advance(by: InsightsFeed.readGapMs)
        XCTAssertEqual(count(s, "sessions.insight_cards"), 1)
        XCTAssertEqual(s.host.feed.phase, .loaded)
        XCTAssertEqual(s.host.feed.rows.map(\.session.rawValue), ["a1", "a2", "a3"])
        await s.daemon.stop()
    }

    /// A press of Refresh while a read is out asks for one more read after it, and sends nothing now.
    func testARefreshWhileAReadIsOutSendsNoSecondRead() async {
        let s = await setup(seeded())
        s.socket.holding = true
        s.host.open()
        await s.time.settle()
        s.host.refresh()
        s.host.refresh()
        await s.time.settle()
        XCTAssertEqual(count(s, "sessions.insight_heads"), 1)
        s.socket.holding = false
        s.socket.releaseOne()
        await s.time.advance(by: 5_000)
        XCTAssertEqual(count(s, "sessions.insight_heads"), 2, "one re-read for the presses, not one each")
        await s.daemon.stop()
    }

    // MARK: A card's records

    /// A card opened reads its records once, after the gap that follows the read before it, and the
    /// answer is in the feed for the card. Opening it again reads again, and a second press while the
    /// first read is out adds no read.
    func testAnOpenedCardReadsItsRecordsOncePerOpeningAfterTheGap() async {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        let card = InsightCardRef(session: InsightSessionID("a1"), id: "a")

        s.host.wantSources(card)
        s.host.wantSources(card)
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await until(s) { self.count(s, "insights.source") >= 1 }
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.settle()
        XCTAssertEqual(count(s, "insights.source"), 1, "two presses were one opening")
        guard case .read(let read)? = s.host.feed.sourceReadings[card] else { return XCTFail("\(String(describing: s.host.feed.sourceReadings[card]))") }
        XCTAssertEqual(read.records.map(\.text), ["quote of a"])

        s.host.wantSources(card)
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await until(s) { self.count(s, "insights.source") >= 2 }
        XCTAssertEqual(count(s, "insights.source"), 2, "an opening of the card after it was closed is a new read")
        await s.daemon.stop()
    }

    /// After a delete, the same card id opened again reads afresh and shows no record of the deleted set.
    func testADeleteDropsTheKeptRecordsBeforeTheSameIdIsOpenedAgain() async {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        let card = InsightCardRef(session: InsightSessionID("a1"), id: "a")
        s.host.wantSources(card)
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await until(s) { self.count(s, "insights.source") >= 1 && !s.host.feed.isReadingSource(card) }
        guard case .read? = s.host.feed.sourceReadings[card] else { return XCTFail("no records were read") }

        s.host.insightsDeleted(card.session)
        XCTAssertNil(s.host.feed.sourceReadings[card], "the deleted set is not drawn")
        s.host.wantSources(card)
        XCTAssertEqual(s.host.feed.sourceReadings[card], .reading, "the reopened card shows a read under way, not the old quotes")
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await until(s) { self.count(s, "insights.source") >= 2 }
        XCTAssertEqual(count(s, "insights.source"), 2)
        await s.daemon.stop()
    }

    /// A delete that lands while a read of the session's records is queued leaves no record
    /// for the card, and the read is never sent. A read already out is dropped by the core, which the feed model checks.
    func testADeleteWhileASourceReadIsQueuedSendsNothingAndDrawsNothing() async {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        let card = InsightCardRef(session: InsightSessionID("a1"), id: "a")
        s.host.wantSources(card)
        await s.time.settle()

        // The read is queued behind the gap, so the delete finds it waiting.
        s.host.insightsDeleted(card.session)
        XCTAssertNil(s.host.feed.sourceReadings[card])
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.settle()
        XCTAssertNil(s.host.feed.sourceReadings[card], "no record is drawn for the deleted set")
        XCTAssertEqual(count(s, "insights.source"), 0, "a read queued before the delete is never sent")
        await s.daemon.stop()
    }

    /// A refusal of the records is kept for the card in words, and does not touch the page's own reads.
    func testARefusedSourceReadIsWordsInTheCardAndLeavesThePageAlone() async {
        var fake = seeded()
        fake.insights.sourcesAreNotResident = true
        let s = await setup(fake)
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        let card = InsightCardRef(session: InsightSessionID("a2"), id: "a")
        s.host.wantSources(card)
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await until(s) { self.count(s, "insights.source") >= 1 }
        await until(s) { !s.host.feed.isReadingSource(card) }
        XCTAssertEqual(s.host.feed.sourceReadings[card], .refused("Sources are read while the session is open. Open it first."))
        XCTAssertEqual(s.host.feed.phase, .loaded)
        XCTAssertNil(s.host.feed.note, "the refusal is said in the card and not as the page's line")
        await s.daemon.stop()
    }

    func testAQuietReadComesAMinuteAfterTheLastOneEnded() async {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.advance(by: 600)
        XCTAssertEqual(count(s, "sessions.insight_heads"), 1)
        await s.time.advance(by: 58_000)
        XCTAssertEqual(count(s, "sessions.insight_heads"), 1, "not before the minute")
        await s.time.advance(by: 2_000)
        await until(s) { count(s, "sessions.insight_heads") == 2 }
        XCTAssertEqual(count(s, "sessions.insight_heads"), 2)
        await s.daemon.stop()
    }

    func testClosingThePageStopsEveryRead() async {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.advance(by: 600)
        s.host.close()
        await s.time.advance(by: 300_000)
        XCTAssertEqual(count(s, "sessions.insight_heads"), 1, "a closed page is not read")
        await s.daemon.stop()
    }

    func testAMarkIsSavedOnlyOnceTheDaemonStoredItAndAMovedViewIsNot() async throws {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.advance(by: 600)
        await until(s) { !s.host.feed.rows.isEmpty }
        let row = try XCTUnwrap(s.host.feed.rows.first)
        let press = InsightsFeed.MarkPress(session: row.session, card: "a", view: try XCTUnwrap(row.view), kind: .useful)
        let saved = await s.host.mark(press)
        XCTAssertEqual(saved, .saved)
        XCTAssertEqual(s.host.feed.rows.first?.cards.first?.myMark, .useful, "the page shows the mark the daemon stored")

        // The daemon rebuilt the session's copy, so the view the page holds is old.
        s.socket.mutate { $0.insights.rebuild("a1", rewind: false) }
        let stale = await s.host.mark(.init(session: row.session, card: "a", view: press.view, kind: .noise))
        XCTAssertEqual(stale, .failed)
        XCTAssertEqual(s.host.feed.rows.first?.cards.first?.myMark, .useful, "a refused mark changes nothing on the page")
        await s.time.advance(by: 5_000)
        await until(s) { s.host.feed.rows.first?.view == s.socket.viewOf("a1") }
        XCTAssertEqual(s.host.feed.rows.first?.view, s.socket.viewOf("a1"), "and the page reads again to see the new view")
        await s.daemon.stop()
    }

    func testAFlagThatIsOffIsDrawnAsOffAndNotAsAnError() async {
        var fake = seeded()
        fake.insights.isOn = false
        let s = await setup(fake)
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.advance(by: 600)
        XCTAssertEqual(s.host.feed.phase, .off)
        XCTAssertNil(s.host.feed.note)
        await s.daemon.stop()
    }

    func testAMarkToADaemonThatIsGoneFailsOnceAndDoesNotHang() async throws {
        let s = await setup(seeded())
        s.host.open()
        await s.time.settle()
        await s.time.advance(by: InsightsFeed.readGapMs)
        await s.time.advance(by: 600)
        await until(s) { !s.host.feed.rows.isEmpty }
        let row = try XCTUnwrap(s.host.feed.rows.first)
        await s.host.sync([])
        let result = await s.host.mark(.init(session: row.session, card: "a", view: row.view ?? "", kind: .useful))
        XCTAssertEqual(result, .failed)
        await s.daemon.stop()
    }
}

extension FakeControlSocket {
    /// The view token the simulated daemon holds for a session.
    func viewOf(_ id: String) -> String {
        var token = ""
        mutate { token = $0.insights.view(id) }
        return token
    }
}
