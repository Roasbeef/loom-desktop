import LoomKit

// Turning a session's Insights on is the one press in the panel that lets a model read the
// session's text, so the owner decides first (protocol-change/135, section 9). The daemon holds the
// route and accepts only that route's recipient, and it describes the recipient only when a press
// names another one. The flow is therefore two presses: a probe with a recipient no route matches,
// whose refusal names the real one in words, and then, if the owner approves, the same press with
// exactly that recipient. This value decides each step and sends nothing; `InsightsTurnOnHost`
// carries its effects out.
//
// ## Flow
//
// `askPressed` sends the probe and `probed` reads its answer. A recipient to approve is offered;
// the other refusals are declined in words and ask for nothing. `approvePressed` sends the
// recipient that was offered, and `answered` either finishes or, when the route changed in the
// meantime and the daemon names a new recipient, offers that one, so an approval is never
// carried over to a route it was not given for.

/// The turn-on consent flow as a state machine.
public struct InsightsTurnOn: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case idle
        /// The probe is out.
        case probing
        /// The owner is shown who would read the session, and has not decided.
        case offering(InsightsRecipient)
        /// The approved recipient is out.
        case approving(InsightsRecipient)
        /// The Insights are on.
        case done
        /// The daemon declined, in words, and asking again cannot help until something changes.
        case declined(String)
        /// A press failed, in words, and may be made again.
        case failed(String)
    }

    public enum Event: Sendable, Equatable {
        case askPressed
        case probed(InsightsSwitchOn)
        case approvePressed
        case answered(InsightsSwitchOn)
        /// A press could not be sent or its reply was lost.
        case failed(String)
        /// "Not now" or a close of the offer.
        case dismissed
    }

    public enum Effect: Sendable, Equatable {
        /// Send the turn-on press with `InsightsWire.probeRecipient`.
        case probe
        /// Send the turn-on press with exactly this recipient.
        case approve(InsightsRecipient)
        /// The Insights are on, so the page is read again. It is returned once, by the answer that
        /// finished the flow, and not by the host watching the phase.
        case turnedOn
    }

    public private(set) var phase = Phase.idle

    public init() {}

    /// The fixed sentences for the refusals that ask for nothing.
    public static let noRouteWords = "No summarize model is set, so nothing can be written."
    public static let movedAwayWords = "This session has moved to another daemon. Turn Insights on there."
    public static let tooLongWords = "The route to the summarize model is too long to record."

    /// Whether a press is out, so that a second one is not made.
    public var isBusy: Bool {
        switch phase {
        case .probing, .approving: return true
        case .idle, .offering, .done, .declined, .failed: return false
        }
    }

    public mutating func step(_ event: Event) -> [Effect] {
        switch (phase, event) {
        case (.idle, .askPressed), (.declined, .askPressed), (.failed, .askPressed), (.done, .askPressed):
            phase = .probing
            return [.probe]

        case (.probing, .probed(let answer)):
            return settle(answer)

        case (.offering(let recipient), .approvePressed):
            phase = .approving(recipient)
            return [.approve(recipient)]

        case (.approving, .answered(let answer)):
            return settle(answer)

        case (.probing, .failed(let words)), (.approving, .failed(let words)):
            phase = .failed(words)
            return []

        case (.offering, .dismissed), (.declined, .dismissed), (.failed, .dismissed), (.done, .dismissed):
            phase = .idle
            return []

        // Anything else is a press out of its turn, such as a second approval, and changes nothing.
        default:
            return []
        }
    }

    /// What an answer does, whichever press it answered.
    private mutating func settle(_ answer: InsightsSwitchOn) -> [Effect] {
        switch answer {
        case .turnedOn:
            phase = .done
            return [.turnedOn]
        case .needsApproval(let recipient): phase = .offering(recipient)
        case .noRoute: phase = .declined(Self.noRouteWords)
        case .movedAway: phase = .declined(Self.movedAwayWords)
        case .tooLong: phase = .declined(Self.tooLongWords)
        case .refused(let words): phase = .failed(words)
        }
        return []
    }
}
