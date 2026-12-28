import Foundation
import LoomKit

// A comment on a document: who it goes to and how it reads when it gets there. Pure, and what
// becomes of a comment is `LoomCore.ProjectRemarks`.

/// The document a comment is on.
public struct RemarkSubject: Sendable, Equatable, Hashable {
    public let name: String
    /// The thread that wrote it, or nil when the owner or nobody the board lists did.
    public let ticket: String?
    /// The version that was read, for a shared file.
    public let version: Int?

    /// What tells the document from every other. A shared file is one by its name, whoever saved
    /// it last, and two threads can each have a document at the same path.
    public var place: String { version == nil ? "\(ticket ?? "")/\(name)" : "shared/\(name)" }

    public init(name: String, ticket: String?, version: Int?) {
        self.name = name
        self.ticket = ticket
        self.version = version
    }
}

public enum ProjectRemarkRule {
    /// The most of a passage that is quoted. The document is where the reader is told, so a
    /// long passage is known by its start.
    public static let quoteLimit = 1_200

    /// Who a comment goes to, with the name the box says: the thread that wrote the document
    /// while it can be written to, or else the project, whose router knows how to reach it.
    /// A thread that waits for the answer to its question takes nothing else, so a comment
    /// goes to the project then too.
    public static func recipient(
        _ subject: RemarkSubject, project: ProjectSummary, tickets: [ProjectTicket], state: (String) -> SessionState?
    ) -> (to: Recipient, name: String) {
        if let ticket = tickets.first(where: { $0.id == subject.ticket }),
           case .chat(let session) = ProjectThreadRule.reply(ticket, state: ticket.session.flatMap(state)) {
            return (.worker(project: project.id, ticket: ticket.id, session: session), ProjectRule.titleWords(ticket))
        }
        return (.project(project.id), project.name)
    }

    /// The passage as it is quoted, or nil when there is nothing in it to quote.
    public static func quote(_ selected: String) -> String? {
        let lines = selected.replacingOccurrences(of: "\r\n", with: "\n")
            // What separates one paragraph from the next in a text that is drawn.
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = lines.joined(separator: "\n")
        guard text.count > quoteLimit else { return text.isEmpty ? nil : text }
        return text.prefix(quoteLimit).trimmingCharacters(in: .whitespacesAndNewlines) + "\u{2026}"
    }

    /// The comment as its reader gets it. The router is also told which thread wrote the
    /// document, since it is asked to reach it.
    public static func message(_ text: String, on subject: RemarkSubject, quote: String, to recipient: Recipient) -> String {
        var place = "`\(subject.name)`"
        if let version = subject.version { place += " (version \(version) of the project's shared file)" }
        if case .project = recipient, let ticket = subject.ticket { place += ", which the thread on ticket \(ticket) wrote" }
        let quoted = quote.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        return "My comment on \(place), on this passage:\n\n\(quoted)\n\n\(text)"
    }

    public static func problem(_ typed: String) -> String? {
        let count = typed.trimmingCharacters(in: .whitespacesAndNewlines).count
        return count > ProjectPost.limit ? "That is \(count - ProjectPost.limit) characters over the \(ProjectPost.limit) a comment may hold." : nil
    }

    public static let projectLostWords = "No reply arrived, so it may have been sent. Sending it again is safe."
    public static let threadLostWords = "No reply arrived, so the thread may have it. Sending it again could tell it twice."
}
