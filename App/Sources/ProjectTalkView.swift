import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// The conversation with a project's router, as the daemon keeps it: the person's requests with
// what became of each, the router's answers, and the tickets that came to need the person or
// ended in between. Which pages are read and when is `LoomCore.ProjectTalk`, and the words are
// `ProjectTalkRule`.
//
// The router has read what strangers wrote, so its answers and the tickets' titles are external
// text. An answer goes through the markdown view that the transcripts use, which fetches
// nothing and follows a link only when it is pressed and passes the link rule.

struct ProjectTalkView: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtBottom = true
    @State private var viewport: CGFloat = 0

    private var talk: ProjectTalk { model.projectTalks.talk(project.id) }

    var body: some View {
        let talk = talk
        let firstNew = model.visits.since(project: project.id).flatMap { ProjectTalkRule.firstNew(in: talk.entries, since: $0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                top(talk)
                ForEach(talk.entries) { entry in
                    // One view for each entry, which lets the lazy stack count them unbuilt.
                    VStack(alignment: .leading, spacing: 18) {
                        if entry.id == firstNew { NewLine() }
                        GutterRow(at: entry.atMs) { ProjectTalkRow(project: project, entry: entry) }
                    }
                }
                if let words = talk.problem {
                    Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure)
                        .padding(.leading, GutterRow<EmptyView>.width)
                        .accessibilityIdentifier("project-talk-problem")
                }
            }
            .frame(maxWidth: Theme.contentWidth + GutterRow<EmptyView>.width, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 28)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)

            // A short conversation starts at the top and follows the bottom once it overflows.
            .frame(minHeight: viewport, alignment: .top)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 40
        } action: { _, atBottom in
            isAtBottom = atBottom
        }
        .onChange(of: talk.entries.last?.id) {
            guard isAtBottom else { return }
            Task { @MainActor in position.scrollTo(edge: .bottom) }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { viewport = $0 }
        .accessibilityIdentifier("project-talk")
    }

    @ViewBuilder
    private func top(_ talk: ProjectTalk) -> some View {
        if talk.hasOlder {
            Button(talk.isReadingOlder ? "Loading\u{2026}" : "Load Older Messages") { model.tellTalk(project.id, .older) }
                .buttonStyle(.textLink)
                .disabled(talk.isReadingOlder)
                .frame(maxWidth: .infinity)
        } else {
            Text("Beginning of the conversation")
                .font(Theme.caption).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ProjectTalkRow: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let entry: ProjectTalkEntry
    @State private var isHovering = false

    private var desk: ProjectDesk { model.projectDesks.desk(project.id) }

    var body: some View {
        switch entry.kind {
        case .post(let trigger, let text, let isCut, let outcome, let ticket):
            VStack(alignment: .trailing, spacing: 5) {
                HStack(alignment: .top, spacing: 6) {
                    Spacer(minLength: 80)
                    CopyButton(text: text, label: "Copy message").opacity(isHovering ? 1 : 0)
                    UserText(text: text)
                }
                if isCut { cut }
                fate(trigger, outcome, ticket)
            }
            .padding(.top, 6)
            .onHover { isHovering = $0 }
        case .answer(_, let text, let isCut):
            VStack(alignment: .leading, spacing: 5) {
                Text("Router").font(Theme.caption.weight(.semibold)).foregroundStyle(.secondary)
                MarkdownView(source: text)
                if isCut { cut }
            }
            .overlay(alignment: .topTrailing) {
                CopyButton(text: text, label: "Copy reply").opacity(isHovering ? 1 : 0)
            }
            .onHover { isHovering = $0 }
        case .message(let message):
            VStack(alignment: .leading, spacing: 5) {
                Text(ProjectTalkRule.heading(message.want)).font(Theme.caption.weight(.semibold))
                    .foregroundStyle(message.want == .answer ? .primary : .secondary)
                MarkdownView(source: message.text)
                if message.isCut { cut }
                asks(message)
            }
            .overlay(alignment: .topTrailing) {
                CopyButton(text: message.text, label: "Copy message").opacity(isHovering ? 1 : 0)
            }
            .onHover { isHovering = $0 }
        case .ticket(let id, let title, let hasEnded, let stage):
            change(id, title.isEmpty ? "Untitled ticket" : InboxRule.oneLine(title), hasEnded: hasEnded, stage)
        }
    }

    private var cut: some View {
        Text("The rest is too long to show here.").font(Theme.caption).foregroundStyle(.secondary)
    }

    /// The answers a question suggests, and the ticket it is about. An answer goes into the
    /// composer and is sent by the person, because the router wrote it and has read strangers.
    @ViewBuilder
    private func asks(_ message: ProjectTalkMessage) -> some View {
        let answers = ProjectTalkRule.answers(message, over: desk.text)
        if !answers.isEmpty || message.ticket != nil {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(answers.enumerated()), id: \.offset) { _, answer in
                    Button {
                        model.tell(project.summary, .mode(.ask))
                        model.tell(project.summary, .typed(answer))
                    } label: { Text(verbatim: answer) }
                        .buttonStyle(.textLink)
                        .disabled(desk.isPosting)
                        .help("Put this answer in the composer")
                }
                if let ticket = message.ticket {
                    Button("Open Ticket") { model.open(.ticket(ticket), in: project.id) }.buttonStyle(.textLink)
                }
            }
            .font(Theme.caption)
        }
    }

    /// What became of a request, and what can be asked of it now.
    @ViewBuilder
    private func fate(_ trigger: String, _ outcome: ProjectPostOutcome, _ ticket: String?) -> some View {
        HStack(spacing: 8) {
            if let words = desk.offerProblems[trigger] {
                Text(verbatim: words).foregroundStyle(Theme.failure)
            } else if let words = ProjectTalkRule.outcomeWords(outcome) {
                Text(verbatim: words).foregroundStyle(.secondary)
            }
            if let ticket {
                Button("Open Ticket") { model.open(.ticket(ticket), in: project.id) }.buttonStyle(.textLink)
            }
            if let again = ProjectTalkRule.again(outcome) {
                Button(again.title) { model.tell(project.summary, .offerAgain(trigger: trigger)) }
                    .buttonStyle(.textLink)
                    .disabled(desk.offering.contains(trigger))
                    .help(again == .asWork ? "Give this back to the router to turn into a ticket" : "Give this back to the router")
            }
        }
        .font(Theme.caption)
    }

    /// A ticket that came to need the person, or ended. The daemon's stage word stays, with what
    /// it means beside it.
    private func change(_ id: String, _ title: String, hasEnded: Bool, _ stage: ProjectStage) -> some View {
        Button { model.open(.ticket(id), in: project.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StatusDot(liveness: hasEnded ? .off : .needsYou)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(Theme.body).lineLimit(1)
                    Text(verbatim: "\(stage.word) \u{00B7} \(ProjectRule.gloss(stage))")
                        .font(Theme.caption).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isHovering ? Theme.tintStrong : Theme.tint, in: .rect(cornerRadius: Theme.radius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("\(title), \(hasEnded ? "ended" : "needed you"), \(stage.word)")
        .accessibilityHint("Opens the ticket")
    }
}

extension AppModel {
    /// Gives a project's conversation an event, with the connection its reads go through.
    func tellTalk(_ project: String, _ event: ProjectTalk.Event) {
        projectTalks.send(event, to: project, control: daemon(holdingProject: project)?.control)
    }

    /// What a page that shows the conversation was shown on: a daemon that comes back, or a
    /// newer one in its place, is told that the page is shown.
    func talkSource(_ project: String) -> String? {
        guard let daemon = daemon(holdingProject: project), daemon.control != nil else { return nil }
        return "\(daemon.id)/\(daemon.hello?.epoch ?? "")"
    }
}
