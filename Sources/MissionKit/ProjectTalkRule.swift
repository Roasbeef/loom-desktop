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

    /// The last entry that tells of each ticket, by the entry's id. It is where the page shows
    /// what the ticket's thread made, once and beside its newest news.
    public static func lastWords(_ entries: [ProjectTalkEntry]) -> [ProjectTalkEntry.ID: String] {
        var last: [String: ProjectTalkEntry.ID] = [:]
        for entry in entries {
            switch entry.kind {
            case .post(_, _, _, _, let ticket?), .ticket(let ticket, _, _, _): last[ticket] = entry.id
            case .message(let message): if let ticket = message.ticket { last[ticket] = entry.id }
            case .post, .answer: break
            }
        }
        return Dictionary(uniqueKeysWithValues: last.map { ($0.value, $0.key) })
    }

    /// What a request that waits says, with how long it has waited. The router reads one message
    /// at a time and says nothing of what it is doing, so the time is all there is to tell.
    public static func waitingWords(since: Int?, now: Int) -> String {
        guard let since, now >= since else { return "Waiting for the router" }
        let seconds = (now - since) / 1000
        let length = switch seconds {
        case ..<60: "\(seconds)s"
        case ..<3600: "\(seconds / 60)m \(seconds % 60)s"
        default: "\(seconds / 3600)h \(seconds % 3600 / 60)m"
        }
        return "Waiting for the router \u{00B7} \(length)"
    }

    /// What a thread that changed says under its title.
    public static func changeWords(_ stage: ProjectStage) -> String {
        guard case .ended(let outcome) = stage else {
            let words = ProjectRule.gloss(stage)
            return words.prefix(1).uppercased() + words.dropFirst()
        }
        switch outcome {
        case "merged": return "Merged"
        case "closed": return "Closed"
        case "abandoned": return "Abandoned"
        case "stopped": return "Stopped"
        default: return outcome
        }
    }

    /// The emoji the picker offers. The daemon takes any single one, and an entry shows
    /// whatever it holds, so this only limits what is one click away.
    public static let picker = ["👍", "👎", "❤️", "🎉", "😂", "👀", "✅", "🙏"]

    /// Who left a mark, in words: the person as `You`, the router, or the thread's title for
    /// its worker. A thread the board no longer holds is `a thread`.
    public static func reactors(_ by: [String], title: (String) -> String?) -> String {
        by.map { actor in
            switch actor {
            case ProjectReaction.owner: "You"
            case ProjectReaction.router: "Router"
            default: title(actor) ?? "a thread"
            }
        }.joined(separator: ", ")
    }

    /// Why the daemon did not take a press, in its words when it gave any.
    public static func reactionRefusal(code: String, message: String) -> String {
        if code == "unsupported" { return "This daemon does not take reactions yet." }
        return message.isEmpty ? "The daemon refused the reaction (\(ProjectText.safe(code, limit: 32)))." : ProjectText.safe(message, limit: 600)
    }

    public static let reactionNotSent = "Not connected to the daemon. The reaction was not sent."
    public static let reactionLost = "The daemon did not answer. It may hold the reaction."

    /// The letter that names the answer at `index`.
    public static func letter(_ index: Int) -> String {
        UnicodeScalar(UInt8(ascii: "A") + UInt8(clamping: min(max(index, 0), 25))).description
    }

    /// Who a message of the router's is from, and whether it waits for the person.
    public static func heading(_ want: ProjectTalkMessage.Want) -> String {
        switch want {
        case .answer: "Router asks you"
        case .noLonger, .nothing: "Router"
        }
    }

    /// The answers a question of the router's offers as buttons. A question that is over offers
    /// none, because the words would then be a new request and not its answer.
    public static func answers(_ message: ProjectTalkMessage) -> [String] {
        message.want == .answer ? message.options : []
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
