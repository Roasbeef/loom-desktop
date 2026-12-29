import LoomKit
import MissionKit

/// The large view that a file, a document or a picture opens in, as a value.
///
/// It covers the window, with the chat the thing came from docked beside it, so a person can
/// read and answer in one place. What it covers stays as it was. That is why it is apart from
/// `ProjectWindow`: a document used to take the page's middle and turn its pane, and closing it
/// had to guess what both held before.
///
/// The bytes are not held here. A shared file's are `ProjectShelf`'s, a document's are among
/// its thread's changes, and a picture's are in the transcript it was pressed in.
///
/// ## Rules
///
/// `ProjectViewerModelTests` checks them after every step:
///
/// - V1 what is viewed is what the person opened last, until they close it, go to another place
///   or the project or session it came from is gone. A file that was removed stays, and its
///   page says so.
/// - V2 the chat beside it is the one it was opened from, or the one the person turned to
///   since. A thread that is gone gives way to its project's conversation.
/// - V3 a closed chat stays closed while the person turns from one file to the next.
/// - V4 the zoom is a picture's own: another one starts fitted, and it never leaves its range.
/// - V5 Escape closes the comment box that is open on what is viewed, and otherwise the view.
///   A box on another document is not on the screen, so it never takes the key.
public struct ProjectViewer: Sendable, Equatable {
    public enum Item: Sendable, Equatable {
        /// One of a project's shared files, by its name.
        case file(project: String, name: String)
        /// One document among a thread's changes, by its path.
        case document(project: String, ticket: String, path: String)
        /// A picture of a transcript, by its place there.
        case picture(id: String)
    }

    /// What is docked beside it.
    public enum Chat: Sendable, Equatable {
        case project(String)
        case thread(project: String, ticket: String)
        case session(String)

        public var project: String? {
            switch self {
            case .project(let project), .thread(let project, _): project
            case .session: nil
            }
        }
    }

    /// What Escape closes.
    public enum Escape: Sendable, Equatable {
        /// The comment box of the project.
        case comment(project: String)
        case view
    }

    public enum Zoom: Sendable, Equatable { case closer, wider, fitted }

    public enum Event: Sendable, Equatable {
        case open(Item, from: Chat)
        /// Another file, document or picture in this one's place.
        case turn(Item)
        case chat(isOpen: Bool)
        case zoom(Zoom)
        case close
        /// What a person did on a project's page, or in the chat docked here, which is one.
        case page(ProjectWindow.Event)
        /// The window went to another place.
        case left
    }

    public struct Shown: Sendable, Equatable {
        public fileprivate(set) var item: Item
        public fileprivate(set) var chat: Chat
        public fileprivate(set) var isChatOpen = true
        /// How many steps closer than fitted, up to `ProjectViewer.closest`.
        public fileprivate(set) var zoom = 0
    }

    public static let closest = 5

    public private(set) var shown: Shown?

    public init() {}

    /// How large a picture is drawn, where 1 fits it to the view.
    public var scale: Double { (0..<(shown?.zoom ?? 0)).reduce(1) { scale, _ in scale * 1.5 } }

    /// The shared file that is read, which its project's shelf follows.
    public var file: (project: String, name: String)? {
        if case .file(let project, let name)? = shown?.item { (project, name) } else { nil }
    }

    /// What Escape closes now. `box` is the document whose comment box is open in a project,
    /// as `ProjectRemarks.open` names it.
    public func escape(box: (String) -> String?) -> Escape {
        let project: String
        let read: RemarkSubject
        switch shown?.item {
        case .file(let id, let name)?: (project, read) = (id, RemarkSubject(name: name, ticket: nil, version: 0))
        case .document(let id, let ticket, let path)?: (project, read) = (id, RemarkSubject(name: path, ticket: ticket, version: nil))
        case .picture?, nil: return .view
        }
        return box(project) == read.place ? .comment(project: project) : .view
    }

    public mutating func apply(_ event: Event) {
        switch event {
        case .open(let item, let chat):
            shown = Shown(item: item, chat: chat)
        case .turn(let item):
            guard shown != nil, shown?.item != item else { return }
            shown?.item = item
            shown?.zoom = 0
        case .chat(let isOpen):
            shown?.isChatOpen = isOpen
        case .zoom(let zoom):
            guard let at = shown?.zoom else { return }
            shown?.zoom = switch zoom {
            case .closer: min(Self.closest, at + 1)
            case .wider: max(0, at - 1)
            case .fitted: 0
            }
        case .close, .left:
            shown = nil
        case .page(let event):
            follow(event)
        }
    }

    /// Keeps the view true of the projects that are held now, and of the sessions that are
    /// listed once any daemon said which they are.
    public mutating func settle(_ projects: [ProjectState], sessions: AppCore.Catalogue) {
        switch shown?.chat {
        case nil: break
        case .session(let id)?:
            if case .listing(let listed) = sessions, !listed.contains(id) { shown = nil }
        case .project(let id)?:
            if !projects.contains(where: { $0.id == id }) { shown = nil }
        case .thread(let id, let ticket)?:
            switch ProjectSelection.settled(.ticket(project: id, ticket: ticket), projects: projects) {
            case nil: shown = nil
            case .project?: shown?.chat = .project(id)
            case .ticket?: break
            }
        }
    }

    /// The chat docked here has the page's own controls, so a press in it reaches the page. One
    /// that leads to a thread of the project, or back from one, turns the chat. Any other asks
    /// to see the page, which this covers.
    private mutating func follow(_ event: ProjectWindow.Event) {
        guard let project = shown?.chat.project else { return }
        switch event {
        case .select(.ticket(project, let ticket)?):
            shown?.chat = .thread(project: project, ticket: ticket)
            shown?.isChatOpen = true
        case .back:
            shown?.chat = .project(project)
        case .select, .widen, .narrow:
            shown = nil
        case .tab, .pane, .search:
            break
        }
    }
}
