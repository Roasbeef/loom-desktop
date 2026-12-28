import LoomKit
import MissionKit

/// The app's decisions that span sessions and daemons, as a value.
///
/// `AppModel` held these as observed properties changed from several places: `trackBoard`
/// recomputed the board from an observation one main-actor turn after an input changed, the
/// views wrote the inbox selection and the project selection directly, and the notifier kept
/// its own copy of the previous board. Here the shell reports the facts it holds, and one step
/// computes the board and Now's list, settles what is open and the project selection against
/// them, plans the notices, and names what to persist, so no surface can see a board the
/// selection has not met.
///
/// Four values it holds have rules and simulations of their own: `WorkBoard`, what Now lists and
/// has open, `ProjectWindow`, what a project's page shows and where, `ProjectViewer`, the file or
/// picture that is read over the window, and `Visits`, the line between seen and new.
///
/// ## What the shell still does
///
/// It gathers `Facts` from the daemons and sessions it owns, so an input that changes in a
/// model is reported one turn later, as the observation did. What changed is that the
/// decisions made from the facts are made in one place, in one step, and are testable.
///
/// ## Invariants
///
/// `AppCoreModelTests` checks them after every step:
///
/// - B2 the board equals `InboxRule.board` recomputed from the facts.
/// - B3 the open thread is a row the board lists, or is marked resolved, or is none, and a
///   refresh never moves it.
/// - B1 the Dock label the shell was last told equals the board's.
/// - B4 the place shown is a session some daemon lists, or the core moved it to Now and
///   said so with `left(session:)`.
/// - B5 the project selection names a project the core holds, and a project's page that lost
///   its project gives way to Now.
/// - B7 the unseen-reply mark of a session is clear while it is the place shown.
/// - N2 a notice is planned at most once per row and kind, and removed when its row leaves
///   the board.
/// - B8 while no daemon answers, `lastKnown` is the last moment one did, and nil otherwise.
/// - P1 every persisted value decodes to the state it came from.
/// - P2 nothing persisted carries a credential, only reply digests, the times of visits and how
///   the project pane was left.
public struct AppCore: Sendable, Equatable {
    /// Where the main window is, as far as the core needs to know.
    public enum Place: Sendable, Equatable {
        /// Now.
        case inbox
        case session(String)
        /// A project's conversation.
        case project(String)
        case other
    }

    /// Which sessions the daemons list, once any daemon has answered. Before that a session the
    /// shell names (at launch, from a saved window) is not judged to be gone.
    public enum Catalogue: Sendable, Equatable {
        case unread
        case listing(Set<String>)
    }

    /// What the shell holds that the board and the marks are computed from.
    public struct Facts: Sendable, Equatable {
        public var threads: [InboxThread] = []
        public var feed: [String: AttentionRow] = [:]
        public var raised: [String: Int] = [:]
        public var reviewing: Set<String> = []
        public var saved: InboxSaved = .unchecked
        public var projects: [ProjectState] = []
        public var machines: [String] = []
        public var catalogue: Catalogue = .unread
        /// A digest of each session's latest reply.
        public var replies: [String: String] = [:]
        /// Every session a person can open, and what each running one is doing.
        public var sessions: [WorkSession] = []
        public var activity: [String: SessionActivity] = [:]
        /// Whether any daemon answers now. What the facts hold is old while none does.
        public var isConnected = false

        public init() {}
    }

    public enum Event: Sendable, Equatable {
        case facts(Facts, now: Int)
        case place(Place, now: Int)
        /// The app came to the front of the screen or left it.
        case front(Bool, now: Int)
        case chooseInbox(InboxSelection?)
        case openInbox(InboxSubject)
        /// What a person did in Now's list or its pane.
        case work(WorkBoard.Event)
        /// What a person did on a project's page, or the page they went to.
        case window(ProjectWindow.Event)
        /// What a person did with the file, document or picture that is read over the window.
        case viewer(ProjectViewer.Event)
        /// The open session shows its latest reply.
        case markSeen(session: String)
        /// The first reply seen from each session counts as read.
        case recordFirstReplies
    }

    public enum Effect: Sendable, Equatable {
        /// Write this value under this key in the preferences.
        case persist(key: String, JSONValue)
        /// Post and remove these notices.
        case notify(NoticePlan)
        /// Clear notices a previous run left for items that resolved while the app was quit.
        case sweep(keeping: Set<String>)
        case dockBadge(String?)
        case navigate(Place)
        /// The session that was shown is no longer listed by any daemon, so the place is now
        /// Now. The shell moves the window there and may say why.
        case left(session: String)
        /// The project whose page was shown is held by no daemon any more, so the window goes to Now.
        case leftProject(String)
    }

    /// The preferences key the reply digests are kept under.
    public static let repliesKey = "seenReplyDigests"

    public private(set) var facts = Facts()
    public private(set) var board = InboxBoard.empty
    public private(set) var work = WorkBoard()
    public private(set) var visits: Visits
    public private(set) var window: ProjectWindow
    public private(set) var viewer = ProjectViewer()
    public private(set) var place: Place = .other
    public private(set) var seenReplies: [String: String]
    /// When the daemons were last heard from, while none of them answers and one did before.
    public private(set) var lastKnown: Int?

    private var previous = InboxBoard.empty
    private var hasSwept = false
    private var isFront = false

    /// Starts from the digests and the visits the last run stored.
    public init(seenReplies: [String: String] = [:], visits: Visits = Visits(), window: ProjectWindow = ProjectWindow()) {
        self.seenReplies = seenReplies
        self.window = window
        self.visits = visits
    }

    /// The project, or the ticket of one, that is open.
    public var selection: ProjectSelection? { window.selection }

    /// What Now has open.
    public var opening: InboxOpening { work.opening }

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .facts(let facts, let now):
            if facts.isConnected { lastKnown = nil } else if self.facts.isConnected { lastKnown = now }
            self.facts = facts
            return settle(now: now)

        case .place(let place, let now):
            if place != self.place { viewer.apply(.left) }
            self.place = place
            return settle(now: now)

        case .front(let isFront, let now):
            self.isFront = isFront
            return settle(now: now)

        case .chooseInbox(let choice):
            if let choice { work.apply(.choose(choice)) }
            return []

        case .work(let event):
            work.apply(event)
            return []

        case .openInbox(let subject):
            place = .inbox
            viewer.apply(.left)
            work.apply(.arrived)
            work.apply(.open(subject))
            return [.navigate(.inbox)]

        case .window(let event):
            let stored = window.stored
            window.apply(event)
            viewer.apply(.page(event))
            return window.stored == stored ? [] : [.persist(key: ProjectWindow.key, window.stored)]

        case .viewer(let event):
            viewer.apply(event)
            return []

        case .markSeen(let session):
            guard let digest = facts.replies[session], seenReplies[session] != digest else { return [] }
            seenReplies[session] = digest
            return [persistReplies()]

        case .recordFirstReplies:
            var changed = false
            for (id, digest) in facts.replies.sorted(by: { $0.key < $1.key }) where seenReplies[id] == nil {
                seenReplies[id] = digest
                changed = true
            }
            return changed ? [persistReplies()] : []
        }
    }

    /// Whether a session finished something while the person was away.
    public func hasUnseenReply(_ session: String) -> Bool {
        guard let digest = facts.replies[session] else { return false }
        if place == .session(session) { return false }
        guard let seen = seenReplies[session] else { return false }
        return seen != digest
    }

    // MARK: Settling

    private var lastNow = 0

    /// Recomputes everything that depends on the facts or the place, in one step.
    private mutating func settle(now: Int) -> [Effect] {
        lastNow = now
        var effects: [Effect] = []
        board = InboxRule.board(
            threads: facts.threads, feed: facts.feed, raised: facts.raised, reviewing: facts.reviewing, saved: facts.saved,
            tickets: ProjectRule.waiting(facts.projects),
            ticketsLeftOut: facts.projects.reduce(0) { $0 + ProjectRule.leftOutWaiting($1) },
            now: now
        )

        // Whether the window is moved to Now here, and not by the person.
        var isBrought = false

        // A session that no daemon lists any more is not left on screen. This comes first, so the thread that opens on arriving at the inbox is settled in this same step.
        if case .session(let id) = place, case .listing(let listed) = facts.catalogue, !listed.contains(id) {
            place = .inbox
            isBrought = true
            effects.append(.left(session: id))
        }

        // A ticket that has gone from its board never leaves the pane naming it, and a project
        // that is gone has no page to stay on.
        window.settle(facts.projects)
        viewer.settle(facts.projects, sessions: facts.catalogue)
        if case .project(let id) = place, !facts.projects.contains(where: { $0.id == id }) {
            place = .inbox
            isBrought = true
            effects.append(.leftProject(id))
        }

        // What was read over a page that is gone goes with it.
        if isBrought { viewer.apply(.left) }

        // Where the person is moves the line first, so the list is drawn against the visit it
        // belongs to.
        var project: String?
        if case .project(let id) = place { project = id }
        if visits.move(isHere: isFront, project: project, now: now) {
            effects.append(.persist(key: Visits.key, visits.stored))
        }

        // What is open is settled against the rows it reads. Arriving opens the first one then,
        // and leaving drops one that is resolved. Being brought here opens no approval.
        work.apply(place != .inbox ? .left : isBrought ? .brought : .arrived)
        work.settle(
            WorkRule.rows(board: board, projects: facts.projects, sessions: facts.sessions, activity: facts.activity, since: visits.since),
            machines: facts.machines, isRead: facts.catalogue != .unread
        )

        // The first board that holds a session is the baseline against which notices a
        // previous run delivered are swept.
        if !hasSwept, board.reported > 0 {
            hasSwept = true
            effects.append(.sweep(keeping: Set(board.rows.compactMap(Notices.notice(of:)).map(\.identifier))))
        }
        let plan = Notices.plan(previous: previous, next: board)
        if board != previous { effects.append(.dockBadge(board.dockLabel)) }
        previous = board
        if !plan.isEmpty { effects.append(.notify(plan)) }
        return effects
    }

    private func persistReplies() -> Effect {
        .persist(key: Self.repliesKey, .object(seenReplies.mapValues { .string($0) }))
    }
}
