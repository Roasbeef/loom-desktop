import LoomKit
import MissionKit

/// One daemon's projects as places, as a value: the form for each project's words, the archive,
/// and which project a session is in.
///
/// `ProjectDesk` is what a person asks a project to do. This is what they do to the project.
///
/// ## Reads
///
/// A project, or the archive, has one read out at a time. A read that was out when something
/// was changed may answer with how it was before, so its answer is not believed and the read is
/// made again. Without that an archived project could come back into a list it had just left.
///
/// ## What a silence means
///
/// Archiving, restoring and moving a session can each be sent twice with the same outcome. So a
/// reply that never came is said as what it is, the lists are read, and the person may press
/// again. The daemon's `unavailable` is the same: a busy project may stop after it is given.
///
/// ## Flow
///
/// `apply` hands a project's form to `ProjectProfile` and the rest to `act`, `acted`, `place`
/// and `placed`. `listed` sees each read of the active projects, and opens a restored one.
public struct ProjectCabinet: Sendable, Equatable {
    /// What came of a write.
    public enum Written: Sendable, Equatable {
        case done(ProjectRecord)
        case refused(code: String, message: String)
        /// It never left, because no daemon was connected.
        case notSent
        /// No answer came, so the daemon may have done it.
        case lost
    }

    /// What came of moving a session.
    public enum Placed: Sendable, Equatable {
        case done
        case refused(code: String, message: String)
        case notSent
        case lost
    }

    public enum Read<Value: Sendable & Equatable>: Sendable, Equatable {
        case held(Value)
        case failed(words: String)
    }

    /// Something that went wrong with an act, said until the person puts it away.
    public struct Problem: Sendable, Equatable {
        /// The project or the session it is about.
        public let subject: String
        public let words: String
    }

    /// The archived projects as they were last read.
    public struct Archive: Sendable, Equatable {
        /// Nil before the first read, which is not the same as none.
        public var rows: [ProjectSummary]?
        /// Why the last read failed. The rows from before it stay.
        public var problem: String?
    }

    public enum Event: Sendable, Equatable {
        /// A project's words are on screen.
        case show(project: String)
        case typed(project: String, ProjectField, String)
        case save(project: String)
        case discard(project: String)
        case read(project: String, Read<ProjectRecord>)
        case saved(project: String, Written)
        /// The daemon's active projects were read.
        case listed([ProjectSummary])
        case openArchive
        case archiveRead(Read<[ProjectSummary]>)
        case archive(project: String)
        case restore(project: String)
        case acted(project: String, Written)
        /// The person left the place they restored a project from, so it no longer opens.
        case leave
        case place(session: String, from: String?, to: String?)
        case placed(session: String, Placed)
        case dismissProblem
    }

    public enum Effect: Sendable, Equatable {
        case read(project: String)
        case update(project: String, revision: Int, changes: [ProjectField: String])
        case readArchive
        case archive(project: String)
        case restore(project: String)
        /// Read the active projects, and report them as `listed`.
        case readProjects
        /// Read which sessions there are and what project each is in.
        case readSessions
        case add(session: String, project: String)
        case remove(session: String, project: String)
        case open(project: String)
    }

    /// A read that is out, and whether something changed under it since.
    private enum Reading: Sendable, Equatable { case current, outdated }

    private struct Opening: Sendable, Equatable {
        let project: String
        var isRestored = false
    }

    private enum Act: Sendable, Equatable { case archive, restore }

    public private(set) var archive = Archive()
    public private(set) var problems: [Problem] = []
    /// The sessions whose move is out.
    public private(set) var moving: Set<String> = []

    private var profiles: [String: ProjectProfile] = [:]
    /// Why a project that was never read could not be.
    private var readProblems: [String: String] = [:]
    private var reading: [String: Reading] = [:]
    private var archiveReading: Reading?
    private var acts: [String: Act] = [:]
    /// The words of each project as the list last had them.
    private var listedWords: [String: [String?]] = [:]
    /// The project a person last restored, which opens once it is back on the list.
    private var opening: Opening?

    public init() {}

    public func profile(_ project: String) -> ProjectProfile { profiles[project] ?? ProjectProfile() }

    public func readProblem(_ project: String) -> String? { readProblems[project] }

    /// Whether the project is being archived or restored.
    public func isActing(_ project: String) -> Bool { acts[project] != nil }

    // MARK: Events

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .show(let project):
            return read(project)
        case .typed(let project, let field, let text):
            profiles[project]?.type(field, text)
        case .save(let project):
            guard let sent = profiles[project]?.submit() else { return [] }
            return [.update(project: project, revision: sent.revision, changes: sent.changes)]
        case .discard(let project):
            profiles[project]?.discard()
        case .read(let project, let answer):
            return took(project, answer)
        case .saved(let project, let answer):
            return saved(project, answer)
        case .listed(let rows):
            return listed(rows)
        case .openArchive:
            return readArchive()
        case .archiveRead(let answer):
            return tookArchive(answer)
        case .archive(let project):
            return act(.archive, project)
        case .restore(let project):
            return act(.restore, project)
        case .acted(let project, let answer):
            return acted(project, answer)
        case .leave:
            opening = nil
        case .place(let session, let from, let to):
            return place(session, from: from, to: to)
        case .placed(let session, let answer):
            return placed(session, answer)
        case .dismissProblem:
            if !problems.isEmpty { problems.removeFirst() }
        }
        return []
    }

    // MARK: A project's words

    private mutating func read(_ project: String) -> [Effect] {
        guard reading[project] == nil else { return [] }
        reading[project] = .current
        return [.read(project: project)]
    }

    /// Reads a project after something that a read already out may not have seen.
    private mutating func readAfresh(_ project: String) -> [Effect] {
        guard reading[project] == nil else {
            reading[project] = .outdated
            return []
        }
        return read(project)
    }

    private mutating func took(_ project: String, _ answer: Read<ProjectRecord>) -> [Effect] {
        guard let was = reading.removeValue(forKey: project) else { return [] }
        if was == .outdated { return read(project) }
        switch answer {
        case .held(let record):
            readProblems[project] = nil
            profiles[project, default: ProjectProfile()].adopt(record)
        case .failed(let words):
            // What was read before stays, and a form that is open stays usable.
            readProblems[project] = words
        }
        return []
    }

    private mutating func saved(_ project: String, _ answer: Written) -> [Effect] {
        guard profiles[project]?.isSaving == true, var profile = profiles[project] else { return [] }
        let mustRead = profile.settle(answer)
        profiles[project] = profile
        if mustRead { return readAfresh(project) }
        guard case .done = answer else { return [] }
        if reading[project] != nil { reading[project] = .outdated }

        // The name is on the sidebar, the page and the list.
        return [.readProjects]
    }

    // MARK: The lists

    private mutating func listed(_ rows: [ProjectSummary]) -> [Effect] {
        var effects: [Effect] = []
        for row in rows {
            // The list carries no revision, so a name or a description that moved is the
            // sign that someone changed the project. Only a form that was read cares.
            let words = [row.givenName, row.about]
            let before = listedWords.updateValue(words, forKey: row.id)
            if let before, before != words, profiles[row.id] != nil { effects += readAfresh(row.id) }
        }
        if let wanted = opening, wanted.isRestored, rows.contains(where: { $0.id == wanted.project }) {
            opening = nil
            effects.append(.open(project: wanted.project))
        }
        return effects
    }

    private mutating func readArchive() -> [Effect] {
        guard archiveReading == nil else { return [] }
        archiveReading = .current
        return [.readArchive]
    }

    private mutating func tookArchive(_ answer: Read<[ProjectSummary]>) -> [Effect] {
        guard let was = archiveReading else { return [] }
        archiveReading = nil
        if was == .outdated { return readArchive() }
        switch answer {
        case .held(let rows): archive = Archive(rows: rows, problem: nil)
        case .failed(let words): archive.problem = words
        }
        return []
    }

    // MARK: Archive and restore

    private mutating func act(_ act: Act, _ project: String) -> [Effect] {
        guard acts[project] == nil else { return [] }
        acts[project] = act
        problems.removeAll { $0.subject == project }
        if act == .restore {
            opening = Opening(project: project)
            return [.restore(project: project)]
        }
        return [.archive(project: project)]
    }

    private mutating func acted(_ project: String, _ answer: Written) -> [Effect] {
        guard let act = acts.removeValue(forKey: project) else { return [] }
        switch (act, answer) {
        case (.restore, .done):
            // It is nil here when the person has left, and another project's when they have
            // restored that one since.
            if opening?.project == project { opening?.isRestored = true }
        case (.archive, .done):
            break
        case (_, .notSent):
            // Nothing left this Mac, so the lists say nothing new.
            problems.append(Problem(subject: project, words: ProjectWording.notSentWords))
            return []
        case (.archive, .refused(let code, let message)):
            problems.append(Problem(subject: project, words: ProjectWording.archiveRefusal(code: code, message: message)))
        case (.restore, .refused(let code, let message)):
            problems.append(Problem(subject: project, words: ProjectWording.restoreRefusal(code: code, message: message)))
        case (.archive, .lost):
            problems.append(Problem(subject: project, words: ProjectWording.archiveLostWords))
        case (.restore, .lost):
            problems.append(Problem(subject: project, words: ProjectWording.restoreLostWords))
        }

        // The archive is read when a person has looked at it, and not for one who never did.
        var effects: [Effect] = [.readProjects]
        if archiveReading != nil {
            archiveReading = .outdated
        } else if archive.rows != nil {
            effects += readArchive()
        }
        return effects
    }

    // MARK: Sessions

    private mutating func place(_ session: String, from: String?, to: String?) -> [Effect] {
        guard from != to, moving.insert(session).inserted else { return [] }
        problems.removeAll { $0.subject == session }
        if let to { return [.add(session: session, project: to)] }
        return from.map { [.remove(session: session, project: $0)] } ?? []
    }

    private mutating func placed(_ session: String, _ answer: Placed) -> [Effect] {
        guard moving.remove(session) != nil else { return [] }
        switch answer {
        case .done:
            break
        case .refused(let code, let message):
            problems.append(Problem(subject: session, words: ProjectWording.placeRefusal(code: code, message: message)))
        case .notSent:
            problems.append(Problem(subject: session, words: ProjectWording.notSentWords))
            return []
        case .lost:
            problems.append(Problem(subject: session, words: ProjectWording.placeLostWords))
        }
        return [.readSessions, .readProjects]
    }
}
