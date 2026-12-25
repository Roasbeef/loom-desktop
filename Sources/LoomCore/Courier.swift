import Foundation
import LoomKit
import MissionKit

/// The composer that reaches every project, as a value: what is typed, who it is for, and what
/// became of what was sent.
///
/// `ProjectDesk` is the composer of one page and always knows where a message goes. This one
/// does not, so it has one rule above the others: a message goes only where the composer said
/// it would when the person pressed Send. The recipients are therefore resolved when the person
/// types or picks, and kept. A board that is read a moment before the press can take a
/// recipient away, and then the person picks again, but it can never put another in its place.
///
/// ## Sending once
///
/// `projects.post` changes nothing when an id is sent again, so a request no answer came for is
/// tried again under its id. A message to a worker has no such id. Trying it again could tell
/// the worker twice, so its receipt says that it may have arrived and the person decides.
///
/// ## Flow
///
/// `typed` and `choose` → `resolve` → `send` → `settle`, then `retry`, `stop` and `alsoAsk` on
/// the receipt.
///
/// ## Invariants
///
/// `CourierModelTests` checks them after every step:
///
/// - D1 a part is sent once for each time the person meant it, and only where the composer said.
/// - D2 a recipient changes only when the person types or picks. A read may only take one away.
/// - D3 nothing is sent while a part has no recipient.
/// - D4 what was typed is in the field or on a receipt until the daemon holds it.
/// - D5 a receipt says what is true: sent when the daemon holds it, not sent when it cannot,
///   and otherwise that nobody knows.
/// - D6 an id names one text and one recipient.
/// - D7 a turn is stopped only by the person, and once for each press.
public struct Courier: Sendable, Equatable {
    /// One message of the draft, with where it goes.
    public struct Part: Sendable, Equatable {
        public let text: String
        public fileprivate(set) var address: Address
        /// Whether the person picked the recipient.
        public fileprivate(set) var isChosen = false
    }

    /// A message that was sent, and what became of it.
    public struct Receipt: Sendable, Equatable, Identifiable {
        public enum State: Sendable, Equatable {
            case sending
            case delivered
            /// Nothing was sent, for this reason. The text is still here.
            case refused(String)
            /// No answer came, so it may have arrived.
            case unsure
        }

        public enum Stop: Sendable, Equatable {
            case offered
            case stopping
            case stopped
            case failed(String)
        }

        public let id: String
        public let text: String
        public let recipient: Recipient
        /// The recipient's name when it was sent, which outlives the ticket.
        public let name: String
        public fileprivate(set) var state = State.sending
        /// What stopping the worker's turn came to. Nil when there is no turn to stop.
        public fileprivate(set) var stop: Stop?
        /// An earlier attempt at this message was never answered, so a later one that is refused
        /// does not say that nothing arrived.
        fileprivate var isInDoubt = false

        /// Whether the text is only here, so the receipt must not go away by itself.
        public var holdsText: Bool { state != .delivered }
    }

    public enum Answer: Sendable, Equatable {
        case delivered
        case refused(words: String)
        /// It never left, because no daemon was connected.
        case notSent
        /// No answer came, so the daemon may hold it.
        case lost
    }

    public enum Event: Sendable, Equatable {
        case typed(String)
        case book(AddressBook)
        case choose(part: Int, Recipient)
        /// Sends the draft whole although it reads as two messages.
        case keepAsOne(Bool)
        case send
        case answered(id: String, Answer)
        case retry(id: String)
        /// Puts the text of a message that did not go back in the field.
        case edit(id: String)
        case dismiss(id: String)
        case stop(id: String)
        /// A stop came back, with the reason it did not work or none.
        case stopped(id: String, problem: String?)
        /// Sends the same words to another project as well.
        case alsoAsk(id: String, project: String)
        case publishes(project: String, Bool)
        /// The setting was not read, so it is asked for again.
        case publishingUnread(project: String)
    }

    public enum Effect: Sendable, Equatable {
        case post(id: String, project: String, text: String)
        case tell(id: String, session: String, text: String)
        case interrupt(id: String, session: String)
        /// The project's board has something new on it.
        case readBoard(project: String)
        /// Whether the project opens a pull request when work ends, for the line under a part.
        case readPublishing(project: String)
    }

    /// The most settled receipts kept.
    public static let kept = 3

    public private(set) var text = ""
    public private(set) var parts: [Part] = []
    public private(set) var isKeptAsOne = false
    public private(set) var receipts: [Receipt] = []
    public private(set) var book = AddressBook(projects: [], tickets: [])

    private var publishing: [String: Bool] = [:]
    private var asked: Set<String> = []
    private let seed: String
    private var count = 0

    /// `seed` names this composer, once: the host passes a fresh identifier.
    public init(seed: String) {
        self.seed = seed
    }

    // MARK: What the composer draws

    /// Whether the draft would be cut in two were it not kept as one.
    public var isSplittable: Bool { AddressRule.parts(text).count > 1 }

    /// Why the draft cannot be sent, when it is too long.
    public var problem: String? { ProjectPost.problem(text) }

    public var canSend: Bool {
        problem == nil && !parts.isEmpty && parts.allSatisfy { $0.address.recipient != nil }
    }

    /// Whether what the worker of this part does may end in a pull request nobody pressed for.
    public func mayPublish(_ part: Part) -> Bool {
        guard case .worker(let project, _, _)? = part.address.recipient else { return false }
        return publishing[project] == true
    }

    /// Whom a person can pick for a part, the best guess first.
    public func choices(for part: Part) -> [Recipient] {
        let guess = part.address.suggestion.map { [$0] } ?? []
        return guess + book.projects.map { .project($0.id) }.filter { !guess.contains($0) && $0 != part.address.recipient }
    }

    // MARK: Events

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .typed(let text):
            self.text = text
            if text.isEmpty { isKeptAsOne = false }
            return resolve()
        case .keepAsOne(let isKept):
            isKeptAsOne = isKept
            return resolve()
        case .choose(let index, let recipient):
            guard parts.indices.contains(index), book.name(of: recipient) != nil else { return [] }
            parts[index].address = Address(recipient: recipient)
            parts[index].isChosen = true
            return askPublishing()
        case .book(let book):
            read(book)
        case .send:
            return send()
        case .answered(let id, let answer):
            return settle(id, answer)
        case .retry(let id):
            return retry(id)
        case .edit(let id):
            guard let index = index(id), case .refused = receipts[index].state else { return [] }
            let old = receipts.remove(at: index).text
            text = text.isEmpty ? old : "\(old)\n\(text)"
            return resolve()
        case .dismiss(let id):
            if let index = index(id), receipts[index].state != .sending { receipts.remove(at: index) }
        case .stop(let id):
            guard let index = index(id), case .worker(_, _, let session) = receipts[index].recipient else { return [] }
            switch receipts[index].stop {
            case .offered?, .failed?: receipts[index].stop = .stopping
            case .stopping?, .stopped?, nil: return []
            }
            return [.interrupt(id: id, session: session)]
        case .stopped(let id, let problem):
            guard let index = index(id), receipts[index].stop == .stopping else { return [] }
            receipts[index].stop = problem.map { .failed($0) } ?? .stopped
        case .alsoAsk(let id, let project):
            guard let index = index(id), let name = book.name(of: project),
                  receipts[index].recipient != .project(project) else { return [] }
            return [dispatch(receipts[index].text, to: .project(project), name: name)]
        case .publishes(let project, let isOn):
            publishing[project] = isOn
        case .publishingUnread(let project):
            asked.remove(project)
        }
        return []
    }

    // MARK: Addressing

    /// Reads the draft's parts and their recipients again. What the person picked for a part
    /// stays picked while the draft still has as many parts.
    private mutating func resolve() -> [Effect] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let texts = isKeptAsOne ? (trimmed.isEmpty ? [] : [trimmed]) : AddressRule.parts(text)
        let before = parts
        parts = texts.enumerated().map { index, text in
            if before.count == texts.count, before[index].isChosen {
                return Part(text: text, address: before[index].address, isChosen: true)
            }
            return Part(text: text, address: AddressRule.resolve(text, book: book))
        }
        return askPublishing()
    }

    /// A read of the boards. It takes away a recipient that is gone and gives none.
    private mutating func read(_ book: AddressBook) {
        self.book = book
        for index in parts.indices {
            let address = parts[index].address
            let isGone = address.recipient.map { book.name(of: $0) == nil } ?? false
            let isGuessGone = address.suggestion.map { book.name(of: $0) == nil } ?? false
            guard isGone || isGuessGone else { continue }
            parts[index].address = Address(recipient: isGone ? nil : address.recipient, matched: isGone ? nil : address.matched)
            if isGone { parts[index].isChosen = false }
        }
    }

    /// Each project's setting is read once, the first time a part goes to a worker in it.
    private mutating func askPublishing() -> [Effect] {
        parts.compactMap { part in
            guard case .worker(let project, _, _)? = part.address.recipient, asked.insert(project).inserted else { return nil }
            return .readPublishing(project: project)
        }
    }

    // MARK: Sending

    private mutating func send() -> [Effect] {
        guard canSend else { return [] }
        let sending = parts
        text = ""
        parts = []
        isKeptAsOne = false
        return sending.compactMap { part in
            guard let recipient = part.address.recipient else { return nil }
            return dispatch(part.text, to: recipient, name: book.name(of: recipient) ?? "")
        }
    }

    private mutating func dispatch(_ text: String, to recipient: Recipient, name: String) -> Effect {
        count += 1
        let receipt = Receipt(id: "\(seed)-\(count)", text: text, recipient: recipient, name: name)
        receipts.append(receipt)
        trim()
        return Self.effect(receipt)
    }

    private static func effect(_ receipt: Receipt) -> Effect {
        switch receipt.recipient {
        case .project(let project): return .post(id: receipt.id, project: project, text: receipt.text)
        case .worker(_, _, let session): return .tell(id: receipt.id, session: session, text: receipt.text)
        }
    }

    private mutating func settle(_ id: String, _ answer: Answer) -> [Effect] {
        guard let index = index(id), receipts[index].state == .sending else { return [] }
        let recipient = receipts[index].recipient
        let isInDoubt = receipts[index].isInDoubt
        switch answer {
        case .delivered:
            receipts[index].state = .delivered
            if case .worker = recipient { receipts[index].stop = .offered }
        case .refused(let words):
            receipts[index].state = isInDoubt ? .unsure : .refused(words)
            return []
        case .notSent:
            receipts[index].state = isInDoubt ? .unsure : .refused(ProjectPost.notSentWords)
            return []
        case .lost:
            receipts[index].state = .unsure
            receipts[index].isInDoubt = true
        }
        trim()
        if case .project(let project) = recipient { return [.readBoard(project: project)] }
        return []
    }

    /// Sends a message again as the person asked. A request keeps its id, which the daemon
    /// knows if it holds it. A message to a worker is a new one, and the person was told that
    /// the first may have arrived.
    private mutating func retry(_ id: String) -> [Effect] {
        guard let index = index(id) else { return [] }
        switch receipts[index].state {
        case .sending, .delivered: return []
        case .refused, .unsure: break
        }
        let old = receipts[index]
        if case .project = old.recipient {
            receipts[index].state = .sending
            return [Self.effect(receipts[index])]
        }
        receipts.remove(at: index)
        let effect = dispatch(old.text, to: old.recipient, name: old.name)
        if let last = receipts.indices.last { receipts[last].isInDoubt = old.state == .unsure }
        return [effect]
    }

    private func index(_ id: String) -> Int? { receipts.firstIndex { $0.id == id } }

    /// Old receipts go, but never one that still holds a person's words or a stop that is out.
    private mutating func trim() {
        while receipts.filter({ !$0.holdsText && $0.stop != .stopping }).count > Self.kept,
              let index = receipts.firstIndex(where: { !$0.holdsText && $0.stop != .stopping }) {
            receipts.remove(at: index)
        }
    }
}
