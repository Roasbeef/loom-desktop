import Foundation

// A project as a place to work (loom's protocol-change/138): its words, its state and which
// sessions are in it. All of it is the owner's alone. A daemon that has this sends
// `session_count` on every row of `projects.list`, which `ProjectSummary.keepsMembers` reads,
// and the app offers none of these commands for a project of a daemon that does not.

/// One of the three things an owner writes about a project.
public enum ProjectField: String, Sendable, Equatable, Hashable, CaseIterable {
    case name, description, instructions

    /// The most bytes the daemon takes.
    public var limit: Int {
        switch self {
        case .name: 256
        case .description: 2_048
        case .instructions: 16_384
        }
    }
}

/// What a project says about itself, as the daemon holds it.
///
/// The text is kept exactly as it came, unlike every other text of a project. It goes into an
/// editor and back, so a character dropped here would be a change the owner did not make.
public struct ProjectWords: Sendable, Equatable {
    public var name: String
    public var description: String
    public var instructions: String

    public init(name: String = "", description: String = "", instructions: String = "") {
        self.name = name
        self.description = description
        self.instructions = instructions
    }

    public subscript(field: ProjectField) -> String {
        get {
            switch field {
            case .name: name
            case .description: description
            case .instructions: instructions
            }
        }
        set {
            switch field {
            case .name: name = newValue
            case .description: description = newValue
            case .instructions: instructions = newValue
            }
        }
    }
}

/// The reply of `projects.get`, and of each command that changes a project.
public struct ProjectRecord: Sendable, Equatable {
    public let id: String
    public let words: ProjectWords
    /// Counts the changes to the words. A write names the one it read.
    public let revision: Int
    /// Nil when the daemon said neither word, so a client claims neither.
    public let isArchived: Bool?

    public init?(_ value: JSONValue) {
        guard let id = value["id"]?.string, !id.isEmpty, let revision = value["revision"]?.natural,
              let name = value["name"]?.string else { return nil }
        self.id = id
        self.revision = revision
        words = ProjectWords(
            name: name, description: value["description"]?.string ?? "", instructions: value["instructions"]?.string ?? ""
        )
        isArchived = ProjectSummary.isArchived(value["state"])
    }

    private init(id: String, words: ProjectWords, revision: Int, isArchived: Bool?) {
        self.id = id
        self.words = words
        self.revision = revision
        self.isArchived = isArchived
    }

    /// The same record holding other words.
    public func with(_ words: ProjectWords) -> ProjectRecord {
        ProjectRecord(id: id, words: words, revision: revision, isArchived: isArchived)
    }
}

extension ControlClient {
    /// One project's words and state.
    public func project(_ project: String) async throws -> ProjectRecord {
        try record("projects.get", try await request("projects.get", body: ["project": .string(project)]))
    }

    /// Writes the fields in `changes` at the revision that was read, and leaves every other.
    /// A revision that is no longer the current one is refused `conflict` and writes nothing.
    public func updateProject(_ project: String, revision: Int, changes: [ProjectField: String]) async throws -> ProjectRecord {
        var body: [String: JSONValue] = ["project": .string(project), "revision": .int(Int64(revision))]
        for (field, text) in changes { body[field.rawValue] = .string(text) }
        return try record("projects.update", try await request("projects.update", body: .object(body)))
    }

    /// Stops the project's process and its router and takes it off the list. The daemon
    /// refuses while a ticket is being worked, with a sentence. `unavailable` is not a
    /// refusal: the project did not answer in time and may still stop.
    public func archiveProject(_ project: String) async throws -> ProjectRecord {
        try record("projects.archive", try await request("projects.archive", body: ["project": .string(project)]))
    }

    /// Puts an archived project back on the list and starts it from what it had recorded.
    public func restoreProject(_ project: String) async throws -> ProjectRecord {
        try record("projects.restore", try await request("projects.restore", body: ["project": .string(project)]))
    }

    /// The owner's archived projects. A daemon that keeps no archive ignores the question and
    /// lists its active ones, so only a row that says it is archived is one.
    public func archivedProjects() async throws -> [ProjectSummary] {
        ProjectList.decode(try await request("projects.list", body: ["state": "archived"])).filter { $0.isArchived == true }
    }

    /// Puts a session in a project, out of any other it was in.
    public func addSession(_ session: String, toProject project: String) async throws {
        _ = try await request("projects.add_session", body: ["project": .string(project), "session": .string(session)])
    }

    /// Takes a session out of a project it is in.
    public func removeSession(_ session: String, fromProject project: String) async throws {
        _ = try await request("projects.remove_session", body: ["project": .string(project), "session": .string(session)])
    }

    private func record(_ command: String, _ body: JSONValue) throws -> ProjectRecord {
        guard let record = ProjectRecord(body) else { throw LoomError.protocolViolation("\(command) returned no project") }
        return record
    }
}
