import Foundation
import LoomCore
import LoomKit
import MissionKit
import Observation

/// The shell around `LoomCore.ProjectShelf`: one for each project, whose requests it sends and
/// whose answers it reports. It holds no decision.
@MainActor
@Observable
public final class ProjectShelfHost {
    /// How a project's daemon is reached now, or nil while none is connected.
    public struct Reach: Sendable {
        let control: ControlClient
        let transfer: any ProjectFileTransfer

        public init(control: ControlClient, transfer: any ProjectFileTransfer) {
            self.control = control
            self.transfer = transfer
        }
    }

    private var shelves: [String: ProjectShelf] = [:]

    public init() {}

    public func shelf(_ project: String) -> ProjectShelf { shelves[project] ?? ProjectShelf() }

    public func send(_ event: ProjectShelf.Event, to project: String, reach: Reach?) {
        var shelf = shelf(project)
        let effects = shelf.apply(event)
        if shelves[project] != shelf { shelves[project] = shelf }
        for effect in effects {
            Task {
                let answer = await Self.perform(effect, project: project, reach: reach)
                send(answer, to: project, reach: reach)
            }
        }
    }

    private static func perform(_ effect: ProjectShelf.Effect, project: String, reach: Reach?) async -> ProjectShelf.Event {
        switch effect {
        case .read(let after):
            return .read(after: after, await page(project, after: after, reach: reach))
        case .send(let upload, let local):
            return .sent(upload: upload, await outcome(reach, lost: ProjectFileRule.lostWords) {
                try await $0.transfer.upload(URL(fileURLWithPath: local.path), project: project, name: local.name)
            })
        case .act(let act, let file):
            return .acted(file: file, await outcome(reach, lost: ProjectFileRule.actLostWords) {
                try await $0.control.actOnProjectFile(act, project: project, name: file)
            })
        case .download(let file, let version, let path):
            return .downloaded(file: file, await outcome(reach, lost: ProjectFileRule.downloadLostWords, local: ProjectFileRule.unwrittenWords) {
                try await $0.transfer.download(project: project, version: version, to: URL(fileURLWithPath: path))
            })
        case .clear:
            return .cleared(await outcome(reach, lost: ProjectFileRule.actLostWords) {
                try await $0.control.clearProjectFileHistory(project)
            })
        case .versions(let file):
            guard let reach else { return .versions(file: file, .failed(words: ProjectWording.unreadWords)) }
            do {
                return .versions(file: file, .versions(try await reach.control.projectFileVersions(project, name: file)))
            } catch {
                return .versions(file: file, .failed(words: unread(error)))
            }
        case .contents(let version):
            guard let reach else { return .contents(version: version, .failed(words: ProjectWording.unreadWords)) }
            do {
                let data = try await reach.transfer.contents(project: project, version: version)
                return .contents(version: version, .contents(String(data: data, encoding: .utf8).map { .text(ProjectText.safe($0, limit: ProjectShelf.readableBytes)) } ?? .binary))
            } catch {
                return .contents(version: version, .failed(words: unread(error)))
            }
        }
    }

    private static func page(_ project: String, after: String, reach: Reach?) async -> ProjectShelf.PageAnswer {
        guard let reach else { return .failed(words: ProjectWording.unreadWords) }
        do {
            return .page(try await reach.control.projectFiles(project, after: after))
        } catch let error as LoomError where error.isUnknownCommand {
            return .unsupported
        } catch {
            return .failed(words: unread(error))
        }
    }

    private static func outcome(
        _ reach: Reach?, lost: String, local: String = ProjectFileRule.localWords, _ run: (Reach) async throws -> Void
    ) async -> ProjectShelf.Outcome {
        guard let reach else { return .failed(words: ProjectFileRule.notSentWords) }
        do {
            try await run(reach)
            return .done
        } catch LoomError.server(let code, let message, _) {
            return .failed(words: ProjectFileRule.refusal(code: code, message: message))
        } catch is LoomError {
            return .failed(words: lost)
        } catch {
            // Anything else is this Mac's own: the file moved, or its place may not be written.
            return .failed(words: local)
        }
    }

    private static func unread(_ error: any Error) -> String {
        if case LoomError.server(let code, let message, _) = error { return ProjectFileRule.refusal(code: code, message: message) }
        return ProjectWording.unreadWords
    }
}
