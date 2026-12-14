// Which files of a session's Changes tab are folded.
//
// The state is a rule for every file and the paths that depart from it, rather
// than a set of folded paths. "Collapse all" is then a statement about every
// file, so one the agent touches afterwards arrives folded too, and a person who
// collapsed everything to read the list is not handed an open patch by the next
// edit.
//
// A file is known by its path and never by its patch. The board is read again
// after every tool run, so a fold keyed by the patch would open again whenever
// the agent edited that file.

/// The folds of one session's changed files.
public struct ChangeFolds: Sendable, Equatable {
    /// How a file is drawn when the person has not chosen otherwise for it.
    public enum Rule: Sendable, Equatable {
        case open
        case folded
    }

    public private(set) var rule: Rule
    private var departures: Set<String> = []

    public init(rule: Rule = .open) {
        self.rule = rule
    }

    /// Whether the file at `path` shows its patch.
    public func isOpen(_ path: String) -> Bool {
        (rule == .open) != departures.contains(path)
    }

    /// Whether any of `paths` shows its patch, which is what decides whether the
    /// one control collapses or expands.
    public func anyOpen(_ paths: [String]) -> Bool {
        paths.contains(where: isOpen)
    }

    /// Folds or opens one file and leaves every other as it was.
    public mutating func toggle(_ path: String) {
        departures.formSymmetricDifference([path])
    }

    /// Applies one rule to every file, including those not listed yet.
    public mutating func setAll(_ rule: Rule) {
        self.rule = rule
        departures = []
    }
}
