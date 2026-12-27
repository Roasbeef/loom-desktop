import Foundation
import LoomKit
import MissionKit

/// The comments a person makes on one project's documents, as a value: what is typed about
/// which passage, where it goes, and what became of it.
///
/// ## The draft
///
/// A person selects a passage and writes. Each document keeps its own draft. Closing the box
/// keeps the words, and the next passage picked in that document takes the quote's place and
/// not theirs. While the box is open with words in it, its passage stays: a person selects in
/// a document to copy from it too, and that must not move what they are writing about.
///
/// ## Sending
///
/// A comment goes where the box said it would when the person pressed Send, and that is kept
/// with it. `projects.post` changes nothing when an id is sent again, so one to the project may
/// go again under its id. A message to a thread has no such id, so an unanswered one says that
/// the thread may have it.
///
/// ## Flow
///
/// `select` → `typed` → `send` → `answered`, then `retry` or `dismiss` on one that did not go.
///
/// ## Rules
///
/// `ProjectRemarksModelTests` checks them after every step:
///
/// - N1 a comment is sent once for each press, to the reader the press named, with its passage.
/// - N2 what was typed is in a draft or on a comment until the daemon has it.
/// - N3 an id names one text and one reader.
/// - N4 a comment says what is true: sent when the daemon has it, not sent when it can't have
///   it, and otherwise that nobody knows.
/// - N5 one document's draft never becomes another's.
public struct ProjectRemarks: Sendable, Equatable {
    public struct Draft: Sendable, Equatable {
        public internal(set) var subject: RemarkSubject
        public internal(set) var quote: String
        public internal(set) var text = ""
    }

    public struct Remark: Sendable, Equatable, Identifiable {
        public enum State: Sendable, Equatable {
            case sending, sent
            /// It is only here, for this reason.
            case refused(String)
            /// No answer came, so it may have arrived.
            case unsure(String)
        }

        public let id: String
        public let subject: RemarkSubject
        public let quote: String
        public let text: String
        public let recipient: Recipient
        /// What the reader was called when it was sent, which outlives the ticket.
        public let name: String
        public internal(set) var state = State.sending
        /// An earlier try was never answered, so a refusal of a later one proves nothing.
        var isInDoubt = false
    }

    public enum Event: Sendable, Equatable {
        /// A passage was picked to comment on, as it reads on the page.
        case select(RemarkSubject, passage: String)
        case typed(String)
        /// The box goes away. Its words are kept for the document's next passage.
        case close
        case send(to: Recipient, name: String)
        case answered(id: String, Courier.Answer)
        case retry(id: String)
        case dismiss(id: String)
    }

    public enum Effect: Sendable, Equatable {
        case post(id: String, project: String, text: String)
        case tell(id: String, session: String, text: String)
    }

    /// The most comments kept that arrived.
    public static let kept = 40

    /// The document whose box is open, by its `place`.
    public private(set) var open: String?
    private var drafts: [String: Draft] = [:]
    /// Oldest first.
    public private(set) var remarks: [Remark] = []

    private let seed: String
    private var count = 0

    /// `seed` names this value, once: the host passes a fresh identifier.
    public init(seed: String) {
        self.seed = seed
    }

    // MARK: What is drawn

    public var draft: Draft? { open.flatMap { drafts[$0] } }

    public var canSend: Bool {
        guard let draft else { return false }
        return ProjectPost.text(draft.text) != nil
    }

    /// The comments a document's page lists: every one that is not settled, and the last that
    /// arrived, whose place is a word to the person who just sent it.
    public func listed(on subject: RemarkSubject) -> [Remark] {
        let found = remarks.filter { $0.subject.place == subject.place }
        let last = found.last { $0.state == .sent }?.id
        return found.filter { $0.state != .sent || $0.id == last }
    }

    // MARK: Events

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .select(let subject, let passage):
            guard let quote = ProjectRemarkRule.quote(passage) else {
                // A press beside the passage puts away a box that nothing was written in.
                return open == subject.place && Self.isEmpty(draft?.text ?? "") ? apply(.close) : []
            }
            if open == subject.place, let draft, !Self.isEmpty(draft.text) { return [] }
            var draft = drafts[subject.place] ?? Draft(subject: subject, quote: quote)
            draft.subject = subject
            draft.quote = quote
            drafts[subject.place] = draft
            open = subject.place
        case .typed(let text):
            guard let open else { return [] }
            drafts[open]?.text = text
        case .close:
            guard let open else { return [] }
            if Self.isEmpty(drafts[open]?.text ?? "") { drafts[open] = nil }
            self.open = nil
        case .send(let recipient, let name):
            guard let open, let draft, let text = ProjectPost.text(draft.text) else { return [] }
            count += 1
            let remark = Remark(
                id: "\(seed)-\(count)", subject: draft.subject, quote: draft.quote, text: text, recipient: recipient, name: name
            )
            remarks.append(remark)
            drafts[open] = nil
            self.open = nil
            return [effect(of: remark)]
        case .answered(let id, let answer):
            settle(id, answer)
        case .retry(let id):
            guard let index = remarks.firstIndex(where: { $0.id == id }) else { return [] }
            switch remarks[index].state {
            case .sending, .sent: return []
            case .refused, .unsure: break
            }
            remarks[index].state = .sending
            return [effect(of: remarks[index])]
        case .dismiss(let id):
            remarks.removeAll { $0.id == id && $0.state != .sending }
        }
        return []
    }

    private static func isEmpty(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    private func effect(of remark: Remark) -> Effect {
        let words = ProjectRemarkRule.message(remark.text, on: remark.subject, quote: remark.quote, to: remark.recipient)
        switch remark.recipient {
        case .project(let project): return .post(id: remark.id, project: project, text: words)
        case .worker(_, _, let session): return .tell(id: remark.id, session: session, text: words)
        }
    }

    private mutating func settle(_ id: String, _ answer: Courier.Answer) {
        guard let index = remarks.firstIndex(where: { $0.id == id && $0.state == .sending }) else { return }
        let lost = if case .project = remarks[index].recipient { ProjectRemarkRule.projectLostWords } else { ProjectRemarkRule.threadLostWords }
        switch answer {
        case .delivered:
            remarks[index].state = .sent
        case .lost:
            remarks[index].isInDoubt = true
            remarks[index].state = .unsure(lost)
        case .refused(let words):
            remarks[index].state = remarks[index].isInDoubt ? .unsure(lost) : .refused(words)
        case .notSent:
            remarks[index].state = remarks[index].isInDoubt ? .unsure(lost) : .refused(ProjectPost.notSentWords)
        }

        // One that did not arrive is the only copy of its words, so it is never dropped.
        while remarks.count(where: { $0.state == .sent }) > Self.kept, let oldest = remarks.firstIndex(where: { $0.state == .sent }) {
            remarks.remove(at: oldest)
        }
    }
}
