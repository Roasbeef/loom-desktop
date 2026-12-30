import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// A project's page. The middle is the project's conversation: what its router has read and
// said, over a composer that asks the project for work or starts a session in it. The pane
// beside it holds the project's threads, grouped by whose move each is, and its context: its
// instructions, its router and its settings. A thread opens in the pane, over the list, so the
// conversation it came from stays on screen. It can take the whole page, as can its changes with
// the thread beside them. `LoomCore.ProjectWindow` holds which of these is drawn and where, and
// this file draws it. A document or a file is read over the page (`Viewer.swift`).
//
// The conversation is the daemon's own account of it (`ProjectTalkView`). A daemon that keeps
// none gives the router's transcript in its place, which is read here and not written to. Work
// reaches the router through `projects.post`, which records who asked for it.

struct ProjectPage: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    private var router: SessionRecord? {
        project.summary.routerSession.flatMap { id in model.sessions.first { $0.id == id } }
    }

    private var lane: String? { ProjectPlaces.lane(router: router, talk: model.projectTalks.talk(project.id).reading) }

    /// The shared file of this project that is read over the page.
    private var file: String? { model.viewer.file.flatMap { $0.project == project.id ? $0.name : nil } }

    var body: some View {
        @Bindable var model = model
        let ticket = model.projectWindow.ticket

        // A stack and not a group: a group hands its modifiers to whichever branch is drawn, so
        // the pane would be made again, and lose its state, at each change.
        ZStack {
            switch model.projectWindow.middle {
            case .conversation:
                ProjectChat(project: project)
            case .thread(let ticket):
                ProjectThread(project: project, ticketID: ticket).id(ticket)
            case .changes(let ticket):
                ThreadChangesPage(project: project, ticketID: ticket)
            }
        }
        .modifier(TicketReading(
            project: project.id, ticket: ticket, reader: ticket.map { model.reader(of: $0, in: project.id) }
        ))
        .task(id: lane) {
            if let lane { model.daemon(holding: lane)?.attach(lane) }
        }
        .onChange(of: model.talkSource(project.id), initial: true) {
            model.tellTalk(project.id, .show)
            model.tellShelf(project.id, .show)
        }
        .onChange(of: file, initial: true) { _, file in model.tellShelf(project.id, .open(file: file)) }
        .onDisappear {
            model.tellTalk(project.id, .hide)
            model.tellShelf(project.id, .hide)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(project.summary.name)
        .navigationSubtitle(ProjectPlaces.card(project, work: model.projectWork(project)).waiting)
        .inspector(isPresented: $model.showsProjectPane) {
            ProjectSidePane(project: project)
                // The pane does not give up width when the window narrows, so its opening width is
                // one the smallest window has room for beside the sidebar and the composer.
                .inspectorColumnWidth(min: 280, ideal: 290, max: 900)
        }
        .toolbar {
            ToolbarItem {
                Button { model.showsProjectPane.toggle() } label: {
                    Label("Project Pane", systemImage: "sidebar.trailing")
                }
                .help("Show the project's threads and context (\u{2325}\u{2318}I)")
            }
        }
        .accessibilityIdentifier("project-page/\(project.id)")
    }
}

// MARK: Conversation

/// A project's conversation with its composer, on its page or docked beside what is read.
struct ProjectChat: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    private var router: SessionRecord? {
        project.summary.routerSession.flatMap { id in model.sessions.first { $0.id == id } }
    }

    private var controller: SessionController? {
        router.flatMap { model.controller(for: $0.id) }.flatMap { $0.isAdopted && !$0.blocks.isEmpty ? $0 : nil }
    }

    var body: some View {
        ProjectConversation(
            project: project, controller: controller,
            middle: ProjectPlaces.middle(talk: model.projectTalks.talk(project.id).reading, router: router, hasWords: controller != nil)
        )
        .environment(\.viewerChat, .project(project.id))
    }
}

/// What the owner and the router said to each other, or what the project is for while that is
/// nothing, over the project's composer.
private struct ProjectConversation: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let controller: SessionController?
    let middle: ProjectMiddle
    @Environment(\.conversationPlace) private var place

    var body: some View {
        // A stack, for the same reason: the router's first words must not remake the composer.
        ZStack {
            switch middle {
            case .talk:
                ProjectTalkView(project: project)
            case .reading(let problem):
                if let problem {
                    Text(verbatim: problem).font(Theme.caption).foregroundStyle(Theme.failure)
                        .frame(maxWidth: 440, maxHeight: .infinity)
                        .accessibilityIdentifier("project-talk-problem")
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .transcript:
                if let controller { SessionTranscript(controller: controller, since: model.visits.since(project: project.id)) }
            case .welcome:
                welcome
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                ProjectDock(project: project)
                ProjectComposer(project: project.summary)
            }
                .frame(maxWidth: Theme.contentWidth)
                .padding(.horizontal, place == .page ? 20 : 12)
                .padding(.bottom, 16)
                .barWidthFloor()
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            ProjectMark(name: project.summary.name, size: 52)
            Text(verbatim: project.summary.name).font(Theme.title).multilineTextAlignment(.center)
            Text(verbatim: project.summary.about ?? FolderPicker.abbreviate(project.summary.workspace))
                .font(Theme.body).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
            Text("Ask for work and the project turns it into tickets, each with a worker of its own. Or start a session and work in it yourself.")
                .font(Theme.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)

            // A saved router holds the project's past conversation, so the page says where it is.
            if case .welcome(let saved?) = middle {
                HStack(spacing: 8) {
                    Text("The router is saved, with the earlier conversation in it.").foregroundStyle(.secondary)
                    Button("Open Router Session") { model.destination = .session(saved) }.buttonStyle(.textLink)
                }
                .font(Theme.caption)
            }
        }
        .frame(maxWidth: 440)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Dock

/// What a thread asks of the owner, over the project's composer, so that it is settled without
/// opening the thread. Which one is `ProjectThreadRule.docked`.
private struct ProjectDock: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    private var open: String? { if case .thread(let ticket) = model.projectWindow.pane { ticket } else { nil } }

    var body: some View {
        if let docked = ProjectThreadRule.docked(project.page, needing: Set(model.board.needingSessions), open: open) {
            DockedAsk(project: project, docked: docked).id(docked.ticket.id)
        }
    }
}

private struct DockedAsk: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let docked: ProjectThreadRule.Docked
    @State private var reader = TicketReader()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ThreadLink(project: project, ticket: docked.ticket.id)
                Spacer(minLength: 0)
                if docked.more > 0 {
                    Button("\(docked.more) more waiting") { model.arrange(.tab(.threads)) }.buttonStyle(.textLink).font(Theme.caption)
                }
            }
            .padding(.horizontal, 6)
            switch docked.ask {
            case .question(let question):
                DecisionCard(
                    heading: "The worker asks", text: question.text, options: question.options, isSending: reader.sending
                ) {
                    model.press(.answer(seq: question.seq), of: docked.ticket, in: project.id, reader: reader, answer: $0)
                } foot: {
                    HStack(spacing: 10) {
                        Button("View Thread") { model.open(.ticket(docked.ticket.id), in: project.id) }
                            .buttonStyle(.quiet).controlSize(.small)
                        if let result = model.ticketResults[.ticket(project: project.id, ticket: docked.ticket.id)], result.isRefusal {
                            Text(verbatim: result.words).font(Theme.caption).foregroundStyle(Theme.failure)
                        }
                    }
                }
            case .approval(let session):
                if let controller = model.controller(for: session), !controller.escalations.isEmpty {
                    WorkerApproval(session: session, controller: controller)
                } else {
                    // The worker waits on something other than an approval, or its lane is not open yet.
                    HStack(spacing: 10) {
                        Text("The worker waits for you.").font(Theme.body)
                        Spacer(minLength: 0)
                        Button("View Thread") { model.open(.ticket(docked.ticket.id), in: project.id) }
                            .buttonStyle(.quiet).controlSize(.small)
                    }
                    .padding(12)
                    .surface(fill: Theme.raised, radius: Theme.radiusFloating)
                }
            }
        }
        .task(id: docked.ticket.session) {
            // An approval is decided beside its evidence, which only a lane to its session brings.
            if case .approval(let session) = docked.ask { model.daemon(holding: session)?.attach(session) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-dock")
    }
}

// MARK: Side pane

private struct ProjectSidePane: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    var body: some View {
        VStack(spacing: 0) {
            switch model.projectWindow.pane {
            case .thread(let ticket):
                ProjectThread(project: project, ticketID: ticket).id(ticket)
            case .context:
                tabs(.context)
                ProjectContext(project: project)
            case .threads, .closed:
                tabs(.threads)
                ProjectThreadList(project: project)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .inked()
    }

    private func tabs(_ shown: ProjectWindow.Tab) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tab(.threads, "Threads", icon: "list.bullet.rectangle", isShown: shown == .threads)
                tab(.context, "Context", icon: "book", isShown: shown == .context)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            Hairline()
        }
    }

    private func tab(_ tab: ProjectWindow.Tab, _ title: String, icon: String, isShown: Bool) -> some View {
        let needing = tab == .threads ? ProjectPlaces.card(project, work: model.projectWork(project)).needing : 0
        let held = tab == .threads ? project.page.map { model.projectRulings.rulings(project.id).waiting(on: $0) } ?? 0 : 0
        return Button { model.arrange(.tab(tab)) } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).imageScale(.small)
                Text(title)
                if needing + held > 0 { NeedsBadge(count: needing + held) }
            }
            .font(Theme.body.weight(.medium))
            .foregroundStyle(isShown ? Theme.ink : Theme.inkSoft)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isShown ? Theme.tintStrong : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

/// The project's threads and sessions, grouped by whose move each is.
private struct ProjectThreadList: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    /// The groups whose fold a person changed from how it starts.
    @State private var turned: Set<ProjectWorkGroup> = []

    private var selected: ProjectWorkItem.Target? { model.projectWindow.ticket.map(ProjectWorkItem.Target.ticket) }

    private var query: Binding<String> {
        Binding(get: { model.projectWindow.query }, set: { model.arrange(.search($0)) })
    }

    /// A search looks in every group, so what it finds is never under a fold.
    private func isFolded(_ group: ProjectWorkGroup) -> Bool {
        query.wrappedValue.isEmpty && group.startsFolded != turned.contains(group)
    }

    var body: some View {
        let work = model.projectWork(project)
        let found = ProjectThreadRule.found(work, query: query.wrappedValue)
        let waits = project.page.map { model.projectRulings.rulings(project.id).waiting(on: $0) } ?? 0
        if work.isEmpty, waits == 0, project.page != nil {
            ContentUnavailableView {
                Label("No threads yet", systemImage: "bubble.left.and.text.bubble.right")
            } description: {
                Text("Ask the project for some work. Each piece gets a thread here, where you can follow it and reply.")
            }
            .frame(maxHeight: .infinity)
        } else {
            search
            if found.isEmpty, !work.isEmpty, waits == 0 {
                Text("No thread matches.").font(Theme.body).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(found)
            }
        }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
            TextField("Search threads", text: query).textFieldStyle(.plain).accessibilityLabel("Search threads")
            if !query.wrappedValue.isEmpty {
                Button { model.arrange(.search("")) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .font(Theme.body)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .surface(radius: 8)
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func list(_ found: [ProjectWorkSection]) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if query.wrappedValue.isEmpty {
                        ProjectWaiting(project: project)
                        ArtifactStrip(project: project)
                    }
                    ForEach(found) { section in
                        heading(section)
                        if !isFolded(section.group) {
                            ForEach(section.items) { item in
                                ProjectThreadRow(item: item, isSelected: item.target == selected) { model.open(item.target, in: project.id) }
                            }
                        }
                    }
                    notes.padding(.horizontal, 10).padding(.top, 10)
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
        }
    }

    private func heading(_ section: ProjectWorkSection) -> some View {
        Button { turned.formSymmetricDifference([section.group]) } label: {
            HStack(spacing: 5) {
                Text("\(section.group.title) \u{00B7} \(section.items.count)").fontWeight(.medium).monospacedDigit()
                    .foregroundStyle(section.group == .needsYou ? AnyShapeStyle(Theme.attention) : AnyShapeStyle(.secondary))
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isFolded(section.group) ? 0 : 90))
                Spacer()
            }
            .font(Theme.caption)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(section.group.title), \(section.items.count)")
        .accessibilityHint(isFolded(section.group) ? "Shows the rows" : "Hides the rows")
    }

    /// What the board says it left out. The list holds one page of tickets.
    @ViewBuilder
    private var notes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let page = project.page {
                if let left = page.leftOut, left > 0 { Text("\(left) more threads are not shown.") }
                if page.unreadable > 0 { Text("\(page.unreadable) threads could not be read.") }
            } else {
                Text("The board has not been read.")
            }
        }
        .font(Theme.caption)
        .foregroundStyle(.secondary)
    }
}

private struct ProjectThreadRow: View {
    let item: ProjectWorkItem
    let isSelected: Bool
    let open: () -> Void
    @State private var isHovering = false

    /// A ticket is one of the project's threads, and a session is a conversation the owner has.
    private var isSession: Bool { if case .session = item.target { true } else { false } }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                StatusDot(liveness: item.group.liveness)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: item.title).font(Theme.body.weight(.medium)).lineLimit(1)
                        if isSession {
                            Image(systemName: "terminal").imageScale(.small).foregroundStyle(.tertiary).accessibilityLabel("Session")
                        }
                        Spacer(minLength: 4)
                        if let at = item.atMs {
                            Text(Date(milliseconds: at).compactAge).font(Theme.caption).monospacedDigit().foregroundStyle(.tertiary)
                        }
                    }
                    if !item.detail.isEmpty {
                        Text(verbatim: item.detail).font(Theme.caption).foregroundStyle(.secondary).lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if let address = item.pullRequest { PullRequestLabel(address: address) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isSelected ? Theme.selection : isHovering ? Theme.tint : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel([item.title, item.detail].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(item.id)
    }
}

// MARK: Context

/// What stands behind the project: the instructions its sessions get, their files, its folder, its router
/// with what that declined, and the settings.
private struct ProjectContext: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    @State private var showsSettings = false

    private var desk: ProjectDesk { model.projectDesks.desk(project.id) }

    private var session: SessionRecord? {
        project.summary.routerSession.flatMap { id in model.sessions.first { $0.id == id } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if project.summary.keepsMembers { ProjectInstructionsPreview(project: project.summary) }
                ProjectFilesSection(project: project)
                folder
                let unrouted = project.page?.unrouted ?? []
                if !unrouted.isEmpty { declined(unrouted) }
                router
                ProjectReminders(project: project)
                settings
                if project.summary.keepsMembers {
                    Button("Archive Project\u{2026}") { model.archivingProject = project.summary }.buttonStyle(.quiet)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var folder: some View {
        PaneSection("Folder") {
            VStack(alignment: .leading, spacing: 8) {
                if let about = project.summary.about {
                    Text(verbatim: about).font(Theme.body).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(verbatim: FolderPicker.abbreviate(project.summary.workspace)).font(Theme.meta).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if model.daemon(holdingProject: project.id)?.isRemote == false {
                        Button { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.summary.workspace) } label: {
                            Image(systemName: "arrow.up.forward.square")
                        }
                        .buttonStyle(.icon)
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal in Finder")
                    }
                }
                if project.summary.isRunning == false {
                    Text("The project's process is not running, so its board cannot be read.")
                        .font(Theme.caption).foregroundStyle(Theme.failure)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface()
        }
    }

    // MARK: Router

    private var router: some View {
        PaneSection("Router") {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProjectRule.routerWords(session?.state)
                        + (session.map { " \u{00B7} \(ProjectRule.activityWords(model.activity[$0.id]))" } ?? "")).font(Theme.body)
                    if let page = project.page, page.replies > 0 {
                        Text("\(page.replies) replies queued").font(Theme.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if let session {
                    Button("Open Router Session") { model.destination = .session(session.id) }.buttonStyle(.quiet).controlSize(.small)
                }
            }
            .padding(12)
            .surface()
        }
    }

    /// The messages the router declined three times. The daemon keeps no log of the rest of its
    /// decisions.
    private func declined(_ unrouted: [ProjectUnrouted]) -> some View {
        PaneSection("Not routed") {
            ForEach(unrouted) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Untrusted text from \(item.actor) via \(item.source)").font(Theme.caption).foregroundStyle(.secondary)
                    Text(verbatim: item.text).font(Theme.body).textSelection(.enabled)
                    Text(verbatim: "Reason: \(item.reason)"
                        + (ProjectRule.declinedAge(item, now: Int(Date().timeIntervalSince1970 * 1000)).map { " \u{00B7} \($0) ago" } ?? ""))
                        .font(Theme.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Offer Again") { model.tell(project.summary, .offerAgain(trigger: item.trigger)) }.buttonStyle(.quiet)
                            .controlSize(.small)
                            .disabled(desk.offering.contains(item.trigger))
                            .accessibilityLabel("Offer message again: \(item.trigger)")
                        if let words = desk.offerProblems[item.trigger] {
                            Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface()
            }
        }
    }

    // MARK: Settings

    /// The check, the setup and the rest, which are set once and seldom read again.
    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { showsSettings.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "gearshape")
                    Text("Settings").fontWeight(.semibold)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showsSettings ? 90 : 0))
                }
                .font(.subheadline).foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsSettings ? "Hide Settings" : "Show Settings")
            if showsSettings { ProjectSettingsView(project: project.id) }
        }
    }
}
