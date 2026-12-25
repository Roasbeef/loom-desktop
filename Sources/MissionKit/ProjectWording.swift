import Foundation
import LoomKit

/// The words around a project's name, description and instructions, its archive and its
/// sessions, and what of a typed text the daemon will take.
public enum ProjectWording {
    public static func title(_ field: ProjectField) -> String {
        switch field {
        case .name: "Name"
        case .description: "Description"
        case .instructions: "Instructions"
        }
    }

    /// Who reads the instructions, and from when. A session's prompt is fixed when it first
    /// starts, so a change reaches no session that has already run.
    public static let instructionsNote =
        "Every session of the project that starts from now on is given these, the router and the workers too. "
        + "A session that has already started keeps what it was given."

    /// A typed text as it is sent. A name is one line, so the space around it is dropped. The
    /// other two are the owner's prose and go as they are.
    public static func sent(_ field: ProjectField, _ typed: String) -> String {
        field == .name ? typed.trimmingCharacters(in: .whitespacesAndNewlines) : typed
    }

    /// Why the daemon would refuse a typed text. It answers a bare `bad_request` for each of
    /// these, which says nothing about which field or why, so they are said here first.
    public static func problem(_ field: ProjectField, _ typed: String) -> String? {
        let text = sent(field, typed)
        if field == .name, text.isEmpty { return "A project needs a name." }
        let bytes = text.utf8.count
        if bytes > field.limit { return "\(title(field)) is \(bytes - field.limit) bytes over the \(field.limit) the daemon takes." }
        let isRefused = text.unicodeScalars.contains { scalar in
            guard scalar.properties.generalCategory == .control else { return false }
            return field == .name || !["\t", "\n", "\r"].contains(scalar)
        }
        return isRefused ? "\(title(field)) holds a control character, which the daemon does not take." : nil
    }

    // MARK: Reading

    public static let unreadWords = "The daemon did not answer, so this could not be read."

    public static func readRefusal(code: String, message: String) -> String {
        refusal(code: code, message: message, owner: "read this", bad: "The daemon refused to read it.")
    }

    // MARK: Saving

    public static let savedWords = "Saved."
    public static let notSentWords = "The daemon is not connected, so nothing was sent."
    public static let lostWords = "No reply arrived, so it may have been saved. Reading the project again to see."
    public static let busyWords = "The daemon was busy, so it may have been saved. Reading the project again to see."
    public static let conflictWords = "The project changed since it was read. Reading it again."
    public static let notHeldWords = "The project does not hold what you typed. Save again to send it."

    /// The words for fields that someone else changed while the owner was editing them.
    public static func clashWords(_ fields: [ProjectField]) -> String {
        let names = fields.map { title($0).lowercased() }
        let what = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names.last! : names.first ?? "project"
        return "The \(what) changed elsewhere while you were editing. Saving replaces that change with yours."
    }

    public static func updateRefusal(code: String, message: String) -> String {
        refusal(code: code, message: message, owner: "change a project", bad: "The daemon refused those words.")
    }

    // MARK: Acts

    public static func archiveRefusal(code: String, message: String) -> String {
        refusal(code: code, message: message, owner: "archive a project", bad: "The daemon refused to archive it.")
    }

    public static func restoreRefusal(code: String, message: String) -> String {
        refusal(code: code, message: message, owner: "restore a project", bad: "The daemon refused to restore it.")
    }

    public static func placeRefusal(code: String, message: String) -> String {
        code == "not_found"
            ? "The session or the project is gone, or the project is archived."
            : refusal(code: code, message: message, owner: "move a session", bad: "The daemon refused to move the session.")
    }

    public static let archiveLostWords = "No reply arrived, so the project may be archived. If it is still listed, archive it again."
    public static let restoreLostWords = "No reply arrived, so the project may be restored. If it is not listed, restore it again."
    public static let placeLostWords = "No reply arrived, so the session may have moved. Moving it again is safe."

    private static func refusal(code: String, message: String, owner: String, bad: String) -> String {
        let said = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = said.isEmpty || said == "request refused" ? nil : ProjectText.safe(said, limit: 600)
        switch code {
        case "forbidden": return "Only the owner can \(owner)."
        case "not_found": return "The project is gone."
        case "bad_request": return sentence ?? bad
        case "unavailable": return sentence ?? "The daemon could not do it now. Try again."
        default: return "The daemon refused it (\(ProjectText.safe(code, limit: 32)))."
        }
    }
}
