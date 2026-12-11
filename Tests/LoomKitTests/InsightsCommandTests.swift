import Foundation
import XCTest
@testable import LoomKit

/// A control exchange that records each command and answers from a script, so a test
/// states what the client sent and what it does with each reply or refusal.
private actor ScriptedExchange: ControlExchange {
    struct Sent: Equatable {
        let cmd: String
        let body: JSONValue
        let priority: ControlLane.Priority
    }

    private let epochWord: String?
    private let script: @Sendable (String, JSONValue) throws -> JSONValue
    private(set) var sent: [Sent] = []

    init(epoch: String? = "ep-7f3a", script: @escaping @Sendable (String, JSONValue) throws -> JSONValue) {
        epochWord = epoch
        self.script = script
    }

    func close() {}

    func request(_ cmd: String, body: JSONValue, priority: ControlLane.Priority) async throws -> JSONValue {
        sent.append(Sent(cmd: cmd, body: body, priority: priority))
        return try script(cmd, body)
    }

    func epoch() -> String? { epochWord }
}

/// The times a load waited, in the order it waited them.
private final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var waited: [Duration] = []

    func add(_ duration: Duration) {
        lock.lock()
        waited.append(duration)
        lock.unlock()
    }

    var all: [Duration] {
        lock.lock()
        defer { lock.unlock() }
        return waited
    }
}

/// The four Insights commands as the client sends them and reads their answers (loom
/// docs/client-protocol.md section 3.34a and protocol-change/135). A fixture names the
/// line of the document it is taken from.
final class InsightsCommandTests: XCTestCase {
    private static func json(_ text: String) throws -> JSONValue {
        try JSONValue.parse(Data(text.utf8))
    }

    private func json(_ text: String) throws -> JSONValue {
        try Self.json(text)
    }

    private let view = "3.5.41.0123456789abcdef0123456789abcdef"
    private let session = "0198c0de-0000-7000-8000-000000000001"

    private static func head(_ session: String, status: String = "current") -> String {
        #"{"session":"\#(session)","status":"\#(status)","covers_to":null,"newer_records":0,"newer":"exact","mark":null,"new_cards":null,"newest_card_at":null,"open_rows":0,"may_wait":"no","gaps":0}"#
    }

    private static func row(_ session: String) -> String {
        #"{"session":"\#(session)","status":"current","view":"1.1.1.0123456789abcdef0123456789abcdef","mark":null,"mark_to":null,"left":[],"cards":[]}"#
    }

    /// The sessions a request names, in order.
    private static func requested(_ body: JSONValue) -> [String] {
        (body["sessions"]?.array ?? []).compactMap(\.string)
    }

    private func client(_ script: @escaping @Sendable (String, JSONValue) throws -> JSONValue) -> (ControlClient, ScriptedExchange) {
        let exchange = ScriptedExchange(script: script)
        return (ControlClient(exchange: exchange), exchange)
    }

    // MARK: What is sent

    /// Fixture: the two request examples of client-protocol.md lines 2315 and 2316, whole
    /// frames, as `encodeCommand` writes them.
    func testTheDocumentedFramesAreWhatIsEncoded() throws {
        let mark = try encodeCommand(
            id: 7, cmd: "insights.mark",
            body: InsightsWire.markBody(session: session, card: "f41", kind: .useful, view: view, epoch: "ep-7f3a")
        )
        XCTAssertEqual(try json(mark), try json("""
        {"v":2,"id":7,"cmd":"insights.mark","body":{"session":"0198c0de-0000-7000-8000-000000000001","card":"f41","mark":"useful","view":"3.5.41.0123456789abcdef0123456789abcdef","epoch":"ep-7f3a"}}
        """))

        let entry = InsightCaughtUpEntry(
            session: InsightSessionID(session), markTo: try XCTUnwrap(InsightMark(json(#"{"seq":7312,"brief":12,"at":1790000000000}"#))), view: view
        )
        let press = try encodeCommand(id: 8, cmd: "insights.caught_up", body: InsightsWire.caughtUpBody([entry], epoch: "ep-7f3a"))
        XCTAssertEqual(try json(press), try json("""
        {"v":2,"id":8,"cmd":"insights.caught_up","body":{"marks":[{"session":"0198c0de-0000-7000-8000-000000000001","mark_to":{"seq":7312,"brief":12,"at":1790000000000},"view":"3.5.41.0123456789abcdef0123456789abcdef"}],"epoch":"ep-7f3a"}}
        """))
    }

    /// The two reads send their sessions and the epoch from `hello`, as background reads.
    func testTheReadsSendTheirSessionsAndTheEpoch() async throws {
        let (client, exchange) = client { cmd, body in
            cmd == "sessions.insight_heads" ? try Self.json(#"{"heads":[]}"#) : try Self.json(#"{"rows":[]}"#)
        }
        _ = try await client.insightHeads(sessions: ["a", "b"])
        _ = try await client.insightCards(sessions: ["c"])
        let sent = await exchange.sent
        XCTAssertEqual(sent, [
            .init(cmd: "sessions.insight_heads", body: try json(#"{"sessions":["a","b"],"epoch":"ep-7f3a"}"#), priority: .background),
            .init(cmd: "sessions.insight_cards", body: try json(#"{"sessions":["c"],"epoch":"ep-7f3a"}"#), priority: .background),
        ])
    }

    /// A mark and a press are a person's action, so they go ahead of the polls. A cleared
    /// mark is the word `clear`.
    func testAMarkAndAPressAreOwnerCommands() async throws {
        let (client, exchange) = client { cmd, _ in
            cmd == "insights.mark"
                ? try Self.json(#"{"marked":{"card":"f41","mark":"clear"}}"#)
                : try Self.json(#"{"caught_up":{"stored":[],"skipped":[]}}"#)
        }
        try await client.markInsightCard(session: InsightSessionID(session), card: "f41", kind: nil, view: view)
        let mark = try XCTUnwrap(InsightMark(json(#"{"seq":1,"brief":1,"at":2}"#)))
        _ = try await client.insightsCaughtUp([InsightCaughtUpEntry(session: InsightSessionID(session), markTo: mark, view: view)])
        let sent = await exchange.sent
        XCTAssertEqual(sent.map(\.priority), [.owner, .owner])
        XCTAssertEqual(sent[0].body["mark"], "clear")
        XCTAssertEqual(sent[1].body["marks"]?.array?.first?["mark_to"], try json(#"{"seq":1,"brief":1,"at":2}"#))
    }

    /// The daemon refuses a list outside 1 to 24 (heads and press) or 1 to 8 (cards), and a repeated
    /// session, whole. The client refuses the same lists itself and sends nothing, so no read is spent.
    func testAListTheDaemonWouldRefuseIsNeverSent() async throws {
        let (client, exchange) = client { _, _ in .object([:]) }
        let many = (0..<25).map { "s\($0)" }
        let attempts: [() async throws -> Void] = [
            { _ = try await client.insightHeads(sessions: []) },
            { _ = try await client.insightHeads(sessions: many) },
            { _ = try await client.insightHeads(sessions: ["a", "a"]) },
            { _ = try await client.insightCards(sessions: Array(many.prefix(9))) },
        ]
        for attempt in attempts {
            do {
                try await attempt()
                XCTFail("the list should be refused")
            } catch let error as InsightsError {
                guard case .refused(.badRequest) = error else { return XCTFail("\(error)") }
            }
        }
        let sent = await exchange.sent
        XCTAssertEqual(sent, [])
    }

    /// The planner gives each id once, in order, in requests of at most the bound.
    func testBatchesAreDistinctOrderedAndBounded() {
        let ids = (0..<20).map { "s\($0)" } + ["s3", "s19"]
        let batches = InsightsWire.batches(ids, size: 8)
        XCTAssertEqual(batches.map(\.count), [8, 8, 4])
        XCTAssertEqual(Array(batches.joined()), (0..<20).map { "s\($0)" })
        XCTAssertEqual(InsightsWire.batches([], size: 8), [])
    }

    // MARK: What is read

    /// The reads' replies go to the existing decoders: the contract sample's heads and rows.
    func testTheSampleRepliesDecode() async throws {
        let (client, _) = client { cmd, _ in
            cmd == "sessions.insight_heads" ? try Self.json(InsightsSampleJSON.heads) : try Self.json(InsightsSampleJSON.cards)
        }
        let heads = try await client.insightHeads(sessions: ["s-gateway"])
        XCTAssertEqual(heads.heads.count, 10)
        let cards = try await client.insightCards(sessions: ["s-gateway"])
        XCTAssertEqual(cards.rows.count, 5)
    }

    /// A reply with no list is a protocol violation and not an empty feed.
    func testAReplyWithNoListIsAViolation() async throws {
        let (client, _) = client { _, _ in .object([:]) }
        do {
            _ = try await client.insightHeads(sessions: ["a"])
            XCTFail("a reply with no heads should fail")
        } catch let error as InsightsError {
            guard case .failed(.protocolViolation) = error else { return XCTFail("\(error)") }
        }
        do {
            _ = try await client.insightCards(sessions: ["a"])
            XCTFail("a reply with no rows should fail")
        } catch let error as InsightsError {
            guard case .failed(.protocolViolation) = error else { return XCTFail("\(error)") }
        }
    }

    /// An answer that names another card is not the answer to this mark.
    func testAMarkAnsweredForAnotherCardIsAViolation() async throws {
        let (client, _) = client { _, _ in try Self.json(#"{"marked":{"card":"f99","mark":"useful"}}"#) }
        do {
            try await client.markInsightCard(session: InsightSessionID(session), card: "f41", kind: .useful, view: view)
            XCTFail("the answer is for another card")
        } catch let error as InsightsError {
            guard case .failed(.protocolViolation) = error else { return XCTFail("\(error)") }
        }
    }

    /// Fixture: the reply shape of 135's `insights.caught_up`: stored with `limited`, skipped
    /// with a reason. An entry that cannot be read costs only itself and is counted.
    func testACaughtUpAnswerReads() async throws {
        let (client, _) = client { _, _ in
            try Self.json("""
            {"caught_up":{"stored":[{"session":"a","seq":7312,"brief":12,"at":1790000000000,"limited":"no"},
                                    {"session":"b","seq":10,"brief":2,"at":5,"limited":"yes"},
                                    {"session":"c","seq":-1,"brief":2,"at":5,"limited":"no"}],
                          "skipped":[{"session":"d","reason":"stale_view"},{"session":"f","reason":"unavailable"},
                                    {"session":"g","reason":"a_later_reason","from_a_later_daemon":1},{"session":"e"}]}}
            """)
        }
        let mark = try XCTUnwrap(InsightMark(json(#"{"seq":1,"brief":1,"at":2}"#)))
        let read = try await client.insightsCaughtUp([InsightCaughtUpEntry(session: InsightSessionID("a"), markTo: mark, view: view)])
        XCTAssertEqual(read.stored.map(\.session.rawValue), ["a", "b"])
        XCTAssertEqual(read.stored.map(\.isLimited), [false, true])
        XCTAssertEqual(read.stored.first?.mark.seq, 7312)
        XCTAssertEqual(read.skipped.map(\.reason), ["stale_view", "unavailable", "a_later_reason"])
        XCTAssertEqual(read.unreadable, 2)
    }

    /// A press whose answer has no `caught_up` object is not a success.
    func testACaughtUpAnswerWithNoObjectIsAViolation() async throws {
        let (client, _) = client { _, _ in .object([:]) }
        let mark = try XCTUnwrap(InsightMark(json(#"{"seq":1,"brief":1,"at":2}"#)))
        do {
            _ = try await client.insightsCaughtUp([InsightCaughtUpEntry(session: InsightSessionID("a"), markTo: mark, view: view)])
            XCTFail("the answer holds nothing")
        } catch let error as InsightsError {
            guard case .failed(.protocolViolation) = error else { return XCTFail("\(error)") }
        }
    }

    /// A command sent before `hello` has no epoch to carry, and fails as a violation and not a crash.
    func testACommandBeforeHelloIsAViolation() async throws {
        let exchange = ScriptedExchange(epoch: nil) { _, _ in .object([:]) }
        do {
            _ = try await ControlClient(exchange: exchange).insightHeads(sessions: ["a"])
            XCTFail("there is no epoch")
        } catch let error as InsightsError {
            guard case .failed(.protocolViolation) = error else { return XCTFail("\(error)") }
        }
        let sent = await exchange.sent
        XCTAssertEqual(sent, [])
    }

    // MARK: Refusals

    /// Each code and message the daemon answers, as the typed refusal. The two `unavailable`
    /// words of 135 (client-protocol.md section 3.34a) are told apart by their words.
    func testEveryRefusalIsTyped() {
        let table: [(String, String, InsightsRefusal)] = [
            ("unavailable", "insights are not enabled on this daemon", .off),
            ("unavailable", "Insights were read a moment ago; try again shortly.", .busy),
            ("unavailable", "Insights could not be read.", .unavailable("Insights could not be read.")),
            ("unavailable", "Marks were saved a moment ago; try again shortly.", .unavailable("Marks were saved a moment ago; try again shortly.")),
            ("stale_epoch", "old", .staleEpoch),
            ("stale_view", "These cards have changed; read them again.", .staleView),
            ("not_found", "no such session", .notFound),
            ("forbidden", "no", .forbidden),
            ("bad_request", "view is not a view token", .badRequest("view is not a view token")),
            ("bad_request", "unsupported control command", .off),
            ("unsupported", "", .off),
            ("something_new", "words", .other(code: "something_new", message: "words")),
        ]
        for (code, message, expected) in table {
            XCTAssertEqual(InsightsRefusal(code: code, message: message), expected, "\(code): \(message)")
            XCTAssertFalse(expected.words.isEmpty)
        }
    }

    /// Every one of the four commands turns a daemon's refusal into `InsightsError.refused`, whatever
    /// the code, and never throws anything else for it.
    func testEachCommandThrowsATypedRefusal() async throws {
        let mark = try XCTUnwrap(InsightMark(json(#"{"seq":1,"brief":1,"at":2}"#)))
        let entry = InsightCaughtUpEntry(session: InsightSessionID("a"), markTo: mark, view: view)
        let commands: [(String, (ControlClient) async throws -> Void)] = [
            ("heads", { _ = try await $0.insightHeads(sessions: ["a"]) }),
            ("cards", { _ = try await $0.insightCards(sessions: ["a"]) }),
            ("mark", { try await $0.markInsightCard(session: InsightSessionID("a"), card: "f1", kind: .noise, view: self.view) }),
            ("caught up", { _ = try await $0.insightsCaughtUp([entry]) }),
        ]
        let refusals: [(String, String, InsightsRefusal)] = [
            ("unavailable", "insights are not enabled on this daemon", .off),
            ("stale_epoch", "the epoch moved", .staleEpoch),
            ("stale_view", "These cards have changed; read them again.", .staleView),
            ("not_found", "no such card in this view", .notFound),
        ]
        for (name, command) in commands {
            for (code, message, expected) in refusals {
                let (client, _) = client { _, _ in throw LoomError.server(code: code, message: message, details: nil) }
                do {
                    try await command(client)
                    XCTFail("\(name) should be refused as \(code)")
                } catch let error as InsightsError {
                    XCTAssertEqual(error, .refused(expected), "\(name): \(code)")
                }
            }
        }
    }

    /// A lost reply or a closed socket is a failure and not a refusal. A lost reply to a mark is an
    /// unknown outcome, which the caller reports and does not resend.
    func testATransportFailureIsNotARefusal() async throws {
        let (client, _) = client { cmd, _ in throw LoomError.outcomeUnknown(command: cmd) }
        do {
            try await client.markInsightCard(session: InsightSessionID(session), card: "f41", kind: .wrong, view: view)
            XCTFail("the reply was lost")
        } catch let error as InsightsError {
            XCTAssertEqual(error, .failed(.outcomeUnknown(command: "insights.mark")))
            XCTAssertNil(error.refusal)
        }
    }

    // MARK: A mark in a row

    /// A saved mark is put into the row's card, and a card the row does not hold changes nothing.
    func testSettingAMarkChangesOnlyThatCard() throws {
        let row = try XCTUnwrap(InsightsSample.rowsRead(
            #"{"session":"s-t","status":"current","view":"v1","mark":null,"left":[],"cards":[\#(card("a")),\#(card("b"))]}"#
        ).rows.first)
        let marked = row.settingMark(.useful, onCard: "b")
        XCTAssertEqual(marked.cards.map(\.myMark), [nil, .useful])
        XCTAssertEqual(marked.settingMark(nil, onCard: "b").cards.map(\.myMark), [nil, nil])
        XCTAssertEqual(row.settingMark(.noise, onCard: "zz"), row)
    }

    private func card(_ id: String) -> String {
        #"{"id":"\#(id)","group":"results","kind":"result","at":1,"age":"new","source":"brief","text":"x","quote":null,"by":null,"my_mark":null,"clipped":[]}"#
    }

    // MARK: A whole read

    /// A list of 30 sessions is two requests of heads (24 and 6). Cards are read only for the
    /// heads that may have some, in requests of 8, and the reads are 400 ms apart.
    func testAWholeReadBatchesAndPaces() async throws {
        let ids = (0..<30).map { "s\($0)" }
        let (client, exchange) = client { cmd, body in
            let named = Self.requested(body)
            if cmd == "sessions.insight_heads" {
                let heads = named.map { id in Self.head(id, status: (Int(id.dropFirst()) ?? 0) % 3 == 0 ? "off" : "current") }
                return try Self.json(#"{"heads":[\#(heads.joined(separator: ","))]}"#)
            }
            return try Self.json(#"{"rows":[\#(named.map(Self.row).joined(separator: ","))]}"#)
        }
        let pauses = Pauses()
        let load = await client.loadInsights(sessions: ids + ["s1"], pause: { pauses.add($0) })
        let sent = await exchange.sent

        // Heads: 24 then 6. The 20 sessions whose head is not `off` have cards in 8, 8 and 4.
        XCTAssertEqual(sent.map(\.cmd), ["sessions.insight_heads", "sessions.insight_heads"] + Array(repeating: "sessions.insight_cards", count: 3))
        XCTAssertEqual(sent.map { Self.requested($0.body).count }, [24, 6, 8, 8, 4])
        XCTAssertEqual(load.heads.count, 30)
        XCTAssertEqual(load.rows.count, 20)
        XCTAssertNil(load.stopped)
        XCTAssertEqual(load.failedReads, [])

        // The reads are 400 ms apart, one wait fewer than the reads.
        XCTAssertEqual(pauses.all, Array(repeating: InsightsLoad.readGap, count: 4))
        XCTAssertEqual(InsightsLoad.readGap, .milliseconds(400))
    }

    /// A daemon with the flag off answers the first read `unavailable`. The load says it is off, stops
    /// there, and has asked for nothing else.
    func testAFlagOffDaemonEndsTheReadAtTheFirstRequest() async throws {
        let (client, exchange) = client { _, _ in
            throw LoomError.server(code: "unavailable", message: "insights are not enabled on this daemon", details: nil)
        }
        let load = await client.loadInsights(sessions: ["a", "b"], pause: { _ in })
        let sent = await exchange.sent
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(load.isOff)
        XCTAssertEqual(load.heads, [])
        XCTAssertEqual(load.rows, [])
    }

    /// The allowance runs out on the second request of cards. The rows already read stay, the load
    /// stops, and every session it did not reach is named, so none is told it has no cards.
    func testASpentAllowanceStopsTheReadAndNamesTheRest() async throws {
        let ids = (0..<20).map { "s\($0)" }
        let (client, exchange) = client { cmd, body in
            let named = Self.requested(body)
            if cmd == "sessions.insight_heads" {
                return try Self.json(#"{"heads":[\#(named.map { Self.head($0) }.joined(separator: ","))]}"#)
            }
            if named.first == "s8" {
                throw LoomError.server(code: "unavailable", message: "Insights were read a moment ago; try again shortly.", details: nil)
            }
            return try Self.json(#"{"rows":[\#(named.map(Self.row).joined(separator: ","))]}"#)
        }
        let load = await client.loadInsights(sessions: ids, pause: { _ in })
        let sent = await exchange.sent
        XCTAssertEqual(sent.count, 3, "heads, the first cards, and the refused cards")
        XCTAssertEqual(load.rows.count, 8)
        XCTAssertEqual(load.stopped, .refused(.busy))
        XCTAssertEqual(load.failedReads, Set((8..<20).map { InsightSessionID("s\($0)") }))
        XCTAssertFalse(load.isOff)
    }
}
