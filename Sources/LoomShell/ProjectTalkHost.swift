import LoomCore
import LoomKit
import MissionKit
import Observation

/// The shell around `LoomCore.ProjectTalk`: one for each project, which it reads for and
/// reports to. It holds no decision.
@MainActor
@Observable
public final class ProjectTalkHost {
    private var talks: [String: ProjectTalk] = [:]

    public init() {}

    public func talk(_ project: String) -> ProjectTalk { talks[project] ?? ProjectTalk() }

    public func send(_ event: ProjectTalk.Event, to project: String, control: ControlClient?) {
        var talk = talk(project)
        let effects = talk.apply(event)
        if talks[project] != talk { talks[project] = talk }
        for case .read(let before) in effects {
            Task {
                let answer = await Self.read(project, before: before, control: control)
                send(.read(before: before, answer), to: project, control: control)
            }
        }
    }

    private static func read(_ project: String, before: Int?, control: ControlClient?) async -> ProjectTalk.Answer {
        guard let control else { return .failed(words: ProjectWording.unreadWords) }
        do {
            return .page(try await control.projectConversation(project, before: before))
        } catch let error as LoomError where error.isUnknownCommand {
            return .unsupported
        } catch LoomError.server(let code, let message, _) {
            return .failed(words: ProjectWording.readRefusal(code: code, message: message))
        } catch {
            return .failed(words: ProjectWording.unreadWords)
        }
    }
}
