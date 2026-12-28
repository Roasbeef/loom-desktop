import LoomKit
import MissionKit

/// The composer of one project's page as a value.
///
/// The page asks its project for work, or starts a session in it. The first half lived in a
/// view: its `@State` held whether a request was out and what had come of it, and an `async`
/// function decided when the request's id was kept and when it was dropped. When the page
/// redrew itself the view was made again and the answer was gone, and only a run of the whole
/// app could see it. This value holds both halves, and the simulation runs it.
///
/// ## The request id
///
/// `projects.post` changes nothing when an id is sent again, which is what makes a retry safe
/// after a reply was lost. So an id must name one text, and a text whose fate is unknown must
/// go out again under the id it had. The view dropped the id at the first keystroke, so a word
/// added and taken back again could post one request twice. Here an unanswered text is
/// remembered with its id until something else is sent.
///
/// ## The text
///
/// What a person types is theirs until the daemon holds it. An accepted request empties the
/// field only while the field still says what was sent.
///
/// ## Reactions
///
/// A press on an emoji adds the person's mark, or takes it back when the entry as read shows
/// it. The daemon takes a repeat as done, so a lost reply is safe to press again. One press
/// per message and emoji is out at a time, and what the page shows is what was read, so the
/// board is read again after a press that may have landed.
///
/// ## Flow
///
/// `apply` → `submit` → `settle`, then `launched` for the other half, `offered` for a
/// declined message that is queued again, and `press` → `reacted` for an emoji.
public struct ProjectDesk: Sendable, Equatable {
    /// What the composer does with what is typed. Each half keeps its own text, so a change of
    /// mode never sends to one what was written for the other.
    public enum Mode: Sendable, Equatable, CaseIterable {
        /// The request goes to the project's router, which decides what becomes work.
        case ask
        /// A session starts in the project's folder with the message.
        case session
    }

    /// What came of a request that was sent.
    public enum Answer: Sendable, Equatable {
        case posted(ProjectPostReceipt)
        case refused(code: String, message: String)
        /// It never left, because no daemon was connected.
        case notSent
        /// No answer came, so the daemon may hold it.
        case lost
    }

    /// What the composer says about the last request.
    public struct Notice: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case posted, refused, unknown }
        public let kind: Kind
        public let words: String
    }

    public enum Event: Sendable, Equatable {
        case mode(Mode)
        case typed(String)
        case submit
        /// The person picked one of the answers a question of the router's suggests. It goes out
        /// as a request in those words, and what is half written in the field stays there.
        case choose(String)
        /// The person puts a question's card away, or takes it up again. The daemon is not told:
        /// the question stands there until the next request, whatever that says.
        case skip(question: String, Bool)
        case answered(id: String, Answer)
        /// Edits to the new-session form, whose rules are `DispatchForm`'s.
        case form([DispatchForm.Edit])
        case launch
        /// A dispatch ended. `isShowing` is whether the person is still on this page.
        case launched(DispatchForm.Result, isShowing: Bool)
        /// The person opened the session a dispatch made without sending its message.
        case openedUnsent
        /// Queue a message the router declined again.
        case offerAgain(trigger: String)
        case offered(trigger: String, Offer)
        /// The person pressed an emoji on the entry at `line`, which showed these marks.
        case press(line: Int, emoji: String, shown: [ProjectReaction])
        case reacted(line: Int, emoji: String, ReactionAnswer)
    }

    /// What came of queueing a declined message again.
    public enum Offer: Sendable, Equatable {
        case queued
        case refused(code: String, message: String)
        case failed(words: String)
    }

    /// What came of a press on an emoji.
    public enum ReactionAnswer: Sendable, Equatable {
        case done
        case refused(code: String, message: String)
        /// It never left, because no daemon was connected.
        case notSent
        /// No answer came, so the daemon may hold it.
        case lost
    }

    /// One emoji on one entry, which is what a press is out for.
    public struct ReactionKey: Sendable, Hashable {
        public let line: Int
        public let emoji: String

        public init(line: Int, emoji: String) {
            self.line = line
            self.emoji = emoji
        }
    }

    public enum Effect: Sendable, Equatable {
        case react(line: Int, emoji: String, ProjectReaction.Change)
        case post(id: String, text: String)
        /// The project's board has something new on it.
        case readBoard
        case dispatch(DispatchForm.Request)
        case open(session: String)
        case requeue(trigger: String)
    }

    private struct Sent: Sendable, Equatable {
        let id: String
        let text: String
    }

    public private(set) var mode = Mode.ask
    /// The request as it is typed.
    public private(set) var text = ""
    public private(set) var notice: Notice?
    public private(set) var form: DispatchForm

    /// The declined messages whose requeue is out, so a second press queues nothing.
    public private(set) var offering: Set<String> = []
    /// Why a declined message was not queued again, by its trigger.
    public private(set) var offerProblems: [String: String] = [:]

    /// The presses on emoji that are out.
    public private(set) var reacting: Set<ReactionKey> = []
    /// Why a press on an entry did not take, by its line.
    public private(set) var reactionProblems: [Int: String] = [:]

    /// The questions of the router's whose card the person put away.
    public private(set) var skipped: Set<String> = []

    /// The request that is out, with the text it was sent with.
    private var out: Sent?
    /// The last request no answer came for.
    private var unsure: Sent?
    private let seed: String
    private var requests = 0
    private var forms = 0

    /// `seed` names this desk, once: the host passes a fresh identifier.
    public init(seed: String) {
        self.seed = seed
        form = DispatchForm(seed: "\(seed)-f0")
    }

    public var isPosting: Bool { out != nil }

    /// Why the typed request cannot be sent, when it is too long.
    public var problem: String? { ProjectPost.problem(text) }

    public var canPost: Bool { out == nil && ProjectPost.text(text) != nil }

    // MARK: Events

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .mode(let mode):
            self.mode = mode
        case .typed(let text):
            self.text = text
        case .submit:
            return send(text)
        case .choose(let answer):
            return send(answer)
        case .skip(let question, let isSkipped):
            if isSkipped { skipped.insert(question) } else { skipped.remove(question) }
        case .answered(let id, let answer):
            return settle(id, answer)
        case .form(let edits):
            for edit in edits { _ = form.apply(.edit(edit)) }
        case .launch:
            return form.apply(.submit).compactMap(Self.dispatch)
        case .launched(let result, let isShowing):
            return launched(result, isShowing: isShowing)
        case .openedUnsent:
            guard let session = form.createdID else { return [] }
            renewForm()
            return [.open(session: session)]
        case .offerAgain(let trigger):
            guard offering.insert(trigger).inserted else { return [] }
            offerProblems[trigger] = nil
            return [.requeue(trigger: trigger)]
        case .offered(let trigger, let offer):
            return offered(trigger, offer)
        case .press(let line, let emoji, let shown):
            guard reacting.insert(ReactionKey(line: line, emoji: emoji)).inserted else { return [] }
            reactionProblems[line] = nil
            let isMine = shown.contains { $0.emoji == emoji && $0.isMine }
            return [.react(line: line, emoji: emoji, isMine ? .remove : .add)]
        case .reacted(let line, let emoji, let answer):
            return reacted(ReactionKey(line: line, emoji: emoji), answer)
        }
        return []
    }

    private mutating func offered(_ trigger: String, _ offer: Offer) -> [Effect] {
        guard offering.remove(trigger) != nil else { return [] }
        switch offer {
        case .queued:
            // The message leaves the declined list once it is queued, so there is nothing to
            // say beside it.
            return [.readBoard]
        case .refused(let code, let message):
            offerProblems[trigger] = ProjectRule.requeueRefusal(code: code, message: message)
        case .failed(let words):
            offerProblems[trigger] = words
        }
        return []
    }

    private mutating func reacted(_ key: ReactionKey, _ answer: ReactionAnswer) -> [Effect] {
        guard reacting.remove(key) != nil else { return [] }
        switch answer {
        case .done:
            // The mark reaches the page with the next read of the conversation.
            return [.readBoard]
        case .refused(let code, let message):
            reactionProblems[key.line] = ProjectTalkRule.reactionRefusal(code: code, message: message)
        case .notSent:
            reactionProblems[key.line] = ProjectTalkRule.reactionNotSent
        case .lost:
            reactionProblems[key.line] = ProjectTalkRule.reactionLost

            // The daemon may hold it, and the conversation is where that shows.
            return [.readBoard]
        }
        return []
    }

    private mutating func send(_ typed: String) -> [Effect] {
        guard out == nil, let words = ProjectPost.text(typed) else { return [] }
        let sent: Sent
        if let unsure, unsure.text == words {
            sent = unsure
        } else {
            requests += 1
            sent = Sent(id: "\(seed)-\(requests)", text: words)
        }
        out = sent
        unsure = nil
        notice = nil
        return [.post(id: sent.id, text: sent.text)]
    }

    private mutating func settle(_ id: String, _ answer: Answer) -> [Effect] {
        guard let sent = out, sent.id == id else { return [] }
        out = nil
        switch answer {
        case .posted(let receipt):
            notice = Notice(kind: .posted, words: ProjectPost.receiptWords(receipt))
            if ProjectPost.text(text) == sent.text { text = "" }
            return [.readBoard]
        case .refused(let code, let message):
            // Nothing was posted, so the next attempt is a new request.
            notice = Notice(kind: .refused, words: ProjectPost.refusal(code: code, message: message))
        case .notSent:
            // An earlier attempt under this id may still have arrived, so the id is kept.
            unsure = sent
            notice = Notice(kind: .refused, words: ProjectPost.notSentWords)
        case .lost:
            unsure = sent
            notice = Notice(kind: .unknown, words: ProjectPost.lostWords)

            // The board is the one place that can say whether it arrived.
            return [.readBoard]
        }
        return []
    }

    private mutating func launched(_ result: DispatchForm.Result, isShowing: Bool) -> [Effect] {
        for case .close(let session) in form.apply(.finished(result)) {
            renewForm()

            // A person who has gone elsewhere since is not pulled back.
            return isShowing ? [.open(session: session)] : []
        }
        return []
    }

    /// A form that is done is replaced whole, and its keys are never used again.
    private mutating func renewForm() {
        forms += 1
        form = DispatchForm(seed: "\(seed)-f\(forms)")
    }

    private static func dispatch(_ effect: DispatchForm.Effect) -> Effect? {
        guard case .dispatch(let request) = effect else { return nil }
        return .dispatch(request)
    }
}
