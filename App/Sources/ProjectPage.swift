import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// A project's page. The middle is the project's conversation: what its router has read and
// said, over a composer that asks the project for work or starts a session in it. The pane
// beside it holds the project's work, grouped by whose move it is, and its context: the
// router, the messages it declined and the settings. A ticket opens in the middle and the
// work stays beside it, so a person moves through what waits without losing the list.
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

    private var controller: SessionController? {
        router.flatMap { model.controller(for: $0.id) }.flatMap { $0.isAdopted && !$0.blocks.isEmpty ? $0 : nil }
    }

    private var talk: ProjectTalkRule.Reading { model.projectTalks.talk(project.id).reading }

    private var lane: String? { ProjectPlaces.lane(router: router, talk: talk) }

    private var middle: ProjectMiddle {
        ProjectPlaces.middle(selection: model.projectSelection, talk: talk, router: router, hasWords: controller != nil)
    }

    private var isTicket: Bool { if case .ticket = middle { true } else { false } }

    var body: some View {
        @Bindable var model = model

        // A stack and not a group: a group hands its modifiers to whichever branch is drawn, so
        // the pane would be made again, and lose its state, at each change.
        ZStack {
            if case .ticket(let ticket) = middle {
                TicketPane(project: project.id, ticket: ticket, alignment: .center).id(ticket)
            } else {
                ProjectConversation(project: project, controller: controller, middle: middle)
            }
        }
        .task(id: lane) {
            if let lane { model.daemon(holding: lane)?.attach(lane) }
        }
        .onChange(of: model.talkSource(project.id), initial: true) { model.tellTalk(project.id, .show) }
        .onDisappear { model.tellTalk(project.id, .hide) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(project.summary.name)
        .navigationSubtitle(ProjectPlaces.card(project, work: model.projectWork(project)).waiting)
        .inspector(isPresented: $model.showsProjectPane) {
            ProjectSidePane(project: project)
                // The smallest window has room for no more than this beside the sidebar.
                .inspectorColumnWidth(min: 240, ideal: 300, max: 560)
        }
        .toolbar {
            if isTicket {
                ToolbarItem(placement: .navigation) {
                    Button { model.projectSelection = .project(project.id) } label: {
                        Label("Back to Project", systemImage: "chevron.left")
                    }
                    .help("Back to \(project.summary.name)")
                }
            }
            ToolbarItem {
                Button { model.showsProjectPane.toggle() } label: {
                    Label("Project Pane", systemImage: "sidebar.trailing")
                }
                .help("Show the project's work and context (\u{2325}\u{2318}I)")
            }
        }
        .accessibilityIdentifier("project-page/\(project.id)")
    }
}

// MARK: Conversation

/// What the owner and the router said to each other, or what the project is for while that is
/// nothing, over the project's composer.
private struct ProjectConversation: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let controller: SessionController?
    let middle: ProjectMiddle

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
            // A ticket has a pane of its own in place of this view.
            case .welcome, .ticket:
                welcome
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            ProjectComposer(project: project.summary)
                .frame(maxWidth: Theme.contentWidth)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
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

// MARK: Side pane

/// What the pane beside the conversation shows.
enum ProjectPaneTab: String, CaseIterable {
    case work = "Work"
    case context = "Context"
}

private struct ProjectSidePane: View {
    @AppStorage("projectPaneTab") private var tab = ProjectPaneTab.work
    let project: ProjectState

    var body: some View {
        VStack(spacing: 0) {
            Picker("Pane", selection: $tab) {
                ForEach(ProjectPaneTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Project pane")
            .padding(12)
            switch tab {
            case .work: ProjectWorkList(project: project)
            case .context: ProjectContext(project: project)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// The project's tickets and sessions, grouped by whose move it is.
private struct ProjectWorkList: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    /// The groups whose fold a person changed from how it starts.
    @State private var turned: Set<ProjectWorkGroup> = []

    private var selected: ProjectWorkItem.Target? {
        if case .ticket(_, let ticket)? = model.projectSelection { return .ticket(ticket) }
        return nil
    }

    private func isFolded(_ group: ProjectWorkGroup) -> Bool { group.startsFolded != turned.contains(group) }

    var body: some View {
        let work = model.projectWork(project)
        if work.isEmpty, project.page != nil {
            ContentUnavailableView {
                Label("No work yet", systemImage: "tray")
            } description: {
                Text("Ask for some work, or start a session, and it shows up here.")
            }
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(work) { section in
                            heading(section)
                            if !isFolded(section.group) {
                                ForEach(section.items) { item in
                                    ProjectWorkRow(item: item, isSelected: item.target == selected) { model.open(item.target, in: project.id) }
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
    }

    private func heading(_ section: ProjectWorkSection) -> some View {
        Button { turned.formSymmetricDifference([section.group]) } label: {
            HStack(spacing: 6) {
                Text(section.group.title).fontWeight(.semibold)
                    .foregroundStyle(section.group == .needsYou ? AnyShapeStyle(Theme.attention) : AnyShapeStyle(.secondary))
                Text("\(section.items.count)").monospacedDigit().foregroundStyle(.tertiary)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isFolded(section.group) ? 0 : 90))
            }
            .font(Theme.caption)
            .padding(.horizontal, 10)
            .padding(.top, 12)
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
                if let left = page.leftOut, left > 0 { Text("\(left) more tickets are not shown.") }
                if page.unreadable > 0 { Text("\(page.unreadable) tickets could not be read.") }
            } else {
                Text("The board has not been read.")
            }
        }
        .font(Theme.caption)
        .foregroundStyle(.secondary)
    }
}

private struct ProjectWorkRow: View {
    let item: ProjectWorkItem
    let isSelected: Bool
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StatusDot(liveness: item.group.liveness)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: item.title).font(Theme.body).lineLimit(1)
                        Spacer(minLength: 4)
                        if let at = item.atMs {
                            Text(Date(milliseconds: at).compactAge).font(Theme.caption).monospacedDigit().foregroundStyle(.tertiary)
                        }
                    }
                    HStack(spacing: 6) {
                        if !item.detail.isEmpty {
                            Text(verbatim: item.detail).font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let address = item.pullRequest { PullRequestLabel(address: address) }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isSelected ? Theme.selection : isHovering ? Theme.tint : .clear, in: .rect(cornerRadius: Theme.radiusInner))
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

/// What stands behind the project: its folder, its router, what the router declined, and
/// the settings.
private struct ProjectContext: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    private var desk: ProjectDesk { model.projectDesks.desk(project.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PaneSection("About") {
                    if let about = project.summary.about {
                        Text(verbatim: about).font(Theme.body).textSelection(.enabled)
                    }
                    Text(verbatim: project.summary.workspace).font(Theme.meta).foregroundStyle(.secondary).textSelection(.enabled)
                    if project.summary.isRunning == false {
                        Text("The project's process is not running, so its board cannot be read.")
                            .font(Theme.caption).foregroundStyle(Theme.failure)
                    }
                }
                if project.summary.keepsMembers { ProjectInstructionsPreview(project: project.summary) }
                router(project)
                declined(project)
                ProjectSettingsView(project: project.id)
                if project.summary.keepsMembers {
                    Divider()
                    Button("Archive Project\u{2026}") { model.archivingProject = project.summary }.buttonStyle(.quiet)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Router

    private func record(_ id: String?) -> SessionRecord? {
        id.flatMap { id in model.sessions.first { $0.id == id } }
    }

    private func router(_ state: ProjectState) -> some View {
        let session = record(state.summary.routerSession)
        return PaneSection("Router") {
            Text(verbatim: ProjectRule.routerWords(session?.state)
                + (session.map { " \u{00B7} \(ProjectRule.activityWords(model.activity[$0.id]))" } ?? "")).font(Theme.body)
            if let page = state.page, page.replies > 0 {
                Text("\(page.replies) replies queued").font(Theme.caption).foregroundStyle(.secondary)
            }
            if let session {
                Button("Open Router Session") { model.destination = .session(session.id) }.buttonStyle(.quiet)
            }
            // The daemon serves what the router could not decide, and no log of what
            // it did decide, so the page says only what it can read.
            Text("The daemon lists the messages the router declined three times. It does not serve a log of the rest of its decisions.")
                .font(Theme.caption).foregroundStyle(.secondary)
        }
    }

    private func declined(_ state: ProjectState) -> some View {
        PaneSection("Not routed") {
            let unrouted = state.page?.unrouted ?? []
            if unrouted.isEmpty {
                Text("The router has declined nothing.").font(Theme.caption).foregroundStyle(.secondary)
            }
            ForEach(unrouted) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "Untrusted text from \(item.actor) via \(item.source)").font(Theme.caption).foregroundStyle(.secondary)
                    Text(verbatim: item.text).font(Theme.body).textSelection(.enabled)
                    Text(verbatim: "Reason: \(item.reason)"
                        + (ProjectRule.declinedAge(item, now: Int(Date().timeIntervalSince1970 * 1000)).map { " \u{00B7} \($0) ago" } ?? ""))
                        .font(Theme.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Offer Again") { model.tell(project.summary, .offerAgain(trigger: item.trigger)) }.buttonStyle(.quiet)
                            .disabled(desk.offering.contains(item.trigger))
                            .accessibilityLabel("Offer message again: \(item.trigger)")
                        if let words = desk.offerProblems[item.trigger] {
                            Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure)
                        }
                    }
                }
            }
        }
    }
}
