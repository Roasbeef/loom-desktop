import Foundation
import LoomKit
import MissionKit

/// The sidebar's data, which the view and the debug snapshot both read so that a
/// test of one is a test of the other.
extension AppModel {
    /// The machine whose tools a session uses. A single machine has only one name.
    func machine(of record: SessionRecord) -> String {
        placement(of: record)?.hands ?? "This machine"
    }

    /// The pointer a linked git worktree keeps at its top, which names the
    /// repository it belongs to. Only a daemon on this Mac has a workspace this
    /// app can read.
    func gitPointer(of record: SessionRecord) -> String? {
        guard record.executor == nil, record.pool == nil, daemon(holding: record.id)?.isRemote == false else { return nil }
        return WorkspaceGit.pointer(record.workspace)
    }

    func sidebarSections(grouping: SidebarGrouping, machineFilter: String?) -> [SidebarSection] {
        let records = sessions.filter(isListed)
        return SidebarRows.sections(
            records, activity: activity, grouping: grouping,
            machine: { [self] in machine(of: $0) },
            machineFilter: machineFilter,
            gitPointer: { [self] in gitPointer(of: $0) },
            needing: Set(board.needingSessions),
            projects: grouping == .project ? projectCards : [],
            projectOf: { [self] in project(of: $0) }
        )
    }

    // MARK: Projects as places

    /// The project a session is in, judged among the projects of the daemon that holds it.
    func project(of record: SessionRecord) -> String? {
        guard let daemon = daemon(holding: record.id) else { return nil }
        return ProjectPlaces.project(of: record, among: daemon.projects.map(\.summary))
    }

    /// A project's work as its page and its card list it.
    func projectWork(_ project: ProjectState) -> [ProjectWorkSection] {
        guard let daemon = daemon(holdingProject: project.id) else { return [] }
        return ProjectPlaces.work(
            project, sessions: daemon.sessions, activity: daemon.activity,
            needing: Set(board.needingSessions), projects: daemon.projects.map(\.summary)
        )
    }

    /// Every project's card, in the gallery's order.
    var projectCards: [ProjectCard] {
        ProjectPlaces.ordered(projectStates.map { ProjectPlaces.card($0, work: projectWork($0)) })
    }

    /// Shows the gallery, whichever project was open last.
    func openProjects() {
        projectSelection = nil
        destination = .projects
    }

    /// Shows a project's page.
    func openProject(_ id: String) {
        projectSelection = .project(id)
        destination = .projects
    }

    /// Shows what a row of a project's work names: a ticket beside the project, or a session.
    func open(_ target: ProjectWorkItem.Target, in project: String) {
        switch target {
        case .ticket(let ticket):
            projectSelection = .ticket(project: project, ticket: ticket)
            destination = .projects
        case .session(let id):
            destination = .session(id)
        }
    }

    /// Opens the full new-session form for a project: its folder, and its membership on a
    /// daemon that keeps members.
    func startSession(in project: ProjectSummary) {
        actions.newSessionFolder = project.workspace
        actions.newSessionProject = project.keepsMembers ? project.id : nil
        isDispatching = true
    }

    func sidebarSaved(machineFilter: String?) -> [SidebarRow] {
        SidebarRows.saved(sessions.filter(isListed), activity: activity, machine: { [self] in machine(of: $0) }, machineFilter: machineFilter)
    }

    /// A reservation without a failure is a create still in flight, not a session.
    private func isListed(_ record: SessionRecord) -> Bool {
        // A project's router and a ticket's worker are reached from the Projects
        // destination, so the conversation list leaves them out.
        if record.standing != nil { return false }
        if case .reserved(let failure) = record.state { return failure != nil }
        return true
    }

    /// How many sessions the conversation list holds.
    var listedSessionCount: Int { sessions.filter(isListed).count }

    /// Each machine that holds listed sessions, with how many.
    var machineCounts: [(name: String, count: Int)] {
        Dictionary(grouping: sessions.filter(isListed), by: { machine(of: $0) })
            .map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.name < $1.name }
    }
}

/// Reads a workspace's `.git` entry. A linked worktree has a file there, so a
/// directory or a missing entry reads as nothing.
enum WorkspaceGit {
    @MainActor private static var known: [String: String?] = [:]

    @MainActor static func pointer(_ workspace: String) -> String? {
        if let hit = known[workspace] { return hit }
        let path = (workspace as NSString).appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        var text: String?
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
            text = try? String(contentsOfFile: path, encoding: .utf8)
        }
        known[workspace] = text
        return text
    }
}
