import Foundation

// Which daemon a project id belongs to.
//
// A daemon makes a project's id from the path of its folder. Two daemons on two machines that
// keep their project in the same folder therefore hold the same id for two different projects.
// An app connected to both has to tell them apart, or a message for one is posted to the other.
//
// So the app names a remote daemon's project by the connection as well: `<connection>/<id>`.
// The change is made where a connection's frames enter and leave, in `DaemonHost` and
// `ProjectFileRoutes`. Everything above reads an id as an opaque word and needs no second field
// beside it. The daemon on this machine is named by nothing, so its ids are the daemon's own and
// what the app stored under them still counts.
//
// The way out is a check and not only a translation. An id of another connection is refused
// before anything is written, so a mistake above this line cannot reach the wrong daemon.

public struct ProjectScope: Sendable, Equatable {
    /// The connection's id, or nil for the daemon on this machine.
    public let connection: String?

    /// The daemon on this machine, whose ids are used as they are.
    public static let local = ProjectScope(connection: nil)

    public init(connection: String?) { self.connection = connection }

    // MARK: Ids

    /// The app's id of a project this daemon calls `wire`.
    public func id(_ wire: String) -> String {
        connection.map { "\($0)/\(wire)" } ?? wire
    }

    /// This daemon's own id of a project the app calls `id`. It throws for a project of another
    /// connection, in the words a daemon uses for a project it does not hold.
    public func wire(_ id: String) throws -> String {
        let parts = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        switch (connection, parts.count) {
        case (nil, 1): return id
        case (let connection?, 2) where parts[0] == connection: return parts[1]
        default: throw LoomError.server(code: "not_found", message: "the project is on another machine", details: nil)
        }
    }

    // MARK: Frames

    /// A command's body as this daemon reads it.
    public func sent(_ body: JSONValue) throws -> JSONValue {
        guard case .object(var fields) = body, let project = fields["project"]?.string else { return body }
        fields["project"] = .string(try wire(project))
        return .object(fields)
    }

    /// The reply to `command` as the app reads it. Only the places where the protocol states a
    /// project's id are changed, and never a word somebody wrote.
    public func received(_ reply: JSONValue, to command: String) -> JSONValue {
        guard connection != nil else { return reply }
        switch command {
        case "projects.list":
            return rows("projects", of: reply) { field("id", of: $0) }

        // These answer with the project itself, which is named by `id`.
        case "projects.get", "projects.update", "projects.archive", "projects.restore":
            return field("id", of: reply)
        case _ where command.hasPrefix("projects."):
            return field("project", of: reply)
        case "sessions.elsewhere":
            return rows("orchestrators", of: reply) { rows("sessions", of: $0, session) }
        case _ where command.hasPrefix("sessions."):
            return rows("sessions", of: session(reply), session)
        default:
            return reply
        }
    }

    /// A session's record, which names the project it is in and the one it works for.
    public func session(_ record: JSONValue) -> JSONValue {
        guard connection != nil, case .object(var fields) = field("project", of: record) else { return record }
        if let standing = fields["standing"] { fields["standing"] = field("project", of: standing) }
        return .object(fields)
    }

    private func field(_ key: String, of value: JSONValue) -> JSONValue {
        guard case .object(var fields) = value, let wire = fields[key]?.string, !wire.isEmpty else { return value }
        fields[key] = .string(id(wire))
        return .object(fields)
    }

    private func rows(_ key: String, of value: JSONValue, _ change: (JSONValue) -> JSONValue) -> JSONValue {
        guard case .object(var fields) = value, let rows = fields[key]?.array else { return value }
        fields[key] = .array(rows.map(change))
        return .object(fields)
    }
}
