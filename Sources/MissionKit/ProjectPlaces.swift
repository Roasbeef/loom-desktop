import Foundation
import LoomKit

// A project as a place to work: which sessions are in it, what its work list holds, and
// what its card says. A project's page, Now and the sidebar all read
// these values, so the three cannot disagree about what is in a project or what in it
// waits on the owner.
//
// The rule is pure. It reads no clock and calls no daemon.
//
// Two rules shape it.
//
// - Membership is the daemon's to say. A daemon that keeps members (loom's
//   protocol-change/138) marks each session it holds in a project, and a session in the
//   project's folder that is not marked is not in the project. A daemon from before that
//   records nothing, so there a session counts by the folder it works in.
// - Work is grouped by whose move it is, in the inbox's order, so a person reads one
//   vocabulary: what needs you, what is ready to read, what is running, and what is quiet.
//   A ticket keeps the daemon's own stage word in its detail line.
//
// ## Flow
//
// `project(of:)` → `work` → `card`

/// Whose move a piece of work is, in the order the groups are drawn.
public enum ProjectWorkGroup: Int, Sendable, CaseIterable, Comparable {
    case needsYou, toReview, working, idle, saved, ended

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .needsYou: return "Needs you"
        case .toReview: return "To review"
        case .working: return "Working"
        case .idle: return "Idle"
        case .saved: return "Saved"
        case .ended: return "Ended"
        }
    }

    /// Whether the group is drawn folded until a person opens it. Saved and ended work
    /// waits on nobody, and there is usually much more of it than of the rest.
    public var startsFolded: Bool { self == .saved || self == .ended }

    /// The state glyph the group's rows draw.
    public var liveness: AgentCard.Liveness {
        switch self {
        case .needsYou: return .needsYou
        case .working: return .working
        case .toReview, .idle: return .idle
        case .saved, .ended: return .off
        }
    }
}

/// One piece of a project's work: a ticket, or a session.
public struct ProjectWorkItem: Sendable, Equatable, Identifiable {
    /// What a click on the row opens.
    public enum Target: Sendable, Equatable, Hashable {
        case ticket(String)
        case session(String)
    }

    public let id: String
    public let title: String
    /// The line under the title, or empty when there is nothing to add.
    public let detail: String
    public let group: ProjectWorkGroup
    public let target: Target
    /// The last time anything was known to happen to it, in Unix milliseconds.
    public let atMs: Int?
    /// The address of the pull request the work opened.
    public var pullRequest: String?
}

/// A group of a project's work with its rows, newest first.
public struct ProjectWorkSection: Sendable, Equatable, Identifiable {
    public let group: ProjectWorkGroup
    public let items: [ProjectWorkItem]
    public var id: ProjectWorkGroup { group }
}

/// What a list of projects draws for one of them.
public struct ProjectCard: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// The owner's description, or the folder when there is none.
    public let about: String
    /// What waits on an answer or a decision of the owner's, as the inbox's badge counts it.
    /// Work to read is `reviewing`, so the two never disagree.
    public let needing: Int
    public let reviewing: Int
    public let working: Int
    /// Every ticket the project has had, the ended ones too.
    public let tickets: Int
    public let sessions: Int
    public let lastMs: Int?

    /// The card's figures in words. What needs the owner is left out, because the card
    /// draws that apart and in amber.
    public var words: String {
        var parts: [String] = []
        if reviewing > 0 { parts.append("\(reviewing) to review") }
        if working > 0 { parts.append("\(working) working") }
        if tickets > 0 { parts.append(tickets == 1 ? "1 ticket" : "\(tickets) tickets") }
        if sessions > 0 { parts.append(sessions == 1 ? "1 session" : "\(sessions) sessions") }
        return parts.isEmpty ? "No work yet" : parts.joined(separator: " \u{00B7} ")
    }

    /// What waits on the owner, for the line under a page's title.
    public var waiting: String {
        var parts: [String] = []
        if needing > 0 { parts.append(needing == 1 ? "1 needs you" : "\(needing) need you") }
        if reviewing > 0 { parts.append("\(reviewing) to review") }
        return parts.isEmpty ? "Nothing needs you" : parts.joined(separator: " \u{00B7} ")
    }
}

/// What the middle of a project's page draws.
public enum ProjectMiddle: Sendable, Equatable {
    case ticket(String)
    /// What the owner and the router said to each other.
    case talk
    /// The conversation was asked for, or could not be read, which `problem` says.
    case reading(problem: String?)
    /// The router's transcript, from a daemon that serves no conversation.
    case transcript
    /// What the project is for, before its router has said anything. `savedRouter` is the
    /// router's session when it is saved, since the earlier conversation is then in it and
    /// cannot be read here without opening it.
    case welcome(savedRouter: String?)
}

public enum ProjectPlaces {
    // MARK: The page

    /// What the page draws in the middle. `hasWords` is whether a lane to the router has
    /// brought any of its transcript, which counts only while there is no conversation to read.
    public static func middle(
        selection: ProjectSelection?, talk: ProjectTalkRule.Reading, router: SessionRecord?, hasWords: Bool
    ) -> ProjectMiddle {
        if case .ticket(_, let ticket)? = selection { return .ticket(ticket) }
        switch talk {
        case .entries: return .talk
        case .unread(let problem): return .reading(problem: problem)
        case .unserved where hasWords: return .transcript
        case .empty, .unserved: break
        }
        return .welcome(savedRouter: router.flatMap { $0.state.isResident ? nil : $0.id })
    }

    /// The session the page opens a lane to: its router, while that runs and there is no
    /// conversation to read in its place. Opening a saved one would take one of the daemon's
    /// slots, which is the owner's choice.
    public static func lane(router: SessionRecord?, talk: ProjectTalkRule.Reading) -> String? {
        guard talk == .unserved else { return nil }
        return router.flatMap { $0.state.isResident ? $0.id : nil }
    }

    // MARK: Membership

    /// The project a session is in, among the projects of the daemon that holds the
    /// session, or nil when it is in none. A router and a worker are parts of a project
    /// and not conversations in it, so they are in none here.
    public static func project(of record: SessionRecord, among projects: [ProjectSummary]) -> String? {
        guard record.standing == nil else { return nil }
        if let member = record.membership { return projects.contains { $0.id == member } ? member : nil }

        // An executor's workspace is a name and not a path, so it is never compared.
        guard record.executor == nil, record.pool == nil else { return nil }
        return projects.first { !$0.keepsMembers && !$0.workspace.isEmpty && $0.workspace == record.workspace }?.id
    }

    // MARK: Work

    /// A project's work, grouped by whose move it is. `sessions` is what the project's
    /// daemon lists, `needing` the sessions the inbox board lists under "Needs you", and
    /// `projects` that daemon's projects. Empty groups are left out.
    public static func work(
        _ project: ProjectState,
        sessions: [SessionRecord],
        activity: [String: SessionActivity],
        needing: Set<String>,
        projects: [ProjectSummary]
    ) -> [ProjectWorkSection] {
        var items = (project.page?.tickets ?? []).map { ticketItem($0, activity: activity, needing: needing) }

        // The router is not a row while it is only running, but nothing else on the page
        // would show that it waits on the owner.
        if let router = project.summary.routerSession, needing.contains(router) {
            items.append(ProjectWorkItem(
                id: "session/\(router)", title: "Router", detail: "The router waits for you.",
                group: .needsYou, target: .session(router), atMs: activity[router]?.lastMessageAt
            ))
        }
        items += sessions
            .filter { isListed($0) && self.project(of: $0, among: projects) == project.id }
            .map { sessionItem($0, activity: activity[$0.id], isNeeding: needing.contains($0.id)) }

        return ProjectWorkGroup.allCases.compactMap { group in
            let found = items.filter { $0.group == group }.sorted(by: newestFirst)
            return found.isEmpty ? nil : ProjectWorkSection(group: group, items: found)
        }
    }

    private static func ticketItem(
        _ ticket: ProjectTicket, activity: [String: SessionActivity], needing: Set<String>
    ) -> ProjectWorkItem {
        // A worker can wait on an approval while its ticket reads as working. The ticket's
        // pane cannot decide an approval, so the row then opens the worker's session.
        let waitingWorker = ticket.session.flatMap { needing.contains($0) && !ticket.stage.needsPerson ? $0 : nil }
        let group: ProjectWorkGroup
        if waitingWorker != nil {
            group = .needsYou
        } else {
            switch ticket.stage {
            case .working, .queued: group = .working
            case .idle: group = .idle
            case .ended: group = .ended
            case let stage where stage.needsPerson:
                group = ProjectRule.lane(of: ticket) == .reviewing ? .toReview : .needsYou
            default: group = .idle
            }
        }

        // The daemon's word leads, and a ticket with nothing of its own to say is explained.
        let explained: String? = group == .ended ? nil : ProjectRule.gloss(ticket.stage)
        let said = ticket.question?.text ?? ticket.failure ?? explained
        let detail = [ticket.stage.word, waitingWorker == nil ? said.map(InboxRule.oneLine) : "the worker waits for you"]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        return ProjectWorkItem(
            id: "ticket/\(ticket.id)", title: ProjectRule.titleWords(ticket), detail: detail, group: group,
            target: waitingWorker.map { .session($0) } ?? .ticket(ticket.id),
            atMs: latest([ticket.session.flatMap { activity[$0] }?.lastMessageAt, ticket.openedMs]), pullRequest: ticket.pullRequest
        )
    }

    private static func sessionItem(_ record: SessionRecord, activity: SessionActivity?, isNeeding: Bool) -> ProjectWorkItem {
        let liveness = Mission.liveness(session: record, activity: activity)
        let group: ProjectWorkGroup
        switch liveness {
        case _ where isNeeding && liveness != .off: group = .needsYou
        case .needsYou: group = .needsYou
        case .working: group = .working
        case .idle, .unknown: group = .idle
        case .off: group = .saved
        }

        // A session that is stopped or stuck says so before it says anything else.
        let standing = SidebarRows.standing(of: record, activity: activity)
        let isPlain = ["working", "idle", "needs you", "saved", "running"].contains(standing)
        let said = activity?.lastMessage ?? record.subtitle
        let line = isPlain ? said.map(InboxRule.oneLine) ?? "" : standing
        return ProjectWorkItem(
            id: "session/\(record.id)", title: record.title, detail: line == record.title ? "" : line, group: group,
            target: .session(record.id), atMs: lastMs(record, activity)
        )
    }

    // MARK: Cards

    /// The card of a project from its work, so a card counts what the page lists.
    public static func card(_ project: ProjectState, work: [ProjectWorkSection]) -> ProjectCard {
        func items(_ group: ProjectWorkGroup) -> [ProjectWorkItem] { work.first { $0.group == group }?.items ?? [] }
        let all = work.flatMap(\.items)

        // A ticket is not a session here even when its row opens its worker, nor is the router.
        let router = "session/\(project.summary.routerSession ?? "")"
        let listed = all.filter { $0.id.hasPrefix("session/") && $0.id != router }

        // A board carries one page. The tickets that wait beyond it are counted, not listed.
        let unlisted = ProjectRule.unlistedWaiting(project)
        let counted = project.summary.counts.values.reduce(0, +)
        return ProjectCard(
            id: project.id,
            name: project.summary.name,
            about: project.summary.about.map(InboxRule.oneLine) ?? FolderPicker.abbreviate(project.summary.workspace),
            needing: items(.needsYou).count + unlisted.answering,
            reviewing: items(.toReview).count + unlisted.reviewing,
            working: items(.working).count,
            tickets: max(counted, project.page?.tickets.count ?? 0),
            sessions: listed.count,
            lastMs: latest(all.map(\.atMs) + [project.summary.createdMs])
        )
    }

    /// The order of projects: most recent activity first, a project with none last, then by
    /// name. What needs the owner does not move a card, so a card stays where a person
    /// last saw it until something happens in the project.
    public static func ordered(_ cards: [ProjectCard]) -> [ProjectCard] {
        cards.sorted { left, right in
            if left.lastMs != right.lastMs { return (left.lastMs ?? .min) > (right.lastMs ?? .min) }
            return byName((left.name, left.id), (right.name, right.id))
        }
    }

    // MARK: Helpers

    static func byName(_ left: (name: String, id: String), _ right: (name: String, id: String)) -> Bool {
        let (a, b) = (left.name.lowercased(), right.name.lowercased())
        return a == b ? left.id < right.id : a < b
    }

    /// A reservation without a failure is a create still in flight, and a moved session is
    /// this daemon's tombstone. Neither is work a person can open.
    static func isListed(_ record: SessionRecord) -> Bool {
        if record.hasMoved { return false }
        if case .reserved(let failure) = record.state { return failure != nil }
        return true
    }

    private static func lastMs(_ record: SessionRecord, _ activity: SessionActivity?) -> Int? {
        latest([activity?.lastMessageAt, activity?.turnStartedAt, Int(record.createdAt.timeIntervalSince1970 * 1000)])
    }

    private static func latest(_ times: [Int?]) -> Int? { times.compactMap { $0 }.max() }

    private static func newestFirst(_ left: ProjectWorkItem, _ right: ProjectWorkItem) -> Bool {
        if left.atMs != right.atMs { return (left.atMs ?? .min) > (right.atMs ?? .min) }
        return left.id < right.id
    }
}
