import Foundation
import LoomCore
import LoomKit
import Observation

/// The shell around `LoomCore.ProjectRulings`: one for each project. It sends what the value
/// decides and reports what came of it. It holds no decision.
@MainActor
@Observable
public final class ProjectRulingsHost {
    /// What a ruling's effects need from the app.
    public struct Door {
        let control: ControlClient?
        let readBoard: @MainActor () async -> Void

        public init(control: ControlClient?, readBoard: @escaping @MainActor () async -> Void) {
            self.control = control
            self.readBoard = readBoard
        }
    }

    private var held: [String: ProjectRulings] = [:]

    public init() {}

    public func rulings(_ project: String) -> ProjectRulings { held[project] ?? ProjectRulings() }

    public func send(_ event: ProjectRulings.Event, to project: String, through door: Door) {
        var next = rulings(project)
        let effects = next.apply(event)
        if held[project] != next { held[project] = next }
        for effect in effects {
            switch effect {
            case .rule(let item, let ruling):
                Task {
                    let answer = await Self.perform(item, ruling, in: project, control: door.control)
                    send(.answered(item, answer), to: project, through: door)
                }
            case .readBoard:
                Task { await door.readBoard() }
            }
        }
    }

    private static func perform(
        _ item: ProjectRulings.Item, _ ruling: ProjectRulings.Ruling, in project: String, control: ControlClient?
    ) async -> ProjectRulings.Answer {
        guard let control else { return .notSent }
        do {
            switch item {
            case .held(let key): try await control.settleReply(project, key: key, send: ruling == .accept)
            case .proposal(let id): try await control.settleProposal(project, proposal: id, approve: ruling == .accept)
            case .reminder(let id): try await control.dropReminder(project, reminder: id)
            }
            return .done
        } catch LoomError.server(let code, let message, _) {
            return .refused(message.isEmpty ? "The daemon refused this (\(code))." : ProjectText.safe(message, limit: 400))
        } catch {
            return .lost
        }
    }
}
