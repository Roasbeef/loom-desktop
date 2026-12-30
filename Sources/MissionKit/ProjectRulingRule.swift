import LoomKit

/// The words over the things a project's router waits for the owner to decide. What becomes of a
/// ruling is `LoomCore.ProjectRulings`.
public enum ProjectRulingRule {
    /// Whether a held row opens something of the router's own, and so answers nobody.
    public static func isStart(_ held: ProjectHeld) -> Bool {
        held.purpose == "new thread" || held.purpose == "hand-off"
    }

    /// The line over one held row: what it does and where it would go.
    public static func heading(_ held: ProjectHeld) -> String {
        // A start's `to` is the source and whom it is for, not a thread.
        if isStart(held), let cut = held.to.firstIndex(of: "/") {
            let source = held.to[..<cut], who = held.to[held.to.index(after: cut)...]
            return held.purpose == "hand-off" ? "Hands work to \(who) on \(source)" : "Opens a thread on \(source) for \(who)"
        }
        let does = switch held.purpose {
        case "acknowledge": "Acknowledges a message"
        case "clarify": "Asks a question"
        case "decline": "Declines a request"
        case "answer": "Answers a question"
        default: "Replies"
        }
        return "\(does) on \(held.to)"
    }

    /// What sending one does. Only one on a GitHub thread is posted there under the owner's name.
    public static func sending(_ held: ProjectHeld) -> String {
        if held.to.hasPrefix("#") { return "Sending it posts it on GitHub as you." }
        return isStart(held)
            ? "Sending it lets that source\u{2019}s program post it."
            : "Sending it lets the program that brought the message post it there."
    }

    /// What approving a proposed setting does.
    public static func changeWords(_ proposal: ProjectSettingProposal) -> String {
        proposal.now.isEmpty ? "Set \(proposal.setting), which has no value now" : "Change \(proposal.setting)"
    }

    /// When a reminder comes and who set it.
    public static func when(_ reminder: ProjectReminder) -> String {
        let repeats = reminder.everyMs.map { ", then every \(spelled($0 / 60_000))" } ?? ""
        return "In \(spelled(reminder.inMinutes))\(repeats), set by \(reminder.isOwners ? "you" : "the router")"
    }

    /// A length of time in the largest unit that fits it, rounded down. A unit begins at two, so
    /// that rounding down never halves the time.
    private static func spelled(_ minutes: Int) -> String {
        let (count, unit) = minutes >= 2880 ? (minutes / 1440, "day") : minutes >= 120 ? (minutes / 60, "hour") : (minutes, "minute")
        return count == 1 ? "1 \(unit)" : "\(count) \(unit)s"
    }
}
