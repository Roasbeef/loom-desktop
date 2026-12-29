import Foundation

// What the owner and a project's router said to each other, with what became of the tickets
// between (loom's protocol-change/139 and 146, `projects.conversation`). It is the owner's alone and a
// read. A daemon from before it answers the command as unknown.
//
// The router has read what strangers wrote, so an answer and a ticket's title are untrusted
// text: a view fetches no image in them and opens no link without a click.

/// What became of a request.
public enum ProjectPostOutcome: Sendable, Equatable {
    /// The router has not decided.
    case waiting
    case answered
    /// It opened, joined or reopened a ticket.
    case ticket
    /// It stopped a ticket.
    case stopped
    case ignored
    /// The router was offered it several times and decided nothing.
    case unrouted
    case unknown(String)

    init(word: String) {
        switch word {
        case "waiting": self = .waiting
        case "answered": self = .answered
        case "ticket": self = .ticket
        case "stopped": self = .stopped
        case "ignored": self = .ignored
        case "unrouted": self = .unrouted
        default: self = .unknown(ProjectText.safe(word, limit: 64))
        }
    }
}

/// Something the router wrote to the owner without being written to.
public struct ProjectTalkMessage: Sendable, Equatable {
    /// What it wants of the owner.
    public enum Want: Sendable, Equatable {
        /// It was only told.
        case nothing
        /// It is a question that waits for the owner's next request, whatever that says.
        case answer
        /// It was a question, and something was sent or asked since.
        case noLonger
    }

    /// The most answers a question suggests, and the most characters of one that are shown.
    static let optionLimit = (count: 4, length: 80)

    public let id: String
    public let text: String
    public let isCut: Bool
    public let want: Want
    /// The ticket it is about, which it need not have.
    public let ticket: String?
    /// Answers the router suggests. They are text: choosing one is the owner writing it.
    public let options: [String]

    init?(_ value: JSONValue, text: String, isCut: Bool) {
        guard let id = value["id"]?.string else { return nil }
        self.id = id
        self.text = text
        self.isCut = isCut
        switch (value["asks"]?.bool ?? false, value["open"]?.bool ?? false) {
        case (true, true): want = .answer
        case (true, false): want = .noLonger
        case (false, _): want = .nothing
        }
        ticket = value["ticket"]?.string
        options = (value["options"]?.array ?? [])
            .prefix(Self.optionLimit.count)
            .compactMap { $0.string.map { ProjectText.safe($0, limit: Self.optionLimit.length) } }
            .filter { !$0.isEmpty }
    }
}

/// One emoji on an entry, with everyone who left it (loom's protocol-change/152).
public struct ProjectReaction: Sendable, Equatable {
    /// Whether a press adds the person's mark or takes it back.
    public enum Change: String, Sendable, Equatable {
        case add, remove
    }

    /// The wire's name for the owner among those who left a mark.
    public static let owner = "owner"
    /// The wire's name for the router.
    public static let router = "router"

    public let emoji: String
    /// Who left it, first first: `owner`, `router`, or a ticket's id for its worker.
    public let by: [String]

    public init(emoji: String, by: [String]) {
        self.emoji = emoji
        self.by = by
    }

    /// Whether the person's own mark is among them.
    public var isMine: Bool { by.contains(Self.owner) }

    /// An entry's marks. The daemon holds at most twelve on a message and leaves the field
    /// out when there are none, as a daemon from before them does.
    static func decode(_ value: JSONValue?) -> [ProjectReaction] {
        (value?.array ?? []).prefix(12).compactMap { row in
            guard let emoji = row["emoji"]?.string, !emoji.isEmpty else { return nil }
            let by = (row["by"]?.array ?? []).compactMap(\.string)
            return by.isEmpty ? nil : ProjectReaction(emoji: ProjectText.safe(emoji, limit: 40), by: by)
        }
    }
}

/// One entry, at the line of the project's ledger that made it. A line can make several.
public struct ProjectTalkEntry: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// The owner's request. Its outcome is as it was when it was read.
        case post(trigger: String, text: String, isCut: Bool, outcome: ProjectPostOutcome, ticket: String?)
        /// The router's reply to a request. A request can have more than one.
        case answer(trigger: String, text: String, isCut: Bool)
        /// What the router wrote first, which is untrusted as an answer is.
        case message(ProjectTalkMessage)
        /// A ticket came to need a person, or ended.
        case ticket(id: String, title: String, hasEnded: Bool, stage: ProjectStage)
    }

    /// The most characters kept of a text. The daemon cuts one before this.
    static let textLimit = 40_000

    public let seq: Int
    public let atMs: Int?
    public let kind: Kind
    /// The emoji on it, in the order each first appeared. A ticket's change has none.
    public let reactions: [ProjectReaction]

    /// A line can hold entries of several tickets, so the line alone names none of them.
    public var id: String {
        switch kind {
        case .post(let trigger, _, _, _, _): "\(seq)/post/\(trigger)"
        case .answer(let trigger, _, _): "\(seq)/answer/\(trigger)"
        case .message(let message): "\(seq)/message/\(message.id)"
        case .ticket(let ticket, _, _, _): "\(seq)/ticket/\(ticket)"
        }
    }

    init?(_ value: JSONValue) {
        guard let seq = value["seq"]?.natural else { return nil }
        self.seq = seq
        atMs = value["at_ms"]?.natural
        reactions = ProjectReaction.decode(value["reactions"])
        let text = ProjectText.safe(value["text"]?.string ?? "", limit: Self.textLimit)
        let isCut = value["truncated"]?.bool ?? false
        switch value["kind"]?.string {
        case "post":
            guard let trigger = value["trigger"]?.string else { return nil }
            kind = .post(
                trigger: trigger, text: text, isCut: isCut,
                outcome: ProjectPostOutcome(word: value["outcome"]?.string ?? ""), ticket: value["ticket"]?.string
            )
        case "answer":
            guard let trigger = value["trigger"]?.string else { return nil }
            kind = .answer(trigger: trigger, text: text, isCut: isCut)
        case "message":
            guard let message = ProjectTalkMessage(value, text: text, isCut: isCut) else { return nil }
            kind = .message(message)
        case "ticket":
            guard let ticket = value["ticket"]?.string, let change = value["change"]?.string,
                  ["needs_person", "ended"].contains(change) else { return nil }
            kind = .ticket(
                id: ticket, title: ProjectText.safe(value["title"]?.string ?? "", limit: 400),
                hasEnded: change == "ended", stage: ProjectStage(word: value["stage"]?.string ?? "")
            )
        default:
            return nil
        }
    }
}

/// One page of a project's conversation, oldest entry first.
public struct ProjectTalkPage: Sendable, Equatable {
    public let project: String
    /// The newest line of the project's ledger when the page was read, as the board has it.
    public let revision: Int
    /// What to send as `before` for the page above, or nil when this one holds the start. The
    /// page holds every entry from this line up to the `before` it was asked with.
    public let next: Int?
    public let entries: [ProjectTalkEntry]
    /// Entries this build cannot read and left out.
    public let unreadable: Int

    public init?(_ value: JSONValue) {
        guard let project = value["project"]?.string, let revision = value["revision"]?.natural,
              let rows = value["entries"]?.array else { return nil }
        self.project = project
        self.revision = revision
        next = value["next"]?.natural
        entries = rows.compactMap(ProjectTalkEntry.init)
        unreadable = rows.count - entries.count
    }
}

extension ControlClient {
    /// Adds or takes back the person's emoji on the entry at `line` of the project's ledger.
    /// Asking for what is already so changes nothing.
    public func reactInProject(_ project: String, line: Int, emoji: String, change: ProjectReaction.Change) async throws {
        _ = try await request("projects.react", body: [
            "project": .string(project), "target": .string("line:\(line)"),
            "emoji": .string(emoji), "action": .string(change.rawValue),
        ])
    }

    /// The newest page of a project's conversation, or the one above the line `before`.
    public func projectConversation(_ project: String, before: Int? = nil) async throws -> ProjectTalkPage {
        var body: [String: JSONValue] = ["project": .string(project)]
        if let before { body["before"] = .int(Int64(before)) }
        let reply = try await request("projects.conversation", body: .object(body), priority: .background)
        guard let page = ProjectTalkPage(reply) else {
            throw LoomError.protocolViolation("projects.conversation returned no page")
        }
        return page
    }
}
