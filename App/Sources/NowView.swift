import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// Now: every piece of work in one list, beside the one that is open.
//
// What the list holds and in which order is `MissionKit.WorkRule`. What is open, what opens
// next and which bands are folded is `LoomCore.WorkBoard`, and what is new is
// `LoomCore.Visits`. These views draw those values and hand a person's acts back as events.
//
// ## Flow
//
// `NowView` lays the two sides out. `NowList` is the headline, the search, the bands and, under
// them, the composer that reaches every project (`NowComposer.swift`). `NowPane` draws the open
// row: the same `ThreadPane` a thread's own window draws, so an approval is decided beside its
// evidence wherever it is met.

struct NowView: View {
    @Environment(AppModel.self) private var model
    /// A draft for each thread, so a message half written survives a move down the list.
    @State private var drafts: [String: String] = [:]

    private var watcher: UpdateWatcher { model.updateWatcher }

    /// The sessions whose briefs the board of cards reads. Nothing is read while it is closed.
    private var watched: [String] {
        isWatching ? UpdateWatch.targets(rows: model.board.rows, excluding: watcher.paneSession) : []
    }

    private var isWatching: Bool { model.inboxWatching }

    var body: some View {
        // Ages are counted from the time the list was drawn, so it redraws each half minute
        // even when nothing the daemons say has changed.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = Int(context.date.timeIntervalSince1970 * 1000)
            HSplitView {
                NowList(now: now)
                    .frame(minWidth: InboxPaneWidth.listMinimum, idealWidth: InboxPaneWidth.listIdeal, maxWidth: InboxPaneWidth.listMaximum)
                    #if DEBUG
                    .onGeometryChange(for: Int.self) { Int($0.size.width) } action: { model.debugNowListWidth = $0 }
                    #endif
                pane(now: now)
                    .frame(minWidth: InboxPaneWidth.paneMinimum, idealWidth: InboxPaneWidth.paneIdeal, maxWidth: .infinity, maxHeight: .infinity)
                    #if DEBUG
                    .onGeometryChange(for: Int.self) { Int($0.size.width) } action: { model.debugInboxPaneWidth = $0 }
                    #endif
            }
        }
        .navigationTitle("Now")
        .navigationSubtitle(model.board.subtitle)
        .onAppear { model.startReadingInboxInsights() }
        .task(id: model.insightSourceKey) { await model.syncInboxInsights() }
        .onDisappear { model.stopReadingInboxInsights() }
        .task(id: watched) { await watcher.run(model: model, targets: watched) }
        .toolbar {
            ToolbarItem {
                Toggle(isOn: Binding(get: { model.inboxWatching }, set: { model.inboxWatching = $0 })) {
                    Label("Watch all", systemImage: "square.grid.2x2")
                }
                .toggleStyle(.button)
                .help("Watch every working session as a board of live cards")
                .accessibilityIdentifier("watch-all")
            }
        }
        .focusedSceneValue(\.inboxContext, openContext)
    }

    /// What the Thread menu acts on while this view is in the focused window: the open thread,
    /// and whether the list has one before and after it.
    private var openContext: InboxCommandContext {
        let row = model.work.opening.isResolved ? nil : model.work.openRow?.thread
        return model.commandContext(for: row, neighbors: InboxCommands.neighbors(of: model.work.opening.selection, in: model.work.drawn))
    }

    private func pane(now: Int) -> some View {
        VStack(spacing: 0) {
            Group {
                if isWatching {
                    UpdateBoardView(rows: model.board.rows, watcher: watcher, now: now)
                } else {
                    NowPane(drafts: $drafts)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let next = nextRow { NextBar(row: next) }
        }
    }

    private var nextRow: WorkRow? {
        model.work.next.flatMap { subject in model.work.rows.first { $0.subject == subject } }
    }
}

/// The widths of Now's two sides. The window is at least 880 pt wide and the
/// sidebar may be dragged to 380 pt, which leaves the detail column 500 pt. The two
/// minimums sum to that, so nothing clips even then: the pane keeps the width it can
/// be read at, and the list gives way down to a width that still shows a name.
enum InboxPaneWidth {
    static let listMinimum: CGFloat = 160
    static let listIdeal: CGFloat = 380
    static let listMaximum: CGFloat = 560
    /// The least the pane is ever given, at the window's smallest size.
    static let paneMinimum: CGFloat = 340
    /// The width at which the pane reads comfortably.
    static let paneIdeal: CGFloat = 520
}

// MARK: The list

private struct NowList: View {
    @Environment(AppModel.self) private var model
    let now: Int
    @FocusState private var isFocused: Bool

    private var machines: [AttentionItem] { model.attention.filter { $0.kind == .machine } }

    private var openKey: String {
        guard case .thread(let subject)? = model.work.opening.selection,
              model.work.drawn.contains(.thread(subject)) else { return "" }
        return subject.key
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            rows
            NowComposer()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(Theme.title).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("now-headline")
                Text(subline).font(Theme.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("now-subline")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                    TextField("Search all work", text: Binding(get: { model.work.query }, set: { model.act(.search($0)) }))
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Search all work")
                    if !model.work.query.isEmpty {
                        Button { model.act(.search("")) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                            .accessibilityLabel("Clear the search")
                    }
                }
                .font(Theme.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .surface(radius: Theme.radiusInner)
                Menu {
                    Picker("Show", selection: Binding(get: { model.work.filter }, set: { model.act(.filter($0)) })) {
                        ForEach(WorkFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 4) {
                        Text(model.work.filter.rawValue)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    // A menu drawn as a button takes its name from its label and from nothing outside it.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Show \(model.work.filter.rawValue)")
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.quiet)
                .fixedSize()
                .controlSize(.small)
                .help("Show one kind of work")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var headline: String {
        model.lastKnown.map { "Last known at \(ClockTime.local($0))" } ?? WorkRule.headline(model.board, rows: model.work.rows)
    }

    private var subline: String {
        model.lastKnown == nil
            ? WorkRule.subline(model.board, rows: model.work.rows)
            : "Loom is not answering. Trying again. Nothing can be decided until it does."
    }

    // MARK: Rows

    private var rows: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if model.work.hiddenWaiting > 0 { hidden }
                    ForEach(model.work.sections.filter { $0.band == .waiting }) { band($0) }
                    notes
                    machineRows
                    ForEach(model.work.sections.filter { $0.band != .waiting }) { band($0) }
                    elsewhere
                    if model.work.rows.isEmpty { empty } else if model.work.shown.isEmpty { noMatch }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { step(.next) }
            .onKeyPress(.upArrow) { step(.previous) }
            .onChange(of: openKey, initial: true) { _, key in
                if !key.isEmpty { reader.scrollTo(key) }
                #if DEBUG
                model.debugInboxHighlighted = key
                #endif
            }
        }
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("now-list")
        #if DEBUG
        .onChange(of: drawnBands, initial: true) { _, bands in model.debugInboxDrawn = bands }
        #endif
    }

    #if DEBUG
    private var drawnBands: [String] {
        model.work.sections.map { "\($0.band.title) \u{00B7} \($0.rows.count)" + (model.work.isUnfolded($0.band) ? "" : " folded") }
    }
    #endif

    private func step(_ step: InboxCommands.Step) -> KeyPress.Result {
        model.stepInbox(step)
        return .handled
    }

    @ViewBuilder
    private func band(_ section: WorkSection) -> some View {
        let isOpen = model.work.isUnfolded(section.band)
        BandHeading(section: section, isOpen: isOpen, since: model.visits.since)
        ForEach(model.work.drawnRows(of: section)) { row in
            NowRow(row: row, isOpen: openKey == row.id && !model.inboxWatching, now: now) {
                isFocused = true
                model.chooseInbox(.thread(row.subject))
            }
            .id(row.id)
        }
    }

    private var hidden: some View {
        note("\(model.work.hiddenWaiting) waiting on you \(model.work.hiddenWaiting == 1 ? "is" : "are") hidden here.", action: "Show All") {
            model.act(.search(""))
            model.act(.filter(.everything))
        }
    }

    @ViewBuilder
    private var notes: some View {
        let unlisted = WorkRule.unlisted(model.board, rows: model.work.rows)
        if unlisted > 0 {
            Text("\(unlisted) more \(unlisted == 1 ? "waits" : "wait") past what a daemon lists at once.")
                .font(Theme.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 12)
        }
    }

    @ViewBuilder
    private var machineRows: some View {
        let machines = machines
        if !machines.isEmpty {
            Heading(title: "Machines", count: machines.count)
            ForEach(machines) { item in
                Button {
                    isFocused = true
                    model.chooseInbox(.machine(item.id))
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        WorkGlyph(kind: .failure).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.agent).font(Theme.body).lineLimit(1)
                            Text(verbatim: item.title).font(Theme.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .rowSurface(isOpen: model.work.opening.selection == .machine(item.id))
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Sessions another orchestrator holds are not in the list, so a line says they exist and
    /// where to read them.
    @ViewBuilder
    private var elsewhere: some View {
        let count = model.elsewhere.reduce(0) { $0 + $1.sessions.count }
        if count > 0 {
            note("\(count) on other orchestrators.", action: "Machines") { model.destination = .machines }
        }
    }

    private func note(_ words: String, action: String, _ act: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(words).foregroundStyle(.secondary)
            Button(action, action: act).buttonStyle(.textLink)
        }
        .font(Theme.caption)
        .padding(.horizontal, 10)
        .padding(.top, 10)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No work yet").font(Theme.heading)
            Text("Start an agent, or make a project and ask it for work. Everything they do shows up here.")
                .font(Theme.body).foregroundStyle(.secondary)
            HStack {
                Button("New Agent") { model.isDispatching = true }.buttonStyle(.filled).keyboardShortcut(.defaultAction)
                if model.offersProjects { Button("New Project") { model.isCreatingProject = true }.buttonStyle(.quiet) }
            }
        }
        .padding(10)
        .padding(.top, 12)
    }

    private var noMatch: some View {
        Text("No work matches.").font(Theme.body).foregroundStyle(.secondary).padding(10).padding(.top, 8)
    }
}

extension WorkBand {
    var title: String {
        switch self {
        case .waiting: return "Waiting on you"
        case .fresh: return "New since you left"
        case .working: return "Working"
        case .earlier: return "Earlier"
        }
    }
}

private struct Heading: View {
    let title: String
    let count: Int
    var isAttention = false
    /// What the count leaves out, said next to it.
    var beside: String?
    /// Which way the chevron points, or nil for a heading that does not fold.
    var isOpen: Bool?
    var detail: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).fontWeight(.semibold)
                .foregroundStyle(isAttention ? AnyShapeStyle(Theme.attention) : AnyShapeStyle(.secondary))
            Text("\(count)").monospacedDigit().foregroundStyle(.tertiary)
            if let beside { Text("\u{00B7} \(beside)").foregroundStyle(.tertiary).lineLimit(1) }
            Spacer(minLength: 4)
            if let detail { Text(detail).foregroundStyle(.tertiary).lineLimit(1) }
            if let isOpen {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
        }
        .font(Theme.caption)
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .contentShape(.rect)
    }
}

/// A band's heading, which folds it. What waits never folds.
private struct BandHeading: View {
    @Environment(AppModel.self) private var model
    let section: WorkSection
    let isOpen: Bool
    let since: Int?

    var body: some View {
        if section.band == .waiting {
            Heading(
                title: section.band.title, count: section.needs, isAttention: true,
                beside: section.reviews > 0 ? "\(section.reviews) to review" : nil
            )
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
        } else {
            Button { model.act(.unfold(section.band, !isOpen)) } label: {
                Heading(
                    title: section.band.title, count: section.rows.count, isOpen: isOpen,
                    detail: section.band == .fresh ? since.map { "since \(ClockTime.local($0))" } : nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(section.band.title), \(section.rows.count)")
            .accessibilityHint(isOpen ? "Hides the rows" : "Shows the rows")
            .accessibilityAddTraits(.isHeader)
        }
    }
}

/// One piece of work: what it asks or what it is, then whose it is.
private struct NowRow: View {
    @Environment(AppModel.self) private var model
    let row: WorkRow
    let isOpen: Bool
    /// The time the ages were counted at, so the row redraws when it moves.
    let now: Int
    let open: () -> Void

    private var age: String? { row.atMs.map { Date(milliseconds: $0).compactAge } }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                WorkGlyph(kind: row.kind)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // A row's title is a person's or a model's words, so it is never markup.
                        Text(verbatim: row.title)
                            .font(Theme.body)
                            .fontWeight(model.work.isUnread(row) ? .semibold : .regular)
                            .lineLimit(row.isWaiting ? 2 : 1)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        if let age { Text(age).font(Theme.caption).monospacedDigit().foregroundStyle(.tertiary) }
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: row.detail).font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)

                        // New Insights cards are information. They are not a need and are never counted as one.
                        if let words = InboxInsights.words(model.insightsNewCards[row.thread.sessionID]) { NewCardsBadge(words: words) }
                        if let address = row.pullRequest { PullRequestLabel(address: address) }
                    }
                }
            }
            .rowSurface(isOpen: isOpen)
        }
        .buttonStyle(.plain)
        .inboxContextMenu(for: row.thread)
        .accessibilityLabel([row.kind.word, row.title, row.detail, age].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(model.work.isUnread(row) ? "Not read" : "")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityIdentifier(row.id)
    }
}

extension View {
    /// A row of a list: its padding, and its fill while it is open or under the pointer.
    fileprivate func rowSurface(isOpen: Bool) -> some View { modifier(RowSurface(isOpen: isOpen)) }
}

private struct RowSurface: ViewModifier {
    let isOpen: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isOpen ? Theme.selection : isHovering ? Theme.tintStrong : .clear, in: .rect(cornerRadius: Theme.radiusInner))
            .contentShape(.rect)
            .onHover { isHovering = $0 }
    }
}

// MARK: The pane

/// What the open row says. A row that was resolved while it was open stays, marked so, until
/// the person moves on.
private struct NowPane: View {
    @Environment(AppModel.self) private var model
    @Binding var drafts: [String: String]

    var body: some View {
        let opening = model.work.opening
        switch opening.selection {
        case .machine(let id)?:
            if let item = model.attention.first(where: { $0.id == id }) {
                ScrollView {
                    AttentionItemBody(item: item)
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(id)
            } else {
                ContentUnavailableView(
                    "This machine is no longer listed", systemImage: "checkmark.circle",
                    description: Text("It stays open until you pick another row.")
                )
            }
        case .thread?:
            if let row = model.work.openRow {
                thread(row).id(row.id)
            } else if let held = opening.held {
                ResolvedPane(row: held).id(held.id)
            } else {
                clear
            }
        case nil:
            clear
        }
    }

    @ViewBuilder
    private func thread(_ row: WorkRow) -> some View {
        switch row.kind {
        case .answer, .saved, .savedNeed: PlainPane(row: row)
        case .idle where !row.thread.isTicket: PlainPane(row: row)
        default:
            if isRouter(row), let project = row.project {
                PlainPane(row: row, project: project)
            } else {
                ThreadPane(
                    row: row.thread, items: model.paneItems(for: row.subject),
                    draft: Binding(get: { drafts[row.id] ?? "" }, set: { drafts[row.id] = $0 })
                )
            }
        }
    }

    private func isRouter(_ row: WorkRow) -> Bool {
        guard row.kind == .working, let project = row.project else { return false }
        return model.projectStates.first { $0.id == project }?.summary.routerSession == row.thread.sessionID
    }

    private var clear: some View {
        VStack(spacing: 6) {
            if model.board.needing == 0 {
                Text("Nothing needs you").font(Theme.heading)
                Text("You can stop here. You will hear if an agent stops for you.").foregroundStyle(.secondary)
            } else {
                Text("Pick something to read").font(Theme.heading)
            }
        }
        .font(Theme.body)
        .multilineTextAlignment(.center)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A session with nothing to decide in it: what it last said and the way to its own page. A
/// project's answer leads to the project, which is where the conversation is.
private struct PlainPane: View {
    @Environment(AppModel.self) private var model
    let row: WorkRow
    var project: String?

    private var owner: String? { project ?? (row.kind == .answer ? row.project : nil) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: row.title).font(Theme.title).textSelection(.enabled)
                    Text(row.kind.word).font(Theme.caption).foregroundStyle(.secondary)
                }
                if case .savedNeed = row.kind {
                    Text("This session is not running. Open it and resume it to answer.").font(Theme.body)
                }
                LastMessage(activity: model.activity[row.thread.sessionID], brief: nil, working: false)
                HStack {
                    if let owner {
                        Button("Open Project") { model.openProject(owner) }.keyboardShortcut(.return, modifiers: .command)
                    } else {
                        Button("Open Session") { model.destination = .session(row.thread.sessionID) }
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .buttonStyle(.quiet)
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What waits next, offered and not opened, because the pane never moves off something a
/// person is reading or writing, and an approval is only ever opened by them.
private struct NextBar: View {
    @Environment(AppModel.self) private var model
    let row: WorkRow

    var body: some View {
        HStack(spacing: 10) {
            WorkGlyph(kind: row.kind)
            Text(verbatim: "Next: \(row.title)").font(Theme.body).lineLimit(1)
            Spacer(minLength: 8)
            Button("Open It") { model.act(.openNext) }.buttonStyle(.quiet)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(Theme.tint)
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-next")
    }
}

/// The pane of a thread that was resolved while it was open. It names the thread and
/// says it no longer needs the owner, and offers the session. It draws none of the
/// thread's own words, which are agent text, and none of its controls, which would act
/// on a thread that has already been decided.
struct ResolvedPane: View {
    @Environment(AppModel.self) private var model
    let row: InboxRow
    var note = "Resolved. This thread no longer needs you. It stays open here until you pick another row."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.kind.chip).font(Theme.caption).foregroundStyle(.secondary)
            Text(verbatim: row.name).font(.title3.weight(.semibold)).textSelection(.enabled)
            if case .ticket(let project, let ticket) = row.subject {
                // The act's own result stays on screen, since the ticket left the list because of it.
                let key = ProjectSelection.ticket(project: project, ticket: ticket)
                Text(verbatim: model.ticketResults[key]?.words ?? "Resolved. This ticket no longer needs you.")
                    .font(Theme.body).foregroundStyle(.secondary)
                Button("Open in the Project") {
                    model.projectSelection = key
                    model.destination = .projects
                }
                .buttonStyle(.quiet)
            } else {
                Text(note)
                    .font(Theme.body)
                    .foregroundStyle(.secondary)
                Button("Open Session") { model.destination = .session(row.sessionID) }.buttonStyle(.quiet)
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Resolved thread")
    }
}

/// One item of `Mission.attention` in the pane: a pending approval with its live
/// card, a failed run's last words, or a sick machine.
struct AttentionItemBody: View {
    @Environment(AppModel.self) private var model
    let item: AttentionItem

    var body: some View {
        switch item.source {
        case .session(let sessionID, let escalation):
            if let escalation, let controller = model.controller(for: sessionID) {
                ApprovalCard(record: escalation, controller: controller)
            } else if !item.detail.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(Theme.label)
                    MarkdownView(source: item.detail)
                }
            }
        case .machine:
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).font(.title3.weight(.semibold))
                Text(item.detail).font(Theme.body).textSelection(.enabled)
                Button("Open Machines") { model.destination = .machines }
                    .buttonStyle(.quiet)
            }
        }
    }
}
