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

    /// What the delete confirmation says. The three things a delete removes are the ones the daemon
    /// names (protocol-change/135, section 6), and the transcript is not one of them.
    public enum DeleteConfirmation {
        public static let title = "Delete this session's insights?"
        public static let removes = [
            "The cards written for this session.",
            "The saved copy of those cards.",
            "Every reader's marks on them.",
        ]
        public static let keeps = "The session's transcript is not touched."
        public static let afterwards = "Insights stay off until you turn them on again, and are then written afresh."
        public static let button = "Delete insights"
    }

    /// Whether a failed delete may still have removed the cards: a lost reply or a transport failure,
    /// and `unavailable`, which the daemon answers after the cells are gone as well as before any work.
    /// What the client kept is dropped and read again in either case.
    public static func deleteOutcomeIsUnknown(_ error: InsightsError) -> Bool {
        switch error {
        case .failed, .refused(.unavailable): return true
        case .refused: return false
        }
    }

    /// A failed delete, in words for each refusal the daemon makes of it. A daemon that predates
    /// the command answers it as an unknown one, which the client reads as `off`.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// SessionInsightsWords.deleteFailed(.refused(.forbidden))  // "Only the session's owner can delete its insights."
    /// ```
    public static func deleteFailed(_ error: InsightsError) -> String {
        guard let refusal = error.refusal else { return error.errorDescription ?? "Insights could not be deleted." }
        switch refusal {
        case .off: return "This daemon cannot delete insights yet."
        case .busy, .storeBusy: return "The daemon could not use the Insights store just now. Nothing was deleted. Try again."
        case .conflict: return "The session changed or moved while its insights were being deleted. Try again."
        // The daemon answers this both before any work, when its control state cannot be read, and after the cells were removed, when only the saved copy could not be replaced. The words are true of both.
        case .unavailable: return "The deletion may not have finished. Delete again to make sure."
        case .notResident: return "This session is not open on its daemon. Open it first, then delete its insights."
        case .forbidden: return "Only the session's owner can delete its insights."
        case .notFound: return "The daemon no longer holds this session."
        case .staleEpoch, .staleView, .badRequest, .other: return error.errorDescription ?? "Insights could not be deleted."
        }
    }

    /// A failed read of the records behind a card.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// SessionInsightsWords.sourceFailed(.refused(.notResident))  // "Sources are read while the session is open. Open it first."
    /// ```
    public static func sourceFailed(_ error: InsightsError) -> String {
        guard let refusal = error.refusal else { return error.errorDescription ?? "The sources could not be read." }
        switch refusal {
        case .notResident: return "Sources are read while the session is open. Open it first."
        case .notFound: return "The daemon no longer holds the records for this card."
        case .off: return "This daemon cannot read sources yet."
        case .staleEpoch: return "The daemon restarted. Open this card again."
        case .busy: return "Sources were read a moment ago. Open this card again shortly."
        case .storeBusy: return "The daemon could not read the sources just now. Open this card again."
        default: return error.errorDescription ?? "The sources could not be read."
        }
    }

    /// A card whose session no connected daemon holds.
    public static let noDaemonForSource = "No connected daemon holds this session, so its sources cannot be read."

    /// A failed turn-on press.
    public static func turnOnFailed(_ error: InsightsError) -> String {
        error.errorDescription ?? "Insights could not be turned on."
    }
}

/// What an opened card says about its records when there is something other than records to say.
public enum InsightsSourceWords {
    /// The daemon answered and holds no record for the card.
    public static let empty = "The daemon holds no records for this card."

    /// Some records of the answer could not be read.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InsightsSourceWords.skipped(1)  // "1 record could not be read."
    /// ```
    public static func skipped(_ count: Int) -> String {
        count == 1 ? "1 record could not be read." : "\(count) records could not be read."
    }

    /// No read has been made for the card, as in a view that has no daemon.
    public static let notLoaded = "No sources are loaded"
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
