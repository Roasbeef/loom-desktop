import Foundation
import LoomCore
import LoomKit
import MissionKit
import Observation

/// The shell around `LoomCore.ProjectDesk`: it holds a desk for each project, carries out what
/// a desk decides and reports what came of it as the next event. It holds no decision, so what
/// is sent, under which id and what the person is told are the core's.
///
/// The desks are here and not in the page's views, so a message half written, or a request that
/// is out, survives a page that is redrawn or left.
@MainActor
@Observable
public final class ProjectDeskHost {
    /// What a desk's effects need from the app, stated for the project they are for.
    public struct Door {
        let control: ControlClient?
        let dispatch: @MainActor (DispatchForm.Request) async -> DispatchForm.Result
        let readBoard: @MainActor () async -> Void
        let isShowing: @MainActor () -> Bool
        let open: @MainActor (_ session: String) -> Void

        public init(
            control: ControlClient?,
            dispatch: @escaping @MainActor (DispatchForm.Request) async -> DispatchForm.Result,
            readBoard: @escaping @MainActor () async -> Void,
            isShowing: @escaping @MainActor () -> Bool,
            open: @escaping @MainActor (_ session: String) -> Void
        ) {
            self.control = control
            self.dispatch = dispatch
            self.readBoard = readBoard
            self.isShowing = isShowing
            self.open = open
        }
    }

    private var desks: [String: ProjectDesk] = [:]
    @ObservationIgnored private let makeSeed: @MainActor () -> String

    public init(makeSeed: @escaping @MainActor () -> String = { "desktop-" + UUID().uuidString.lowercased() }) {
        self.makeSeed = makeSeed
    }

    /// A project's desk to draw. One that was never used is an empty desk.
    public func desk(_ project: String) -> ProjectDesk { desks[project] ?? ProjectDesk(seed: "") }

    public func send(_ event: ProjectDesk.Event, to project: String, through door: Door) {
        var desk = desks[project] ?? ProjectDesk(seed: makeSeed())
        let effects = desk.apply(event)
        if desks[project] != desk { desks[project] = desk }
        for effect in effects { perform(effect, for: project, through: door) }
    }

    private func perform(_ effect: ProjectDesk.Effect, for project: String, through door: Door) {
        switch effect {
        case .post(let id, let text):
            Task {
                let answer = await Self.post(project, id: id, text: text, control: door.control)
                send(.answered(id: id, answer), to: project, through: door)
            }
        case .readBoard:
            Task { await door.readBoard() }
        case .dispatch(let request):
            Task {
                let result = await door.dispatch(request)
                send(.launched(result, isShowing: door.isShowing()), to: project, through: door)
            }
        case .open(let session):
            door.open(session)
        case .react(let line, let emoji, let change):
            Task {
                let answer = await Self.react(project, line: line, emoji: emoji, change: change, control: door.control)
                send(.reacted(line: line, emoji: emoji, answer), to: project, through: door)
            }
        case .requeue(let trigger):
            Task {
                let offer = await Self.requeue(project, trigger: trigger, control: door.control)
                send(.offered(trigger: trigger, offer), to: project, through: door)
            }
        }
    }

    private static func requeue(_ project: String, trigger: String, control: ControlClient?) async -> ProjectDesk.Offer {
        guard let control else { return .failed(words: ProjectPost.notSentWords) }
        do {
            try await control.requeueTrigger(project, trigger: trigger)
            return .queued
        } catch LoomError.server(let code, let message, _) {
            return .refused(code: code, message: message)
        } catch {
            return .failed(words: error.localizedDescription)
        }
    }

    private static func react(
        _ project: String, line: Int, emoji: String, change: ProjectReaction.Change, control: ControlClient?
    ) async -> ProjectDesk.ReactionAnswer {
        guard let control else { return .notSent }
        do {
            try await control.reactInProject(project, line: line, emoji: emoji, change: change)
            return .done
        } catch LoomError.server(let code, let message, _) {
            return .refused(code: code, message: message)
        } catch {
            return .lost
        }
    }

    /// Sends a request and says what came of it.
    private static func post(_ project: String, id: String, text: String, control: ControlClient?) async -> ProjectDesk.Answer {
        guard let control else { return .notSent }
        do {
            return .posted(try await control.postToProject(project, requestID: id, text: text))
        } catch LoomError.server(let code, let message, _) {
            return .refused(code: code, message: message)
        } catch {
            return .lost
        }
    }
}
