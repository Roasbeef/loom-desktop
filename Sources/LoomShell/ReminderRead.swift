import LoomCore
import LoomKit

/// The shell around `LoomCore.ReminderWalk`: it asks for each page the walk names.
public enum ReminderRead {
    /// A project's reminders, or nil to keep what is shown.
    public static func read(_ project: String, control: ControlClient) async -> [ProjectReminder]? {
        var walk = ReminderWalk()
        var after: String?
        while true {
            let answer: ReminderWalk.Answer
            do {
                let page = try await control.reminderPage(project, after: after)
                answer = .page(page.rows, more: page.more)
            } catch let error as LoomError where error.isUnknownCommand {
                answer = .unknownCommand
            } catch {
                answer = .failed
            }
            switch walk.apply(answer) {
            case .read(let next): after = next
            case .done(let found): return found
            }
        }
    }
}
