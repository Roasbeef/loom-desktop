import LoomKit

/// The reading of one project's reminders as a value: which page is asked for next, when the
/// reading is over, and whether what it found replaces what was shown.
///
/// The board does not carry reminders. `projects.reminders` answers them twenty at a time, after
/// the last id a client names, and starts again from the first when that id has gone since
/// (loom protocol-change/159). A page of rows already held is therefore not the end: the walk
/// goes on from the page's own last row, however few of its rows are new.
///
/// ## Flow
///
/// `apply` for each answer, until it says `done`.
///
/// ## Rules
///
/// `ReminderWalkModelTests` checks them after every step:
///
/// - M1 a reminder is held once.
/// - M2 each page is asked for after the last row of the page before it.
/// - M3 a reading ends within `mostPages`.
/// - M4 a read that failed, or a daemon without the command, leaves what was shown.
/// - M5 a reading finds every reminder that stayed on the list, and exactly the list if nobody
///   changed it.
public struct ReminderWalk: Sendable, Equatable {
    public enum Answer: Sendable, Equatable {
        case page([ProjectReminder], more: Bool)
        /// The daemon does not serve the command.
        case unknownCommand
        case failed
    }

    public enum Step: Sendable, Equatable {
        case read(after: String?)
        /// The reading is over. Nil keeps what was shown before it.
        case done([ProjectReminder]?)
    }

    /// A daemon holds at most 200, which is ten pages. The rest is room for a list that moved.
    public static let mostPages = 24

    private var found: [ProjectReminder] = []
    private var ids: Set<String> = []
    private var pages = 0

    public init() {}

    public mutating func apply(_ answer: Answer) -> Step {
        switch answer {
        case .failed, .unknownCommand:
            return .done(nil)
        case .page(let rows, let more):
            pages += 1
            found += rows.filter { ids.insert($0.id).inserted }
            guard more, pages < Self.mostPages, let last = rows.last else { return .done(found) }
            return .read(after: last.id)
        }
    }
}
