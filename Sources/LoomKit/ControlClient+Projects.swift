import Foundation

// The control commands behind project mode (loom docs/client-protocol.md section
// 3.32). They are the owner's alone and take no epoch. A daemon that started no
// project table answers every one `not_found`, and one that predates a command
// answers it as unknown, which `LoomError.isUnknownCommand` reports. The reads are
// `projects.list`, `projects.board` and `projects.ticket`; every other command
// changes a ticket and replies an echo, and a refusal carries the daemon's own
// sentence in its message.

extension ControlClient {
    /// The owner's projects with their counts by stage.
    public func projects() async throws -> [ProjectSummary] {
        ProjectList.decode(try await request("projects.list", body: [:], priority: .background))
    }

    /// One page of a project's board, needs-a-person first. Page zero also carries
    /// the router's queued replies and the messages it declined to route, and here
    /// the reminders, which the daemon serves by a command of their own.
    public func projectBoard(_ project: String, page: Int = 0) async throws -> ProjectPage {
        let body = try await request("projects.board", body: [
            "project": .string(project), "page": .int(Int64(page)),
        ], priority: .background)
        guard var found = ProjectPage(body) else {
            throw LoomError.protocolViolation("projects.board returned no board")
        }
        if page == 0, let reminders = try await projectReminders(project) { found.reminders = reminders }
        return found
    }

    /// Every reminder that waits, oldest first (loom protocol-change/159), or nil on a
    /// daemon that does not serve the command. The daemon answers twenty at a time and
    /// holds at most 200, so the bound on pages is one a sound daemon never reaches.
    public func projectReminders(_ project: String) async throws -> [ProjectReminder]? {
        var found: [ProjectReminder] = []
        var ids: Set<String> = []
        var body: [String: JSONValue] = ["project": .string(project)]
        for _ in 0..<12 {
            let reply: JSONValue
            do {
                reply = try await request("projects.reminders", body: .object(body), priority: .background)
            } catch let error as LoomError where error.isUnknownCommand {
                return nil
            }
            // A cursor that has gone since it was named starts the list again, so a row
            // already held is dropped.
            let fresh = (reply["reminders"]?.array ?? []).compactMap(ProjectReminder.init).filter { ids.insert($0.id).inserted }
            found += fresh
            guard reply["more"]?.bool == true, let last = fresh.last else { break }
            body["after"] = .string(last.id)
        }
        return found
    }

    /// One ticket with its assignments and the messages on its opening thread.
    public func projectTicket(_ project: String, ticket: String) async throws -> ProjectDetail {
        let body = try await request("projects.ticket", body: ["project": .string(project), "ticket": .string(ticket)])
        guard let detail = ProjectDetail(body) else {
            throw LoomError.protocolViolation("projects.ticket returned no ticket")
        }
        return detail
    }

    /// Answers the ticket's open question, echoing its `seq`. A question that has
    /// moved on is refused `conflict` and records nothing.
    public func answerTicket(_ project: String, ticket: String, seq: Int, text: String) async throws {
        _ = try await request("projects.answer", body: [
            "project": .string(project), "ticket": .string(ticket),
            "seq": .int(Int64(seq)), "text": .string(text),
        ])
    }

    /// Queues a message the router declined, or that overload shed, for a fresh read.
    /// The engine refuses a message that is not waiting, with the project's sentence.
    public func requeueTrigger(_ project: String, trigger: String) async throws {
        _ = try await request("projects.requeue", body: ["project": .string(project), "trigger": .string(trigger)])
    }

    /// Sends or drops what waits under `key`. A key that no longer waits is `bad_request`.
    public func settleReply(_ project: String, key: String, send: Bool) async throws {
        _ = try await request("projects.settle_reply", body: [
            "project": .string(project), "key": .string(key), "ruling": .string(send ? "send" : "discard"),
        ])
    }

    /// Puts a proposed setting in force, or leaves the setting alone.
    public func settleProposal(_ project: String, proposal: String, approve: Bool) async throws {
        _ = try await request("projects.settle_proposal", body: [
            "project": .string(project), "proposal": .string(proposal), "ruling": .string(approve ? "approve" : "decline"),
        ])
    }

    /// Takes back a reminder, whoever set it.
    public func dropReminder(_ project: String, reminder: String) async throws {
        _ = try await request("projects.drop_reminder", body: ["project": .string(project), "reminder": .string(reminder)])
    }

    /// One of the commands that names a ticket and replies an echo.
    public func actOnTicket(_ act: TicketAct, project: String, ticket: String) async throws {
        _ = try await request(act.command, body: ["project": .string(project), "ticket": .string(ticket)])
    }
}

/// An act on a ticket that needs only its address.
public enum TicketAct: String, Sendable, Equatable, CaseIterable {
    case close, retry, recheck, publish, stop

    /// The wire command.
    public var command: String { "projects.\(rawValue)" }
}
