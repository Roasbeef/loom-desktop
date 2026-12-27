import Foundation
import LoomKit

// A ticket drawn as a thread: its worker's chat, with what the ticket needs over the reply
// box. This file says what the reply box does, what stands over it, and which of the thread's
// files can be read as a document. It is pure, and the view is `App/Sources/ProjectThread.swift`.

/// Where the words a person writes in a thread go.
public enum ProjectThreadReply: Sendable, Equatable {
    /// To the open question, by its number, through the project's ledger.
    case answer(seq: Int)
    /// Into the worker's own session.
    case chat(session: String)
    /// Nowhere, and why.
    case closed(String)
}

public enum ProjectThreadRule {
    /// Where a reply goes. An open question comes before the chat, because only its answer
    /// moves the ticket on. `state` is of the worker's session, or nil when no daemon lists it.
    public static func reply(_ ticket: ProjectTicket, state: SessionState?) -> ProjectThreadReply {
        if case .answer(let seq)? = ProjectRule.controls(ticket).first(where: { if case .answer = $0 { true } else { false } }) {
            return .answer(seq: seq)
        }
        if case .ended(let outcome) = ticket.stage {
            return .closed(outcome == "stopped"
                ? "This thread was stopped, so it can't be reopened. Ask the project for the work again."
                : "This thread is closed. Ask the project to reopen it.")
        }
        guard let session = ticket.session else { return .closed("No worker has started on this yet.") }
        guard let state, state.isResident else {
            return .closed("The worker isn't running. Write to the project and it will wake it.")
        }
        return .chat(session: session)
    }

    /// The controls that act on the ticket itself. An answer goes through the reply box.
    public static func controls(_ ticket: ProjectTicket) -> [TicketControl] {
        ProjectRule.controls(ticket).filter { if case .answer = $0 { false } else { true } }
    }

    /// Whether the ticket's own card stands over the reply box. It does while the ticket waits
    /// for a person for something other than an answer, which the question's card asks for.
    public static func showsCard(_ ticket: ProjectTicket) -> Bool {
        ticket.stage.needsPerson && ticket.question == nil
    }

    /// The sentence that card leads with.
    public static func cardWords(_ ticket: ProjectTicket) -> String {
        if let failure = ticket.failure { return failure }
        if let check = ticket.check, check.outcome == .failed {
            return "The check failed" + (check.cause.map { " (\($0))" } ?? "") + "."
        }
        return ticket.review ?? "Waiting for you: \(ProjectRule.gloss(ticket.stage))."
    }

    /// The size of a thread's change, as its chip says it, or nil when there is none.
    public static func changeWords(_ review: ReviewRead?) -> String? {
        guard let review, review.stat.files > 0 else { return nil }
        return review.stat.files == 1 ? "1 file" : "\(review.stat.files) files"
    }

    // MARK: The dock

    /// What a thread asks of the owner that can be settled without opening it.
    public enum Ask: Sendable, Equatable {
        case question(ProjectQuestion)
        /// The worker waits on an approval, which its session holds.
        case approval(session: String)
    }

    public struct Docked: Sendable, Equatable {
        public let ticket: ProjectTicket
        public let ask: Ask
        /// How many more threads ask something.
        public let more: Int
    }

    /// The ask that is drawn over the project's composer: the first in the board's order. The
    /// thread that is open draws its own, so it is not drawn twice. `needing` is the sessions
    /// the inbox board lists as waiting.
    public static func docked(_ page: ProjectPage?, needing: Set<String>, open: String?) -> Docked? {
        let asks = ProjectRule.ordered(page?.tickets ?? []).compactMap { ticket -> (ProjectTicket, Ask)? in
            guard ticket.id != open else { return nil }
            if ticket.offers(.answer), let question = ticket.question { return (ticket, .question(question)) }
            if let session = ticket.session, needing.contains(session) { return (ticket, .approval(session: session)) }
            return nil
        }
        return asks.first.map { Docked(ticket: $0.0, ask: $0.1, more: asks.count - 1) }
    }

    // MARK: Documents

    /// A file the worker wrote that is prose, whole or as much as the daemon sent.
    public struct Document: Sendable, Equatable, Identifiable {
        public let path: String
        public let text: String
        /// How many lines past the daemon's bounds are not here.
        public let missing: Int
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }
    }

    /// The new Markdown files among a thread's changes, in the review's order. A changed file
    /// is not one, since the daemon sends its changed lines and not the rest of it.
    public static func documents(_ review: ReviewRead?) -> [Document] {
        (review?.files ?? []).compactMap { file in
            let kind = (file.path as NSString).pathExtension.lowercased()
            guard file.change == .added, file.content == .text, ["md", "markdown"].contains(kind) else { return nil }
            let lines = file.hunks.flatMap(\.lines).filter { $0.kind == .added }
            guard !lines.isEmpty else { return nil }
            return Document(
                path: file.path, text: ProjectText.safe(lines.map(\.text).joined(separator: "\n"), limit: 200_000),
                missing: max(0, file.added - lines.count)
            )
        }
    }

    // MARK: The list

    /// The threads whose title or line under it holds every word searched for.
    public static func found(_ work: [ProjectWorkSection], query: String) -> [ProjectWorkSection] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return work }
        return work.compactMap { section in
            let items = section.items.filter { item in
                words.allSatisfy { item.title.localizedCaseInsensitiveContains($0) || item.detail.localizedCaseInsensitiveContains($0) }
            }
            return items.isEmpty ? nil : ProjectWorkSection(group: section.group, items: items)
        }
    }
}
