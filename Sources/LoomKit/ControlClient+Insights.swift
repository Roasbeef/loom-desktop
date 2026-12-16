import Foundation

// The control commands behind the Insights feed (loom docs/client-protocol.md section
// 3.34a and protocol-change/135): `sessions.insight_heads`, `sessions.insight_cards`,
// `insights.source`, `insights.mark` and `insights.caught_up`, and the owner's `insights.switch`
// and `insights.delete`.
//
// Every command takes the epoch the last `hello` named. The daemon serves them only
// behind its development flag, and with the flag off it answers each one `unavailable`
// with "insights are not enabled on this daemon", after it has checked the request and
// the epoch and before it has read anything. A client therefore treats that answer as
// "Insights are off", which is a state of the daemon and not a failure. Every other
// refusal is a typed `InsightsRefusal`, and any other error is `InsightsError.failed`.
// Nothing here traps on a reply the client does not expect.
//
// The three reads (`sessions.insight_heads`, `sessions.insight_cards` and `insights.source`)
// share one allowance for the credential: 12 reads in 4,000 ms, taken before the registry
// is asked anything. `insights.mark` and `insights.caught_up` are not counted. The caller paces the reads; `InsightsFeed` in LoomCore does it for the app.
//
// ## Flow
//
// `InsightsWire` builds each body and holds the bounds of each list. A `ControlClient`
// method checks its list against those bounds before sending, because the daemon
// refuses a request whole and an over-long list would cost a read that finds nothing,
// sends one command, and hands the reply to `InsightsFeedReader` or to the decoders of
// `InsightsCaughtUpRead`.

// MARK: Refusals

/// Why the daemon refused an Insights command, in the words a page needs.
public enum InsightsRefusal: Sendable, Equatable {
    /// Insights are not served: the daemon's flag is off, or the daemon predates the
    /// commands. The page says Insights are off and shows no error.
    case off
    /// The credential's allowance of reads is spent for now.
    case busy
    /// The catalogue could not read or store what was asked, with the daemon's words.
    case unavailable(String)
    /// The daemon restarted since `hello`.
    case staleEpoch
    /// The cards the reader marked from have since been replaced by a newer copy.
    case staleView
    /// The store could not be read or written just now (`busy`). Nothing was changed, and the press
    /// may be made again.
    case storeBusy
    /// The session moved away, or a record kept changing under the command (`conflict`), with the
    /// daemon's words.
    case conflict(String)
    /// The session is saved and not running, so the daemon has no store to read or change
    /// (`not_resident`: open the session first).
    case notResident
    /// The session or the card is not one this credential holds.
    case notFound
    case forbidden
    /// The request did not decode. It is a defect of this client, with the daemon's words.
    case badRequest(String)
    /// A code this client has no case for.
    case other(code: String, message: String)

    /// Classifies one `server` refusal. The two `unavailable` answers that mean
    /// different things share a code, so the daemon's fixed words tell them apart:
    /// "insights are not enabled on this daemon" and "Insights were read a moment ago;
    /// try again shortly." (client protocol 3.34a). Words this client does not know
    /// stay an `unavailable` with those words, which a page treats as a failed read.
    init(code: String, message: String) {
        switch code {
        case "unsupported":
            self = .off
        case "bad_request":
            self = message.contains("unsupported control command") ? .off : .badRequest(message)
        case "unavailable":
            if message.contains("not enabled") {
                self = .off
            } else if message.hasPrefix("Insights were read") {
                self = .busy
            } else {
                self = .unavailable(message)
            }
        case "stale_epoch": self = .staleEpoch
        case "stale_view": self = .staleView
        case "busy": self = .storeBusy
        case "conflict": self = .conflict(message)
        case "not_resident": self = .notResident
        case "not_found": self = .notFound
        case "forbidden": self = .forbidden
        default: self = .other(code: code, message: message)
        }
    }

    /// One sentence for a person, never a code.
    public var words: String {
        switch self {
        case .off: return "Insights are off on this daemon."
        case .busy: return "Insights were read a moment ago. They will be read again shortly."
        case .unavailable(let message): return message.isEmpty ? "The daemon could not read Insights." : message
        case .staleEpoch: return "The daemon restarted. Insights will be read again."
        case .staleView: return "These cards changed. They will be read again."
        case .storeBusy: return "The daemon could not use the Insights store just now. Nothing was changed."
        case .conflict(let message): return message.isEmpty ? "The session changed while this was done. Nothing was changed." : message
        case .notResident: return "This session is not open on its daemon. Open it first."
        case .notFound: return "The daemon has no such session or card."
        case .forbidden: return "This account cannot do that."
        case .badRequest(let message): return "The daemon could not read the request: \(message)"
        case .other(let code, let message): return "\(code): \(message)"
        }
    }
}

/// What went wrong with an Insights command: the daemon refused it, or it never got
/// a usable answer.
public enum InsightsError: Error, Sendable, Equatable, LocalizedError {
    case refused(InsightsRefusal)
    /// A transport failure, a lost reply or a reply that broke the protocol. A lost
    /// reply to a mark or a press is an unknown outcome and is never resent.
    case failed(LoomError)

    /// Sorts any error a command can throw. A caller that holds an `any Error` uses
    /// it to say what went wrong in the same words as one thrown by this client.
    public init(_ error: any Error) {
        if let error = error as? InsightsError {
            self = error
        } else if case LoomError.server(let code, let message, _) = error {
            self = .refused(InsightsRefusal(code: code, message: message))
        } else if let error = error as? LoomError {
            self = .failed(error)
        } else {
            self = .failed(.closed(error.localizedDescription))
        }
    }

    public var errorDescription: String? {
        switch self {
        case .refused(let refusal): return refusal.words
        case .failed(let error): return error.errorDescription
        }
    }

    /// The refusal, when the daemon made one.
    public var refusal: InsightsRefusal? {
        if case .refused(let refusal) = self { return refusal }
        return nil
    }
}

// MARK: Request bodies

/// The request bodies and the bound of each list, apart from the socket, so a test
/// states them.
public enum InsightsWire {
    /// `sessions.insight_heads` takes 1 to 24 distinct sessions.
    public static let headsBatch = 24
    /// `sessions.insight_cards` takes 1 to 8 distinct sessions.
    public static let cardsBatch = 8
    /// `insights.caught_up` takes 1 to 24 entries for distinct sessions.
    public static let caughtUpBatch = 24

    public static func headsBody(sessions: [String], epoch: String) -> JSONValue {
        ["sessions": .array(sessions.map { .string($0) }), "epoch": .string(epoch)]
    }

    public static func cardsBody(sessions: [String], epoch: String) -> JSONValue {
        ["sessions": .array(sessions.map { .string($0) }), "epoch": .string(epoch)]
    }

    /// `mark` is `useful`, `noise` or `wrong`, and `clear` when `kind` is nil.
    public static func markBody(session: String, card: String, kind: InsightMarkKind?, view: String, epoch: String) -> JSONValue {
        [
            "session": .string(session),
            "card": .string(card),
            "mark": .string(kind.map(word) ?? "clear"),
            "view": .string(view),
            "epoch": .string(epoch),
        ]
    }

    /// Each `mark_to` is sent exactly as the read gave it, with the `view` of the same row.
    public static func caughtUpBody(_ entries: [InsightCaughtUpEntry], epoch: String) -> JSONValue {
        let marks: [JSONValue] = entries.map { entry in
            [
                "session": .string(entry.session.rawValue),
                "mark_to": [
                    "seq": .int(Int64(entry.markTo.seq)),
                    "brief": .int(Int64(entry.markTo.brief)),
                    "at": .int(Int64(entry.markTo.at)),
                ],
                "view": .string(entry.view),
            ]
        }
        return ["marks": .array(marks), "epoch": .string(epoch)]
    }

    /// Turns one session's Insights off. `off` needs no route, and the daemon serves it with
    /// its flag on or off.
    public static func switchOffBody(session: String, epoch: String) -> JSONValue {
        ["session": .string(session), "switch": "off", "epoch": .string(epoch)]
    }

    /// Turns one session's Insights on for a recipient. The daemon accepts only the recipient of the
    /// route it holds, so a press with any other recipient is how a client reads that one.
    public static func switchOnBody(session: String, recipient: JSONValue, epoch: String) -> JSONValue {
        ["session": .string(session), "switch": "on", "recipient": recipient, "epoch": .string(epoch)]
    }

    /// A deliberately wrong recipient: no route points at this host, so the daemon answers a
    /// `conflict` that names the real one, and nothing is stored.
    public static let probeRecipient: JSONValue = [
        "dialect": "openai", "scheme": "https", "host": "recipient-probe.invalid", "port": 443,
        "path": "/v1", "key_name": .null, "profile": .null,
    ]

    /// Reads the records behind one card. `card` is the card's id as the read gave it.
    public static func sourceBody(session: String, card: String, epoch: String) -> JSONValue {
        ["session": .string(session), "id": .string(card), "epoch": .string(epoch)]
    }

    /// Deletes one session's saved Insights, which the daemon refuses unless `confirm` is the
    /// word it names.
    public static func deleteBody(session: String, epoch: String) -> JSONValue {
        ["session": .string(session), "confirm": "delete_insights", "epoch": .string(epoch)]
    }

    /// The ids in the order given, each once, split into requests of at most `size`.
    /// The daemon refuses a repeated id and an over-long list whole, so a caller
    /// plans with this and never sends a list it built by hand.
    public static func batches(_ ids: [String], size: Int) -> [[String]] {
        var seen: Set<String> = []
        let distinct = ids.filter { seen.insert($0).inserted }
        return stride(from: 0, to: distinct.count, by: size).map { Array(distinct[$0..<min($0 + size, distinct.count)]) }
    }

    static func word(_ kind: InsightMarkKind) -> String {
        switch kind {
        case .useful: return "useful"
        case .noise: return "noise"
        case .wrong: return "wrong"
        }
    }

    /// Refuses a list the daemon would refuse, before any read is spent on it.
    static func check(_ ids: [String], most: Int, name: String) throws {
        guard !ids.isEmpty, ids.count <= most, Set(ids).count == ids.count else {
            throw InsightsError.refused(.badRequest("\(name) takes 1 to \(most) distinct sessions"))
        }
    }
}

// MARK: Caught up

/// One session's press of "Mark all caught up": the `mark_to` its row gave and the row's `view`.
public struct InsightCaughtUpEntry: Sendable, Equatable {
    public let session: InsightSessionID
    public let markTo: InsightMark
    public let view: String

    public init(session: InsightSessionID, markTo: InsightMark, view: String) {
        self.session = session
        self.markTo = markTo
        self.view = view
    }
}

/// What `insights.caught_up` answered. A session the credential does not hold is in
/// neither list, and one failure never fails the rest.
public struct InsightsCaughtUpRead: Sendable, Equatable {
    public struct Stored: Sendable, Equatable {
        public let session: InsightSessionID
        /// The mark the daemon stored, which may be lower than the one sent.
        public let mark: InsightMark
        /// The daemon lowered the mark it was sent (`limited: "yes"`).
        public let isLimited: Bool
    }

    public struct Skipped: Sendable, Equatable {
        public let session: InsightSessionID
        /// `stale_view`, `no_brief`, `no_change`, `unknown` or `bad_value`, or a later word.
        public let reason: String
    }

    public let stored: [Stored]
    public let skipped: [Skipped]
    /// Entries that could not be read, which are neither stored nor skipped.
    public let unreadable: Int

    /// Reads `{"caught_up":{"stored":[...],"skipped":[...]}}`, or nil when the reply
    /// holds no `caught_up` object. An entry that cannot be read costs only itself.
    init?(_ body: JSONValue) {
        guard let inner = body["caught_up"], inner.members != nil else { return nil }
        let storedList = inner["stored"]?.array ?? []
        let skippedList = inner["skipped"]?.array ?? []
        let stored = storedList.compactMap { item -> Stored? in
            // The stored mark has the members of a mark (`seq`, `brief` and `at`), beside the session.
            guard let session = item["session"]?.string, let mark = InsightMark(item) else { return nil }
            return Stored(session: InsightSessionID(session), mark: mark, isLimited: item["limited"]?.string == "yes")
        }
        let skipped = skippedList.compactMap { item -> Skipped? in
            guard let session = item["session"]?.string, let reason = item["reason"]?.string else { return nil }
            return Skipped(session: InsightSessionID(session), reason: reason)
        }
        self.stored = stored
        self.skipped = skipped
        unreadable = storedList.count + skippedList.count - stored.count - skipped.count
    }
}

// MARK: The commands

extension ControlClient {
    /// The heads of 1 to 24 distinct sessions, in request order. A session the
    /// credential does not hold, or that has no saved copy, has no head. One read of
    /// the allowance. Throws `InsightsError`.
    public func insightHeads(sessions: [String]) async throws -> InsightHeadsRead {
        try InsightsWire.check(sessions, most: InsightsWire.headsBatch, name: "sessions.insight_heads")
        let body = try await insightsRequest("sessions.insight_heads", priority: .background) {
            InsightsWire.headsBody(sessions: sessions, epoch: $0)
        }
        guard body["heads"]?.array != nil else {
            throw InsightsError.failed(.protocolViolation("sessions.insight_heads returned no heads"))
        }
        return InsightsFeedReader.heads(body)
    }

    /// The cards of 1 to 8 distinct sessions, one row each in request order. One read
    /// of the allowance. Throws `InsightsError`.
    public func insightCards(sessions: [String]) async throws -> InsightCardsRead {
        try InsightsWire.check(sessions, most: InsightsWire.cardsBatch, name: "sessions.insight_cards")
        let body = try await insightsRequest("sessions.insight_cards", priority: .background) {
            InsightsWire.cardsBody(sessions: sessions, epoch: $0)
        }
        guard body["rows"]?.array != nil else {
            throw InsightsError.failed(.protocolViolation("sessions.insight_cards returned no rows"))
        }
        return InsightsFeedReader.cards(body)
    }

    /// The records and quotes behind one card (at most 5), which the daemon reads from the running
    /// session's store. One read of the allowance. Any reader may ask: an observer reads them too.
    /// A session that is saved and not running is `not_resident`, and a card the session does not
    /// hold is `not_found`. Throws `InsightsError`.
    public func insightSource(session: InsightSessionID, card: String) async throws -> InsightSourcesRead {
        let body = try await insightsRequest("insights.source", priority: .background) {
            InsightsWire.sourceBody(session: session.rawValue, card: card, epoch: $0)
        }

        // The answer names the session and card it read, and one that names others is not an answer to this ask.
        guard body["session"]?.string == session.rawValue, body["id"]?.string == card, body["records"]?.array != nil else {
            throw InsightsError.failed(.protocolViolation("insights.source answered for another card"))
        }
        return InsightsFeedReader.sourceRecords(body["records"])
    }

    /// Marks one card `useful`, `noise` or `wrong`, or clears the mark when `kind` is
    /// nil. `view` is the token of the row the card came from. The daemon refuses a
    /// view that is no longer the copy's (`stale_view`), a card the view does not hold
    /// (`not_found`) and a session the credential does not hold (`not_found`). Throws
    /// `InsightsError`. A lost reply is `failed(.outcomeUnknown)`: the mark may have
    /// been saved, and it is never sent again on its own.
    public func markInsightCard(session: InsightSessionID, card: String, kind: InsightMarkKind?, view: String) async throws {
        let body = try await insightsRequest("insights.mark", priority: .owner) {
            InsightsWire.markBody(session: session.rawValue, card: card, kind: kind, view: view, epoch: $0)
        }

        // The answer names the card it saved, and one that names another is not an answer to this press.
        guard body["marked"]?["card"]?.string == card else {
            throw InsightsError.failed(.protocolViolation("insights.mark answered for a different card"))
        }
    }

    /// Presses "Mark all caught up" for 1 to 24 sessions. Each entry's `mark_to` is
    /// sent as the read gave it. The answer lists what was stored and what was skipped,
    /// and a session that is in neither is not one this credential holds. Throws
    /// `InsightsError`.
    public func insightsCaughtUp(_ entries: [InsightCaughtUpEntry]) async throws -> InsightsCaughtUpRead {
        try InsightsWire.check(entries.map(\.session.rawValue), most: InsightsWire.caughtUpBatch, name: "insights.caught_up")
        let body = try await insightsRequest("insights.caught_up", priority: .owner) {
            InsightsWire.caughtUpBody(entries, epoch: $0)
        }
        guard let read = InsightsCaughtUpRead(body) else {
            throw InsightsError.failed(.protocolViolation("insights.caught_up returned no caught_up"))
        }
        return read
    }

    /// Turns the session's Insights off. Only the owner may, and the session must be open on
    /// its daemon. Throws `InsightsError`. A reply that names another switch is not an answer.
    public func switchInsightsOff(session: InsightSessionID) async throws {
        let body = try await insightsRequest("insights.switch", priority: .owner) {
            InsightsWire.switchOffBody(session: session.rawValue, epoch: $0)
        }
        guard body["insights_switch"]?["switch"]?.string == "off" else {
            throw InsightsError.failed(.protocolViolation("insights.switch did not answer off"))
        }
    }

    /// Asks to turn the session's Insights on for `recipient`. The answer says whether it is on, or
    /// what the owner must approve first, or why it cannot be turned on. Throws `InsightsError` for
    /// every other failure.
    public func switchInsightsOn(session: InsightSessionID, recipient: JSONValue) async throws -> InsightsSwitchOn {
        do {
            let body = try await request(
                "insights.switch", body: InsightsWire.switchOnBody(session: session.rawValue, recipient: recipient, epoch: try await currentEpoch()),
                priority: .owner
            )
            guard body["insights_switch"]?["switch"]?.string == "on" else {
                throw InsightsError.failed(.protocolViolation("insights.switch did not answer on"))
            }
            return .turnedOn
        } catch LoomError.server(let code, let message, let details) {
            if let answer = InsightsSwitchOn.refusal(code: code, message: message, details: details) { return answer }
            throw InsightsError(LoomError.server(code: code, message: message, details: details))
        } catch {
            throw InsightsError(error)
        }
    }

    /// Deletes the session's saved Insights: the cards, the saved copy and every reader's marks.
    /// The transcript is untouched. Only the owner may, the daemon serves it with its flag on or
    /// off, and a daemon that predates it answers as an unknown command, which reads as
    /// `InsightsRefusal.off`. Throws `InsightsError`.
    public func deleteInsights(session: InsightSessionID) async throws {
        let body = try await insightsRequest("insights.delete", priority: .owner) {
            InsightsWire.deleteBody(session: session.rawValue, epoch: $0)
        }
        guard body["insights_delete"]?["session"]?.string == session.rawValue else {
            throw InsightsError.failed(.protocolViolation("insights.delete answered for another session"))
        }
    }

    /// One command with the current epoch in its body, whose every failure is an `InsightsError`.
    private func insightsRequest(_ cmd: String, priority: ControlLane.Priority, body: (String) -> JSONValue) async throws -> JSONValue {
        do {
            return try await request(cmd, body: body(try await currentEpoch()), priority: priority)
        } catch {
            throw InsightsError(error)
        }
    }
}

// MARK: What a host needs to run the feed

/// The six things the Agent feed's host asks of a daemon's control connection. `ControlClient`
/// is the one real conformer, and a test stands in with a fake that answers as the daemon does.
public protocol InsightsControl: Sendable {
    /// The epoch the last `hello` named, or nil before one.
    func epoch() async -> String?
    func insightHeads(sessions: [String]) async throws -> InsightHeadsRead
    func insightCards(sessions: [String]) async throws -> InsightCardsRead
    func insightSource(session: InsightSessionID, card: String) async throws -> InsightSourcesRead
    func markInsightCard(session: InsightSessionID, card: String, kind: InsightMarkKind?, view: String) async throws
    func insightsCaughtUp(_ entries: [InsightCaughtUpEntry]) async throws -> InsightsCaughtUpRead
}

extension ControlClient: InsightsControl {
    public func epoch() async -> String? { await exchange.epoch() }
}


// MARK: Turning on

/// What the daemon answered to a press of "turn on" (protocol-change/135, section 9).
public enum InsightsSwitchOn: Sendable, Equatable {
    /// The session's Insights are on.
    case turnedOn
    /// The press named a recipient that is not the route's. The owner decides whether the route's
    /// recipient may read the session, and the press is made again with exactly this one.
    case needsApproval(InsightsRecipient)
    /// No `summarize` model is routed, so nothing could write the Insights.
    case noRoute
    /// The session moved to another daemon.
    case movedAway
    /// The route is too long to record.
    case tooLong
    /// Any other refusal, in its words.
    case refused(String)

    /// What is shown when the daemon names a recipient and no words for it.
    public static let missingWords = "The daemon did not say who would read this session."

    /// Sorts a `conflict` refusal of the switch, or nil when the refusal is not one of its answers.
    /// A `conflict` that names a recipient is the ask for approval, and the four fixed sentences
    /// are the daemon's own for the others.
    ///
    /// ## Examples
    ///
    /// ```swift
    /// InsightsSwitchOn.refusal(code: "conflict", message: "no summarize model is routed", details: nil)  // .noRoute
    /// ```
    public static func refusal(code: String, message: String, details: JSONValue?) -> InsightsSwitchOn? {
        guard code == "conflict" else { return nil }
        if let recipient = details?["recipient"], case .object = recipient {
            // An approval is of a sentence the owner can read. A recipient with no words is not offered.
            guard let words = details?["words"]?.string, !words.isEmpty else { return .refused(missingWords) }
            return .needsApproval(InsightsRecipient(json: recipient, words: words))
        }
        switch message {
        case "no summarize model is routed": return .noRoute
        case "the session has moved away": return .movedAway
        case "the route is too long to record": return .tooLong
        default: return .refused(message)
        }
    }
}

/// The recipient of a session's route as the daemon described it: the object to send back, and the
/// sentence that names who would read the session's text.
public struct InsightsRecipient: Sendable, Equatable {
    public let json: JSONValue
    public let words: String

    public init(json: JSONValue, words: String) {
        self.json = json
        self.words = words
    }
}
