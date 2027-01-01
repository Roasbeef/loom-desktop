import Foundation
#if os(macOS)
import CoreServices
#endif

// A project's shared files (loom's protocol-change/151). The commands list them, pin them and
// bring back an old version. Contents are too large for a control message, so they go over
// HTTP with the same credential.

/// Who saved a version of a file. The daemon works it out from the session, so it is not
/// something a worker can claim.
public struct ProjectFileAuthor: Sendable, Equatable {
    public enum Part: Sendable, Equatable {
        case owner, router, worker, member
        case unknown(String)
    }

    public let part: Part
    public let session: String?
    public let ticket: String?

    public init(part: Part, session: String? = nil, ticket: String? = nil) {
        self.part = part
        self.session = session
        self.ticket = ticket
    }

    init?(_ value: JSONValue?) {
        guard let value, let word = value["part"]?.string else { return nil }
        part = switch word {
        case "owner": .owner
        case "router": .router
        case "worker": .worker
        case "member": .member
        default: .unknown(word)
        }
        session = value["session"]?.string
        ticket = value["ticket"]?.string
    }
}

/// One version of a file. Its number names the same contents for ever.
public struct ProjectFileVersion: Sendable, Equatable, Identifiable {
    public let id: Int
    public let digest: String
    public let size: Int
    public let savedMs: Int
    public let author: ProjectFileAuthor

    /// When the name stopped standing for it, or nil while it still does.
    public let endedMs: Int?

    public init(id: Int, digest: String, size: Int, savedMs: Int, author: ProjectFileAuthor, endedMs: Int? = nil) {
        self.id = id
        self.digest = digest
        self.size = size
        self.savedMs = savedMs
        self.author = author
        self.endedMs = endedMs
    }

    init?(_ value: JSONValue) {
        guard let id = value["version"]?.natural, let size = value["size"]?.natural,
              let author = ProjectFileAuthor(value["saved_by"]) else { return nil }
        self.id = id
        self.size = size
        self.author = author
        digest = value["digest"]?.string ?? ""
        savedMs = value["saved_ms"]?.natural ?? 0
        endedMs = value["ended_ms"]?.natural
    }
}

/// A file of the project, as its list has it.
public struct ProjectFile: Sendable, Equatable, Identifiable {
    public let name: String
    public let isPinned: Bool
    public let version: ProjectFileVersion

    public var id: String { name }

    public init(name: String, isPinned: Bool, version: ProjectFileVersion) {
        self.name = name
        self.isPinned = isPinned
        self.version = version
    }

    init?(_ value: JSONValue) {
        guard let name = value["name"]?.string, let version = ProjectFileVersion(value) else { return nil }
        self.name = name
        self.version = version
        isPinned = value["pinned"]?.bool ?? false
    }
}

/// What the files take up on the daemon's disk, in bytes, beside what they may.
public struct ProjectFileUsage: Sendable, Equatable {
    /// With the old versions that are still kept.
    public let stored: Int
    public let current: Int
    public let limit: Int
    /// The most one file may hold.
    public let fileLimit: Int

    public init(stored: Int, current: Int, limit: Int, fileLimit: Int) {
        self.stored = stored
        self.current = current
        self.limit = limit
        self.fileLimit = fileLimit
    }

    init?(_ value: JSONValue?) {
        guard let value, let stored = value["stored"]?.natural, let limit = value["limit"]?.natural else { return nil }
        self.stored = stored
        self.limit = limit
        current = value["current"]?.natural ?? stored
        fileLimit = value["file_limit"]?.natural ?? limit
    }
}

/// One page of the list, by name.
public struct ProjectFilePage: Sendable, Equatable {
    /// Rises with every change to the files, so two pages of one revision are of one list.
    public let revision: Int
    public let files: [ProjectFile]
    /// The name to ask after for the next page.
    public let next: String?
    public let usage: ProjectFileUsage

    public init?(_ value: JSONValue) {
        guard let revision = value["revision"]?.natural, let rows = value["files"]?.array,
              let usage = ProjectFileUsage(value["usage"]) else { return nil }
        self.revision = revision
        self.usage = usage
        files = rows.compactMap(ProjectFile.init)
        next = value["next"]?.string
    }
}

/// What a person does to one file.
public enum ProjectFileAct: Sendable, Equatable {
    case pin(Bool)
    case remove
    /// Makes an old version the current one again.
    case restore(version: Int)
}

extension ControlClient {
    public func projectFiles(_ project: String, after: String = "") async throws -> ProjectFilePage {
        // The first page names no `after`, since the daemon refuses an empty one.
        var body: [String: JSONValue] = ["project": .string(project)]
        if !after.isEmpty { body["after"] = .string(after) }
        let reply = try await request("projects.files", body: .object(body), priority: .background)
        guard let page = ProjectFilePage(reply) else { throw LoomError.protocolViolation("projects.files returned no list") }
        return page
    }

    /// Every version of one name that is still kept, newest first.
    public func projectFileVersions(_ project: String, name: String) async throws -> [ProjectFileVersion] {
        let reply = try await request("projects.file_versions", body: ["project": .string(project), "name": .string(name)])
        guard let rows = reply["versions"]?.array else { throw LoomError.protocolViolation("projects.file_versions returned no versions") }
        return rows.compactMap(ProjectFileVersion.init)
    }

    public func actOnProjectFile(_ act: ProjectFileAct, project: String, name: String) async throws {
        let id = JSONValue.string(project)
        _ = switch act {
        case .pin(let isPinned):
            try await request("projects.pin_file", body: ["project": id, "name": .string(name), "pinned": .bool(isPinned)])
        case .remove:
            try await request("projects.remove_file", body: ["project": id, "name": .string(name)])
        case .restore(let version):
            try await request("projects.restore_file", body: ["project": id, "version": .int(Int64(version))])
        }
    }

    public func clearProjectFileHistory(_ project: String) async throws {
        _ = try await request("projects.clear_file_history", body: ["project": .string(project)])
    }
}

/// Moves the contents of files to and from a daemon.
public protocol ProjectFileTransfer: Sendable {
    /// Saves a local file under a name. Saving the same contents again changes nothing, so a
    /// save whose answer was lost may be sent again.
    func upload(_ file: URL, project: String, name: String) async throws
    /// The whole of one version.
    func contents(project: String, version: Int) async throws -> Data
    /// Writes one version to a place on this Mac.
    func download(project: String, version: Int, to destination: URL) async throws
}

/// The daemon's two HTTP routes for contents.
public struct ProjectFileRoutes: ProjectFileTransfer {
    private let endpoint: DaemonEndpoint

    private let scope: ProjectScope

    /// `scope` is the daemon's, as `DaemonHost` has it, so a file goes only to the daemon that
    /// holds its project.
    public init(endpoint: DaemonEndpoint, scope: ProjectScope = .local) {
        self.endpoint = endpoint
        self.scope = scope
    }

    public func upload(_ file: URL, project: String, name: String) async throws {
        // A folder or a file that moved fails inside the connection, where it reads as a lost one.
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw CocoaError(.fileReadUnknown) }
        var request = try self.request("/v2/projects/\(scope.wire(project))/files", query: [URLQueryItem(name: "name", value: name)])
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let ready = request
        let (body, response) = try await carried { try await $0.upload(for: ready, fromFile: file) }
        try Self.check(response, body: body)
    }

    public func contents(project: String, version: Int) async throws -> Data {
        let request = try request("/v2/projects/\(scope.wire(project))/files/\(version)")
        let (body, response) = try await carried { try await $0.data(for: request) }
        try Self.check(response, body: body)
        return body
    }

    public func download(project: String, version: Int, to destination: URL) async throws {
        let request = try request("/v2/projects/\(scope.wire(project))/files/\(version)")
        let (file, response) = try await carried { try await $0.download(for: request) }
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.check(response, body: (response as? HTTPURLResponse)?.statusCode == 200 ? Data() : (try? Data(contentsOf: file)) ?? Data())

        // The save panel asked before naming a file that exists.
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: file, to: destination)
        Self.quarantine(destination)
    }

    /// Marks a file as a browser's download is, so that macOS asks before it opens one that can
    /// run something. A thread wrote it, and the thread may have read a stranger's words.
    private static func quarantine(_ file: URL) {
        #if os(macOS)
        var file = file
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String, kLSQuarantineAgentNameKey as String: "Loom"]
        try? file.setResourceValues(values)
        #endif
    }

    private func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard var parts = URLComponents(url: try endpoint.url(path: path), resolvingAgainstBaseURL: false) else {
            throw LoomError.protocolViolation("the daemon's address is not a URL")
        }
        parts.scheme = endpoint.scheme == "wss" ? "https" : "http"
        if !query.isEmpty { parts.queryItems = query }

        // A `+` stands for itself in a URL and for a space in a query, so it is always escaped.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw LoomError.protocolViolation("the file's name does not fit a URL") }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Runs one request on a session of its own, as the sockets have: nothing is cached or kept,
    /// and the credential goes through no proxy.
    private func carried<Answer: Sendable>(_ run: @Sendable (URLSession) async throws -> Answer) async throws -> Answer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            return try await run(session)
        } catch let error as URLError {
            throw LoomError.closed(error.localizedDescription)
        }
    }

    /// The daemon's refusal, in the words and the code its control socket would use.
    private static func check(_ response: URLResponse, body: Data) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return }
        let said = try? JSONValue.parse(Data(body.prefix(4_096)))
        let code = said?["error"]?.string ?? (status == 401 || status == 403 ? "forbidden" : status == 404 ? "not_found" : "unavailable")
        throw LoomError.server(code: code, message: said?["message"]?.string ?? "", details: nil)
    }
}
