import LoomCore
import LoomKit
import LoomShell
import MissionKit
import SwiftUI

// The Insights tab of the session panel, connected to the daemon. What the tab shows is
// `SessionInsightsPage` and `SessionInsightsView` draws it; what is read and when is
// `LoomCore.InsightsFeed`, run for this one session by the inspector's `InsightsHost`. This view
// reads the host's feed, builds the page, and carries the tab's three presses to the daemon:
// a mark on a card, "Mark caught up", and the two commands of the menu.

extension InspectorTab {
    /// The symbol drawn when the panel is too narrow for titled segments.
    var symbol: String {
        switch self {
        case .insights: return "text.append"
        case .changes: return "plusminus"
        case .agents: return "person.2"
        case .trace: return "curlybraces"
        case .details: return "info.circle"
        }
    }
}

extension AppModel {
    /// The catalogue's counts for saved sessions, across daemons. A daemon whose read has not
    /// answered adds none, and its saved sessions are then "not checked".
    var savedAttention: SavedReading {
        var rows: [String: SavedAttention] = [:]
        var anyRead = false
        for daemon in daemons {
            guard case .read(let read) = daemon.savedReading else { continue }
            anyRead = true
            rows.merge(read) { _, new in new }
        }
        return anyRead ? .read(rows) : .unchecked
    }

    /// What the Insights views need of one session: the session as the app knows it, with the
    /// asks, approvals and stuck strands Loom's own records name.
    func insightsSession(_ record: SessionRecord) -> InsightsSession {
        InsightsSessions.build(records: [record], activity: activity, feed: attentionRows, saved: savedAttention).first
            ?? InsightsSession(
                session: InsightSessionID(record.id), name: record.name, workspace: record.workspaceName, run: .unknown, runAt: nil,
                needs: .notChecked, asks: [], approvals: 0, stuck: 0
            )
    }
}

extension AppModel {
    /// The connected daemons and the conversations each holds, for an `InsightsHost`. A
    /// project's router and tickets are not conversations, so the daemon is not asked for them.
    var insightSources: [InsightsHost.Source] {
        daemons.compactMap { daemon in
            guard daemon.state == .connected, let control = daemon.control else { return nil }
            return InsightsHost.Source(id: daemon.id, control: control, sessions: daemon.sessions.filter { $0.standing == nil }.map(\.id))
        }
    }

    /// Changes when a daemon connects or drops or its sessions change, which is when a host is told again.
    var insightSourceKey: [String] {
        daemons.filter { $0.state == .connected }.map { $0.id + ":" + String($0.sessions.map(\.id).hashValue) }
    }

    /// One session's page, from what a host's feed read for it.
    func insightsPage(for record: SessionRecord, in host: InsightsHost, clock: InsightsClock) -> SessionInsightsPage {
        let id = InsightSessionID(record.id)
        return SessionInsightsPage.make(
            session: insightsSession(record), head: host.feed.heads.first { $0.session == id },
            row: host.feed.rows.first { $0.session == id }, readFailed: host.feed.failedReads.contains(id), clock: clock
        )
    }

    /// The new cards of each session, by id, which the inbox shows and never counts as a need.
    var insightsNewCards: [String: Int] { InboxInsights.newCards(inboxInsights.feed.heads) }
}

/// Sends one card's mark through a host. It is saved only once the daemon said so.
@MainActor
func saveInsightsMark(_ mark: InsightsCardMark, through host: InsightsHost) async -> InsightsMarkAnswer {
    let kind: InsightMarkKind?
    switch mark.change {
    case .set(let chosen): kind = chosen
    case .clear: kind = nil
    }
    let press = InsightsFeed.MarkPress(session: mark.session, card: mark.card, view: mark.view, kind: kind)
    return await host.mark(press) == .saved ? .saved : .failed
}

struct SessionInsightsPane: View {
    @Environment(AppModel.self) private var model
    let record: SessionRecord
    let host: InsightsHost
    let control: ControlClient?

    var body: some View {
        switch host.feed.phase {
        case .closed, .waiting, .empty:
            message("Waiting for the daemon", "Insights are read once it is connected.")
        case .loading where !hasData:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        case .off:
            message("Insights are off", "This daemon does not serve Insights.")
        case .failed(let words):
            VStack(alignment: .leading, spacing: 8) {
                message("Insights could not be read", words)
                Button("Try again") { host.refresh() }
            }
        case .loading, .loaded:
            tab
        }
    }

    private var hasData: Bool { !host.feed.heads.isEmpty || !host.feed.rows.isEmpty }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.label)
            Text(verbatim: detail).font(Theme.body).foregroundStyle(InsightsText.quiet)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tab: some View {
        let id = InsightSessionID(record.id)
        let clock = InsightsClock(now: Int(Date().timeIntervalSince1970 * 1000))
        let page = model.insightsPage(for: record, in: host, clock: clock)
        return VStack(alignment: .leading, spacing: 8) {
            if let note = host.feed.note {
                Text(verbatim: note).font(Theme.caption).foregroundStyle(InsightsText.quiet)
            }
            SessionInsightsView(
                page: page, clock: clock, menu: control == nil ? nil : menu(id),
                saveMark: { await save($0) },
                catchUp: { host.catchUp([InsightCaughtUpEntry(session: $0.session, markTo: $0.markTo, view: $0.view)]) },
                open: { handle($0) }
            )
        }
    }

    private func handle(_ target: InsightsOpen) {
        switch target {
        case .session(let session): model.destination = .session(session.rawValue)
        case .ask(let session, let id): model.openInbox(.ask(session: session.rawValue, id: id))
        }
    }

    private func save(_ mark: InsightsCardMark) async -> InsightsMarkAnswer {
        await saveInsightsMark(mark, through: host)
    }

    /// The menu's two commands. Either one is followed by a read, so the tab shows what the daemon holds now.
    private func menu(_ id: InsightSessionID) -> SessionInsightsMenu {
        SessionInsightsMenu(
            turnOff: {
                guard let control else { return nil }
                do {
                    try await control.switchInsightsOff(session: id)
                    host.refresh()
                    return nil
                } catch {
                    return InsightsError(error).errorDescription ?? "Insights could not be turned off."
                }
            },
            deleteInsights: {
                guard let control else { return nil }
                do {
                    try await control.deleteInsights(session: id)
                    host.refresh()
                    return nil
                } catch {
                    // The daemon answers an unknown command as "off", and it has no delete yet.
                    if InsightsError(error).refusal == .off { return "This daemon cannot delete insights yet." }
                    return InsightsError(error).errorDescription ?? "Insights could not be deleted."
                }
            }
        )
    }
}
