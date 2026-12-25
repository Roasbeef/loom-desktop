import LoomKit
import MissionKit

/// Now's list and what it has open, as a value.
///
/// `WorkRule` says which rows there are. This value holds what a person did with them: what is
/// open, what the list is narrowed to, and what comes next once something is decided. Those
/// were spread over the inbox's opening, its folder and three views, and each moved on its own.
///
/// ## What may open by itself
///
/// A person decides an approval by pressing a button where a button was. If the pane changes
/// under the pointer, the press lands on something they did not read. So the pane moves only
/// when a person acts, with two exceptions that open nothing that can be approved: the first
/// row, when nothing is open, and the next row, after they settled the one before. An approval
/// is offered instead, by name, and opens when they ask for it. Nothing opens while they type,
/// since what they are writing is about what they see.
///
/// ## Flow
///
/// `settle` runs after each refresh, `choose` and `openNext` on a person's own act, and
/// `advance` once what they settled waits no more. `next` is what the pane offers.
///
/// ## Invariants
///
/// `WorkBoardModelTests` checks them after every step:
///
/// - W1 everything that waits on a person is a row that is drawn, or is counted in
///   `hiddenWaiting` while a filter or a search hides it.
/// - W2 an approval opens only by a person's own act.
/// - W3 a refresh never moves what is open while it is listed.
/// - W4 nothing opens by itself while a person types.
/// - W5 a piece of work has one row, and a ticket and its worker's session are one piece.
/// - W6 what waits is first, in the order of what it stops and then of the longest wait.
/// - W7 what is offered next is waiting, and is not what is open.
/// - W8 what is open is drawn while it is listed, in a folded band too, unless the filter or
///   the search leaves it out.
public struct WorkBoard: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        /// The person came to Now. The first row opens for them, whatever it is, because they
        /// have not begun to read.
        case arrived
        /// The window was moved to Now because what it showed is gone. The person did not come
        /// to read, so nothing opens that could not open by itself.
        case brought
        case left
        case choose(InboxSelection)
        /// Something elsewhere names a thread to read. The filter is dropped so it is drawn.
        case open(InboxSubject)
        case openNext
        case filter(WorkFilter)
        case search(String)
        /// Unfolds or folds the bands that are not in front of the person.
        case unfold(WorkBand, Bool)
        /// The person decided, answered or closed this, and the daemon took it.
        case decided(InboxSubject)
        case typing(Bool)
    }

    public private(set) var rows: [WorkRow] = []
    public private(set) var opening = InboxOpening.none
    public private(set) var filter = WorkFilter.everything
    public private(set) var query = ""
    /// What the pane offers to open, when it opened nothing itself.
    public private(set) var next: InboxSubject?

    private var machines: [String] = []
    private var isHere = false
    private var isTyping = false
    /// The person arrived and nothing has been read to open for them yet.
    private var isArriving = false
    /// What the person just settled, until it stops waiting.
    private var settled: InboxSubject?
    private var unfolded: [WorkBand: Bool] = [:]
    /// When each row the person opened had last changed, so it is drawn as read until it
    /// changes again.
    private var read: [InboxSubject: Int?] = [:]

    public init() {}

    // MARK: What the list draws

    /// The rows the filter and the search keep.
    public var shown: [WorkRow] { WorkRule.shown(rows, filter: filter, query: query) }

    public var sections: [WorkSection] { WorkRule.sections(shown) }

    /// How many rows that wait on the person the filter or the search hides.
    public var hiddenWaiting: Int { rows.filter(\.isWaiting).count - shown.filter(\.isWaiting).count }

    /// Whether a band draws its rows. What waits is never folded, and neither is a search's
    /// answer. The rest gives way when much is waiting, and what is over is folded until asked
    /// for.
    public func isUnfolded(_ band: WorkBand) -> Bool {
        if band == .waiting || !query.isEmpty || filter != .everything { return true }
        if let chosen = unfolded[band] { return chosen }
        return band != .earlier && rows.filter(\.isWaiting).count <= WorkRule.foldsAfter
    }

    /// The rows a band draws. A folded band still draws what is open, so the pane never shows
    /// something no row of the list is marked for.
    public func drawnRows(of section: WorkSection) -> [WorkRow] {
        isUnfolded(section.band) ? section.rows : section.rows.filter { opening.selection == .thread($0.subject) }
    }

    /// The selections the list draws, top to bottom, which Next and Previous step through. A
    /// machine that is down stops what depends on it, so it follows what waits.
    public var drawn: [InboxSelection] {
        let rows = drawnRows
        return rows.filter(\.isWaiting).map { .thread($0.subject) } + machines.map { .machine($0) }
            + rows.filter { !$0.isWaiting }.map { .thread($0.subject) }
    }

    /// Whether a row is drawn as something the person has not looked at.
    public func isUnread(_ row: WorkRow) -> Bool {
        guard row.band == .waiting || row.band == .fresh else { return false }
        guard let seen = read[row.subject] else { return true }
        return seen != row.atMs
    }

    /// The row what is open names, while it is listed.
    public var openRow: WorkRow? {
        guard case .thread(let subject)? = opening.selection else { return nil }
        return rows.first { $0.subject == subject }
    }

    // MARK: Events

    public mutating func apply(_ event: Event) {
        switch event {
        case .arrived:
            guard !isHere else { return }
            isHere = true
            isArriving = true
        case .brought:
            isHere = true
            isArriving = false
        case .left:
            isHere = false
            isArriving = false
            if opening.isResolved { opening = .none }
            settled = nil
        case .choose(let selection):
            choose(selection)
        case .open(let subject):
            filter = .everything
            query = ""
            choose(.thread(subject))
        case .openNext:
            if let next { choose(.thread(next)) }
        case .filter(let filter):
            self.filter = filter
        case .search(let query):
            self.query = query
        case .unfold(let band, let isOpen):
            unfolded[band] = isOpen
        case .decided(let subject):
            if opening.selection == .thread(subject) { settled = subject }
        case .typing(let isTyping):
            self.isTyping = isTyping
        }
        offer()
    }

    /// Takes the rows of a refresh. `isRead` is whether any daemon has answered, since before
    /// that an empty list says nothing.
    public mutating func settle(_ rows: [WorkRow], machines: [String], isRead: Bool) {
        self.rows = rows
        self.machines = machines
        let threads = rows.map(\.thread)
        let place: InboxPlace = isHere ? .inbox : .elsewhere

        // Whether anything opens by itself is decided below, so this only keeps what is open.
        if opening.selection != nil { opening = InboxRule.settle(opening, rows: threads, machines: machines, place: place) }
        read = read.filter { entry in rows.contains { $0.subject == entry.key } }

        if isHere, let settled, opening.selection == .thread(settled), opening.isResolved || openRow?.isWaiting == false {
            advance()
        } else if isHere, opening.selection == nil, isRead {
            openFirst()
        }
        if isRead { isArriving = false }
        offer()
    }

    private mutating func choose(_ selection: InboxSelection) {
        let opened = InboxRule.open(selection, from: opening, rows: rows.map(\.thread), machines: machines)
        guard opened.selection == selection, !opened.isResolved else { return }
        opening = opened
        isArriving = false
        settled = nil
        markRead()
    }

    private mutating func openFirst() {
        guard let row = drawnRows.first else {
            if isArriving, let machine = machines.first { choose(.machine(machine)) }
            return
        }
        guard isArriving || mayOpenItself(row) else { return }
        choose(.thread(row.subject))
    }

    /// What a person settled waits no more, so the next thing that does opens, unless it may
    /// not open by itself.
    private mutating func advance() {
        settled = nil
        guard let row = waitingNext, mayOpenItself(row) else { return }
        choose(.thread(row.subject))
    }

    private func mayOpenItself(_ row: WorkRow) -> Bool { !isTyping && !row.kind.isApproval }

    private var drawnRows: [WorkRow] { sections.flatMap(drawnRows(of:)) }

    /// The first thing that waits and is not what is open.
    private var waitingNext: WorkRow? {
        rows.first { $0.isWaiting && opening.selection != .thread($0.subject) }
    }

    /// Something is offered whenever what is open asks nothing of the person.
    private mutating func offer() {
        next = openRow?.isWaiting == true ? nil : waitingNext?.subject
    }

    private mutating func markRead() {
        guard let row = openRow else { return }
        read[row.subject] = .some(row.atMs)
    }
}
