import LoomKit
import MissionKit

// What the session panel's Insights tab draws, decided from values and not inside a view: which
// of its states the feed's phase is, which controls the viewer may have, and the words of a failed
// press. The view reads these and draws them.

/// The state the tab is in, from the feed's phase.
public enum SessionInsightsContent: Sendable, Equatable {
    case waiting(title: String, detail: String)
    case reading
    case off(title: String, detail: String)
    case failed(title: String, detail: String)
    /// The cards, or the empty tab's words.
    case tab

    /// The content for a feed phase. `hasData` is whether the feed holds any head or row yet, so a
    /// refresh over an existing page keeps showing it.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// SessionInsightsContent.of(.loading, hasData: true)  // .tab
    /// ```
    public static func of(_ phase: InsightsFeed.Phase, hasData: Bool) -> SessionInsightsContent {
        switch phase {
        case .closed, .waiting, .empty:
            return .waiting(title: "Waiting for the daemon", detail: "Insights are read once it is connected.")
        case .loading where !hasData:
            return .reading
        case .off:
            return .off(title: "Insights are off", detail: "This daemon does not serve Insights.")
        case .failed(let words):
            return .failed(title: "Insights could not be read", detail: words)
        case .loading, .loaded:
            return .tab
        }
    }
}

/// Which controls the tab offers the viewer. Only the session's owner decides where its text may
/// go, so only the owner has the menu or the offer, and only while a daemon is connected.
public struct SessionInsightsControls: Sendable, Equatable {
    public let menu: Bool
    public let turnOff: Bool
    public let turnOn: Bool

    /// The controls for a viewer's role, whether a daemon is connected, and the session's status.
    /// The offer to turn on is made when the session is off, has not been read yet, or needs its
    /// approval again.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// SessionInsightsControls.of(role: "observer", connected: true, status: .off)  // no menu, no offer
    /// ```
    public static func of(role: String, connected: Bool, status: InsightStatus) -> SessionInsightsControls {
        guard role == "owner", connected else { return SessionInsightsControls(menu: false, turnOff: false, turnOn: false) }
        switch status {
        // Off or never read, there is nothing to turn off. Delete stays in the menu.
        case .off, .notRead, .consent: return SessionInsightsControls(menu: true, turnOff: false, turnOn: true)
        case .current, .behind, .working, .noRoute, .budget, .limit, .failed, .tooLarge:
            return SessionInsightsControls(menu: true, turnOff: true, turnOn: false)
        }
    }
}

/// The words a failed menu command or turn-on press shows.
public enum SessionInsightsWords {
    /// A failed turn off.
    public static func turnOffFailed(_ error: InsightsError) -> String {
        error.errorDescription ?? "Insights could not be turned off."
    }

    /// A failed delete. The daemon answers a command it does not serve as an unknown one, which
    /// the client reads as `off`.
    public static func deleteFailed(_ error: InsightsError) -> String {
        if error.refusal == .off { return "This daemon cannot delete insights yet." }
        return error.errorDescription ?? "Insights could not be deleted."
    }

    /// A failed turn-on press.
    public static func turnOnFailed(_ error: InsightsError) -> String {
        error.errorDescription ?? "Insights could not be turned on."
    }
}

extension InsightsFeed.Phase {
    /// The phase as one word, which the debug snapshot reports and a UI scenario waits on.
    public var word: String {
        switch self {
        case .closed: return "closed"
        case .waiting: return "waiting"
        case .empty: return "empty"
        case .loading: return "loading"
        case .loaded: return "loaded"
        case .off: return "off"
        case .failed(let words): return "failed: " + words
        }
    }
}
