import LoomKit
import MissionKit

/// What the owner decides about the things a project's router may not do by itself, as a value:
/// which ruling is out, what came of it, and what is still offered.
///
/// The board lists three such things: a reply or a thread start held for the owner, a setting the
/// router proposed, and a reminder the owner may take back. The daemon has no key for a repeat of
/// any of the three rulings, so one that was never answered is not sent again by itself. The board
/// is read, and what it lists says whether the ruling was taken.
///
/// ## The row
///
/// A ruling the daemon took hides its row at once, because a board read that was already on its
/// way still lists it. The row is forgotten when a board stops listing it. A ruling that was
/// refused or never answered leaves the row, with the reason under it.
///
/// ## Flow
///
/// `board` → `rule` → `answered`.
///
/// ## Rules
///
/// `ProjectRulingsModelTests` checks them after every step:
///
/// - W1 one ruling about a row is out at a time.
/// - W2 a ruling is sent once for each press, as the press chose, and only about a row that is shown.
/// - W3 a row is hidden once the person's side hears the daemon took its ruling, and only then.
/// - W4 a row says why its last ruling did not take, until it is ruled on again or is gone.
/// - W5 nothing is kept about a row no board lists and no ruling is out for.
public struct ProjectRulings: Sendable, Equatable {
    public enum Item: Sendable, Hashable {
        /// A held reply or thread start, by its key.
        case held(String)
        /// A proposed setting, by its id.
        case proposal(String)
        /// A reminder, by its id.
        case reminder(String)
    }

    public enum Ruling: Sendable, Equatable {
        /// Send a held one, or approve a proposal.
        case accept
        /// Drop a held one, decline a proposal, or cancel a reminder.
        case reject
    }

    public enum Answer: Sendable, Equatable {
        case done
        case refused(String)
        /// It never left, because no daemon was connected.
        case notSent
        /// No answer came, so the daemon may have taken it.
        case lost
    }

    public enum Event: Sendable, Equatable {
        /// What a board now lists.
        case board(Set<Item>)
        case rule(Item, Ruling)
        case answered(Item, Answer)
    }

    public enum Effect: Sendable, Equatable {
        case rule(Item, Ruling)
        case readBoard
    }

    public static let lostWords = "No answer came, so this may have been done. The list shows whether it still waits."
    public static let notSentWords = "No daemon is connected, so nothing was sent."

    /// What the last board listed.
    private var listed: Set<Item> = []
    /// The rulings that are out.
    private var out: [Item: Ruling] = [:]
    /// Rows the daemon has ruled on that a board still lists.
    private var taken: Set<Item> = []
    private var problems: [Item: String] = [:]

    public init() {}

    /// What a board lists that the owner can rule on.
    public static func items(_ page: ProjectPage) -> Set<Item> {
        Set(page.held.map { .held($0.key) } + page.proposals.map { .proposal($0.id) } + page.reminders.map { .reminder($0.id) })
    }

    // MARK: What is drawn

    /// Whether a row the board lists is still offered.
    public func isShown(_ item: Item) -> Bool { !taken.contains(item) }

    public func isOut(_ item: Item) -> Bool { out[item] != nil }

    public func problem(_ item: Item) -> String? { problems[item] }

    /// How many rows of a board wait for the owner. A reminder waits for nobody.
    public func waiting(on page: ProjectPage) -> Int {
        page.held.count { isShown(.held($0.key)) } + page.proposals.count { isShown(.proposal($0.id)) }
    }

    // MARK: Events

    public mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .board(let items):
            listed = items
            taken.formIntersection(items)
            problems = problems.filter { items.contains($0.key) }
        case .rule(let item, let ruling):
            guard listed.contains(item), !taken.contains(item), out[item] == nil else { return [] }
            // A reminder is only ever taken back.
            if case .reminder = item, ruling == .accept { return [] }
            problems[item] = nil
            out[item] = ruling
            return [.rule(item, ruling)]
        case .answered(let item, let answer):
            guard out.removeValue(forKey: item) != nil else { return [] }
            let isListed = listed.contains(item)
            switch answer {
            case .done:
                if isListed { taken.insert(item) }
                return [.readBoard]
            case .refused(let words):
                if isListed { problems[item] = words }
                return [.readBoard]
            case .lost:
                if isListed { problems[item] = Self.lostWords }
                return [.readBoard]
            case .notSent:
                if isListed { problems[item] = Self.notSentWords }
            }
        }
        return []
    }
}
