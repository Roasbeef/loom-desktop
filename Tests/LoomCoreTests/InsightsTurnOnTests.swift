import XCTest
import LoomKit
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The consent flow for turning a session's Insights on, as a value: a probe, then an approval of
/// exactly the recipient the daemon named, and no press out of its turn.
final class InsightsTurnOnTests: XCTestCase {
    private let first = InsightsRecipient(json: ["host": "a.example"], words: "A reads it.")
    private let second = InsightsRecipient(json: ["host": "b.example"], words: "B reads it.")

    func testAskingProbesAndTheNamedRecipientIsOffered() {
        var flow = InsightsTurnOn()
        XCTAssertEqual(flow.step(.askPressed), [.probe])
        XCTAssertEqual(flow.phase, .probing)
        XCTAssertEqual(flow.step(.probed(.needsApproval(first))), [])
        XCTAssertEqual(flow.phase, .offering(first))
    }

    func testApprovingSendsExactlyTheOfferedRecipientAndFinishes() {
        var flow = InsightsTurnOn()
        _ = flow.step(.askPressed)
        _ = flow.step(.probed(.needsApproval(first)))
        XCTAssertEqual(flow.step(.approvePressed), [.approve(first)])
        XCTAssertTrue(flow.isBusy)

        // A second press while the first is out sends nothing.
        XCTAssertEqual(flow.step(.approvePressed), [])
        XCTAssertEqual(flow.step(.answered(.turnedOn)), [.turnedOn], "the page is told once, by the answer")
        XCTAssertEqual(flow.phase, .done)
    }

    func testAnApprovalIsNotCarriedToAChangedRoute() {
        var flow = InsightsTurnOn()
        _ = flow.step(.askPressed)
        _ = flow.step(.probed(.needsApproval(first)))
        _ = flow.step(.approvePressed)
        _ = flow.step(.answered(.needsApproval(second)))
        XCTAssertEqual(flow.phase, .offering(second), "the owner is asked again, for the new recipient")
        XCTAssertEqual(flow.step(.approvePressed), [.approve(second)])
    }

    func testTheOtherConflictsAreDeclinedInTheirOwnWordsAndAskForNothing() {
        let cases: [(InsightsSwitchOn, String)] = [
            (.noRoute, InsightsTurnOn.noRouteWords), (.movedAway, InsightsTurnOn.movedAwayWords), (.tooLong, InsightsTurnOn.tooLongWords),
        ]
        for (answer, words) in cases {
            var flow = InsightsTurnOn()
            _ = flow.step(.askPressed)
            XCTAssertEqual(flow.step(.probed(answer)), [])
            XCTAssertEqual(flow.phase, .declined(words))
            XCTAssertEqual(flow.step(.approvePressed), [], "there is nothing to approve")
        }
    }

    func testAFailedPressCanBeMadeAgainAndDismissingResets() {
        var flow = InsightsTurnOn()
        _ = flow.step(.askPressed)
        _ = flow.step(.failed("The connection closed."))
        XCTAssertEqual(flow.phase, .failed("The connection closed."))
        XCTAssertEqual(flow.step(.askPressed), [.probe])
        _ = flow.step(.probed(.needsApproval(first)))
        _ = flow.step(.dismissed)
        XCTAssertEqual(flow.phase, .idle)
    }

    func testAnAnswerOutOfTurnChangesNothing() {
        var flow = InsightsTurnOn()
        XCTAssertEqual(flow.step(.probed(.turnedOn)), [])
        XCTAssertEqual(flow.phase, .idle)
        XCTAssertEqual(flow.step(.approvePressed), [])
    }

    // MARK: The refusals the client reads

    func testAConflictNamesTheRecipientOrOneOfTheFourSentences() {
        let named: JSONValue = ["recipient": ["host": "a.example"], "words": "A reads it."]
        XCTAssertEqual(
            InsightsSwitchOn.refusal(code: "conflict", message: "the route changed; read it again", details: named),
            .needsApproval(InsightsRecipient(json: ["host": "a.example"], words: "A reads it."))
        )
        XCTAssertEqual(InsightsSwitchOn.refusal(code: "conflict", message: "no summarize model is routed", details: nil), .noRoute)
        XCTAssertEqual(InsightsSwitchOn.refusal(code: "conflict", message: "the session has moved away", details: nil), .movedAway)
        XCTAssertEqual(InsightsSwitchOn.refusal(code: "conflict", message: "the route is too long to record", details: nil), .tooLong)
        XCTAssertNil(InsightsSwitchOn.refusal(code: "forbidden", message: "only the owner switches insights", details: nil))
    }

    func testARecipientWithNoWordsIsNeverOfferedForApproval() {
        for words: JSONValue? in [nil, "", .int(3)] {
            var details: [String: JSONValue] = ["recipient": ["host": "a.example"]]
            if let words { details["words"] = words }
            XCTAssertEqual(
                InsightsSwitchOn.refusal(code: "conflict", message: "m", details: .object(details)),
                .refused("The daemon did not say who would read this session.")
            )
        }
    }

    func testTheProbeNamesAHostNoRouteHas() {
        XCTAssertEqual(InsightsWire.probeRecipient["host"]?.string, "recipient-probe.invalid")
    }

    func testAnErrorBodysOtherMembersAreItsDetails() {
        let body: JSONValue = ["code": "conflict", "message": "m", "recipient": ["host": "a"], "words": "w"]
        XCTAssertEqual(ControlLane.refusalDetails(body)?["words"]?.string, "w")
        XCTAssertNil(ControlLane.refusalDetails(["code": "x", "message": "m"]))
        XCTAssertEqual(ControlLane.refusalDetails(["code": "x", "details": ["k": 1]])?["k"]?.int, 1)
    }
}

/// What the panel draws, decided from values.
final class SessionInsightsPaneRuleTests: XCTestCase {
    func testThePhaseDecidesTheContent() {
        XCTAssertEqual(SessionInsightsContent.of(.loading, hasData: true), .tab)
        XCTAssertEqual(SessionInsightsContent.of(.loading, hasData: false), .reading)
        XCTAssertEqual(SessionInsightsContent.of(.loaded, hasData: false), .tab)
        if case .off = SessionInsightsContent.of(.off, hasData: true) {} else { XCTFail("off") }
        if case .failed(_, let words) = SessionInsightsContent.of(.failed("nope"), hasData: true) { XCTAssertEqual(words, "nope") } else { XCTFail("failed") }
        for phase in [InsightsFeed.Phase.closed, .waiting, .empty] {
            if case .waiting = SessionInsightsContent.of(phase, hasData: false) {} else { XCTFail("\(phase)") }
        }
    }

    func testOnlyTheOwnerHasTheMenuOrTheOffer() {
        for status in [InsightStatus.off, .notRead, .consent, .current] {
            for role in ["observer", "operator", ""] {
                XCTAssertEqual(SessionInsightsControls.of(role: role, connected: true, status: status), SessionInsightsControls(menu: false, turnOff: false, turnOn: false), role)
            }
            XCTAssertEqual(SessionInsightsControls.of(role: "owner", connected: false, status: status), SessionInsightsControls(menu: false, turnOff: false, turnOn: false))
        }
    }

    func testTheOwnerIsOfferedTurnOnForAnOffUnreadOrUnapprovedSessionOnly() {
        for status in [InsightStatus.off, .notRead, .consent] {
            XCTAssertEqual(SessionInsightsControls.of(role: "owner", connected: true, status: status), SessionInsightsControls(menu: true, turnOff: false, turnOn: true))
        }
        for status in [InsightStatus.current, .behind, .working, .noRoute, .budget, .limit, .failed, .tooLarge] {
            XCTAssertEqual(SessionInsightsControls.of(role: "owner", connected: true, status: status), SessionInsightsControls(menu: true, turnOff: true, turnOn: false))
        }
    }

    func testTheSelectedSegmentIsAlwaysATabThePanelOffers() {
        for chosen in InspectorTab.allCases {
            for offer in [InspectorTab.Offer.unknown, .present, .absent] {
                XCTAssertTrue(InspectorTab.shown(offer).contains(InspectorTab.effective(chosen, offer)), "\(chosen) \(offer)")
            }
        }
        XCTAssertEqual(InspectorTab.effective(.insights, .absent), .changes)
        XCTAssertEqual(InspectorTab.effective(.insights, .unknown), .insights, "Insights stays first while the daemon has not answered")
    }

    func testDeleteOnADaemonThatDoesNotServeItSaysSo() {
        XCTAssertEqual(SessionInsightsWords.deleteFailed(.refused(InsightsRefusal(code: "unavailable", message: "not enabled"))), "This daemon cannot delete insights yet.")
    }
}

final class InsightsReadersTests: XCTestCase {
    func testManySelectionsOpenTheHostOnceAndTheLastLeavingClosesIt() {
        var readers = InsightsReaders()
        var opens = 0
        var closes = 0
        func tally(_ effect: InsightsReaders.Effect?) {
            if effect == .open { opens += 1 }
            if effect == .close { closes += 1 }
        }

        // The inbox is shown, and then twenty threads are selected in turn: each remakes its pane,
        // which leaves and arrives, with the inbox still there.
        tally(readers.start())
        for _ in 0..<20 {
            tally(readers.start())
            tally(readers.stop())
        }
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(closes, 0)
        tally(readers.stop())
        XCTAssertEqual(closes, 1)
        XCTAssertNil(readers.stop(), "a stop with no reader does nothing")
        XCTAssertEqual(readers.count, 0)
    }
}
