import LoomKit
import MissionKit
import SwiftUI

// The Agent feed destination: the Insights page connected to the daemons. The page
// itself is `InsightsView`, which draws a board and runs the reducer, and
// `InsightsFeedModel` holds what the daemons answered. This view decides when to read and
// what to say when there is nothing to draw.
//
// When it reads. On open, which is also when the set of connected daemons changes, on
// the toolbar's Refresh and after "Mark all caught up". Beside those, once a minute
// while the page is open. The daemon pushes nothing and rebuilds each session's copy on
// its own schedule, so a page left open would otherwise show cards that were replaced.
// A whole read costs `InsightsLoad.readGap` apart reads, one per 24 sessions for heads
// and one per 8 for cards, which is far under the credential's 12 reads in 4 seconds,
// and a minute is long enough that a page at rest never contends with an explicit read.
// The loop is a task of this view, so leaving the page ends it.
//
// What it says. A daemon with the flag off answers `unavailable`, and the page then
// says Insights are off and shows no error. A first read that fails says why and offers
// a retry. A read that ends early keeps the cards it has and adds one quiet line.

struct InsightsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var feed = InsightsFeedModel()

    /// Whether "Open now" is on, kept across launches. The page's reducer owns the live
    /// value, and this is where its changes are remembered.
    @AppStorage("insightsOpenNow") private var remembersOpenNow = false

    /// How long the page waits between quiet reads. See the header.
    private static let quietRefresh: Duration = .seconds(60)

    var body: some View {
        content
            .navigationTitle("Agent feed")
            .toolbar {
                ToolbarItem {
                    Button {
                        Task { await feed.reload(app) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(feed.phase == .loading)
                    .help("Read the Agent feed again")
                }
            }
            .task(id: connected) { await feed.reload(app) }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.quietRefresh)
                    guard !Task.isCancelled else { return }
                    await feed.reload(app)
                }
            }
    }

    /// The daemons that can be read, which changes when one connects or drops.
    private var connected: [String] {
        app.daemons.filter { $0.state == .connected }.map(\.id)
    }

    @ViewBuilder
    private var content: some View {
        switch feed.phase {
        case .waiting, .loading where !hasData:
            VStack(spacing: 8) {
                ProgressView()
                Text("Reading the Agent feed").font(Theme.body).foregroundStyle(InsightsText.quiet)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .off:
            message("Insights are off", "This daemon does not serve Insights. The Agent feed fills in once it does.")
        case .failed(let words):
            VStack(spacing: 10) {
                message("The Agent feed could not be read", words)
                Button("Try again") { Task { await feed.reload(app) } }
            }
        case .loading, .loaded:
            page
        }
    }

    private var hasData: Bool { !feed.heads.isEmpty || !feed.rows.isEmpty }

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
            heads: feed.heads, rows: feed.rows, failedReads: feed.failedReads, clock: clock
        )
        return VStack(alignment: .leading, spacing: 0) {
            if let note = feed.note {
                Text(verbatim: note)
                    .font(Theme.caption)
                    .foregroundStyle(InsightsText.quiet)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }
            InsightsView(
                board: board, clock: clock, initial: InsightsPageState(showsOpenNow: remembersOpenNow),
                saveMark: { await feed.save($0, app: app) },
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
            Task { await feed.catchUp(requests, app: app) }
        case .open(.session(let session)):
            app.destination = .session(session.rawValue)
        case .open(.ask(let session, let id)):
            app.openInbox(.ask(session: session.rawValue, id: id))
        case .cardMark:
            break
        }
    }
}
