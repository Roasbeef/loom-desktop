import Foundation
import XCTest
@testable import LoomKit
@testable import MissionKit

/// The Insights contract sample (version 6) as the tests use it: the ten sessions the
/// app would know, built by hand from the `sessions` and `needs` of the sample, and
/// the heads and card rows, read by the same readers the app uses. The sample's
/// instant is Tue 24 Nov 2026 14:20 UTC, and every time in a test is worded in UTC.
enum InsightsSample {
    /// The `now` of the sample, in Unix milliseconds.
    static let now = 1_795_530_000_000

    /// The clock of the sample: the sample's instant, in UTC.
    static var clock: InsightsClock {
        InsightsClock(now: now, zone: TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current)
    }

    // MARK: Names

    static func id(_ raw: String) -> InsightSessionID {
        InsightSessionID(raw)
    }

    static func ref(_ session: String, _ card: String) -> InsightCardRef {
        InsightCardRef(session: InsightSessionID(session), id: card)
    }

    // MARK: Reading JSON

    static func json(_ text: String) throws -> JSONValue {
        try JSONValue.parse(Data(text.utf8))
    }

    /// Reads a reply of `sessions.insight_heads` that holds the given heads.
    static func headsRead(_ heads: String...) throws -> InsightHeadsRead {
        InsightsFeedReader.heads(try json(#"{"heads":["# + heads.joined(separator: ",") + "]}"))
    }

    /// Reads a reply of `sessions.insight_cards` that holds the given rows.
    static func rowsRead(_ rows: String...) throws -> InsightCardsRead {
        InsightsFeedReader.cards(try json(#"{"rows":["# + rows.joined(separator: ",") + "]}"))
    }

    /// The heads of the sample, as the reader returns them.
    static func sampleHeads() throws -> InsightHeadsRead {
        InsightsFeedReader.heads(try json(InsightsSampleJSON.heads))
    }

    /// The card rows of the sample, as the reader returns them.
    static func sampleRows() throws -> InsightCardsRead {
        InsightsFeedReader.cards(try json(InsightsSampleJSON.cards))
    }

    // MARK: The ten sessions

    static func session(
        _ raw: String, _ name: String, _ workspace: String, _ run: InsightsRun, at: Int? = nil,
        needs: InsightsNeedsCheck = .checked, asks: [InsightsAsk] = [], approvals: Int = 0, stuck: Int = 0
    ) -> InsightsSession {
        InsightsSession(
            session: InsightSessionID(raw), name: name, workspace: workspace, run: run, runAt: at, needs: needs, asks: asks,
            approvals: approvals, stuck: stuck
        )
    }

    /// The ten sessions of the sample, in the sample's order.
    static func sessions() -> [InsightsSession] {
        let ask = InsightsAsk(
            id: "ask-sample-02", at: 1_795_527_600_000, head: "Which retry limit should the gateway use?",
            options: ["3", "5", "The provider's advice"], recommended: "The provider's advice"
        )
        return [
            session("s-gateway", "gateway-retries", "loom", .running, asks: [ask]),
            session("s-index", "index-repair", "loom", .stopped),
            session("s-review", "btc-review", "btcd", .idle, at: 1_795_522_800_000, needs: .notChecked),
            session("s-budget", "import-tidy", "aegis", .idle, at: 1_795_509_600_000),
            session("s-parser", "parser-limits", "aegis", .idle, at: 1_795_512_600_000),
            session("s-docs", "docs-pass", "loom", .saved),
            session("s-play", "playground", "misc", .running),
            session("s-saved", "old-import", "misc", .saved, needs: .notChecked),
            session("s-unread", "first-look", "misc", .idle, at: 1_795_338_000_000),
            session("s-hidden", "wallet-notes", "btcd", .running, approvals: 1),
        ]
    }

    // MARK: The board

    /// The board of the sample. A caller that passes its own heads, rows or sessions
    /// replaces only that part, and `rows: []` is a board that has no cards loaded.
    static func board(
        sessions: [InsightsSession]? = nil, heads: [InsightHead]? = nil, rows: [InsightRow]? = nil,
        failedReads: Set<InsightSessionID> = []
    ) throws -> InsightsBoard {
        let readHeads = try heads ?? sampleHeads().heads
        let readRows = try rows ?? sampleRows().rows
        return InsightsRule.board(
            sessions: sessions ?? Self.sessions(), heads: readHeads, rows: readRows, failedReads: failedReads, clock: clock
        )
    }

    // MARK: A board of one session

    /// The one session of a small board, with its identity and nothing that needs the reader.
    static let lone = session("s-1", "alpha", "ws", .idle)

    /// The mark of the small boards: Mon 23 Nov 18:00 UTC, in the sample's week.
    static let loneMark = #"{"seq":10,"brief":2,"at":1795456800000}"#

    /// A board of the one session `s-1` over the given head and row JSON.
    static func loneBoard(
        session: InsightsSession = lone, heads: [String], rows: [String] = [], failedReads: Set<InsightSessionID> = []
    ) throws -> InsightsBoard {
        let readHeads = InsightsFeedReader.heads(try json(#"{"heads":["# + heads.joined(separator: ",") + "]}"))
        let readRows = InsightsFeedReader.cards(try json(#"{"rows":["# + rows.joined(separator: ",") + "]}"))
        return InsightsRule.board(
            sessions: [session], heads: readHeads.heads, rows: readRows.rows, failedReads: failedReads, clock: clock
        )
    }
}
