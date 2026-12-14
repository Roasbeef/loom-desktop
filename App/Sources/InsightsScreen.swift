import LoomCore
import LoomKit
import LoomShell
import MissionKit
import SwiftUI

// The Agent feed destination: the Insights page connected to the daemons. The page
// itself is `InsightsView`, which draws a board and runs the reducer. What to read, when,
// and what to keep of an answer is `LoomCore.InsightsFeed`, run by `LoomShell.InsightsHost`.
// This view reports the page and the connected daemons to the host, and draws what the
// host's feed holds.
//
// When it reads is the core's rule, not this view's: on open and when the daemons or their
// sessions change, on the toolbar's Refresh, after "Mark all caught up", and once a minute
// while the page is open, because the daemon pushes nothing and rebuilds each session's
// copy on its own schedule. Reads to one daemon are 400 ms apart, far under the
// credential's 12 reads in 4 seconds. Leaving the page closes the feed, which stops them.
//
// What it says. A daemon with the flag off answers `unavailable`, and the page then
// says Insights are off and shows no error. A first read that fails says why and offers
// a retry. A read that ends early keeps the cards it has and adds one quiet line.

struct InsightsScreen: View {
    @Environment(AppModel.self) private var app
    private var host: InsightsHost { app.insights }

    /// Whether "Open now" is on, kept across launches. The page's reducer owns the live
    /// value, and this is where its changes are remembered.
    @AppStorage("insightsOpenNow") private var remembersOpenNow = false

    var body: some View {
        content
            .navigationTitle("Agent feed")
            .toolbar {
                ToolbarItem {
                    Button {
                        host.refresh()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(host.feed.phase == .loading)
                    .help("Read the Agent feed again")
                }
            }
            .task(id: sourceKey) {
                await host.sync(sources)
                host.open()
            }
            .onDisappear { host.close() }
    }

    /// The connected daemons and the conversations each holds. A project's router and tickets are
    /// not conversations, so the daemon is not asked for them.
    private var sources: [InsightsHost.Source] {
        app.daemons.compactMap { daemon in
            guard daemon.state == .connected, let control = daemon.control else { return nil }
            return InsightsHost.Source(id: daemon.id, control: control, sessions: daemon.sessions.filter { $0.standing == nil }.map(\.id))
        }
    }

    /// Changes when a daemon connects or drops or its sessions change, which is when the host is told again.
    private var sourceKey: [String] {
        app.daemons.filter { $0.state == .connected }.map { $0.id + ":" + String($0.sessions.map(\.id).hashValue) }
    }

    @ViewBuilder
    private var content: some View {
        switch host.feed.phase {
        case .closed, .waiting:
            VStack(spacing: 8) {
                ProgressView()
                Text("Waiting for a daemon").font(Theme.body).foregroundStyle(InsightsText.quiet)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading where !hasData:
            VStack(spacing: 8) {
                ProgressView()
                Text("Reading the Agent feed").font(Theme.body).foregroundStyle(InsightsText.quiet)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            message("No sessions yet", "The Agent feed fills in once a connected daemon holds a session.")
        case .off:
            message("Insights are off", "This daemon does not serve Insights. The Agent feed fills in once it does.")
        case .failed(let words):
            VStack(spacing: 10) {
                message("The Agent feed could not be read", words)
                Button("Try again") { host.refresh() }
            }
        case .loading, .loaded:
            page
        }
    }

    private var hasData: Bool { !host.feed.heads.isEmpty || !host.feed.rows.isEmpty }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(Theme.label)
            Text(verbatim: detail).font(Theme.body).foregroundStyle(InsightsText.quiet).multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var page: some View {
        let clock = InsightsClock(now: Int(Date().timeIntervalSince1970 * 1000))
        let board = InsightsRule.board(
            sessions: InsightsSessions.build(records: app.sessions, activity: app.activity, feed: app.attentionRows, saved: saved),
            heads: host.feed.heads, rows: host.feed.rows, failedReads: host.feed.failedReads, clock: clock
        )
        return VStack(alignment: .leading, spacing: 0) {
            if let note = host.feed.note {
                Text(verbatim: note)
                    .font(Theme.caption)
                    .foregroundStyle(InsightsText.quiet)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }
            InsightsView(
                board: board, clock: clock, initial: InsightsPageState(showsOpenNow: remembersOpenNow),
                saveMark: { await save($0) },
                send: { handle($0) }
            )
        }
    }

    /// The catalogue's counts for saved sessions, across daemons. A daemon whose read
    /// has not answered adds none, and its saved sessions are then "not checked".
    private var saved: SavedReading {
        var rows: [String: SavedAttention] = [:]
        var anyRead = false
        for daemon in app.daemons {
            guard case .read(let read) = daemon.savedReading else { continue }
            anyRead = true
            rows.merge(read) { _, new in new }
        }
        return anyRead ? .read(rows) : .unchecked
    }

    /// What the page asks of the app. Marks never arrive here: the page saves them itself.
    private func handle(_ event: InsightsEvent) {
        switch event {
        case .openNowChanged(let isOn):
            remembersOpenNow = isOn
        case .markAllCaughtUp(let requests):
            host.catchUp(requests.map { InsightCaughtUpEntry(session: $0.session, markTo: $0.markTo, view: $0.view) })
        case .open(.session(let session)):
            app.destination = .session(session.rawValue)
        case .open(.ask(let session, let id)):
            app.openInbox(.ask(session: session.rawValue, id: id))
        case .cardMark:
            break
        }
    }

    /// Sends one card's mark. It is saved only once the daemon said so.
    private func save(_ mark: InsightsCardMark) async -> InsightsMarkAnswer {
        let kind: InsightMarkKind?
        switch mark.change {
        case .set(let chosen): kind = chosen
        case .clear: kind = nil
        }
        let press = InsightsFeed.MarkPress(session: mark.session, card: mark.card, view: mark.view, kind: kind)
        return await host.mark(press) == .saved ? .saved : .failed
    }
}
