import LoomKit
import MissionKit

/// The conversation with one project's router, as a value: which pages are read, when they are
/// read again, and what is kept of a read that fails.
///
/// ## Pages
///
/// A page holds every entry from its `next` up to the line it was asked below, so it replaces
/// that stretch whole. The entries held always run without a gap from `next` to the newest,
/// since the page above is only ever asked for from the oldest line held.
///
/// ## Reading again
///
/// An entry never changes, except that a request's outcome is read as it is now, and a request
/// far up the page can be decided late. So when the project's ledger moves, every stretch that
/// is held is read again from the newest down. What is shown stays until its own page arrives.
///
/// ## Flow
///
/// `apply` → `begin` for a walk from the newest page, or `settle` for the page above → `took`
/// for each page, which goes on down until it has covered what is held, then `settle` again.
///
/// The person's own requests are `ProjectDesk`'s: it sends them, and it queues an answered one
/// again as work. Both end in a read of the board, whose line brings the entry here.
public struct ProjectTalk: Sendable, Equatable {
    public enum Answer: Sendable, Equatable {
        case page(ProjectTalkPage)
        /// The daemon does not know the command.
        case unsupported
        case failed(words: String)
    }

    public enum Event: Sendable, Equatable {
        case show
        case hide
        /// The project's board was read, at this line of its ledger.
        case board(revision: Int)
        /// The person reached the top of what is held.
        case older
        case read(before: Int?, Answer)
    }

    public enum Effect: Sendable, Equatable {
        case read(before: Int?)
    }

    public enum Phase: Sendable, Equatable {
        /// Nothing was read yet.
        case unread
        case held
        /// The daemon keeps no conversation to read, so the page draws the router's transcript.
        case unsupported
    }

    /// A read from the newest page down, over everything that is held.
    private struct Walk: Sendable, Equatable {
        /// The ledger's line when the walk began, which is what the whole of it is good for.
        var revision: Int?
        /// The line the board had named when the walk began.
        let board: Int?
        /// The page that is out.
        var before: Int?
    }

    public private(set) var phase = Phase.unread
    /// Oldest first.
    public private(set) var entries: [ProjectTalkEntry] = []
    /// Why the last read failed. The entries stay, and the board's next read tries again.
    public private(set) var problem: String?
    /// Whether the page above was asked for and has not arrived.
    public private(set) var isReadingOlder = false

    private var isShown = false
    /// Where the page above begins, or nil when the start is held.
    private var next: Int?
    /// The line the entries were last read at, whole.
    private var readAt: Int?
    /// The newest line the board has named.
    private var boardAt: Int?
    /// The board's line that the last whole read was made for. One that the pages never reach,
    /// from a ledger that is no longer the one being read, is read for once and not for ever.
    private var servedBoard: Int?
    private var walk: Walk?
    /// Whether the page above is what is out, rather than a walk.
    private var olderOut = false

    public init() {}

    /// Whether there is more above what is held.
    public var hasOlder: Bool { next != nil }

    /// What the page has to draw.
    public var reading: ProjectTalkRule.Reading {
        switch phase {
        case .unread: .unread(problem: problem)
        case .held: entries.isEmpty ? .empty : .entries
        case .unsupported: .unserved
        }
    }

    private var isReading: Bool { walk != nil || olderOut }

    // MARK: Events

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .show:
            isShown = true
            return begin()
        case .hide:
            // A page that is out still lands. Nothing more is asked for.
            isShown = false
            isReadingOlder = olderOut
        case .board(let revision):
            boardAt = revision
            return settle()
        case .older:
            guard isShown, phase == .held, next != nil, !isReadingOlder else { return [] }
            isReadingOlder = true
            return settle()
        case .read(let before, let answer):
            return took(before, answer)
        }
        return []
    }

    /// Starts reading everything that is held again.
    private mutating func begin() -> [Effect] {
        guard !isReading else { return [] }
        walk = Walk(board: boardAt)
        return [.read(before: nil)]
    }

    /// Asks for what is still owed once nothing is out.
    private mutating func settle() -> [Effect] {
        // A daemon that does not know the command is not asked again, unless the question that
        // was to find a newer one in its place failed.
        guard isShown, !isReading, phase != .unsupported || problem != nil else { return [] }

        // The person waits for the page above, so it goes before reading again.
        if isReadingOlder, let next {
            olderOut = true
            return [.read(before: next)]
        }
        isReadingOlder = false
        guard let boardAt else { return [] }
        let isBehind = readAt.map { boardAt > $0 } ?? true
        return problem != nil || (isBehind && boardAt != servedBoard) ? begin() : []
    }

    private mutating func took(_ before: Int?, _ answer: Answer) -> [Effect] {
        if olderOut, before == next {
            olderOut = false
            isReadingOlder = false
        } else if walk == nil || walk?.before != before {
            return []
        }
        switch answer {
        case .page(let page):
            problem = nil
            phase = .held
            return took(page, before: before)
        case .unsupported:
            // An older daemon took the newer one's place, so what is held is no longer its.
            self = Self.unsupported(isShown: isShown, boardAt: boardAt)
        case .failed(let words):
            // The next read of the board asks again.
            walk = nil
            isReadingOlder = false
            problem = words
        }
        return []
    }

    private static func unsupported(isShown: Bool, boardAt: Int?) -> ProjectTalk {
        var talk = ProjectTalk()
        talk.phase = .unsupported
        talk.isShown = isShown
        talk.boardAt = boardAt
        return talk
    }

    private mutating func took(_ page: ProjectTalkPage, before: Int?) -> [Effect] {
        // How far down the entries reached before this page, or nil when nothing was held.
        let floor = readAt == nil ? nil : next ?? 0
        let above = page.next.map { line in entries.filter { $0.seq < line } } ?? []
        let below = before.map { line in entries.filter { $0.seq >= line } } ?? []
        entries = above + page.entries + below
        guard var walk else {
            next = page.next
            return settle()
        }

        // The walk goes on while there is something held under this page.
        if walk.revision == nil { walk.revision = page.revision }
        if let line = page.next, let floor, line > floor {
            walk.before = line
            self.walk = isShown ? walk : nil
            return isShown ? [.read(before: line)] : []
        }
        next = page.next
        readAt = walk.revision
        servedBoard = walk.board
        self.walk = nil
        return settle()
    }
}
