#if DEBUG
import AppKit
import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// A picture of the Insights feed in one state, for looking at the page before it
// is connected to anything. It exists only in a build that defines `DEBUG`: this
// whole file, and the call that reaches it in `LoomEntry.main`, are inside
// `#if DEBUG`. `make app` passes no `-DDEBUG` and builds a release bundle with
// neither the preview nor a word of it. `make uitest` does define it, and builds the
// same `build/Loom.app` with the debug driver, so that copy has the preview, as it
// has `DebugDriver`.
//
// It is started by launch arguments, before the app is built:
//
//     Loom --insights-preview <state> <light|dark> <width> <output.png> <sample.json>
//
// `state` is one of `feed`, `open-now`, `card-open`, `marked`, `saving`, `save-failed`,
// `filtered`, `confirm`, `other-open`, `expanded`, `catching-up` and `empty`. The program draws the real `InsightsView` into an
// off-screen `NSHostingView`, writes one PNG, and exits. It never makes the app's
// model, a window anyone can see, a socket, a keychain read or a read of the app's
// settings, and it never overwrites a file.
//
// ## Flow
//
// `Request` reads the arguments. `run` reads the sample, decodes it with the real
// readers, builds the real board, reaches the state by calling the real reducer
// (`InsightsPage.reduce`), draws, writes and exits. The events the page sends are
// ignored: nothing is stored. The three states about a mark play the host's part.
// `marked` presses a mark on the board the page had, then reads the sample again with
// that mark in its `my_mark` through the real reader, as the daemon's reply would
// hold it, builds the board again and answers "saved". `saving` is the same press
// with no answer, and `save-failed` answers "failed".
//
// ## What is not in the product
//
// The sample is a JSON file named on the command line, and no data is built into
// the program. The sample's `sessions` and `needs` stand in for what the app will
// read from its own activity and attention reads, so their small decoders live here
// and not in the product code. A sheet is not drawn off-screen, so `confirm` draws
// the confirmation's own view, from the list the reducer fixed, beneath a line that
// nothing was saved.

@MainActor
enum InsightsPreview {
    static let flag = "--insights-preview"

    static let usage = "usage: --insights-preview <feed|open-now|card-open|marked|saving|save-failed|filtered|confirm|other-open|expanded|catching-up|empty|session-tab|session-tab-open|thread|window|window-open|update-row|turn-on|turn-on-done> <light|dark> <width 300 to 3000> <output.png> <sample.json>"

    enum Name: String {
        case feed
        case openNow = "open-now"
        case cardOpen = "card-open"
        case marked
        case saving
        case saveFailed = "save-failed"
        case filtered
        case confirm
        case otherOpen = "other-open"
        /// The first session with cards, filling the page.
        case expanded
        /// The page while a "Mark all caught up" is being sent.
        case catchingUp = "catching-up"
        case empty
        /// One session's tab, and the same with a card open, and an inbox thread.
        case sessionTab = "session-tab"
        case sessionTabOpen = "session-tab-open"
        case thread
        /// The session window (sidebar, transcript, panel) with the tab, and with a card open, and an Updates row.
        case window
        case windowOpen = "window-open"
        case updateRow = "update-row"
        /// The tab of a session that has not been read, with the offer to turn Insights on.
        case turnOn = "turn-on"
        case turnOnDone = "turn-on-done"
        /// The sheet that asks before a session's insights are deleted.
        case deleteConfirm = "delete-confirm"
    }

    enum Scheme: String {
        case light
        case dark
    }

    @MainActor
    struct Request {
        let name: Name
        let scheme: Scheme
        let width: Int
        let output: URL
        let sample: URL

        /// Nil when the launch arguments do not ask for the preview. When they do and
        /// are wrong, the program says so and exits, and never starts the app.
        init?(arguments: [String]) {
            guard arguments.count > 1, arguments[1] == InsightsPreview.flag else { return nil }
            let rest = Array(arguments.dropFirst(2))
            guard rest.count == 5, let name = Name(rawValue: rest[0]), let scheme = Scheme(rawValue: rest[1]),
                  let width = Int(rest[2]), (300...3000).contains(width)
            else { InsightsPreview.fail(InsightsPreview.usage) }
            self.name = name
            self.scheme = scheme
            self.width = width
            output = URL(fileURLWithPath: rest[3])
            sample = URL(fileURLWithPath: rest[4])
        }
    }

    /// Says why and ends the program with a failure status.
    static func fail(_ words: String) -> Never {
        FileHandle.standardError.write(Data((words + "\n").utf8))
        exit(1)
    }

    /// Draws the request's state to its output file and ends the program.
    static func run(_ request: Request) -> Never {
        if FileManager.default.fileExists(atPath: request.output.path) {
            fail("insights preview: the output file exists and is not overwritten")
        }

        var sample: JSONValue?
        if request.name != .empty {
            guard let data = try? Data(contentsOf: request.sample), let value = try? JSONValue.parse(data) else {
                fail("insights preview: the sample could not be read")
            }
            sample = value
        }

        let clock = InsightsClock(now: sample?["now"]?.int ?? 0, zone: .gmt)
        let sources = sourceRecords(sample)

        // The board for a reply of cards. The preview reads no daemon, so no read of
        // cards has failed.
        func makeBoard(cards: JSONValue?) -> InsightsBoard {
            InsightsRule.board(
                sessions: sample.map(sessions) ?? [],
                heads: sample?["heads"].map { InsightsFeedReader.heads($0).heads } ?? [],
                rows: cards.map { InsightsFeedReader.cards($0).rows } ?? [],
                failedReads: [],
                clock: clock
            )
        }
        var board = makeBoard(cards: sample?["cards"])

        // Each state is reached by the same pure function the page uses.
        var state = InsightsPageState()
        func apply(_ action: InsightsAction) {
            state = InsightsPage.reduce(state, action, board: board).state
        }
        switch request.name {
        case .feed, .empty, .catchingUp:
            break
        case .openNow:
            apply(.setOpenNow(true))
        case .cardOpen:
            if let ref = cardToOpen(board, sources: sources) { apply(.toggleCard(ref)) }
        case .marked:
            // The press is made on the board the page had. The host then puts the saved
            // mark into the data, which is read again through the real reader, and
            // answers on the board that data makes.
            if let ref = firstUseful(board) {
                apply(.mark(ref, .noise))
                if let reply = sample?["cards"] {
                    board = makeBoard(cards: settingMark(reply, word: "noise", on: ref))
                }
                apply(.markAnswered(ref, .saved))
            }
        case .saving:
            // The same press with no answer, on an open card, so that the buttons show disabled.
            if let ref = firstUseful(board) {
                apply(.pressLine(.card(ref)))
                apply(.mark(ref, .noise))
            }
        case .saveFailed:
            if let ref = firstUseful(board) {
                apply(.pressLine(.card(ref)))
                apply(.mark(ref, .noise))
                apply(.markAnswered(ref, .failed))
            }
        case .filtered:
            apply(.filter(InsightSessionID("s-budget")))
        case .confirm:
            apply(.askToConfirm)
        case .otherOpen:
            if let session = board.stripRows(state).first?.id { apply(.toggleOther(session)) }
        case .expanded:
            if let session = board.columnCards(state).first?.id { apply(.expand(session)) }
        case .sessionTab, .sessionTabOpen, .thread, .window, .windowOpen, .updateRow, .turnOn, .turnOnDone, .deleteConfirm:
            break
        }

        if [.window, .windowOpen, .updateRow, .turnOn, .turnOnDone].contains(request.name) {
            let picture = windowPicture(request, sample: sample, clock: clock, sources: sources)
            guard let png = render(picture, width: request.width, scheme: request.scheme) else {
                fail("insights preview: the picture could not be drawn")
            }
            do { try png.write(to: request.output, options: .withoutOverwriting) } catch {
                fail("insights preview: the picture could not be written, and no file is overwritten")
            }
            exit(0)
        }

        if [.sessionTab, .sessionTabOpen, .thread, .deleteConfirm].contains(request.name) {
            let picture = sessionPicture(request, sample: sample, clock: clock, sources: sources)
            guard let png = render(picture, width: request.width, scheme: request.scheme) else {
                fail("insights preview: the picture could not be drawn")
            }
            do { try png.write(to: request.output, options: .withoutOverwriting) } catch {
                fail("insights preview: the picture could not be written, and no file is overwritten")
            }
            exit(0)
        }

        let picture = framed(request, board: board, clock: clock, sources: sources, state: state)
        guard let png = render(picture, width: request.width, scheme: request.scheme) else {
            fail("insights preview: the picture could not be drawn")
        }
        do {
            try png.write(to: request.output, options: .withoutOverwriting)
        } catch {
            fail("insights preview: the picture could not be written, and no file is overwritten")
        }
        exit(0)
    }

    // MARK: What is drawn

    /// The page under a plain header that says the data is made up. The product view
    /// never says this. The confirmation's own view stands in for its sheet, and shows
    /// the list the reducer fixed.
    private static func framed(
        _ request: Request, board: InsightsBoard, clock: InsightsClock, sources: [InsightCardRef: InsightsSourceReading],
        state: InsightsPageState
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Preview: made-up data")
                .font(.system(size: 12, weight: .semibold))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.3))
            if request.name == .confirm {
                InsightsConfirmView(marking: state.confirmation ?? board.marking, confirm: {}, cancel: {})
                Text("Preview: nothing was saved")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(8)
            } else {
                InsightsView(
                    board: board, clock: clock, sources: sources, initial: state, layout: .fullHeight, markingAll: request.name == .catchingUp,
                    send: { _ in }
                )
            }
        }
        .frame(width: CGFloat(request.width))
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, request.scheme == .dark ? .dark : .light)
    }

    /// One session's tab or thread, for the first session the sample lists, at the width asked for.
    private static func sessionPicture(
        _ request: Request, sample: JSONValue?, clock: InsightsClock, sources: [InsightCardRef: InsightsSourceReading]
    ) -> some View {
        let known = sample.map(sessions) ?? []
        let heads = sample?["heads"].map { InsightsFeedReader.heads($0).heads } ?? []
        let rows = sample?["cards"].map { InsightsFeedReader.cards($0).rows } ?? []
        let session = known[0]
        let page = SessionInsightsPage.make(
            session: session, head: heads.first { $0.session == session.session },
            row: rows.first { $0.session == session.session }, readFailed: false, clock: clock
        )
        var initial = InsightsPageState()
        if request.name == .sessionTabOpen {
            let first = sources.keys.first { $0.session == session.session }?.id ?? page.groups.first?.cards.first?.ref.id ?? ""
            initial = InsightsPage.reduce(initial, .toggleCard(InsightCardRef(session: session.session, id: first)), board: page.board).state
        }
        return VStack(alignment: .leading, spacing: 0) {
            Text("Preview: made-up data")
                .font(.system(size: 12, weight: .semibold))
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.yellow.opacity(0.3))
            Group {
                if request.name == .thread {
                    SessionInsightsThread(page: page, clock: clock, saveMark: nil)
                } else if request.name == .deleteConfirm {
                    // A sheet is not drawn off-screen, so its own view stands in for it, beside the tab it covers.
                    VStack(alignment: .leading, spacing: 12) {
                        DeleteInsightsConfirmView(confirm: {}, cancel: {})
                            .surface(fill: Theme.tint, radius: Theme.radius)
                        Text("Preview: nothing was deleted").font(Theme.caption)
                    }
                } else {
                    SessionInsightsView(
                        page: page, clock: clock, sources: sources, initial: initial,
                        menu: SessionInsightsMenu(turnOff: { nil }, deleteInsights: { nil })
                    )
                }
            }
            .padding(14)
        }
        .frame(width: CGFloat(request.width))
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, request.scheme == .dark ? .dark : .light)
    }

    /// The session window as the person sees it: the sidebar of sessions, the transcript column (drawn as
    /// grey bars, since the preview reads no transcript), and the panel with its tab bar and the real tab.
    /// Only the Insights views are the product's own; the sidebar and transcript are stand-ins. The same
    /// function draws an Updates row with its count of new cards, from the product's badge view.
    private static func windowPicture(
        _ request: Request, sample: JSONValue?, clock: InsightsClock, sources: [InsightCardRef: InsightsSourceReading]
    ) -> some View {
        let known = sample.map(sessions) ?? []
        let heads = sample?["heads"].map { InsightsFeedReader.heads($0).heads } ?? []
        let rows = sample?["cards"].map { InsightsFeedReader.cards($0).rows } ?? []

        // The turn-on picture is of a session with no head and no row, which is not read yet.
        let isUnread = request.name == .turnOn || request.name == .turnOnDone
        let session = isUnread ? known[known.count - 1] : known[0]
        let page = SessionInsightsPage.make(
            session: session, head: isUnread ? nil : heads.first { $0.session == session.session },
            row: isUnread ? nil : rows.first { $0.session == session.session }, readFailed: false, clock: clock
        )
        var initial = InsightsPageState()
        if request.name == .windowOpen {
            let first = sources.keys.first { $0.session == session.session }?.id ?? page.groups.first?.cards.first?.ref.id ?? ""
            initial = InsightsPage.reduce(initial, .toggleCard(InsightCardRef(session: session.session, id: first)), board: page.board).state
        }
        let newCounts = InboxInsights.newCards(heads: heads, rows: rows)

        return Group {
            if request.name == .updateRow {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(known.prefix(4), id: \.session) { one in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: one.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 6)
                            if let words = InboxInsights.words(newCounts[one.session.rawValue]) { NewCardsBadge(words: words) }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .surface(fill: Theme.tint, radius: Theme.radius)
                    }
                    Text("Preview: made-up data, a stand-in for the Updates list").font(Theme.caption)
                }
                .padding(14)
                .frame(width: CGFloat(request.width))
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Sessions").font(Theme.caption).foregroundStyle(.secondary)
                        ForEach(known, id: \.session) { one in
                            Text(verbatim: one.name)
                                .font(.system(size: 13, weight: one.session == session.session ? .semibold : .regular))
                        }
                        Spacer()
                        Text("Preview: made-up data").font(Theme.caption)
                    }
                    .padding(14)
                    .frame(width: 220, height: 860, alignment: .topLeading)
                    .background(Color(nsColor: .underPageBackgroundColor))
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: session.name).font(.system(size: 13, weight: .semibold))
                        Text("TRANSCRIPT").font(Theme.caption).foregroundStyle(.secondary)
                        ForEach(0..<12, id: \.self) { n in
                            RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.18))
                                .frame(width: CGFloat(200 + (n * 97) % 360), height: 10)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: 860, alignment: .topLeading)
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("", selection: .constant(InspectorTab.insights)) {
                            ForEach(InspectorTab.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                SessionInsightsView(
                                    page: page, clock: clock, sources: sources, initial: initial,
                                    menu: SessionInsightsMenu(turnOff: { nil }, deleteInsights: { nil })
                                )
                                if isUnread {
                                    TurnOnOfferView(
                                        phase: request.name == .turnOnDone ? .done : .offering(InsightsRecipient(
                                            json: [:], words: "OpenAI-compatible API at https://inference.example.invalid/v1, model glm-5.2, using the key named EXAMPLE_API_KEY."
                                        )),
                                        isBusy: false, ask: {}, approve: {}, dismiss: {}
                                    )
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(width: 440, height: 860, alignment: .topLeading)
                }
                .frame(width: CGFloat(request.width), height: 860)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .environment(\.colorScheme, request.scheme == .dark ? .dark : .light)
    }

    /// Draws a view at a width, at the height it needs, and returns it as a PNG.
    private static func render(_ root: some View, width: Int, scheme: Scheme) -> Data? {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize.height
        guard fitting.isFinite, fitting > 0 else { return nil }
        host.frame = NSRect(x: 0, y: 0, width: CGFloat(width), height: min(fitting.rounded(.up), 20_000))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// Every card on the page, in the order the page draws them.
    private static func everyCard(_ board: InsightsBoard) -> [InsightsCardModel] {
        board.cards.flatMap { $0.groups + ($0.fold?.groups ?? []) }.flatMap(\.cards)
    }

    /// The card `card-open` opens: the first one the sample has records for, else
    /// the first card there is.
    private static func cardToOpen(_ board: InsightsBoard, sources: [InsightCardRef: InsightsSourceReading]) -> InsightCardRef? {
        let all = everyCard(board).map(\.ref)
        return all.first { sources[$0] != nil } ?? all.first
    }

    /// The first card, in the sample's order, that is marked Useful. `marked` replaces
    /// that mark with Noise through the reducer.
    private static func firstUseful(_ board: InsightsBoard) -> InsightCardRef? {
        everyCard(board).first { $0.storedMark == .useful }?.ref
    }

    /// The reply of cards with one card's `my_mark` set to a word, as the daemon's
    /// reply holds it after a save. It is read again by `InsightsFeedReader.cards`, so
    /// the data the board takes is decoded, and not built by hand.
    private static func settingMark(_ reply: JSONValue, word: String, on ref: InsightCardRef) -> JSONValue {
        guard case .object(var top) = reply, case .array(let rows)? = top["rows"] else { return reply }
        top["rows"] = .array(rows.map { row in
            guard row["session"]?.string == ref.session.rawValue, case .object(var fields) = row,
                  case .array(let cards)? = fields["cards"]
            else { return row }
            fields["cards"] = .array(cards.map { card in
                guard card["id"]?.string == ref.id, case .object(var own) = card else { return card }
                own["my_mark"] = .string(word)
                return .object(own)
            })
            return .object(fields)
        })
        return .object(top)
    }

    // MARK: The sample's stand-ins for what the app reads elsewhere

    /// The sessions the app lists and what it knows about each: the sample's
    /// `sessions` joined to its `needs`. In the app this comes from the activity and
    /// attention reads, and the product code never decodes `needs`.
    private static func sessions(_ sample: JSONValue) -> [InsightsSession] {
        var needsOf: [String: JSONValue] = [:]
        for item in sample["needs"]?.array ?? [] {
            if let id = item["session"]?.string { needsOf[id] = item }
        }
        return (sample["sessions"]?.array ?? []).compactMap { item -> InsightsSession? in
            guard let id = item["session"]?.string else { return nil }
            let need = needsOf[id]
            let asks = (need?["asks"]?.array ?? []).compactMap { ask -> InsightsAsk? in
                guard let askID = ask["id"]?.string, let head = ask["head"]?.string else { return nil }
                return InsightsAsk(
                    id: askID, at: ask["at"]?.int, head: head,
                    options: (ask["options"]?.array ?? []).compactMap(\.string), recommended: ask["recommended"]?.string
                )
            }
            return InsightsSession(
                session: InsightSessionID(id), name: item["name"]?.string ?? "", workspace: item["workspace"]?.string ?? "",
                run: run(need?["state"]?.string), runAt: need?["state_at"]?.int,
                needs: need?["needs"]?.string == "checked" ? .checked : .notChecked,
                asks: asks, approvals: max(0, need?["approvals"]?.int ?? 0), stuck: max(0, need?["stuck"]?.int ?? 0)
            )
        }
    }

    private static func run(_ word: String?) -> InsightsRun {
        switch word ?? "" {
        case "running": return .running
        case "idle": return .idle
        case "stopped": return .stopped
        case "saved": return .saved
        default: return .unknown
        }
    }

    /// The records the sample holds for cards, by card.
    private static func sourceRecords(_ sample: JSONValue?) -> [InsightCardRef: InsightsSourceReading] {
        var found: [InsightCardRef: InsightsSourceReading] = [:]
        for item in sample?["sources"]?.array ?? [] {
            guard let session = item["session"]?.string, let id = item["id"]?.string else { continue }
            // A sample entry with `refused` stands for a daemon that refused the read, in its words.
            found[InsightCardRef(session: InsightSessionID(session), id: id)] = item["refused"]?.string.map { .refused($0) }
                ?? .read(InsightsFeedReader.sourceRecords(item["records"]))
        }
        return found
    }
}
#endif
