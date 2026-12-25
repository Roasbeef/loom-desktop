import Foundation
import LoomKit

// Where a message goes, read from its own words.
//
// Now has one composer for every project, so something has to say who a message is for. It is
// this rule and the person, and the person always wins: the composer shows each destination
// and the words it was read from before anything is sent, and an uncertain message has none
// until they pick one. What is selected in the list is not an input here. A destination that
// followed the selection would send a message about one thing to another because of a click.
//
// ## Flow
//
// `parts` cuts a draft in at most two, and `resolve` gives each part its destination.

/// Who a message can be sent to.
public enum Recipient: Sendable, Equatable, Hashable {
    /// The project's router, which decides what becomes work.
    case project(String)
    /// The worker of one ticket, in its own session.
    case worker(project: String, ticket: String, session: String)

    public var project: String {
        switch self {
        case .project(let id), .worker(let id, _, _): return id
        }
    }
}

/// What a message can be about, as the app last read it.
public struct AddressBook: Sendable, Equatable {
    public struct Project: Sendable, Equatable {
        public let id: String
        public let name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct Ticket: Sendable, Equatable {
        public let id: String
        public let project: String
        public let title: String
        /// The worker's session, or nil when no message can reach one now.
        public let session: String?

        public init(id: String, project: String, title: String, session: String?) {
            self.id = id
            self.project = project
            self.title = title
            self.session = session
        }
    }

    public let projects: [Project]
    public let tickets: [Ticket]

    public init(projects: [Project], tickets: [Ticket]) {
        self.projects = projects
        self.tickets = tickets
    }

    /// The projects as they were read. An ended ticket takes no message, and a worker that is
    /// not running has no session to write to, so its project is written to instead.
    public init(_ states: [ProjectState], resident: Set<String>) {
        var seen: Set<String> = []
        let states = states.filter { seen.insert($0.id).inserted }
        self.init(
            projects: states.map { Project(id: $0.id, name: $0.summary.name) },
            tickets: states.flatMap { state in
                (state.page?.tickets ?? []).compactMap { ticket in
                    if case .ended = ticket.stage { return nil }
                    guard let title = ticket.title else { return nil }
                    return Ticket(id: ticket.id, project: state.id, title: title, session: ticket.session.flatMap { resident.contains($0) ? $0 : nil })
                }
            }
        )
    }

    public func name(of project: String) -> String? { projects.first { $0.id == project }?.name }

    /// The recipient's name as a person knows it, or nil when it is gone.
    public func name(of recipient: Recipient) -> String? {
        switch recipient {
        case .project(let id): return name(of: id)
        case .worker(let project, let id, let session):
            return tickets.first { $0.project == project && $0.id == id && $0.session == session }?.title
        }
    }
}

/// Where one part of a message goes, and why.
public struct Address: Sendable, Equatable {
    /// Nil when the words do not say, and then the person picks.
    public let recipient: Recipient?
    /// The words of the message the recipient was read from.
    public let matched: String?
    /// What to offer first when there is no recipient.
    public let suggestion: Recipient?

    public init(recipient: Recipient?, matched: String? = nil, suggestion: Recipient? = nil) {
        self.recipient = recipient
        self.matched = matched
        self.suggestion = suggestion
    }
}

public enum AddressRule {
    // MARK: Parts

    /// The words a question starts with. A tail that does not start with one stays with what is
    /// before it, so a list that ends in a question mark is not cut.
    private static let askers: Set<String> = [
        "who", "what", "when", "where", "why", "how", "which", "can", "could", "do", "does", "did", "is", "are",
        "will", "would", "should", "has", "have", "any",
    ]

    private static let joints = [", and ", "; and ", "\n", ". ", "! ", "; "]

    /// A draft as the messages it holds. It is cut only when it ends in a question after
    /// something that is not one, because those two are for different readers: one is work and
    /// the other wants an answer. Everything but the joint between them is kept as typed.
    public static func parts(_ draft: String) -> [String] {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix("?") else { return text.isEmpty ? [] : [text] }
        let cuts = joints.compactMap { joint in text.range(of: joint, options: .backwards).map { (joint, $0) } }
        guard let (joint, cut) = cuts.max(by: { $0.1.upperBound < $1.1.upperBound }) else { return [text] }

        // A full stop or an exclamation mark ends the sentence it is in, so it stays there.
        let end = joint == ". " || joint == "! " ? text.index(after: cut.lowerBound) : cut.lowerBound
        let head = text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = text[cut.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let asks = words(tail)
        guard !head.hasSuffix("?"), words(head).count > 1, asks.count > 1, askers.contains(asks[0]) else { return [text] }
        return [head, tail]
    }

    // MARK: Recipients

    /// Words that name nothing, whichever title they are in.
    private static let common: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "into", "when", "what", "still", "have", "has", "not", "all",
        "add", "fix", "make", "get", "use", "run", "new", "can", "are", "was", "you", "our", "its", "but", "out", "test",
        "tests", "page", "file", "code", "work", "ticket", "project", "should", "does",
    ]

    /// Where one part goes.
    ///
    /// A number or two words of one ticket's title name that ticket, and the project's own name
    /// names the project. One word of a title is a guess, which is offered and not taken. Two
    /// tickets that match alike name neither. A question goes to a project and not to a worker,
    /// since a worker is told things and the project answers them.
    public static func resolve(_ part: String, book: AddressBook) -> Address {
        let said = words(part)
        let spoken = Set(said)
        let isQuestion = part.hasSuffix("?")

        let named = named(in: said, book.projects)
        let project = named.count == 1 ? named[0] : nil

        // A named project narrows which tickets the rest of the words can mean.
        let hits = book.tickets.filter { project == nil || $0.project == project?.id }.compactMap { ticket -> (ticket: AddressBook.Ticket, words: [String])? in
            var seen: Set<String> = []
            let found = words(ticket.title).filter { word in
                spoken.contains(word) && isTelling(word) && seen.insert(word).inserted && project.map { !words($0.name).contains(word) } ?? true
            }
            return found.isEmpty ? nil : (ticket, found)
        }
        let strong = hits.filter { $0.words.count > 1 || $0.words[0].contains(where: \.isNumber) }
        let best = strong.map(\.words.count).max()
        let leading = strong.filter { $0.words.count == best }

        if named.count < 2, leading.count == 1, let hit = leading.first {
            let owner = Recipient.project(hit.ticket.project)
            let matched = hit.words.joined(separator: " ")
            guard !isQuestion, let session = hit.ticket.session else { return Address(recipient: owner, matched: matched) }
            return Address(
                recipient: .worker(project: hit.ticket.project, ticket: hit.ticket.id, session: session), matched: matched
            )
        }
        if let project { return Address(recipient: .project(project.id), matched: project.name) }

        // With one project there is nobody else to mean.
        if book.projects.count == 1 { return Address(recipient: .project(book.projects[0].id)) }

        let guess = (leading.isEmpty ? hits : leading).first.map { hit -> Recipient in
            guard !isQuestion, let session = hit.ticket.session else { return .project(hit.ticket.project) }
            return .worker(project: hit.ticket.project, ticket: hit.ticket.id, session: session)
        }
        return Address(recipient: nil, suggestion: guess ?? named.first.map { .project($0.id) })
    }

    // MARK: Words

    private static func isTelling(_ word: String) -> Bool {
        word.contains(where: \.isNumber) ? word.count > 1 : word.count > 2 && !common.contains(word)
    }

    /// The projects a message names, its words standing together and in order. Longer names are
    /// taken first and their words spent, so "loom desktop" does not also name "loom".
    private static func named(in said: [String], _ projects: [AddressBook.Project]) -> [AddressBook.Project] {
        var left = said
        var found: Set<String> = []
        let longest = projects.map { ($0.id, words($0.name)) }.sorted { ($1.1.count, $0.0) < ($0.1.count, $1.0) }
        for (id, name) in longest where !name.isEmpty && name.count <= said.count {
            for start in 0...(said.count - name.count) where Array(left[start..<(start + name.count)]) == name {
                found.insert(id)
                for spent in start..<(start + name.count) { left[spent] = "" }
            }
        }
        return projects.filter { found.contains($0.id) }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
