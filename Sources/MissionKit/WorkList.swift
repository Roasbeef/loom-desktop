import Foundation
import LoomKit

// Now's list: every piece of work the app knows of, once, in the order a person meets it.
//
// The app had four places that each answered part of one question. The Inbox listed what
// waits, Mission Control what runs, the Agent feed what was said and the Projects gallery
// what is in each project, so one piece of work was in up to four lists and "is there
// anything for me" took four looks. This rule makes the one list that replaces them.
//
// The rule is pure. It reads no clock and calls no daemon: the caller hands it the line
// between seen and new, which `VisitLine` decides.
//
// Four rules shape it.
//
// - What waits on a person is what `InboxRule.board` says waits, and nothing here decides it
//   again. The Dock, the menu bar, the notices and this list then hold one number.
// - A piece of work has one row. A ticket and the session of its worker are one piece, and so
//   are a session and the question it asks. A second row is drawn only when a person owes two
//   different things.
// - A row leads with what is asked and not with who asks, because the first is what a person
//   decides on. Whose it is goes under it.
// - An unknown time is said as unknown. A row with none sorts after those with one.
//
// ## Flow
//
// `WorkRule.rows` → `waiting`, `ticketRow`, `sessionRow` → `sections`, then `shown` for a
// filter and a search, and `headline` for the words over them.

/// The four parts of the list, in the order it draws them.
public enum WorkBand: Int, Sendable, CaseIterable, Comparable {
    /// A person owes it something: a decision, an answer or a read.
    case waiting
    /// It changed while the person was away.
    case fresh
    case working
    /// Everything else, which is most of it.
    case earlier

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What a row is about.
public enum WorkKind: Sendable, Equatable {
    /// Stopped on an approval. `count` is how many the session has pending.
    case approval(count: Int)
    /// A session that is not running and still waits, by what its saved summary counts.
    case savedNeed(approvals: Int, asks: Int)
    case question
    case failure
    /// A failed check that nobody is handling. It is read, as the web view has it.
    case check
    case review
    /// A project's router said something to the person.
    case answer
    /// Finished, or idle after saying something.
    case result
    case find
    case working
    case idle
    case saved

    /// The order within what waits: what stops an agent before what only waits to be read.
    var rank: Int {
        switch self {
        case .approval: return 0
        case .savedNeed(let approvals, _): return approvals > 0 ? 0 : 1
        case .question: return 1
        case .failure: return 2
        case .check: return 3
        case .review: return 4
        default: return 5
        }
    }

    public var isApproval: Bool {
        switch self {
        case .approval: return true
        case .savedNeed(let approvals, _): return approvals > 0
        default: return false
        }
    }

    /// How many things a row of this kind adds to the number a person is told waits.
    var needs: Int {
        if case .savedNeed(let approvals, let asks) = self { return approvals + asks }
        return rank <= WorkKind.failure.rank ? 1 : 0
    }

    /// The word a screen reader says for the row's glyph.
    public var word: String {
        switch self {
        case .approval: return "Approval"
        case .question: return "Question"
        case .savedNeed: return "Saved, waiting on you"
        case .failure: return "Failed"
        case .check: return "Check failed"
        case .review: return "Ready to review"
        case .answer: return "Answered"
        case .result: return "Finished"
        case .find: return "Found"
        case .working: return "Working"
        case .idle: return "Idle"
        case .saved: return "Saved"
        }
    }
}

/// One row of the list.
public struct WorkRow: Sendable, Equatable, Identifiable {
    public let kind: WorkKind
    public let band: WorkBand
    /// What is asked, or the work's own name when nothing is. External text.
    public let title: String
    /// Whose it is, under the title. External text.
    public let detail: String
    public let project: String?
    /// When the wait, the turn or the last word began, in Unix milliseconds.
    public let atMs: Int?
    public let pullRequest: String?
    /// The same thread as the panes and the windows name it.
    public let thread: InboxRow

    public var subject: InboxSubject { thread.subject }
    public var id: String { subject.key }
    public var isWaiting: Bool { band == .waiting }
}

/// A session as the list reads it, stated by the daemon that holds it.
public struct WorkSession: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// The project it is in, as `ProjectPlaces.project` says.
    public let project: String?
    public let standing: ProjectStanding?
    public let isResident: Bool
    public let createdMs: Int?

    public init(id: String, name: String, project: String?, standing: ProjectStanding?, isResident: Bool, createdMs: Int?) {
        self.id = id
        self.name = name
        self.project = project
        self.standing = standing
        self.isResident = isResident
        self.createdMs = createdMs
    }

    /// A daemon's session, or nil for a record nobody can open.
    public init?(_ record: SessionRecord, among projects: [ProjectSummary]) {
        guard ProjectPlaces.isListed(record) else { return nil }
        self.init(
            id: record.id, name: record.title, project: ProjectPlaces.project(of: record, among: projects),
            standing: record.standing, isResident: record.state.isResident,
            createdMs: Int(record.createdAt.timeIntervalSince1970 * 1000)
        )
    }
}

/// A band with its rows, ready to draw.
public struct WorkSection: Sendable, Equatable, Identifiable {
    public let band: WorkBand
    public let rows: [WorkRow]
    public var id: WorkBand { band }

    /// How many things its rows owe a decision, an answer or a look at a failure.
    public var needs: Int { rows.reduce(0) { $0 + $1.kind.needs } }

    /// How many of its rows wait only to be read. No agent is stopped for one, so a heading
    /// says them apart, as the headline does.
    public var reviews: Int { WorkRule.reading(rows) }
}

/// What the list is narrowed to.
public enum WorkFilter: String, Sendable, CaseIterable {
    case everything = "Everything"
    case decisions = "Decisions"
    case reviews = "To review"
    case results = "Results"
    case finds = "Finds"

    func holds(_ kind: WorkKind) -> Bool {
        switch self {
        case .everything: return true
        case .decisions: return kind.rank <= WorkKind.failure.rank
        case .reviews: return kind == .review || kind == .check
        case .results: return kind == .result || kind == .answer
        case .finds: return kind == .find
        }
    }
}

public enum WorkRule {
    /// How many waiting rows leave room for the rest. With more, the bands below them fold.
    public static let foldsAfter = 7

    // MARK: Rows

    /// Every piece of work, in the order the list draws it.
    ///
    /// - `board` is what `InboxRule.board` made of the same facts.
    /// - `since` is the line the person last left at. What changed after it is new, and with no
    ///   line nothing is.
    public static func rows(
        board: InboxBoard, projects: [ProjectState], sessions: [WorkSession], activity: [String: SessionActivity], since: Int?
    ) -> [WorkRow] {
        // Two daemons that hold one folder hold one project, and the first listing wins.
        var known: Set<String> = []
        let projects = projects.filter { known.insert($0.id).inserted }
        let context = Context(projects: projects, sessions: sessions, activity: activity, since: since)

        let owed = board.rows.filter { $0.group == .needsYou || $0.group == .toReview }
        var rows = owed.map { waiting($0, context) }

        // A session that stopped running while it waited is still owed, and opens to be resumed.
        let saved = board.savedNeeds.compactMap { need in context.sessions[need.sessionID].map { savedNeed(need, $0, context) } }
        rows += saved

        // A piece of work that waits has its row already, whichever of its parts is waiting.
        let owedSessions = Set((owed + saved.map(\.thread)).map(\.sessionID).filter { !$0.isEmpty })
        let owedTickets = Set(owed.map(\.subject).filter { if case .ticket = $0 { return true } else { return false } })

        rows += board.rows.filter { $0.group == .finds }.map { find($0, context) }
        for project in projects {
            for ticket in project.page?.tickets ?? [] {
                let subject = InboxSubject.ticket(project: project.id, ticket: ticket.id)
                if owedTickets.contains(subject) || ticket.session.map(owedSessions.contains) == true { continue }
                rows.append(ticketRow(ticket, subject: subject, in: project, context))
            }
        }
        let threads = Dictionary(board.rows.map { ($0.subject, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        for session in sessions where seen.insert(session.id).inserted && !owedSessions.contains(session.id) {
            if let row = sessionRow(session, thread: threads[.session(session.id)], context) { rows.append(row) }
        }

        var listed: Set<InboxSubject> = []
        return rows.filter { listed.insert($0.subject).inserted }.sorted(by: precedes)
    }

    /// The rows in their bands, empty bands left out.
    public static func sections(_ rows: [WorkRow]) -> [WorkSection] {
        WorkBand.allCases.compactMap { band in
            let members = rows.filter { $0.band == band }
            return members.isEmpty ? nil : WorkSection(band: band, rows: members)
        }
    }

    /// What the daemons say waits and no row shows: what a daemon counts and does not list in
    /// one reply, and tickets past the first page of a board.
    public static func unlisted(_ board: InboxBoard, rows: [WorkRow]) -> Int {
        max(0, board.needing - rows.filter(\.isWaiting).reduce(0) { $0 + $1.kind.needs }) + board.tally.ticketsLeftOut
    }

    private struct Context {
        let projects: [String: ProjectSummary]
        let sessions: [String: WorkSession]
        let activity: [String: SessionActivity]
        let since: Int?

        init(projects: [ProjectState], sessions: [WorkSession], activity: [String: SessionActivity], since: Int?) {
            self.projects = Dictionary(projects.map { ($0.id, $0.summary) }, uniquingKeysWith: { first, _ in first })
            self.sessions = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.activity = activity
            self.since = since
        }

        func isNew(_ atMs: Int?) -> Bool {
            guard let atMs, let since else { return false }
            return atMs > since
        }

        func name(_ project: String?) -> String? { project.flatMap { projects[$0]?.name } }

        /// The project a session is part of, whichever part it plays.
        func project(ofSession id: String) -> String? {
            guard let session = sessions[id] else { return nil }
            switch session.standing {
            case .router(let project)?, .worker(let project, _)?: return project
            case nil: return session.project
            }
        }
    }

    /// A row the inbox says a person owes something.
    private static func waiting(_ row: InboxRow, _ context: Context) -> WorkRow {
        let project: String?
        let kind: WorkKind
        let title: String
        var under = row.name
        switch row.kind {
        case .approval:
            let count = context.activity[row.sessionID]?.approvals ?? 1
            kind = .approval(count: count)
            title = count > 1 ? "\(count) approvals: \(row.name)" : "Approval: \(row.name)"
            under = "stopped until you decide"
        case .failed:
            (kind, title) = (.failure, "Failed: \(row.name)")
            under = "its last run failed"
        case .stuck:
            (kind, title) = (.failure, "Stuck: \(row.name)")
            under = row.head
        case .ask:
            (kind, title) = (.question, row.head)
        case .ticket(let lane):
            (kind, title, under) = ticketWords(row, lane: lane, context)
        default:
            (kind, title) = (.review, "Review: \(row.name)")
            under = "finished, with changes to read"
        }
        if case .ticket(let id, _) = row.subject { project = id } else { project = context.project(ofSession: row.sessionID) }
        return WorkRow(
            kind: kind, band: .waiting, title: title, detail: joined(context.name(project), under), project: project,
            atMs: row.since, pullRequest: row.ticket?.pullRequest, thread: row
        )
    }

    /// A session that is not running and waits, from the catalogue's summary of it.
    private static func savedNeed(_ need: SavedAttention, _ session: WorkSession, _ context: Context) -> WorkRow {
        let project = context.project(ofSession: session.id)
        let name = InboxRule.shownName(InboxThread(id: session.id, name: session.name, activity: nil))
        let count = need.pendingApprovals + need.openAsks
        let title: String
        switch (need.pendingApprovals, need.openAsks) {
        case (1, 0): title = "Approval: \(name)"
        case (0, 1): title = "Question: \(name)"
        case (_, 0): title = "\(count) approvals: \(name)"
        case (0, _): title = "\(count) questions: \(name)"
        default: title = "\(count) waiting: \(name)"
        }
        return WorkRow(
            kind: .savedNeed(approvals: need.pendingApprovals, asks: need.openAsks), band: .waiting, title: title,
            detail: joined(context.name(project), "saved, resume it to answer"), project: project, atMs: need.oldestOpenAt, pullRequest: nil,
            thread: InboxRow(
                subject: .session(session.id), kind: .quiet, group: .quiet, name: name, head: title,
                since: need.oldestOpenAt, now: need.oldestOpenAt ?? 0
            )
        )
    }

    /// What a waiting ticket asks, from the stage word its row carries.
    private static func ticketWords(_ row: InboxRow, lane: TicketLane, _ context: Context) -> (WorkKind, String, String) {
        guard let ticket = row.ticket else {
            return (lane == .reviewing ? .review : .question, row.name, "")
        }
        let name = row.name
        switch ticket.stage {
        case .personAnswer:
            guard let question = ticket.question else { return (.question, "Question: \(name)", "") }
            return (.question, InboxRule.cut(InboxRule.oneLine(question.text)), name)
        case .personReview: return (.review, "Review: \(name)", ticket.review.map(InboxRule.oneLine) ?? "ready to read")
        case .personCheck: return (.check, "Check failed: \(name)", "nobody is handling it")
        case .personFailed: return (.failure, "Could not start: \(name)", ticket.failure.map(InboxRule.oneLine) ?? "")
        case .personBlocked: return (.failure, "Blocked: \(name)", ticket.question.map { InboxRule.oneLine($0.text) } ?? "the worker cannot go on")
        case .personDelivery: return (.failure, "Not delivered: \(name)", "a message never reached the worker")
        default: return (lane == .reviewing ? .review : .question, name, ticket.stage.word)
        }
    }

    private static func find(_ row: InboxRow, _ context: Context) -> WorkRow {
        let project = context.project(ofSession: row.sessionID)
        return WorkRow(
            kind: .find, band: context.isNew(row.since) ? .fresh : .earlier, title: "Found: \(row.head)",
            detail: joined(context.name(project), "noticed by \(row.name)"), project: project, atMs: row.since,
            pullRequest: nil, thread: row
        )
    }

    /// A ticket nobody owes anything.
    private static func ticketRow(_ ticket: ProjectTicket, subject: InboxSubject, in project: ProjectState, _ context: Context) -> WorkRow {
        let worker = ticket.session.flatMap { context.activity[$0] }
        let at = [worker?.lastMessageAt, ticket.openedMs].compactMap { $0 }.max()
        let kind: WorkKind
        let band: WorkBand
        var since = at
        switch ticket.stage {
        case .working, .queued:
            (kind, band) = (.working, .working)
            since = worker?.turnStartedAt ?? ticket.openedMs
        case .ended: (kind, band) = (.result, context.isNew(at) ? .fresh : .earlier)
        default: (kind, band) = (.idle, context.isNew(at) ? .fresh : .earlier)
        }
        let name = ProjectRule.titleWords(ticket)
        let said = kind == .working ? worker.flatMap(InboxRule.said).map(InboxRule.oneLine) : nil
        return WorkRow(
            kind: kind, band: band, title: name,
            detail: joined(project.summary.name, said ?? ProjectRule.gloss(ticket.stage)), project: project.id, atMs: since,
            pullRequest: ticket.pullRequest,
            thread: InboxRow(
                subject: subject, kind: .ticket(.reviewing), group: .updates, name: name,
                head: ProjectRule.head(ProjectTicketRef(project: project.id, projectName: project.summary.name, ticket: ticket)),
                since: since, now: since ?? 0, ticket: ticket
            )
        )
    }

    /// A session nobody owes anything, or nil when another row stands for it.
    private static func sessionRow(_ session: WorkSession, thread: InboxRow?, _ context: Context) -> WorkRow? {
        let activity = context.activity[session.id]
        let isWorking = session.isResident && activity?.state == .working
        let said = activity.flatMap(InboxRule.said).map(InboxRule.oneLine)
        let project = context.project(ofSession: session.id)
        let name = InboxRule.shownName(InboxThread(id: session.id, name: session.name, activity: nil))
        var title = name
        var kind: WorkKind
        var band: WorkBand
        switch session.standing {
        case .worker?:
            // Its ticket stands for it.
            return nil
        case .router?:
            // A router that is only idle is the project itself, which the sidebar lists.
            let isNew = context.isNew(activity?.lastMessageAt)
            guard session.isResident, isWorking || isNew, let owner = context.name(project) else { return nil }
            (kind, band) = isNew && !isWorking ? (.answer, .fresh) : (.working, .working)
            title = kind == .answer ? "\(owner) answered" : "\(owner) is reading its messages"
        case nil:
            if isWorking {
                (kind, band) = (.working, .working)
            } else if !session.isResident {
                (kind, band) = (.saved, .earlier)
            } else {
                kind = said == nil ? .idle : .result
                band = said != nil && context.isNew(activity?.lastMessageAt) ? .fresh : .earlier
            }
        }
        let at = isWorking ? activity?.turnStartedAt : activity?.lastMessageAt ?? session.createdMs
        let owner = kind == .answer ? nil : context.name(project)
        let words = said ?? (kind == .saved ? "saved" : kind == .working ? "working" : "idle")
        let boardKind: InboxKind = kind == .working ? .working : said == nil ? .quiet : .waiting
        return WorkRow(
            kind: kind, band: band, title: title, detail: joined(owner, InboxRule.cut(words)), project: project, atMs: at,
            pullRequest: nil,
            thread: thread ?? InboxRow(
                subject: .session(session.id), kind: boardKind, group: InboxRule.group(of: boardKind), name: name,
                head: InboxRule.cut(said ?? name), since: at, now: at ?? 0
            )
        )
    }

    private static func joined(_ parts: String?...) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    /// What waits is by what it stops and then the longest wait first. A run that started
    /// first stays first, so a row of working agents does not move while they work. The rest
    /// is newest first.
    private static func precedes(_ left: WorkRow, _ right: WorkRow) -> Bool {
        if left.band != right.band { return left.band < right.band }
        if left.band == .waiting, left.kind.rank != right.kind.rank { return left.kind.rank < right.kind.rank }
        switch (left.atMs, right.atMs) {
        case (let a?, let b?) where a != b:
            return left.band == .waiting || left.band == .working ? a < b : a > b
        case (.some, nil): return true
        case (nil, .some): return false
        default: return left.id.utf8.lexicographicallyPrecedes(right.id.utf8)
        }
    }

    // MARK: Narrowing

    /// The rows a filter and a search keep: those of the filter's kinds that hold every word
    /// typed, in their title or under it.
    public static func shown(_ rows: [WorkRow], filter: WorkFilter, query: String) -> [WorkRow] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return rows.filter { row in
            guard filter.holds(row.kind) else { return false }
            let text = "\(row.title) \(row.detail) \(row.thread.name)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    /// A pull request's number as a row names it, or its bare name when the address has none.
    public static func pullRequestWords(_ address: String) -> String {
        guard let last = address.split(separator: "/").last, !last.isEmpty, last.allSatisfy(\.isNumber) else { return "Pull request" }
        return "PR \(last)"
    }

    // MARK: Words

    /// The line over the list. It counts what `InboxBoard.needing` counts, so it says the
    /// number the Dock does.
    public static func headline(_ board: InboxBoard, rows: [WorkRow]) -> String {
        if board.needing > 0 { return "\(board.needing) waiting on you" }
        let reading = reading(rows)
        return reading > 0 ? "\(reading) to review" : "Nothing needs you"
    }

    /// The line under the headline: what waits to be read, and what is running.
    public static func subline(_ board: InboxBoard, rows: [WorkRow]) -> String {
        let reading = board.needing > 0 ? reading(rows) : 0
        let working = rows.filter { $0.band == .working }.count
        let running = switch working {
        case 0: "No agent is working"
        case 1: "1 agent is working"
        default: "\(working) agents are working"
        }
        let rest = board.needing == 0 && self.reading(rows) == 0 ? " You can stop here." : ""
        return (reading > 0 ? "\(reading) to review. " : "") + running + "." + rest
    }

    static func reading(_ rows: [WorkRow]) -> Int {
        rows.filter { $0.kind == .review || $0.kind == .check }.count
    }

    /// The most urgent thing a project holds, which its row in the sidebar draws.
    public static func state(of project: String, rows: [WorkRow]) -> WorkKind? {
        // The rows are in the list's order, so the first is the most urgent.
        rows.first { $0.project == project && ($0.band == .waiting || $0.band == .working) }?.kind
    }
}
