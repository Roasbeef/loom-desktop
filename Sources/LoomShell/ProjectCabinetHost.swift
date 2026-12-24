import LoomCore
import LoomKit
import MissionKit
import Observation

/// The shell around `LoomCore.ProjectCabinet`: one for each daemon. It carries out what a
/// cabinet decides and reports what came of it as the next event. It holds no decision, so
/// what is sent, when something is read again and what the person is told are the core's.
///
/// The cabinets are here and not in a sheet's views, so words half written survive a sheet
/// that is closed.
@MainActor
@Observable
public final class ProjectCabinetHost {
    /// What a cabinet's effects need from the app, stated for the daemon they are for.
    public struct Door {
        let control: ControlClient?
        /// Reads the active projects. The app reports every such read as `listed`, this one
        /// and its own.
        let readProjects: @MainActor () async -> Void
        let readSessions: @MainActor () async -> Void
        let open: @MainActor (_ project: String) -> Void

        public init(
            control: ControlClient?,
            readProjects: @escaping @MainActor () async -> Void,
            readSessions: @escaping @MainActor () async -> Void,
            open: @escaping @MainActor (_ project: String) -> Void
        ) {
            self.control = control
            self.readProjects = readProjects
            self.readSessions = readSessions
            self.open = open
        }
    }

    private var cabinets: [String: ProjectCabinet] = [:]

    public init() {}

    public func cabinet(_ daemon: String) -> ProjectCabinet { cabinets[daemon] ?? ProjectCabinet() }

    public func send(_ event: ProjectCabinet.Event, to daemon: String, through door: Door) {
        var cabinet = cabinet(daemon)
        let effects = cabinet.apply(event)
        if cabinets[daemon] != cabinet { cabinets[daemon] = cabinet }
        for effect in effects { perform(effect, for: daemon, through: door) }
    }

    private func perform(_ effect: ProjectCabinet.Effect, for daemon: String, through door: Door) {
        let control = door.control
        switch effect {
        case .open(let project):
            door.open(project)
        case .readProjects:
            Task { await door.readProjects() }
        case .readSessions:
            Task { await door.readSessions() }
        case .read(let project):
            report(to: daemon, through: door) { .read(project: project, await Self.read(control) { try await $0.project(project) }) }
        case .readArchive:
            report(to: daemon, through: door) { .archiveRead(await Self.read(control) { try await $0.archivedProjects() }) }
        case .update(let project, let revision, let changes):
            report(to: daemon, through: door) {
                .saved(project: project, await Self.write(control) { try await $0.updateProject(project, revision: revision, changes: changes) })
            }
        case .archive(let project):
            report(to: daemon, through: door) { .acted(project: project, await Self.write(control) { try await $0.archiveProject(project) }) }
        case .restore(let project):
            report(to: daemon, through: door) { .acted(project: project, await Self.write(control) { try await $0.restoreProject(project) }) }
        case .add(let session, let project):
            report(to: daemon, through: door) { .placed(session: session, await Self.place(control) { try await $0.addSession(session, toProject: project) }) }
        case .remove(let session, let project):
            report(to: daemon, through: door) { .placed(session: session, await Self.place(control) { try await $0.removeSession(session, fromProject: project) }) }
        }
    }

    private func report(to daemon: String, through door: Door, _ answer: @escaping @MainActor () async -> ProjectCabinet.Event) {
        Task { send(await answer(), to: daemon, through: door) }
    }

    // MARK: Answers

    private static func read<Value>(_ control: ControlClient?, _ ask: (ControlClient) async throws -> Value) async -> ProjectCabinet.Read<Value> {
        guard let control else { return .failed(words: ProjectWording.unreadWords) }
        do {
            return .held(try await ask(control))
        } catch LoomError.server(let code, let message, _) {
            return .failed(words: ProjectWording.readRefusal(code: code, message: message))
        } catch {
            return .failed(words: ProjectWording.unreadWords)
        }
    }

    private static func write(_ control: ControlClient?, _ ask: (ControlClient) async throws -> ProjectRecord) async -> ProjectCabinet.Written {
        guard let control else { return .notSent }
        do {
            return .done(try await ask(control))
        } catch LoomError.server(let code, let message, _) {
            return .refused(code: code, message: message)
        } catch {
            return .lost
        }
    }

    private static func place(_ control: ControlClient?, _ ask: (ControlClient) async throws -> Void) async -> ProjectCabinet.Placed {
        guard let control else { return .notSent }
        do {
            try await ask(control)
            return .done
        } catch LoomError.server(let code, let message, _) {
            return .refused(code: code, message: message)
        } catch {
            return .lost
        }
    }
}
