import Foundation
import LoomKit

/// The Agent feed's half of a simulated daemon: the flag, each session's saved copy, and the
/// books that spend the allowance.
///
/// It is strict where the real daemon is (protocol-change 135). A read answers `unavailable`
/// with "not enabled" while the flag is off, and spends nothing. Otherwise it spends one place of
/// the allowance, 12 reads in any 4,000 ms, and a read with none left is refused with the
/// spent-allowance words before the catalogue is touched. Lists are bounded: 24 sessions of heads,
/// 8 of cards, 24 of caught-up entries, each distinct. A source read spends the same allowance,
/// names a card the session holds and is answered `not_found` otherwise, and is `not_resident` for
/// a session that is saved and not running. A mark names the view it was read from, and
/// a view that moved is `stale_view`. The page's marks have a book of their own, 12 in 4,000 ms.
/// Whatever the model does against these rules is counted in `violations`, and the daemon
/// refuses it as the real one would.
struct FakeInsights: Equatable {
    struct Copy: Equatable {
        var version = 1
        var cards: [String] = ["a"]
        var marks: [String: String] = [:]
        var caught: Int?
        var isRewound = false
        var isOff: Bool
    }

    var isOn = true

    /// The session is saved and not running, so its records cannot be read (`not_resident`).
    var sourcesAreNotResident = false

    /// Every `insights.source` ask that was answered with records, as `session/card`.
    var sourceAsks: [String] = []

    /// The recipient of the one route the fake holds, which a press to turn on must name.
    static let route: JSONValue = ["dialect": "openai", "scheme": "https", "host": "route.example", "port": 443, "path": "/v1", "key_name": "KEY", "profile": .null]
    static let routeWords = "OpenAI-compatible API at https://route.example/v1, model m."

    /// Every `insights.switch` press with the recipient it named, so a test can see what was sent.
    struct SwitchPress: Equatable {
        var word: String
        var recipient: JSONValue?
    }

    var switchPresses: [SwitchPress] = []
    /// The daemon cannot store a caught-up mark just now and says `unavailable` for it.
    var skipsUnavailable = false
    var ids: [String] = []
    var copies: [String: Copy] = [:]
    var now = 0
    var readTimes: [Int] = []
    var markTimes: [Int] = []
    var violations: [Sim.Violation] = []
    /// Marks the daemon stored, as `session/card/kind`, so a rule can ask whether a press landed.
    var stored: Set<String> = []

    /// Counts, for the census.
    var reads = 0
    var allowanceRefusals = 0

    static let window = 4_000
    static let readsPerWindow = 12
    static let marksPerWindow = 12

    mutating func hold(_ sessions: [String]) {
        ids = sessions
        for (index, id) in sessions.enumerated() where copies[id] == nil {
            // Every seventh session has Insights off for itself, and so holds no cards.
            copies[id] = Copy(isOff: index % 7 == 6)
        }
    }

    /// A session's copy is rebuilt: its view moves, a card arrives and the old marks stay with their cards.
    /// With `ahead` a second card arrives that is newer than the brief the rebuilt copy covers, so the
    /// row's `mark_to` does not reach it. The next rebuild covers it.
    mutating func rebuild(_ id: String, rewind: Bool, ahead: Bool = false) {
        guard var copy = copies[id], !copy.isOff else { return }
        copy.version += 1
        copy.cards.append("c\(copy.version)")
        if ahead { copy.cards.append("n\(copy.version)") }
        copy.isRewound = rewind
        if rewind { copy.caught = nil }
        copies[id] = copy
    }

    func view(_ id: String) -> String { "v\(copies[id]?.version ?? 0).0123456789abcdef" }

    /// A card's record number, which the daemon sends and the page compares with `mark_to.seq`
    /// (10 times the copy's version). The first card is at 10, `cK` at 10 K, and `nK`, the card newer
    /// than version K's brief, five past it.
    static func seq(of card: String) -> Int {
        let number = Int(card.dropFirst()) ?? 1
        return card.hasPrefix("n") ? 10 * number + 5 : 10 * number
    }

    /// A card is new while its record is past the reader's mark, and every card is new before there is one.
    static func isNew(_ card: String, caught: Int?) -> Bool {
        caught.map { seq(of: card) > 10 * $0 } ?? true
    }

    private func mark(of copy: Copy) -> JSONValue {
        ["seq": .int(Int64(10 * copy.version)), "brief": .int(Int64(copy.version)), "at": .int(Int64(1_000 + copy.version))]
    }

    private func head(_ id: String, _ copy: Copy) -> JSONValue {
        var fields: [String: JSONValue] = [
            "session": .string(id), "status": copy.isOff ? "off" : "current", "covers_to": .null, "newer_records": 0,
            "newer": "exact", "new_cards": .null, "newest_card_at": .null, "open_rows": 0, "may_wait": "no", "gaps": 0,
        ]
        fields["mark"] = copy.caught.map { .object(["seq": .int(Int64(10 * $0)), "brief": .int(Int64($0)), "at": .int(Int64(1_000 + $0))]) } ?? .null

        // With a mark the head counts the cards past it as new, as the daemon does.
        if let caught = copy.caught { fields["new_cards"] = .int(Int64(copy.cards.filter { Self.seq(of: $0) > 10 * caught }.count)) }
        return .object(fields)
    }

    private func row(_ id: String, _ copy: Copy) -> JSONValue {
        var fields: [String: JSONValue] = [
            "session": .string(id), "status": copy.isOff ? "off" : "current", "view": .string(view(id)),
            "mark_to": mark(of: copy), "left": [],
            "cards": .array(copy.cards.map { card -> JSONValue in
                var fields: [String: JSONValue] = [
                    "id": .string(card), "group": "now", "kind": "status", "age": .string(Self.isNew(card, caught: copy.caught) ? "new" : "before"),
                    "source": "brief", "text": "a card",
                    "seq": .int(Int64(Self.seq(of: card))),
                ]
                if let mine = copy.marks[card] { fields["my_mark"] = .string(mine) }
                return .object(fields)
            }),
        ]
        fields["mark"] = copy.caught.map { .object(["seq": .int(Int64(10 * $0)), "brief": .int(Int64($0)), "at": .int(Int64(1_000 + $0))]) } ?? .null
        if copy.isRewound { fields["mark_reset"] = "rewind" }
        return .object(fields)
    }

    private static func refusal(_ id: Int, _ code: String, _ message: String) -> String {
        Frames.error(replyTo: id, code: code, message: message)
    }

    /// The records behind one card: its quote, from the person who wrote it.
    private mutating func source(_ body: JSONValue, id: Int) -> String {
        let session = body["session"]?.string ?? ""
        let card = body["id"]?.string ?? ""
        guard let copy = copies[session], ids.contains(session) else { return Self.refusal(id, "not_found", "no such session") }
        guard !sourcesAreNotResident else { return Self.refusal(id, "not_resident", "open the session first") }
        guard copy.cards.contains(card) else { return Self.refusal(id, "not_found", "no such card") }
        sourceAsks.append(session + "/" + card)
        let record: [String: JSONValue] = ["entry": .string("e-\(card)"), "seq": 5, "at": 1_000, "by": "owner", "name": "Alice", "text": .string("quote of \(card)"), "clipped": "no"]
        return Frames.envelope(replyTo: id, event: "insights.source", body: ["session": .string(session), "id": .string(card), "records": .array([.object(record)])])
    }

    /// One of the commands, as the daemon answers it.
    mutating func reply(_ cmd: String, body: JSONValue, id: Int) -> String {
        let sessions = (body["sessions"]?.array ?? []).compactMap(\.string)
        switch cmd {
        case "sessions.insight_heads", "sessions.insight_cards", "insights.source":
            guard isOn else { return Self.refusal(id, "unavailable", "insights are not enabled on this daemon") }
            readTimes = readTimes.filter { $0 > now - Self.window }
            guard readTimes.count < Self.readsPerWindow else {
                allowanceRefusals += 1
                violations.append(Sim.Violation("G7", "\(cmd) was refused for the allowance: \(readTimes.count) reads in \(Self.window) ms"))
                return Self.refusal(id, "unavailable", "Insights were read a moment ago; try again shortly.")
            }
            readTimes.append(now)
            reads += 1
            if cmd == "insights.source" { return source(body, id: id) }
            let most = cmd == "sessions.insight_heads" ? 24 : 8
            guard (1...most).contains(sessions.count), Set(sessions).count == sessions.count else {
                violations.append(Sim.Violation("G8", "\(cmd) named \(sessions.count) sessions (\(Set(sessions).count) distinct); the bound is \(most)"))
                return Self.refusal(id, "bad_request", "sessions out of bounds")
            }
            let held = sessions.filter { copies[$0] != nil && ids.contains($0) }
            if cmd == "sessions.insight_heads" {
                return Frames.envelope(replyTo: id, event: "heads", body: ["heads": .array(held.compactMap { name in copies[name].map { head(name, $0) } })])
            }
            return Frames.envelope(replyTo: id, event: "rows", body: ["rows": .array(held.compactMap { name in copies[name].map { row(name, $0) } })])
        case "insights.switch":
            let session = body["session"]?.string ?? ""
            switchPresses.append(SwitchPress(word: body["switch"]?.string ?? "", recipient: body["recipient"]))
            guard copies[session] != nil else { return Self.refusal(id, "not_found", "no such session") }
            if body["switch"]?.string == "off" {
                copies[session]?.isOff = true
                return Frames.envelope(replyTo: id, event: "insights.switch", body: ["insights_switch": ["session": .string(session), "switch": "off"]])
            }
            guard isOn else { return Self.refusal(id, "unavailable", "insights are not enabled on this daemon") }
            guard body["recipient"] == Self.route else {
                return Frames.envelope(replyTo: id, event: "error", body: [
                    "code": "conflict", "message": "the route changed; read it again", "recipient": Self.route, "words": .string(Self.routeWords),
                ])
            }
            copies[session]?.isOff = false
            return Frames.envelope(replyTo: id, event: "insights.switch", body: ["insights_switch": ["session": .string(session), "switch": "on"]])
        case "insights.mark":
            guard isOn else { return Self.refusal(id, "unavailable", "insights are not enabled on this daemon") }
            markTimes = markTimes.filter { $0 > now - Self.window }
            guard markTimes.count < Self.marksPerWindow else {
                return Self.refusal(id, "unavailable", "Marks were saved a moment ago; try again shortly.")
            }
            let session = body["session"]?.string ?? ""
            let card = body["card"]?.string ?? ""
            let word = body["mark"]?.string ?? ""
            guard var copy = copies[session], ids.contains(session) else { return Self.refusal(id, "not_found", "no such session") }
            guard body["view"]?.string == view(session) else { return Self.refusal(id, "stale_view", "the view moved") }
            guard copy.cards.contains(card) else { return Self.refusal(id, "not_found", "no such card") }
            markTimes.append(now)
            if word == "clear" { copy.marks[card] = nil } else { copy.marks[card] = word }
            copies[session] = copy
            stored.insert("\(session)/\(card)/\(word)")
            return Frames.envelope(replyTo: id, event: "marked", body: ["marked": ["card": .string(card), "mark": .string(word)]])
        default:
            guard isOn else { return Self.refusal(id, "unavailable", "insights are not enabled on this daemon") }
            let entries = body["marks"]?.array ?? []
            let named = entries.compactMap { $0["session"]?.string }
            guard (1...24).contains(entries.count), Set(named).count == named.count else {
                violations.append(Sim.Violation("G8", "insights.caught_up named \(entries.count) entries (\(Set(named).count) distinct); the bound is 24"))
                return Self.refusal(id, "bad_request", "marks out of bounds")
            }
            var storedList: [JSONValue] = []
            var skipped: [JSONValue] = []
            for entry in entries {
                guard let session = entry["session"]?.string, var copy = copies[session], ids.contains(session) else { continue }
                let brief = Int(entry["mark_to"]?["brief"]?.int ?? 0)
                func skip(_ reason: String) { skipped.append(["session": .string(session), "reason": .string(reason)]) }
                if entry["view"]?.string != view(session) {
                    skip("stale_view")
                } else if skipsUnavailable {
                    skip("unavailable")
                } else if copy.isOff {
                    skip("no_brief")
                } else if copy.caught == brief {
                    skip("no_change")
                } else {
                    copy.caught = brief
                    copies[session] = copy
                    storedList.append(["session": .string(session), "seq": .int(Int64(10 * brief)), "brief": .int(Int64(brief)), "at": .int(Int64(1_000 + brief)), "limited": "no"])
                }
            }
            return Frames.envelope(replyTo: id, event: "caught_up", body: ["caught_up": ["stored": .array(storedList), "skipped": .array(skipped)]])
        }
    }
}
