@testable import LoomKit

/// The simulated daemon's half of loom's protocol-change/138: each project's words behind a
/// revision, its state, and which sessions are in it. Its conversations are `FakeTalk`'s.
///
/// It is strict where the real daemon is. A write at an old revision is `conflict` and changes
/// nothing. Words outside the bounds are a bare `bad_request`, as the catalogue answers them.
/// An archived project takes no sessions. A session is in at most one project, and leaves only
/// the one it is in. Its replies are the wire's own JSON, so the app's decoders read them.
struct FakeProjects: Equatable {
    struct Project: Equatable {
        let id: String
        var words: ProjectWords
        var revision = 0
        var isArchived = false
        /// A ticket is being worked, so the project cannot be archived.
        var isBusy = false
    }

    struct Refusal: Error, Equatable {
        let code: String
        var message = ""
    }

    static let commands: Set<String> = [
        "projects.list", "projects.get", "projects.update", "projects.archive", "projects.restore",
        "projects.add_session", "projects.remove_session", "projects.conversation", "projects.react",
        "projects.files", "projects.file_versions", "projects.pin_file", "projects.remove_file", "projects.restore_file",
        "projects.clear_file_history", "projects.settle_reply", "projects.settle_proposal", "projects.drop_reminder",
        "projects.reminders",
    ]

    var projects: [Project] = []
    /// The held replies, proposals and reminders that wait, by key or id.
    var waiting: Set<String> = []
    /// The ruling each one that no longer waits was given.
    var ruled: [String: String] = [:]
    /// The ids `projects.reminders` lists, oldest first, or nil for a daemon that does not know it.
    var reminders: [String]? = []
    /// The project each member session is in.
    var members: [String: String] = [:]
    /// The project `p`'s conversation, or nil for a daemon that does not know the command.
    var talk: FakeTalk? = FakeTalk()
    /// The project `p`'s shared files, or nil for a daemon that does not know the commands.
    var shelf: FakeShelf? = FakeShelf()
    /// How many reads of the conversation fail before one succeeds.
    var talkFailures = 0
    /// Whether the daemon keeps a routing note. An older one refuses the field.
    var keepsNote = true

    mutating func receive(_ command: String, body: JSONValue) -> Result<JSONValue, Refusal> {
        if command == "projects.list" {
            let wantsArchived = body["state"]?.string == "archived"
            return .success(["projects": .array(projects.filter { $0.isArchived == wantsArchived }.map(row))])
        }
        guard let id = body["project"]?.string, let index = projects.firstIndex(where: { $0.id == id }) else {
            return .failure(Refusal(code: "not_found"))
        }
        switch command {
        case "projects.conversation":
            guard let talk else { return .failure(Refusal(code: "bad_request", message: "unsupported control command")) }
            guard !projects[index].isArchived else { return .failure(Refusal(code: "not_found")) }
            guard talkFailures == 0 else {
                talkFailures -= 1
                return .failure(Refusal(code: "unavailable"))
            }
            return .success(talk.page(before: body["before"]?.natural))
        case "projects.reminders":
            return remindersPage(after: body["after"]?.string)
        case "projects.react":
            return react(body, to: id, isArchived: projects[index].isArchived)
        case "projects.files", "projects.file_versions", "projects.pin_file", "projects.remove_file", "projects.restore_file",
             "projects.clear_file_history":
            return files(command, body: body, isArchived: projects[index].isArchived)
        case "projects.settle_reply", "projects.settle_proposal", "projects.drop_reminder":
            return rule(command, body: body, isArchived: projects[index].isArchived)
        case "projects.update":
            guard body["revision"]?.natural == projects[index].revision else {
                return .failure(Refusal(code: "conflict", message: "the project changed since you read it; read it again"))
            }
            guard keepsNote || body["routing_note"] == nil else { return .failure(Refusal(code: "bad_request")) }
            var words = projects[index].words
            for field in ProjectField.allCases {
                if let text = body[field.rawValue]?.string { words[field] = text }
            }
            guard Self.accepts(words) else { return .failure(Refusal(code: "bad_request")) }
            projects[index].words = words
            projects[index].revision += 1
        case "projects.archive":
            if projects[index].isBusy { return .failure(Refusal(code: "bad_request", message: "a ticket is still being worked")) }
            projects[index].isArchived = true
        case "projects.restore":
            projects[index].isArchived = false
        case "projects.add_session", "projects.remove_session":
            let session = body["session"]?.string ?? ""
            if command == "projects.add_session" {
                guard !projects[index].isArchived else { return .failure(Refusal(code: "not_found")) }
                members[session] = id
            } else {
                guard members[session] == id else { return .failure(Refusal(code: "not_found")) }
                members[session] = nil
            }
            return .success(["project": .string(id), "session": .string(session)])
        default:
            break
        }
        return .success(record(projects[index]))
    }

    /// The owner's word on something that waits. There is no key for a repeat, so one already
    /// ruled on is refused.
    private mutating func rule(_ command: String, body: JSONValue, isArchived: Bool) -> Result<JSONValue, Refusal> {
        let (field, words): (String, Set<String>) = switch command {
        case "projects.settle_reply": ("key", ["send", "discard"])
        case "projects.settle_proposal": ("proposal", ["approve", "decline"])
        default: ("reminder", [])
        }
        let word = body["ruling"]?.string ?? "drop"
        guard let key = body[field]?.string, words.isEmpty || words.contains(word) else {
            return .failure(Refusal(code: "bad_request", message: "expected \(field) and ruling"))
        }
        guard !isArchived, waiting.remove(key) != nil else {
            return .failure(Refusal(code: "bad_request", message: "nothing waits under that key"))
        }
        ruled[key] = word
        return .success([field: .string(key)])
    }

    /// Twenty at a time, and from the start again for a cursor that has gone.
    private func remindersPage(after: String?) -> Result<JSONValue, Refusal> {
        guard let reminders else { return .failure(Refusal(code: "bad_request", message: "unsupported control command")) }
        let start = after.flatMap { reminders.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let page = reminders[start...].prefix(20)
        return .success([
            "reminders": .array(page.map { ["id": .string($0), "text": "read CI", "in_minutes": 90] }),
            "more": .bool(start + page.count < reminders.count),
        ])
    }

    /// The owner's emoji on a line. A target, an emoji or an action the daemon cannot read is
    /// refused, as is a line the conversation does not hold.
    private mutating func react(_ body: JSONValue, to project: String, isArchived: Bool) -> Result<JSONValue, Refusal> {
        guard talk != nil else { return .failure(Refusal(code: "unsupported")) }
        guard !isArchived else { return .failure(Refusal(code: "not_found")) }
        guard let target = body["target"]?.string, target.hasPrefix("line:"), let line = Int(target.dropFirst(5)),
              let emoji = body["emoji"]?.string, emoji.count == 1,
              let action = body["action"]?.string.flatMap(ProjectReaction.Change.init(rawValue:))
        else { return .failure(Refusal(code: "bad_request", message: "a reaction needs a target, one emoji and an action")) }
        guard talk!.react(line: line, emoji: emoji, by: ProjectReaction.owner, adding: action == .add) else {
            return .failure(Refusal(code: "bad_request", message: "there is nothing at that line"))
        }
        return .success(["target": .string(target)])
    }

    /// The files are read of an archived project and not changed.
    private mutating func files(_ command: String, body: JSONValue, isArchived: Bool) -> Result<JSONValue, Refusal> {
        guard shelf != nil else { return .failure(Refusal(code: "bad_request", message: "unsupported control command")) }
        let name = body["name"]?.string ?? ""
        let act: ProjectFileAct
        switch command {
        case "projects.files":
            guard body["after"]?.string != "" else { return .failure(Refusal(code: "bad_request", message: "expected nonempty text field")) }
            return .success(shelf!.page(after: body["after"]?.string ?? ""))
        case "projects.file_versions": return shelf!.history(name).map { .success($0) } ?? .failure(Refusal(code: "not_found", message: "no such file"))
        case "projects.pin_file": act = .pin(body["pinned"]?.bool ?? false)
        case "projects.remove_file": act = .remove
        case "projects.restore_file": act = .restore(version: body["version"]?.natural ?? 0)
        default:
            shelf!.clear()
            return .success(["project": "p", "usage": shelf!.usage])
        }
        guard !isArchived else { return .failure(Refusal(code: "conflict", message: "the project is archived; restore it to change its files")) }
        return shelf!.act(act, on: name) ? .success(["project": "p", "name": .string(name)]) : .failure(Refusal(code: "not_found", message: "no such file"))
    }

    private static func accepts(_ words: ProjectWords) -> Bool {
        ProjectField.allCases.allSatisfy { words[$0].utf8.count <= $0.limit }
            && words.name.contains { !$0.isWhitespace } && !words.name.contains("\n")
    }

    private func row(_ project: Project) -> JSONValue {
        [
            "id": .string(project.id), "name": .string(project.words.name), "description": .string(project.words.description),
            "state": .string(project.isArchived ? "archived" : "active"), "running": .bool(!project.isArchived),
            "workspace": .string("/w/\(project.id)"), "session_count": .int(Int64(members.values.filter { $0 == project.id }.count)),
            "counts": .object([:]),
        ]
    }

    private func record(_ project: Project) -> JSONValue {
        var body = row(project).members ?? [:]
        body["instructions"] = .string(project.words.instructions)
        if keepsNote {
            body["routing_note"] = .string(project.words.routingNote)
            body["decision_service"] = "hosted"
        }
        body["revision"] = .int(Int64(project.revision))
        return .object(body)
    }
}
