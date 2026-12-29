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
    @Environment(\.conversationPlace) private var place

    private var talk: ProjectTalk { model.projectTalks.talk(project.id) }

    var body: some View {
        let talk = talk
        let lastWords = ProjectTalkRule.lastWords(talk.entries)
        let firstNew = model.visits.since(project: project.id).flatMap { ProjectTalkRule.firstNew(in: talk.entries, since: $0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                top(talk)
                ForEach(talk.entries) { entry in
                    // One view for each entry, which lets the lazy stack count them unbuilt.
                    VStack(alignment: .leading, spacing: 22) {
                        if entry.id == firstNew { NewLine() }
                        TimedRow(at: entry.atMs) { ProjectTalkRow(project: project, entry: entry) }

                        // What a thread made is under the last thing the conversation says of it.
                        if let ticket = lastWords[entry.id] { ThreadFiles(project: project, ticket: ticket) }
                    }
                }
                if let words = talk.problem {
                    Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure)
                        .accessibilityIdentifier("project-talk-problem")
                }
            }
            .frame(maxWidth: Theme.contentWidth, alignment: .leading)
            .padding(.horizontal, place.inset)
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
    @State private var isPicking = false

    private var desk: ProjectDesk { model.projectDesks.desk(project.id) }

    var body: some View {
        switch entry.kind {
        case .post(let trigger, let text, let isCut, let outcome, let ticket):
            VStack(alignment: .trailing, spacing: 6) {
                HStack(alignment: .bottom, spacing: 6) {
                    Spacer(minLength: 60)
                    tools(text, "Copy message")
                    UserText(text: text)
                }
                if isCut { cut }
                Reactions(project: project, entry: entry)
                fate(trigger, outcome, ticket)
            }
            .padding(.top, 6)
            .onHover { isHovering = $0 }
        case .answer(_, let text, let isCut):
            VStack(alignment: .leading, spacing: 5) {
                MarkdownView(source: text)
                if isCut { cut }
                Reactions(project: project, entry: entry)
            }
            .overlay(alignment: .bottomTrailing) { tools(text, "Copy reply").offset(y: 14) }
            .onHover { isHovering = $0 }
        case .message(let message):
            VStack(alignment: .leading, spacing: 8) {
                if let ticket = message.ticket {
                    ThreadLink(project: project, ticket: ticket, tag: message.want == .answer ? "Needs your answer" : nil)
                }
                MarkdownView(source: message.text)
                if message.isCut { cut }
                Reactions(project: project, entry: entry)
                asks(message)
            }
            .overlay(alignment: .bottomTrailing) { tools(message.text, "Copy message").offset(y: 14) }
            .onHover { isHovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(ProjectTalkRule.heading(message.want))
        case .ticket(let id, let title, let hasEnded, let stage):
            change(id, title.isEmpty ? "Untitled ticket" : InboxRule.oneLine(title), hasEnded: hasEnded, stage)
        }
    }

    /// What the pointer finds on an entry. They stay while the emoji are open, which would close with their button.
    private func tools(_ text: String, _ label: String) -> some View {
        MessageTools(text: text, label: label, isShown: isHovering || isPicking) {
            ReactionPicker(project: project, entry: entry, isPicking: $isPicking)
        }
    }

    private var cut: some View {
        Text("The rest is too long to show here.").font(Theme.caption).foregroundStyle(.secondary)
    }

    /// The card of a question that is still open. An answer picked on it goes out as the
    /// person's own message, which is how the router takes any answer.
    @ViewBuilder
    private func asks(_ message: ProjectTalkMessage) -> some View {
        let answers = ProjectTalkRule.answers(message)
        if !answers.isEmpty {
            if desk.skipped.contains(message.id) {
                Button("Show Suggested Answers") { model.tell(project.summary, .skip(question: message.id, false)) }
                    .buttonStyle(.textLink).font(Theme.caption)
            } else {
                DecisionCard(heading: "Pick an answer, or write your own below", text: nil, options: answers, isSending: desk.isPosting) {
                    model.tell(project.summary, .choose($0))
                } foot: {
                    HStack(spacing: 8) {
                        if let ticket = message.ticket {
                            Button("View Thread") { model.open(.ticket(ticket), in: project.id) }
                        }
                        Button("Skip") { model.tell(project.summary, .skip(question: message.id, true)) }
                            .help("Put this card away. The question stays open until you write to the project.")
                    }
                    .buttonStyle(.quiet).controlSize(.small)
                }
            }
        }
    }

    /// What became of a request, and what can be asked of it now.
    @ViewBuilder
    private func fate(_ trigger: String, _ outcome: ProjectPostOutcome, _ ticket: String?) -> some View {
        HStack(spacing: 8) {
            if let words = desk.offerProblems[trigger] {
                Text(verbatim: words).foregroundStyle(Theme.failure)
            } else if outcome == .waiting {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(verbatim: ProjectTalkRule.waitingWords(since: entry.atMs, now: Int(context.date.timeIntervalSince1970 * 1000)))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            } else if ticket == nil || outcome != .ticket, let words = ProjectTalkRule.outcomeWords(outcome) {
                Text(verbatim: words).foregroundStyle(.secondary)
            }
            if let ticket { ThreadLink(project: project, ticket: ticket) }
            if let again = ProjectTalkRule.again(outcome) {
                Button(again.title) { model.tell(project.summary, .offerAgain(trigger: trigger)) }
                    .buttonStyle(.textLink)
                    .disabled(desk.offering.contains(trigger))
                    .help(again == .asWork ? "Give this back to the router to turn into a ticket" : "Give this back to the router")
            }
        }
        .font(Theme.caption)
    }

    /// A ticket that came to need the person, or ended.
    private func change(_ id: String, _ title: String, hasEnded: Bool, _ stage: ProjectStage) -> some View {
        Button { model.open(.ticket(id), in: project.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                StatusDot(liveness: hasEnded ? .off : .needsYou)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(Theme.body.weight(.medium)).lineLimit(1)
                    Text(verbatim: ProjectTalkRule.changeWords(stage))
                        .font(Theme.caption).foregroundStyle(.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isHovering ? Theme.tintStrong : Theme.tint, in: .rect(cornerRadius: Theme.radius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("\(title), \(hasEnded ? "ended" : "needed you"), \(stage.word)")
        .accessibilityHint("Opens the thread")
    }
}

/// The emoji on an entry, each with its count. An entry with none draws nothing, so it takes no line.
private struct Reactions: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let entry: ProjectTalkEntry

    private var desk: ProjectDesk { model.projectDesks.desk(project.id) }

    var body: some View {
        let problem = desk.reactionProblems[entry.seq]
        if !entry.reactions.isEmpty || problem != nil {
            HStack(spacing: 4) {
                ForEach(entry.reactions, id: \.emoji) { reaction in chip(reaction) }
                if let problem {
                    Text(verbatim: problem).font(Theme.caption).foregroundStyle(Theme.failure)
                }
            }
        }
    }

    private func chip(_ reaction: ProjectReaction) -> some View {
        let names = ProjectTalkRule.reactors(reaction.by) { ticket in
            project.page?.tickets.first { $0.id == ticket }.map(ProjectRule.titleWords)
        }
        return Button { press(reaction.emoji) } label: {
            HStack(spacing: 4) {
                Text(verbatim: reaction.emoji)
                Text(verbatim: "\(reaction.by.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(Theme.caption)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(reaction.isMine ? Theme.tintStrong : Theme.tint, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(isOut(reaction.emoji))
        .help(names)
        .accessibilityLabel("\(reaction.emoji) \(reaction.by.count), \(names)")
        .accessibilityHint(reaction.isMine ? "Takes your reaction back" : "Adds your reaction")
    }

    private func isOut(_ emoji: String) -> Bool {
        desk.reacting.contains(ProjectDesk.ReactionKey(line: entry.seq, emoji: emoji))
    }

    private func press(_ emoji: String) {
        model.tell(project.summary, .press(line: entry.seq, emoji: emoji, shown: entry.reactions))
    }
}

/// The button that adds an emoji to an entry, among the entry's tools.
private struct ReactionPicker: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let entry: ProjectTalkEntry
    @Binding var isPicking: Bool

    var body: some View {
        Button { isPicking.toggle() } label: {
            Image(systemName: "face.smiling").font(Theme.caption)
                .frame(width: 18, height: 18)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Add a reaction")
        .accessibilityLabel("Add a reaction")
        .popover(isPresented: $isPicking, arrowEdge: .bottom) {
            HStack(spacing: 4) {
                ForEach(ProjectTalkRule.picker, id: \.self) { emoji in
                    Button {
                        isPicking = false
                        model.tell(project.summary, .press(line: entry.seq, emoji: emoji, shown: entry.reactions))
                    } label: {
                        Text(verbatim: emoji).font(.title2).padding(4).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
        }
    }
}

/// The line that names the thread some words are about, and opens it.
struct ThreadLink: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticket: String
    var tag: String?

    /// The board holds one page of tickets, so an old one may have no title here.
    private var title: String {
        project.page?.tickets.first { $0.id == ticket }.map(ProjectRule.titleWords) ?? "Thread"
    }

    var body: some View {
        Button { model.open(.ticket(ticket), in: project.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.text.bubble.right").imageScale(.small)
                Text(verbatim: title).lineLimit(1)
                if let tag {
                    Text(tag).foregroundStyle(Theme.attention)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Theme.attentionFill, in: .capsule)
                }
            }
            .font(Theme.caption)
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Open this thread beside the conversation")
        .accessibilityLabel("Open thread \(title)")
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
