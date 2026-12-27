import Foundation
import LoomCore
import LoomKit
import MissionKit
import Observation

/// The shell around `LoomCore.ProjectRemarks`: one for each project, whose comments it sends
/// through the door the composer uses. It holds no decision.
@MainActor
@Observable
public final class ProjectRemarksHost {
    private var held: [String: ProjectRemarks] = [:]
    private let seed: String

    public init(seed: String = "note-" + UUID().uuidString.lowercased()) {
        self.seed = seed
    }

    public func remarks(_ project: String) -> ProjectRemarks { held[project] ?? ProjectRemarks(seed: seed) }

    public func send(_ event: ProjectRemarks.Event, to project: String, through door: CourierHost.Door) {
        var next = remarks(project)
        let effects = next.apply(event)
        if held[project] != next { held[project] = next }
        for effect in effects {
            Task {
                let (id, answer) = await Self.perform(effect, through: door)
                send(.answered(id: id, answer), to: project, through: door)
            }
        }
    }

    private static func perform(_ effect: ProjectRemarks.Effect, through door: CourierHost.Door) async -> (String, Courier.Answer) {
        switch effect {
        case .post(let id, let project, let text):
            let control = door.control(project)
            return (id, await CourierHost.answer(isConnected: control != nil, refusal: ProjectPost.refusal) {
                _ = try await control?.postToProject(project, requestID: id, text: text)
            })
        case .tell(let id, let session, let text):
            return (id, await CourierHost.told(session, text, through: door))
        }
    }
}
