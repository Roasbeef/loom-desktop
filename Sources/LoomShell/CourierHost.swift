import Foundation
import LoomCore
import LoomKit
import MissionKit
import Observation

/// The shell around `LoomCore.Courier`: it sends what the composer decides and reports what
/// came of it as the next event. Who a message is for, and what its receipt says, are the
/// core's. What this host does decide is nothing: it only tells a refusal, a connection that
/// was never there and a reply that never came apart, because only it sees the difference.
@MainActor
@Observable
public final class CourierHost {
    /// What the composer's effects need from the app.
    public struct Door {
        let control: @MainActor (_ project: String) -> ControlClient?
        /// Sends a message to a worker's session.
        let tell: @MainActor (_ session: String, _ text: String) async throws -> Void
        /// Stops the turn a worker's session is running.
        let interrupt: @MainActor (_ session: String) async throws -> Void
        let readBoard: @MainActor (_ project: String) async -> Void

        public init(
            control: @escaping @MainActor (_ project: String) -> ControlClient?,
            tell: @escaping @MainActor (_ session: String, _ text: String) async throws -> Void,
            interrupt: @escaping @MainActor (_ session: String) async throws -> Void,
            readBoard: @escaping @MainActor (_ project: String) async -> Void
        ) {
            self.control = control
            self.tell = tell
            self.interrupt = interrupt
            self.readBoard = readBoard
        }
    }

    public private(set) var courier: Courier

    public init(seed: String = "now-" + UUID().uuidString.lowercased()) {
        courier = Courier(seed: seed)
    }

    public func send(_ event: Courier.Event, through door: Door) {
        var next = courier
        let effects = next.apply(event)
        if next != courier { courier = next }
        for effect in effects { perform(effect, through: door) }
    }

    private func perform(_ effect: Courier.Effect, through door: Door) {
        switch effect {
        case .post(let id, let project, let text):
            let control = door.control(project)
            Task {
                let answer = await Self.answer(isConnected: control != nil, refusal: ProjectPost.refusal) {
                    _ = try await control?.postToProject(project, requestID: id, text: text)
                }
                send(.answered(id: id, answer), through: door)
            }
        case .tell(let id, let session, let text):
            Task {
                send(.answered(id: id, await Self.told(session, text, through: door)), through: door)
            }
        case .interrupt(let id, let session):
            Task {
                var problem: String?
                do { try await door.interrupt(session) } catch { problem = error.localizedDescription }
                send(.stopped(id: id, problem: problem), through: door)
            }
        case .readBoard(let project):
            Task { await door.readBoard(project) }
        case .readPublishing(let project):
            let control = door.control(project)
            Task {
                guard let settings = try? await control?.projectSettings(project) else {
                    return send(.publishingUnread(project: project), through: door)
                }
                send(.publishes(project: project, ProjectSetup.draft(settings).publish == .pullRequest), through: door)
            }
        }
    }

    /// Sends a message to a worker's session.
    static func told(_ session: String, _ text: String, through door: Door) async -> Courier.Answer {
        await answer(isConnected: true, refusal: { _, message in message }) {
            // A session's lane ends with `closed` only for a command it never wrote. One that
            // was written and not answered is `outcomeUnknown`.
            do { try await door.tell(session, text) } catch LoomError.closed { throw UnsentError(words: ProjectPost.notSentWords) }
        }
    }

    /// A send as the core reads it. A daemon that says no holds nothing. Any other failure
    /// after the message left may have come too late to stop it.
    static func answer(
        isConnected: Bool, refusal: (_ code: String, _ message: String) -> String, _ send: () async throws -> Void
    ) async -> Courier.Answer {
        guard isConnected else { return .notSent }
        do {
            try await send()
            return .delivered
        } catch LoomError.server(let code, let message, _) {
            return .refused(words: refusal(code, message))
        } catch let unsent as UnsentError {
            return .refused(words: unsent.words)
        } catch {
            return .lost
        }
    }
}

/// A message that was held back on this side, with why. Nothing was sent.
public struct UnsentError: LocalizedError {
    public let words: String
    public var errorDescription: String? { words }

    public init(words: String) {
        self.words = words
    }
}
