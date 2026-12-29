import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// A project's thread: a ticket drawn as its worker's chat. What the ticket needs of a person,
// its question or the reason it stopped, stands over the reply box, and the ticket's record
// and its controls are behind the header's button.
//
// Which thread is open, and whether it is beside the conversation or in its place, is
// `LoomCore.ProjectWindow`. Where a reply goes, and what stands over it, is `ProjectThreadRule`.
//
// The words of a question, a title and a check are external text and are drawn as text. The
// chat is the worker's session as the app draws it everywhere.

struct ProjectThread: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticketID: String

    private var reader: TicketReader { model.reader(of: ticketID, in: project.id) }

    /// The last read of the ticket, which is newer than the board's row, or that row.
    private var ticket: ProjectTicket? {
        reader.detail?.ticket ?? project.page?.tickets.first { $0.id == ticketID }
    }

    var body: some View {
        VStack(spacing: 0) {
            ThreadHeader(project: project, ticket: ticket, reader: reader)
            Hairline()
            if let ticket {
                ThreadBody(project: project, ticket: ticket, reader: reader)
            } else {
                ContentUnavailableView(
                    reader.unreadable ? "This thread could not be read" : "This thread is not listed",
                    systemImage: "bubble.left.and.text.bubble.right",
                    description: Text("It may have ended, or the project's board has not been read yet.")
                )
                .frame(maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-thread/\(project.id)/\(ticketID)")
    }
}

// MARK: Header

/// The row over a pane or over what took the conversation's place: where it goes back to, its
/// title, and its buttons.
struct PaneHeader<Actions: View>: View {
    let title: String
    var back: (label: String, act: () -> Void)?
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 6) {
            if let back {
                Button(action: back.act) { Image(systemName: "chevron.left") }
                    .buttonStyle(.icon)
                    .help(back.label)
                    .accessibilityLabel(back.label)
            }
            Text(verbatim: title).font(Theme.heading).lineLimit(1).truncationMode(.tail)
                .padding(.leading, back == nil ? 6 : 0)
                .help(title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 6)
            actions
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }
}

private struct ThreadHeader: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticket: ProjectTicket?
    let reader: TicketReader
    @State private var showsRecord = false
    @Environment(\.conversationPlace) private var place

    private var isWide: Bool { place != .dock && model.projectWindow.wide == .thread }

    var body: some View {
        PaneHeader(
            title: ticket.map(ProjectRule.titleWords) ?? "Thread",
            back: isWide ? nil : (place == .dock ? "Back to Conversation" : "Back to Threads", { model.arrange(.back) })
        ) {
            if let ticket {
                Button { showsRecord.toggle() } label: { Image(systemName: "ellipsis") }
                    .buttonStyle(.icon)
                    .help("What the project records of this thread, and what you can do with it")
                    .accessibilityLabel("Thread Actions")
                    .popover(isPresented: $showsRecord, arrowEdge: .bottom) {
                        ThreadRecord(project: project, ticket: ticket, reader: reader)
                    }
            }
            Button { model.arrange(isWide ? .narrow : .widen(.thread)) } label: {
                Image(systemName: isWide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.icon)
            .help(isWide ? "Put the thread beside the conversation" : "Give the thread the whole page")
            .accessibilityLabel(isWide ? "Collapse Thread" : "Expand Thread")
        }
    }
}

/// What the project's ledger holds of a ticket, and the ticket's controls.
private struct ThreadRecord: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticket: ProjectTicket
    let reader: TicketReader

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The daemon's own word, `person/check` included.
            Text(verbatim: ticket.stage.word).font(Theme.label)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Theme.tintStrong, in: .rect(cornerRadius: 4))
            Text(verbatim: ProjectRule.gloss(ticket.stage)).font(Theme.body)
            VStack(alignment: .leading, spacing: 4) {
                if let words = ProjectRule.mandateWords(ticket.mandate) { Text(verbatim: words) }
                if let age = ProjectRule.age(ticket, now: Int(Date().timeIntervalSince1970 * 1000)) {
                    Text(verbatim: age.words == "now" ? "opened just now" : "opened \(age.words) ago")
                }
                ForEach(Array((reader.detail?.assignments ?? []).enumerated()), id: \.offset) { _, assignment in
                    Text(verbatim: "Worker \(assignment.seq): \(assignment.status)")
                }
            }
            .font(Theme.caption).foregroundStyle(.secondary)
            Hairline()
            TicketControls(project: project.id, ticket: ticket, reader: reader, controls: ProjectThreadRule.controls(ticket))
            if let session = ticket.session, model.workerState(ticket) != nil {
                Button("Open Worker Session") { model.destination = .session(session) }.buttonStyle(.textLink).font(Theme.caption)
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .inked()
    }
}

// MARK: Body

private struct ThreadBody: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticket: ProjectTicket
    let reader: TicketReader
    @Environment(\.conversationPlace) private var place

    private var state: SessionState? { model.workerState(ticket) }
    private var reply: ProjectThreadReply { ProjectThreadRule.reply(ticket, state: state) }

    /// The worker's chat, once a lane to it has brought its transcript.
    private var chat: (session: String, controller: SessionController)? {
        guard let session = ticket.session, state?.isResident == true,
              let controller = model.controller(for: session), controller.isAdopted else { return nil }
        return (session, controller)
    }

    private var takesReplies: Bool { if case .chat = reply { true } else { false } }

    var body: some View {
        Group {
            if let chat {
                SessionChat(session: chat.session, controller: chat.controller, takesReplies: takesReplies) {
                    shelf
                } reply: { foot }
                    .id(chat.session)
            } else {
                ThreadLedger(ticket: ticket, detail: reader.detail, isOpening: state?.isResident == true)
                    .safeAreaBar(edge: .bottom, spacing: 0) {
                        VStack(spacing: 10) {
                            shelf
                            foot
                        }
                        .frame(maxWidth: Theme.contentWidth)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 14)
                        .barWidthFloor()
                    }
            }
        }
        .environment(\.conversationPlace, place == .dock ? .dock : model.projectWindow.wide == .thread ? .page : .pane)
        .environment(\.viewerChat, .thread(project: project.id, ticket: ticket.id))
        // A worker that runs is read from its own session. A saved one is not opened to be read,
        // because that takes one of the daemon's slots.
        .task(id: "\(ticket.session ?? "")/\(state?.isResident == true)") {
            if let session = ticket.session, state?.isResident == true { model.daemon(holding: session)?.attach(session) }
        }
    }

    /// What the thread has to show for itself, and what it needs, over the reply box.
    @ViewBuilder
    private var shelf: some View {
        if ProjectThreadRule.showsCard(ticket) { NeedCard(project: project.id, ticket: ticket, reader: reader) }
        if let question = ticket.question, case .answer = reply {
            DecisionCard(
                heading: "The worker asks", text: question.text, options: question.options,
                isSending: reader.sending
            ) { model.press(.answer(seq: question.seq), of: ticket, in: project.id, reader: reader, answer: $0) }
        }
        ThreadFiles(project: project, ticket: ticket.id)
        ThreadChips(project: project.id, ticket: ticket, reader: reader)

        // The card and the reply box say it themselves. A control in the popover may have closed
        // with it, and an act that moved the ticket on took the card away.
        if !ProjectThreadRule.showsCard(ticket), ticket.question == nil,
           let result = model.ticketResults[.ticket(project: project.id, ticket: ticket.id)] {
            Text(verbatim: result.words).font(Theme.caption)
                .foregroundStyle(result.isRefusal ? Theme.failure : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .accessibilityIdentifier("ticket-notice")
        }
    }

    @ViewBuilder
    private var foot: some View {
        switch reply {
        case .answer(let seq):
            AnswerField(project: project.id, ticket: ticket, seq: seq, reader: reader)
        case .closed(let words):
            HStack(spacing: 10) {
                Text(verbatim: words).font(Theme.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Write to Project") {
                    model.arrange(.back)
                    model.tell(project.summary, .mode(.ask))
                }
                .buttonStyle(.quiet).controlSize(.small)
            }
            .padding(12)
            .surface(radius: Theme.radiusFloating)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("thread-closed")
        case .chat:
            // The chat has its own reply box. Until its first page lands there is nothing to
            // send a message to.
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Opening the worker's chat\u{2026}").font(Theme.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(12)
            .surface(radius: Theme.radiusFloating)
        }
    }
}

/// The messages that reached the ticket, for a worker whose chat cannot be read now.
private struct ThreadLedger: View {
    let ticket: ProjectTicket
    let detail: ProjectDetail?
    let isOpening: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array((detail?.inputs ?? []).enumerated()), id: \.offset) { _, input in
                    VStack(alignment: .trailing, spacing: 4) {
                        if let text = input.text { UserText(text: text) }
                        Text(verbatim: TicketPane.inputLabel(input)).font(Theme.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if let detail, detail.inputs.isEmpty, !isOpening {
                    Text("The ledger holds no text for this thread.").font(Theme.caption).foregroundStyle(.secondary)
                }
                if ticket.session != nil, !isOpening {
                    Text("The worker's chat is saved with its session. Open it from Thread Actions.")
                        .font(Theme.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
            .frame(maxWidth: Theme.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
    }
}

// MARK: What stands over the reply box

/// A question with the answers it suggests, each a row that sends itself. A letter names each
/// so that a person can say which they mean.
struct DecisionCard<Foot: View>: View {
    let heading: String
    let text: String?
    let options: [String]
    let isSending: Bool
    let choose: (String) -> Void
    @ViewBuilder var foot: Foot

    init(
        heading: String, text: String?, options: [String], isSending: Bool, choose: @escaping (String) -> Void,
        @ViewBuilder foot: () -> Foot
    ) {
        self.heading = heading
        self.text = text
        self.options = options
        self.isSending = isSending
        self.choose = choose
        self.foot = foot()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.attention)

            // The question is a model's text, so it is drawn as text and never as markup.
            if let text {
                Text(verbatim: text).font(Theme.body.weight(.medium)).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !options.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        OptionRow(letter: ProjectTalkRule.letter(index), words: option, isEnabled: !isSending) { choose(option) }
                    }
                }
                .padding(.horizontal, -8)
            }
            foot
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(fill: Theme.raised, radius: Theme.radiusFloating)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(heading)
    }
}

extension DecisionCard where Foot == EmptyView {
    init(heading: String, text: String?, options: [String], isSending: Bool, choose: @escaping (String) -> Void) {
        self.init(heading: heading, text: text, options: options, isSending: isSending, choose: choose) { EmptyView() }
    }
}

private struct OptionRow: View {
    let letter: String
    let words: String
    let isEnabled: Bool
    let choose: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(letter).font(Theme.label).foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Theme.tintStrong, in: .rect(cornerRadius: Theme.radiusInner))
                Text(verbatim: words).font(Theme.body).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isHovering && isEnabled ? Theme.tintStrong.opacity(0.6) : .clear, in: .rect(cornerRadius: Theme.radius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isHovering = $0 }
        .help("Send this answer")
        .accessibilityLabel("Answer \(letter): \(words)")
    }
}

/// Why the ticket stopped, with the check's report and what a person can do about it.
private struct NeedCard: View {
    let project: String
    let ticket: ProjectTicket
    let reader: TicketReader
    @State private var showsCheck = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ProjectRule.lane(of: ticket) == .reviewing ? "Ready for you to review" : "Waiting on you")
                .font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.attention)
            Text(verbatim: ProjectThreadRule.cardWords(ticket)).font(Theme.body).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let check = ticket.check {
                Button(showsCheck ? "Hide the Check" : "Show the Check") { showsCheck.toggle() }
                    .buttonStyle(.textLink).font(Theme.caption)
                if showsCheck {
                    ScrollView { TicketCheck(check: check).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 220)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TicketControls(project: project, ticket: ticket, reader: reader, controls: ProjectThreadRule.controls(ticket))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(fill: Theme.raised, radius: Theme.radiusFloating)
    }
}

/// What the thread made: its changes, the documents among them and its pull request.
private struct ThreadChips: View {
    @Environment(AppModel.self) private var model
    let project: String
    let ticket: ProjectTicket
    let reader: TicketReader

    var body: some View {
        let changes = ProjectThreadRule.changeWords(reader.review)
        let documents = ProjectThreadRule.documents(reader.review)
        if changes != nil || ticket.pullRequest != nil {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    if let changes, let stat = reader.review?.stat {
                        Button { model.arrange(.widen(.changes)) } label: {
                            Chip(icon: "plusminus") {
                                Text(verbatim: changes)
                                Text("+\(stat.added)").foregroundStyle(Theme.addedText)
                                Text("\u{2212}\(stat.removed)").foregroundStyle(Theme.removedText)
                            }
                        }
                        .accessibilityLabel("Changes, \(changes)")
                        .help("Read the thread's changes")
                    }
                    ForEach(documents) { document in
                        Button {
                            model.look(.open(.document(project: project, ticket: ticket.id, path: document.path), from: .thread(project: project, ticket: ticket.id)))
                        } label: {
                            Chip(icon: "doc.text") { Text(verbatim: document.name) }
                        }
                        .accessibilityLabel("Document \(document.name)")
                        .help(document.path)
                    }
                    if let address = ticket.pullRequest {
                        Chip(icon: "arrow.triangle.pull") { PullRequestLabel(address: address) }
                    }
                }
                .buttonStyle(.plain)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct Chip<Words: View>: View {
    let icon: String
    @ViewBuilder let words: Words

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).foregroundStyle(.secondary)
            words
        }
        .font(Theme.caption).monospacedDigit()
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Theme.tintStrong, in: .capsule)
        .contentShape(.capsule)
    }
}

/// The reply box of a thread that asks: what is written goes to the question.
private struct AnswerField: View {
    @Environment(AppModel.self) private var model
    let project: String
    let ticket: ProjectTicket
    let seq: Int
    let reader: TicketReader

    /// Kept on the model by ticket, so it outlives the pane and is shared with the inbox's.
    private var draft: Binding<String> {
        let key = ProjectSelection.ticket(project: project, ticket: ticket.id)
        return Binding(get: { model.ticketDrafts[key] ?? "" }, set: { model.ticketDrafts[key] = $0 })
    }

    private var canSend: Bool {
        model.daemon(holdingProject: project)?.state == .connected
            && !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        model.press(.answer(seq: seq), of: ticket, in: project, reader: reader)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ComposerField(prompt: "Answer in your own words", label: "Answer text", text: draft, isDisabled: reader.sending, send: send)
            HStack {
                if let result = model.ticketResults[.ticket(project: project, ticket: ticket.id)] {
                    Text(verbatim: result.words).font(Theme.caption).foregroundStyle(result.isRefusal ? Theme.failure : .secondary)
                }
                Spacer(minLength: 0)
                SendButton(label: "Answer", isSending: reader.sending, isEnabled: canSend, action: send)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 9)
        .surface(fill: Theme.raised, radius: Theme.radiusFloating)
    }
}

// MARK: What a thread made, over the whole page

/// A thread's changes, in the conversation's place, with the thread beside them.
struct ThreadChangesPage: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticketID: String

    var body: some View {
        let reader = model.reader(of: ticketID, in: project.id)
        VStack(spacing: 0) {
            PaneHeader(title: "Changes") { CloseWide() }
            Hairline()
            if let ticket = reader.detail?.ticket ?? project.page?.tickets.first(where: { $0.id == ticketID }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { TicketChanges(ticket: ticket, reader: reader) }
                        .padding(24)
                        .frame(maxWidth: 1000, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
            } else {
                Spacer()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread-changes")
    }
}

/// One document a thread wrote, drawn as a page to read.
struct ThreadDocumentPage: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticketID: String
    let path: String

    var body: some View {
        let documents = ProjectThreadRule.documents(model.reader(of: ticketID, in: project.id).review)
        let index = documents.firstIndex { $0.path == path }
        VStack(spacing: 0) {
            PaneHeader(title: (path as NSString).lastPathComponent) {
                if let index, documents.count > 1 {
                    Text("\(index + 1) of \(documents.count)").font(Theme.caption).monospacedDigit().foregroundStyle(.secondary)
                    turn("chevron.up", "Previous Document", to: index - 1, of: documents)
                    turn("chevron.down", "Next Document", to: index + 1, of: documents)
                }
                if let index { CopyButton(text: documents[index].text, label: "Copy document") }
                ViewerButtons()
            }
            Hairline()
            if let index {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: path).font(Theme.meta).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if documents[index].missing > 0 {
                        Text("The daemon sends the start of a long file. \(documents[index].missing) more lines are not shown here.")
                            .font(Theme.caption).lineLimit(2)
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                DocumentReader(
                    project: project, subject: RemarkSubject(name: path, ticket: ticketID, version: nil),
                    text: documents[index].text, isMarkdown: true
                )
                .id(path)
            } else {
                ContentUnavailableView(
                    "This document is not among the changes", systemImage: "doc.text",
                    description: Text("It may have been merged, moved or removed since.")
                )
                .frame(maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread-document")
    }

    private func turn(_ icon: String, _ label: String, to index: Int, of documents: [ProjectThreadRule.Document]) -> some View {
        Button { model.look(.turn(.document(project: project.id, ticket: ticketID, path: documents[index].path))) } label: { Image(systemName: icon) }
            .buttonStyle(.icon)
            .disabled(!documents.indices.contains(index))
            .help(label)
            .accessibilityLabel(label)
    }
}

struct CloseWide: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.arrange(.narrow) } label: { Image(systemName: "xmark") }
            .buttonStyle(.icon)
            .help("Back to the conversation")
            .accessibilityLabel("Back to Conversation")
    }
}
