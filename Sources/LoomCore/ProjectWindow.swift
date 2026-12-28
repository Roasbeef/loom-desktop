import LoomKit
import MissionKit

/// What a project's page shows and where, as a value.
///
/// The page has two places. The middle is the conversation with the project's router, and the
/// pane beside it holds the project's threads and its context. A thread is a ticket with its
/// worker's chat. It opens in the pane, over the list, so the conversation it came from stays
/// on screen. The pane can be widened: the thread then takes the middle with the list beside
/// it, or its changes or one document of them do, with the thread beside them.
///
/// These choices were spread over a page's `@State`, an `@AppStorage` and two properties of
/// `AppModel`, and nothing said what one of them did to another: a ticket chosen from the
/// sidebar while the pane was closed would have opened nowhere.
///
/// ## Rules
///
/// `AppCoreModelTests` checks them after every step:
///
/// - E1 a thread that a person opened is drawn once, in the pane or in the middle, until they
///   leave it, look at the context instead or close the pane.
/// - E2 what a daemon reports never opens, closes or turns the pane. It ends a thread only
///   when its ticket or its project is gone.
/// - E3 what is widened belongs to the open thread, and ends with it. One of the project's
///   shared files belongs to the project: it needs no thread, leaves the pane as it is, and
///   ends when the person goes to another place.
/// - E4 a search is of one project's threads, and does not follow the person to another.
public struct ProjectWindow: Sendable, Equatable {
    public enum Tab: String, Sendable, Equatable, CaseIterable {
        case threads, context
    }

    /// What takes the middle in place of the conversation.
    public enum Wide: Sendable, Equatable {
        case thread, changes
        /// One document among the changes, by its path.
        case document(String)
        /// One of the project's shared files, by its name.
        case file(String)
    }

    public enum Event: Sendable, Equatable {
        /// A project's page, one of its threads, or nothing.
        case select(ProjectSelection?)
        /// From a thread to the list it was opened from.
        case back
        case tab(Tab)
        case pane(isOpen: Bool)
        case widen(Wide)
        /// The conversation takes the middle again.
        case narrow
        case search(String)
    }

    /// What the middle holds.
    public enum Middle: Sendable, Equatable {
        case conversation
        case thread(String)
        case changes(String)
        case document(ticket: String, path: String)
        case file(String)
    }

    /// What the pane holds.
    public enum Pane: Sendable, Equatable {
        case closed, threads, context
        case thread(String)
    }

    public private(set) var selection: ProjectSelection?
    public private(set) var tab = Tab.threads
    public private(set) var isPaneOpen = true
    public private(set) var wide: Wide?
    public private(set) var query = ""

    public init() {}

    // MARK: What is drawn

    public var ticket: String? {
        if case .ticket(_, let ticket)? = selection { return ticket }
        return nil
    }

    public var middle: Middle {
        switch (ticket, wide) {
        case (_, .file(let name)?): .file(name)
        case (let ticket?, .thread?): .thread(ticket)
        case (let ticket?, .changes?): .changes(ticket)
        case (let ticket?, .document(let path)?): .document(ticket: ticket, path: path)
        default: .conversation
        }
    }

    public var pane: Pane {
        guard isPaneOpen else { return .closed }
        if tab == .context { return .context }
        if let ticket, wide != .thread { return .thread(ticket) }
        return .threads
    }

    /// The shared file that is read, which its reader follows.
    public var file: String? { if case .file(let name)? = wide { name } else { nil } }

    // MARK: Events

    public mutating func apply(_ event: Event) {
        switch event {
        case .select(let chosen):
            choose(chosen)
        case .back:
            if let project = selection?.project { choose(.project(project)) }
        case .tab(let tab):
            self.tab = tab
            isPaneOpen = true
        case .pane(let isOpen):
            isPaneOpen = isOpen
        case .widen(.file(let name)):
            guard selection != nil else { return }
            wide = .file(name)
        case .widen(let wide):
            guard ticket != nil else { return }
            self.wide = wide

            // The changes are read beside the thread they belong to.
            if wide != .thread { showThreads() }
        case .narrow:
            guard wide != nil else { return }
            let wasFile = file != nil
            wide = nil
            if !wasFile { showThreads() }
        case .search(let words):
            query = words
        }
    }

    /// Keeps the selection true of the projects that are held now.
    public mutating func settle(_ projects: [ProjectState]) {
        put(ProjectSelection.settled(selection, projects: projects))
    }

    private mutating func choose(_ chosen: ProjectSelection?) {
        // Another thread's changes are not what the person asked to see, and neither is a file
        // when they press the project or the thread that it covers.
        if file != nil || (chosen != selection && wide != .thread) { wide = nil }
        put(chosen)
        if ticket != nil, wide == nil { showThreads() }
    }

    private mutating func put(_ next: ProjectSelection?) {
        if next?.project != selection?.project {
            query = ""
            wide = nil
        }
        selection = next
        if ticket == nil, file == nil { wide = nil }
    }

    private mutating func showThreads() {
        tab = .threads
        isPaneOpen = true
    }

    // MARK: What is kept

    /// The preferences key the pane's place is kept under.
    public static let key = "projectWindow"

    /// The pane as a person left it. What was open in it is not kept.
    public var stored: JSONValue { .object(["pane": .string(isPaneOpen ? "open" : "closed"), "tab": .string(tab.rawValue)]) }

    public init(stored: [String: String]) {
        isPaneOpen = stored["pane"] != "closed"
        tab = stored["tab"].flatMap(Tab.init(rawValue:)) ?? .threads
    }
}
