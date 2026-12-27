import LoomKit

/// What a project's page draws of the conversation with its router: which of its states the page
/// is in, what each entry says beside its text, and what a person can do from it.
public enum ProjectTalkRule {
    /// What was read of the conversation.
    public enum Reading: Sendable, Equatable {
        /// Nothing yet, and `problem` is why when a read failed.
        case unread(problem: String?)
        case empty
        case entries
        /// The daemon serves no conversation, so the router's transcript stands in for it.
        case unserved
    }

    /// What can be asked of a request that is over: the router gets it again.
    public enum Again: Sendable, Equatable {
        /// It was answered in words, and the person wants work of it.
        case asWork
        /// The router put it aside or could not decide.
        case offer

        public var title: String {
            switch self {
            case .asWork: "Make This Work"
            case .offer: "Offer Again"
            }
        }
    }

    /// What became of a request, in words, or nil for one that was answered, since the answer
    /// is under it. The daemon's word is shown as it came when this build does not know it.
    public static func outcomeWords(_ outcome: ProjectPostOutcome) -> String? {
        switch outcome {
        case .waiting: "The router has not decided yet"
        case .answered: nil
        case .ticket: "Became work"
        case .stopped: "Stopped a ticket"
        case .ignored: "The router put this aside"
        case .unrouted: "The router could not decide"
        case .unknown(let word): word
        }
    }

    /// The daemon takes a request back to its router after these three and refuses the others.
    public static func again(_ outcome: ProjectPostOutcome) -> Again? {
        switch outcome {
        case .answered: .asWork
        case .ignored, .unrouted: .offer
        case .waiting, .ticket, .stopped, .unknown: nil
        }
    }

    /// Who a message of the router's is from, and whether it waits for the person.
    public static func heading(_ want: ProjectTalkMessage.Want) -> String {
        switch want {
        case .answer: "Router asks you"
        case .noLonger, .nothing: "Router"
        }
    }

    /// The answers of a question that can be put into the composer over what is typed there. An
    /// answered question offers none, and nothing the person wrote is replaced: only an empty
    /// composer, or one that holds another of these answers, takes one.
    public static func answers(_ message: ProjectTalkMessage, over typed: String) -> [String] {
        guard message.want == .answer, typed.isEmpty || message.options.contains(typed) else { return [] }
        return message.options
    }

    /// The first entry that arrived since a person was last here, or nil when none did or all
    /// of them did. What the person wrote is not news to them.
    public static func firstNew(in entries: [ProjectTalkEntry], since: Int) -> String? {
        let index = entries.firstIndex { entry in
            if case .post = entry.kind { return false }
            return (entry.atMs ?? 0) > since
        }
        return index.flatMap { $0 > 0 ? entries[$0].id : nil }
    }
}
