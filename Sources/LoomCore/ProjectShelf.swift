import Foundation
import LoomKit
import MissionKit

/// One project's shared files as a value: when the list is read, how added files go up, what
/// an act on a file came to, and which document is open.
///
/// ## The list
///
/// Any thread may save a file at any time, and the project's board does not move when one does.
/// So the list is read again with every read of the board while the project's page is shown,
/// and once more after anything this app did to it. A list of several pages takes the old one's
/// place only when its last page arrived, so what is drawn is never half of two lists.
///
/// ## Adding files
///
/// Files go up one at a time in the order they were added, since the daemon takes them through
/// one door. The daemon changes nothing when a file is saved again as it is, so a file whose
/// answer was lost is offered again without a warning. Nothing is sent again by itself.
///
/// ## The open document
///
/// A version never changes. When a thread saves over the file that is open, the new version is
/// read and the old text stays until it is here. A file that was removed keeps its text, and
/// the page says that it is gone.
///
/// ## Flow
///
/// `apply` → `settle` for the next read of the list → `took` for each page; `advance` for the
/// next file to send; `follow` for the document and the history that the new list outdated.
public struct ProjectShelf: Sendable, Equatable {
    /// A file on this Mac that a person added.
    public struct Local: Sendable, Equatable {
        public let path: String
        public let name: String
        public let size: Int

        public init(path: String, name: String, size: Int) {
            self.path = path
            self.name = name
            self.size = size
        }
    }

    /// A file on its way to the project, or one that did not get there.
    public struct Upload: Sendable, Equatable, Identifiable {
        public enum State: Sendable, Equatable {
            case waiting, sending
            case failed(String)
        }

        public let id: Int
        public let file: Local
        public internal(set) var state: State
    }

    public enum PageAnswer: Sendable, Equatable {
        case page(ProjectFilePage)
        /// The daemon does not know the command.
        case unsupported
        case failed(words: String)
    }

    /// What came of sending something. A failure carries what a person is told.
    public enum Outcome: Sendable, Equatable {
        case done
        case failed(words: String)
    }

    public enum Contents: Sendable, Equatable {
        case text(String)
        case picture(ImageBlock)
        /// The bytes are neither, so there is nothing to draw.
        case binary
    }

    public enum ContentsAnswer: Sendable, Equatable {
        case contents(Contents)
        case failed(words: String)
    }

    public enum VersionsAnswer: Sendable, Equatable {
        case versions([ProjectFileVersion])
        case failed(words: String)
    }

    public enum Event: Sendable, Equatable {
        case show
        case hide
        /// The project's board was read.
        case board
        case read(after: String, PageAnswer)
        case add([Local])
        case sent(upload: Int, Outcome)
        /// A file that did not go up is sent again, or put away.
        case retry(upload: Int)
        case dismiss(upload: Int)
        case press(ProjectFileAct, file: String)
        case acted(file: String, Outcome)
        /// One version is written to a place on this Mac.
        case download(file: String, version: Int, to: String)
        case downloaded(file: String, Outcome)
        /// Old versions are forgotten now.
        case clear
        case cleared(Outcome)
        /// The versions of a file are shown, or nothing's.
        case history(file: String?)
        case versions(file: String, VersionsAnswer)
        /// A file's text is shown, or nothing's.
        case open(file: String?)
        case contents(version: Int, ContentsAnswer)
    }

    public enum Effect: Sendable, Equatable {
        case read(after: String)
        case send(upload: Int, Local)
        case act(ProjectFileAct, file: String)
        case download(file: String, version: Int, to: String)
        case clear
        case versions(file: String)
        case contents(version: Int)
    }

    public enum Phase: Sendable, Equatable {
        case unread, held
        /// The daemon keeps no files for a project.
        case unsupported
    }

    /// The file that is read on the page.
    public struct Document: Sendable, Equatable {
        public let name: String
        /// The version the contents are of, which the list may have moved past.
        public internal(set) var version: ProjectFileVersion?
        public internal(set) var contents: Contents?
        /// Why the newest version is not shown.
        public internal(set) var problem: String?
        /// No file of the project has the name now.
        public internal(set) var isGone = false
        /// The version that is on its way.
        var asked: ProjectFileVersion?

        public var isReading: Bool { asked != nil }
    }

    public struct History: Sendable, Equatable {
        public let name: String
        /// Newest first, or nil until they were read once.
        public internal(set) var versions: [ProjectFileVersion]?
        public internal(set) var problem: String?
        var isOut = false
        /// The list's revision that the versions were read after.
        var readFor: Int?
    }

    /// The largest file that is read to be drawn. A larger one is saved and opened elsewhere.
    public static func readableBytes(_ name: String) -> Int {
        ProjectFileRule.isPicture(name) ? ImageAttachment.byteLimit : textBytes
    }

    /// The largest text that is drawn.
    public static let textBytes = 1_048_576

    public private(set) var phase = Phase.unread
    /// By name, as the daemon orders them.
    public private(set) var files: [ProjectFile] = []
    public private(set) var usage: ProjectFileUsage?
    /// Why the last read of the list failed. The list stays.
    public private(set) var problem: String?
    public private(set) var uploads: [Upload] = []
    /// The files an act is out for.
    public private(set) var acting: Set<String> = []
    /// What went wrong with the last act on a file, by name.
    public private(set) var actProblems: [String: String] = [:]
    /// The files that are on their way to a place on this Mac.
    public private(set) var downloading: Set<String> = []
    public private(set) var isClearing = false
    public private(set) var clearProblem: String?
    public private(set) var document: Document?
    public private(set) var history: History?

    private var isShown = false
    /// The page that is out, by the name it is after.
    private var out: String?
    /// The pages that arrived of the list being read, and the revision of the first of them.
    /// A list that changed on the way is at least as new as that.
    private var gathered: [ProjectFile] = []
    private var gatheredAt: Int?
    /// The revision the files are of, or newer.
    private(set) var revision: Int?
    /// Something changed after the list that is being read was asked for.
    private var isStale = false
    private var nextUpload = 1

    public init() {}

    public func file(_ name: String) -> ProjectFile? { files.first { $0.name == name } }

    // MARK: Events

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .show:
            isShown = true
            // The daemon may be a newer one now.
            isStale = true
            return settle()
        case .hide:
            // What is out still lands, and an upload goes on. The list is not read for nobody.
            isShown = false
        case .board:
            guard phase != .unsupported else { return [] }

            // A list that is out was asked for a moment ago, so it is recent enough.
            if out == nil { isStale = true }
            return settle()
        case .read(let after, let answer):
            return took(after, answer)
        case .add(let locals):
            for local in locals {
                uploads.append(Upload(id: nextUpload, file: local, state: .waiting))
                nextUpload += 1
            }
            return advance()
        case .sent(let id, let outcome):
            return sent(id, outcome)
        case .retry(let id):
            guard let index = uploads.firstIndex(where: { $0.id == id }), case .failed = uploads[index].state else { return [] }
            uploads[index].state = .waiting
            return advance()
        case .dismiss(let id):
            // One that is on its way is the daemon's to settle.
            uploads.removeAll { $0.id == id && $0.state != .sending }
        case .press(let act, let name):
            guard !acting.contains(name) else { return [] }
            acting.insert(name)
            actProblems[name] = nil
            return [.act(act, file: name)]
        case .acted(let name, let outcome):
            guard acting.remove(name) != nil else { return [] }
            if case .failed(let words) = outcome { actProblems[name] = words }

            // A refusal is news of the file too: it may have been removed meanwhile.
            return changed()
        case .download(let name, let version, let path):
            guard !downloading.contains(name) else { return [] }
            downloading.insert(name)
            actProblems[name] = nil
            return [.download(file: name, version: version, to: path)]
        case .downloaded(let name, let outcome):
            guard downloading.remove(name) != nil else { return [] }
            if case .failed(let words) = outcome { actProblems[name] = words }
        case .clear:
            guard !isClearing else { return [] }
            isClearing = true
            clearProblem = nil
            return [.clear]
        case .cleared(let outcome):
            guard isClearing else { return [] }
            isClearing = false
            if case .failed(let words) = outcome { clearProblem = words }
            return changed()
        case .history(let name):
            guard name != history?.name else { return [] }
            history = name.map { History(name: $0) }
            return follow()
        case .versions(let name, let answer):
            return took(versionsOf: name, answer)
        case .open(let name):
            guard name != document?.name else { return [] }
            document = name.map { Document(name: $0) }
            return follow()
        case .contents(let version, let answer):
            return took(contentsOf: version, answer)
        }
        return []
    }

    // MARK: The list

    private mutating func settle() -> [Effect] {
        guard isShown, isStale, out == nil else { return [] }
        isStale = false
        gathered = []
        gatheredAt = nil
        out = ""
        return [.read(after: "")]
    }

    /// The daemon's list is not what was read any more, or may not be.
    private mutating func changed() -> [Effect] {
        // A read that is out may find that a newer daemon took the place of one with no files.
        guard phase != .unsupported || out != nil else { return [] }
        isStale = true
        return settle()
    }

    private mutating func took(_ after: String, _ answer: PageAnswer) -> [Effect] {
        guard out == after else { return [] }
        out = nil
        switch answer {
        case .page(let page):
            // The pages are in order of name, so one that began before a change and one that
            // came after it still hold each name once.
            gathered += page.files
            gatheredAt = gatheredAt ?? page.revision
            if let next = page.next, Self.comes(next, after: after) {
                // A page that was hidden half way down holds the start of a list and no list.
                guard isShown else {
                    isStale = true
                    return []
                }
                out = next
                return [.read(after: next)]
            }
            phase = .held
            files = gathered
            usage = page.usage
            revision = gatheredAt
            problem = nil
            return follow() + settle()
        case .unsupported:
            // An older daemon took the newer one's place, so its files are not here to be read.
            phase = .unsupported
            files = []
            usage = nil
            problem = nil
        case .failed(let words):
            // The next read of the board asks again.
            problem = words
        }
        return []
    }

    /// The daemon orders names by their bytes, where Swift reads two spellings of an accent as one.
    private static func comes(_ name: String, after: String) -> Bool { after.utf8.lexicographicallyPrecedes(name.utf8) }

    // MARK: Adding

    private mutating func advance() -> [Effect] {
        guard !uploads.contains(where: { $0.state == .sending }) else { return [] }
        while let index = uploads.firstIndex(where: { $0.state == .waiting }) {
            let upload = uploads[index]

            // The daemon refuses it by its length alone, so there is no reason to send it.
            if let limit = usage?.fileLimit, upload.file.size > limit {
                uploads[index].state = .failed(ProjectFileRule.tooLargeWords(limit: limit))
                continue
            }
            uploads[index].state = .sending
            return [.send(upload: upload.id, upload.file)]
        }
        return []
    }

    private mutating func sent(_ id: Int, _ outcome: Outcome) -> [Effect] {
        guard let index = uploads.firstIndex(where: { $0.id == id && $0.state == .sending }) else { return [] }
        switch outcome {
        case .done: uploads.remove(at: index)
        case .failed(let words): uploads[index].state = .failed(words)
        }
        return changed() + advance()
    }

    // MARK: What the list outdated

    /// Asks for the open document and the versions shown, where the list has moved past them.
    private mutating func follow() -> [Effect] {
        followDocument() + followHistory()
    }

    private mutating func followDocument() -> [Effect] {
        guard var open = document, phase == .held else { return [] }
        defer { document = open }
        guard let current = file(open.name)?.version else {
            open.isGone = true
            return []
        }
        open.isGone = false
        guard open.asked == nil, current != open.version else { return [] }
        guard current.size <= Self.readableBytes(open.name) else {
            open.version = current
            open.contents = nil
            open.problem = ProjectFileRule.unreadableWords(size: current.size)
            return []
        }
        open.asked = current
        return [.contents(version: current.id)]
    }

    private mutating func took(contentsOf version: Int, _ answer: ContentsAnswer) -> [Effect] {
        guard document?.asked?.id == version else { return [] }
        let asked = document?.asked
        document?.asked = nil
        switch answer {
        case .contents(let contents):
            document?.version = asked
            document?.contents = contents
            document?.problem = nil
        case .failed(let words):
            // The next list asks again.
            document?.problem = words
            return []
        }
        return followDocument()
    }

    private mutating func followHistory() -> [Effect] {
        guard let shown = history, !shown.isOut else { return [] }

        // Any change may be one to this file: an old version is forgotten, or a file is saved
        // and removed again, and its row in the list looks the same.
        guard shown.versions == nil || shown.problem != nil || shown.readFor != revision else { return [] }
        history?.isOut = true
        history?.readFor = revision
        return [.versions(file: shown.name)]
    }

    private mutating func took(versionsOf name: String, _ answer: VersionsAnswer) -> [Effect] {
        guard history?.name == name, history?.isOut == true else { return [] }
        history?.isOut = false
        switch answer {
        case .versions(let versions):
            history?.versions = versions
            history?.problem = nil
        case .failed(let words):
            history?.problem = words
            return []
        }
        return followHistory()
    }
}

extension ProjectShelf.Contents {
    /// What a file's bytes are drawn as. The bytes say it and not the file's name, which a
    /// thread chose.
    public init(_ data: Data, version: Int) {
        if let type = ImageAttachment.mimeType(of: data) {
            let picture = ImageBlock(id: "file/\(version)", mimeType: type, data: data)
            self = ProjectFileRule.isDrawable(picture.pixelSize) ? .picture(picture) : .binary
        } else if data.count <= ProjectShelf.textBytes, let text = String(data: data, encoding: .utf8) {
            self = .text(ProjectText.safe(text, limit: ProjectShelf.textBytes))
        } else {
            self = .binary
        }
    }
}
