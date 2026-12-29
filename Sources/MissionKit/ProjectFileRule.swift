import Foundation
import LoomKit

// How a project's shared files are worded and grouped: which of them a page can draw, which
// belong to a thread, and which are new. Pure, and the views are `App/Sources/ProjectFiles.swift`.

public enum ProjectFileRule {
    // MARK: What a file is

    /// The endings of the text files that are drawn as Markdown. Every other text is drawn as it is.
    private static let markdown: Set<String> = ["md", "markdown", "mdown"]

    public static func isMarkdown(_ name: String) -> Bool { markdown.contains(ending(name)) }

    /// The endings of the pictures that are drawn, which are the types a message may carry.
    private static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

    public static func isPicture(_ name: String) -> Bool { pictures.contains(ending(name)) }

    /// Whether a picture of this many pixels is drawn. A small file can claim a size that takes
    /// all of this Mac's memory to unpack, and one that says no size is not trusted to be small.
    public static func isDrawable(_ pixels: (width: Int, height: Int)?) -> Bool {
        guard let pixels, pixels.width > 0, pixels.height > 0 else { return false }
        return pixels.width <= mostPixels / pixels.height
    }

    private static let mostPixels = 100_000_000

    private static func ending(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    /// The last part of a name, which is what a card has room for.
    public static func title(_ name: String) -> String { (name as NSString).lastPathComponent }

    /// The folders in front of it, or nil when there are none.
    public static func folder(_ name: String) -> String? {
        let folder = (name as NSString).deletingLastPathComponent
        return folder.isEmpty ? nil : folder
    }

    public static func icon(_ name: String) -> String {
        switch ending(name) {
        case "md", "markdown", "mdown", "txt", "rtf", "doc", "docx": "doc.text"
        case "pdf": "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tiff": "photo"
        case "csv", "tsv", "xlsx", "numbers": "tablecells"
        case "json", "toml", "yaml", "yml", "xml", "html", "css", "js", "ts", "swift", "gleam", "go", "py", "rs", "sh": "curlybraces"
        case "zip", "gz", "tgz", "tar", "xz", "zst": "archivebox"
        case "mov", "mp4", "webm", "m4v": "film"
        default: "doc"
        }
    }

    // MARK: Which files are whose

    /// The files a thread saved last, newest first, which its chat shows as cards.
    public static func files(of ticket: String, in files: [ProjectFile]) -> [ProjectFile] {
        newest(files.filter { $0.version.author.part == .worker && $0.version.author.ticket == ticket })
    }

    /// The files the project's threads made for the owner to see. What the owner added is in the
    /// project's context and is no news to them.
    public static func artifacts(_ files: [ProjectFile]) -> [ProjectFile] {
        newest(files.filter { $0.version.author.part != .owner })
    }

    /// The order the context lists them in: pinned first, then newest.
    public static func ordered(_ files: [ProjectFile]) -> [ProjectFile] {
        let newest = newest(files)
        return newest.filter(\.isPinned) + newest.filter { !$0.isPinned }
    }

    private static func newest(_ files: [ProjectFile]) -> [ProjectFile] {
        files.sorted { ($0.version.savedMs, $1.name) > ($1.version.savedMs, $0.name) }
    }

    /// Whether a file changed since the owner last looked at the project. Their own files did
    /// not change behind their back.
    public static func isNew(_ file: ProjectFile, since: Int?) -> Bool {
        guard let since, file.version.author.part != .owner else { return false }
        return file.version.savedMs > since
    }

    // MARK: Words

    /// Who saved a version. A thread is called what the page calls it, when the page has it.
    public static func author(_ author: ProjectFileAuthor, tickets: [ProjectTicket]) -> String {
        switch author.part {
        case .owner: "you"
        case .router: "the router"
        case .member: "a session of the project"
        case .worker:
            tickets.first { $0.id == author.ticket }.map { "\u{201C}\(ProjectRule.titleWords($0))\u{201D}" } ?? "a thread"
        case .unknown: "the project"
        }
    }

    /// A size as the Finder says it, in powers of ten, with no more places than it needs.
    public static func size(_ bytes: Int) -> String {
        guard bytes >= 1_000 else { return bytes == 1 ? "1 byte" : "\(bytes) bytes" }
        var value = Double(bytes)
        var unit = 0
        let units = ["KB", "MB", "GB", "TB"]
        value /= 1_000

        // Rounding may reach the next unit, which 999,999 bytes do.
        while (value >= 100 ? value.rounded() : (value * 10).rounded() / 10) >= 1_000, unit < units.count - 1 {
            value /= 1_000
            unit += 1
        }
        let tenths = (value * 10).rounded() / 10
        let digits = value >= 100 || tenths == tenths.rounded() ? "\(Int(value.rounded()))" : "\(tenths)"
        return "\(digits) \(units[unit])"
    }

    /// How full the project's store is, from 0 to 1, and what is said beside it.
    public static func storage(_ usage: ProjectFileUsage) -> (share: Double, words: String) {
        let share = usage.limit > 0 ? min(1, Double(usage.stored) / Double(usage.limit)) : 1
        return (share, "\(size(usage.stored)) of \(size(usage.limit)) used")
    }

    /// What the old versions take, or nil when there are none to clear.
    public static func oldWords(_ usage: ProjectFileUsage) -> String? {
        let old = usage.stored - usage.current
        return old > 0 ? "\(size(old)) of it is old versions, kept for 30 days." : nil
    }

    public static func tooLargeWords(limit: Int) -> String { "It is larger than the \(size(limit)) a project takes." }
    public static func unreadableWords(size: Int) -> String { "At \(Self.size(size)) it is too large to show here. Save it to open it." }

    public static let notSentWords = "The daemon is not connected, so nothing was sent."
    public static let lostWords = "The connection ended before the daemon answered. Sending it again is safe."
    public static let actLostWords = "No reply arrived, so it may have been done. The list says what the project holds."
    public static let downloadLostWords = "The connection ended before the whole file arrived. Nothing was saved."
    public static let unwrittenWords = "The file could not be saved there."
    public static let localWords = "The file could not be read on this Mac."

    public static func refusal(code: String, message: String) -> String {
        let said = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = said.isEmpty || said == "request refused" ? nil : ProjectText.safe(said, limit: 600)
        switch code {
        case "forbidden": return "Only the owner can reach a project's files."
        case "not_found": return "The file is not in the project any more."
        case "conflict": return sentence ?? "The project is archived."
        case "bad_request", "unavailable": return sentence ?? "The daemon could not do it."
        default: return "The daemon refused it (\(ProjectText.safe(code, limit: 32)))."
        }
    }
}
