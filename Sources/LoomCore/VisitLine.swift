import LoomKit

/// The line between what a person has seen and what is new, as a value.
///
/// "New since you left" needs a moment a person left. The app has no such moment by itself: a
/// window loses focus each time someone looks at their editor, and a line that moved then would
/// say that nothing is new to a person who looked away for a minute. So a visit ends when the
/// person was gone for `gapMs`, and the line is where that visit ended. While they are here the
/// line stays, so something new does not stop being new because they read something else.
///
/// Now has one line and each project's conversation has its own, because a person can be in the
/// app all day and in one project once.
///
/// ## Invariants
///
/// `VisitLineModelTests` checks them after every step:
///
/// - V1 what happened while a person was gone for `gapMs` or longer is after the line when they
///   are back.
/// - V2 a shorter absence does not move the line.
/// - V3 the line is never in the future, whatever the clock did.
/// - V4 the line does not move while the person is here.
/// - V5 a line that was stored and read back is the same line.
public struct VisitLine: Sendable, Equatable {
    /// How long a person is gone before a visit has ended: ten minutes.
    public static let gapMs = 600_000

    /// What happened after this is new, in Unix milliseconds.
    public private(set) var line: Int
    /// When the person left, while they are gone.
    public private(set) var left: Int?
    public private(set) var isHere = false

    /// Someone who was never here has nothing behind them, so nothing is new to them.
    public init(now: Int) {
        line = now
    }

    public mutating func arrive(now: Int) {
        defer { line = min(line, now) }
        guard !isHere else { return }
        isHere = true
        if let left, now - left >= Self.gapMs { line = left }
        left = nil
    }

    public mutating func leave(now: Int) {
        guard isHere else { return }
        isHere = false
        left = now
        line = min(line, now)
    }

    // MARK: Storage

    /// What is kept across launches. A run that ended with no word of it has no `left`, and the
    /// line it had still stands: that shows a person too much as new, and never too little.
    var stored: JSONValue {
        var fields: [String: JSONValue] = ["line": .int(Int64(line))]
        if let left { fields["left"] = .int(Int64(left)) }
        return .object(fields)
    }

    init?(stored: JSONValue) {
        guard let line = stored["line"]?.int else { return nil }
        self.line = line
        left = stored["left"]?.int
    }
}

/// The lines of the app and of each project, moved together by where the person is.
public struct Visits: Sendable, Equatable {
    /// The preferences key the lines are kept under.
    public static let key = "visits"

    public private(set) var app: VisitLine?
    public private(set) var projects: [String: VisitLine] = [:]

    public init() {}

    /// The line a list of everything draws, or nil before the person was ever here.
    public var since: Int? { app?.line }

    public func since(project: String) -> Int? { projects[project]?.line }

    /// Where the person is now: in the app or not, and in which project's conversation. Answers
    /// whether anything moved, which is when it is worth storing.
    public mutating func move(isHere: Bool, project: String?, now: Int) -> Bool {
        let before = self
        var line = app ?? VisitLine(now: now)
        if isHere { line.arrive(now: now) } else { line.leave(now: now) }
        app = line

        let shown = isHere ? project : nil
        for (id, visit) in projects where id != shown && visit.isHere {
            projects[id]?.leave(now: now)
        }
        if let shown { projects[shown, default: VisitLine(now: now)].arrive(now: now) }
        return self != before
    }

    /// Drops the lines of projects that no daemon lists any more.
    public mutating func keep(_ listed: Set<String>) {
        projects = projects.filter { listed.contains($0.key) || $0.value.isHere }
    }

    // MARK: Storage

    public var stored: JSONValue {
        var fields: [String: JSONValue] = ["projects": .object(projects.mapValues(\.stored))]
        if let app { fields["app"] = app.stored }
        return .object(fields)
    }

    public init(stored: JSONValue?) {
        app = stored?["app"].flatMap(VisitLine.init(stored:))
        if case .object(let fields)? = stored?["projects"] { projects = fields.compactMapValues(VisitLine.init(stored:)) }
    }
}
