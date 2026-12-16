import LoomCore
import LoomKit
import Observation

/// The shell around `LoomCore.InsightsTurnOn`: it sends the two presses of the consent flow over a
/// session's daemon connection and reports each answer back as an event. It holds no decision, so
/// what the owner is asked and when is the core's. The press that turns Insights on is sent only for
/// a recipient the core offered and the owner approved.
@MainActor
@Observable
public final class InsightsTurnOnHost {
    /// The flow's state, replaced whole by each step so a view that reads it is redrawn.
    public private(set) var core = InsightsTurnOn()

    /// Called once when the Insights are on, so the page is read again.
    @ObservationIgnored public var turnedOn: (() -> Void)?

    public init() {}

    /// Starts the flow: a probe that reads who would read the session.
    public func ask(session: InsightSessionID, control: ControlClient) {
        send(.askPressed, session: session, control: control)
    }

    /// The owner approved the recipient the offer named.
    public func approve(session: InsightSessionID, control: ControlClient) {
        send(.approvePressed, session: session, control: control)
    }

    public func dismiss(session: InsightSessionID, control: ControlClient) {
        send(.dismissed, session: session, control: control)
    }

    private func send(_ event: InsightsTurnOn.Event, session: InsightSessionID, control: ControlClient) {
        for effect in core.step(event) {
            if effect == .turnedOn {
                turnedOn?()
                continue
            }
            Task { [weak self] in
                let answer = await Self.perform(effect, session: session, control: control)
                self?.send(answer, session: session, control: control)
            }
        }
    }

    /// Carries one effect out and says what happened as the event that follows it.
    private static func perform(_ effect: InsightsTurnOn.Effect, session: InsightSessionID, control: ControlClient) async -> InsightsTurnOn.Event {
        do {
            switch effect {
            case .probe:
                return .probed(try await control.switchInsightsOn(session: session, recipient: InsightsWire.probeRecipient))
            case .approve(let recipient):
                return .answered(try await control.switchInsightsOn(session: session, recipient: recipient.json))
            case .turnedOn:
                return .dismissed
            }
        } catch {
            return .failed(SessionInsightsWords.turnOnFailed(InsightsError(error)))
        }
    }
}
