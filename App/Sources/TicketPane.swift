import LoomKit
import Markup
import MissionKit
import SwiftUI

// A project ticket's pane: why it exists, the thread on its opening message, the
// worker's question and an answer box, the check's output with its cause, the
// assignments of its workers, and a control for every action the daemon lists.
// The inbox draws it for a ticket that waits on a person. A project's page draws a ticket as
// a thread instead (`ProjectThread.swift`), from the parts at the end of this file.
//
// Every string in it is external text. A title, an input and a check's output can
// come from a message anyone could write, and the decoders have already made them
// safe to draw, so each is drawn with `Text(verbatim:)` under a label that says
// whose words they are.

/// What a ticket's pane holds between draws: the last read of the ticket, an act
/// that is out, and the act the pane is asking about. What an act came to is kept on
/// the model (`AppModel.ticketResults`), so it outlives this pane.
@MainActor
@Observable
final class TicketReader {
    private(set) var detail: ProjectDetail?
    private(set) var unreadable = false
    private(set) var sending = false
    private(set) var confirming: TicketControl?
    private(set) var review: ReviewRead?
    private(set) var reviewWords: String?

    private var isReadingChanges = false
    private var pending: (ControlClient, String)?

    /// The session the held review was read from. A review of another session is not
    /// shown, so a retry that binds a new worker never draws the old one's files.
    private var reviewSession: String?

    /// Reads the worker session's files. A refusal is the daemon's own words and leaves
    /// the last read in place, drawn beside the words. A request made while one is out
    /// is kept, with its own client and session, and read when the first returns. A
    /// cancelled caller cannot close the connection (`ControlClient.request` runs the
    /// exchange apart from its caller), so this needs no task of its own.
    func readChanges(control: ControlClient?, session: String) async {
        guard let control else { return }
        if reviewSession != session {
            review = nil
            reviewWords = nil
            reviewSession = session
        }
        if isReadingChanges {
            pending = (control, session)
            return
        }
        isReadingChanges = true
        var next: (ControlClient, String)? = (control, session)
        while let (client, id) = next {
            pending = nil
            do {
                let read = try await client.review(sessionID: id)
                if reviewSession == id { review = read; reviewWords = nil }
            } catch {
                if reviewSession == id { reviewWords = ComposerModel.words(error) }
            }
            next = pending
        }
        isReadingChanges = false
    }

    func read(control: ControlClient?, project: String, ticket: String) async {
        guard let control else { return }
        do {
            detail = try await control.projectTicket(project, ticket: ticket)
            unreadable = false
        } catch {
            unreadable = detail == nil
        }
    }

    /// A press on a control. A control that needs confirmation only asks, and the
    /// confirmation is its own button, so one gesture cannot do both. A press while an
    /// act is out asks nothing.
    func press(
        _ control: TicketControl, ticket: ProjectTicket, daemon: DaemonConnection?, project: String, answer: String,
        answered: @escaping @MainActor () -> Void, record: @escaping @MainActor (TicketResult?) -> Void
    ) {
        guard !sending else { return }
        if control.needsConfirmation, confirming != control {
            confirming = control
            record(nil)
            return
        }
        confirming = nil
        perform(control, ticket: ticket, daemon: daemon, project: project, answer: answer, answered: answered, record: record)
    }

    /// A control the daemon no longer lists cannot be waiting on a confirmation, so a
    /// read that took the action away takes the question with it.
    func reconcile(_ controls: [TicketControl]) {
        if let asking = confirming, !controls.contains(asking) { confirming = nil }
    }

    func cancel() { confirming = nil }

    private func perform(
        _ control: TicketControl, ticket: ProjectTicket, daemon: DaemonConnection?, project: String, answer: String,
        answered: @escaping @MainActor () -> Void, record: @escaping @MainActor (TicketResult?) -> Void
    ) {
        guard let client = daemon?.control else {
            record(TicketResult(words: "The daemon is not connected.", isRefusal: true))
            return
        }
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .answer = control, text.isEmpty { return }
        sending = true
        record(nil)
        Task {
            defer { sending = false }
            do {
                switch control {
                case .answer(let seq): try await client.answerTicket(project, ticket: ticket.id, seq: seq, text: text)
                default: if let act = control.act { try await client.actOnTicket(act, project: project, ticket: ticket.id) }
                }
                if case .answer = control { answered() }
                await read(control: client, project: project, ticket: ticket.id)
                await daemon?.readProjectsNow()

                // The result is kept on the model, because the row this pane was opened
                // from may leave the inbox the moment the daemon moves the ticket, and
                // the pane that replaces it still says what was done.
                record(TicketResult(words: ProjectRule.done(control, stage: detail?.ticket.stage), isRefusal: false))
                return
            } catch LoomError.server(let code, let message, _) {
                record(TicketResult(words: ProjectRule.refusal(code: code, message: message, control: control), isRefusal: true))
            } catch {
                record(TicketResult(
                    words: "No reply arrived, so the outcome is unknown. Read the ticket again before trying again.", isRefusal: true
                ))
            }
            await read(control: client, project: project, ticket: ticket.id)
            await daemon?.readProjectsNow()
        }
    }
}

struct TicketPane: View {
    @Environment(AppModel.self) private var model
    let project: String
    let ticket: String
    @State private var reader = TicketReader()

    private var state: ProjectState? { model.projectStates.first { $0.id == project } }

    /// The answer being written, kept on the model by ticket so it survives a move
    /// down the list and so a test can write it without a key window.
    private var draft: Binding<String> {
        let key = ProjectSelection.ticket(project: project, ticket: ticket)
        return Binding(get: { model.ticketDrafts[key] ?? "" }, set: { model.ticketDrafts[key] = $0 })
    }

    /// The last read of the ticket when one has answered, which is newer than the
    /// board's row, and otherwise the board's row.
    private var current: ProjectTicket? {
        reader.detail?.ticket ?? state?.page?.tickets.first { $0.id == ticket }
    }

    var body: some View {
        Group {
            if let current {
                content(current)
            } else {
                ContentUnavailableView(
                    reader.unreadable ? "This ticket could not be read" : "This ticket is not listed",
                    systemImage: "ticket",
                    description: Text("It may have ended, or the project's board has not been read yet.")
                )
            }
        }
        .modifier(TicketReading(project: project, ticket: ticket, reader: reader))
        .accessibilityIdentifier("ticket-pane/\(project)/\(ticket)")
    }

    private func content(_ ticket: ProjectTicket) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(ticket)
                if let question = ticket.question { questionSection(ticket, question) }
                if let failure = ticket.failure { sentence("The worker could not start", failure) }
                if let check = ticket.check { PaneSection("The check") { TicketCheck(check: check) } }
                if let review = ticket.review { sentence("Why it waits for you", review) }
                if let url = ticket.pullRequest { pullRequest(url) }
                if let detail = reader.detail { threadSection(detail) }
                PaneSection("Changes") { TicketChanges(ticket: ticket, reader: reader) }
                TicketControls(project: project, ticket: ticket, reader: reader, controls: ProjectRule.controls(ticket))
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Header

    private func header(_ ticket: ProjectTicket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // The daemon's own word, `person/check` included.
                Text(verbatim: ticket.stage.word)
                    .font(Theme.caption)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.tintStrong, in: .rect(cornerRadius: 4))
                Text(verbatim: state?.summary.name ?? "").font(Theme.meta).foregroundStyle(.secondary)
            }
            Text(verbatim: ProjectRule.titleWords(ticket))
                .font(.system(size: 20, weight: .semibold)).textSelection(.enabled).lineLimit(3)
            Text(verbatim: ProjectRule.gloss(ticket.stage)).font(Theme.meta).foregroundStyle(.secondary)
            if let words = ProjectRule.mandateWords(ticket.mandate) {
                Text(verbatim: words).font(Theme.meta).foregroundStyle(.secondary)
            }
            if let age = ProjectRule.age(ticket, now: Int(Date().timeIntervalSince1970 * 1000)) {
                Text(age.words == "now" ? "opened just now" : "opened \(age.words) ago").font(Theme.meta).foregroundStyle(.secondary)
            }
        }
    }

    /// The pull request's address, which opens only when it is one a page may open.
    private func pullRequest(_ address: String) -> some View {
        PaneSection("Pull request") {
            if let url = LinkRule.destination(address).flatMap(URL.init(string:)) {
                Link(destination: url) { Text(verbatim: address) }.font(Theme.body)
            } else {
                Text(verbatim: address).font(Theme.body).textSelection(.enabled)
            }
        }
    }

    private func sentence(_ label: String, _ words: String) -> some View {
        PaneSection(label) {
            Text(verbatim: words).font(Theme.body).textSelection(.enabled)
        }
    }

    // MARK: Question

    private func questionSection(_ ticket: ProjectTicket, _ question: ProjectQuestion) -> some View {
        PaneSection("The worker asks") {
            // The question is the worker's text, so it is labelled as untrusted.
            Text("Untrusted text from the worker:").font(Theme.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: question.text).font(Theme.body).textSelection(.enabled)
                if !question.options.isEmpty {
                    Text(verbatim: "Options it offered: " + question.options.joined(separator: " \u{00B7} "))
                        .font(Theme.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.tint, in: .rect(cornerRadius: Theme.radiusInner))
            if ProjectRule.controls(ticket).contains(.answer(seq: question.seq)) {
                TextField("Your answer", text: draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...6)
                    .accessibilityLabel("Answer text")
                    .holdsThePane(while: draft.wrappedValue)
            }
        }
    }

    // MARK: Thread

    private func threadSection(_ detail: ProjectDetail) -> some View {
        PaneSection("Thread") {
            ForEach(Array(detail.inputs.enumerated()), id: \.offset) { _, input in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: Self.inputLabel(input)).font(Theme.caption).foregroundStyle(.secondary)
                    if let text = input.text {
                        Text(verbatim: text).font(Theme.body).textSelection(.enabled)
                    }
                }
            }
            if detail.inputs.isEmpty {
                Text("The ledger holds no text for this thread.").font(Theme.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(detail.assignments.enumerated()), id: \.offset) { _, assignment in
                Text(verbatim: "Worker \(assignment.seq): \(assignment.status)").font(Theme.meta).foregroundStyle(.secondary)
            }
        }
    }

    static func inputLabel(_ input: ProjectInput) -> String {
        let who = [input.actor, input.source.map { "via \($0)" }].compactMap { $0 }.joined(separator: " ")
        return "Untrusted text from " + (who.isEmpty ? "an unknown author" : who) + " \u{00B7} " + input.delivery
    }
}

// MARK: Parts a ticket's thread draws too

/// Reads an open ticket, and its worker's changes, while a view of it is on screen.
struct TicketReading: ViewModifier {
    @Environment(AppModel.self) private var model
    let project: String
    let ticket: String?
    let reader: TicketReader?

    private var state: ProjectState? { model.projectStates.first { $0.id == project } }

    private var current: ProjectTicket? {
        reader?.detail?.ticket ?? state?.page?.tickets.first { $0.id == ticket }
    }

    func body(content: Content) -> some View {
        content
            // The ticket is read again whenever the project's ledger moves, so a stage
            // the board has since changed is never acted on from an older read.
            .task(id: "\(project)/\(ticket ?? "")/\(state?.page?.revision ?? -1)") {
                guard let ticket, let reader else { return }
                await reader.read(control: model.daemon(holdingProject: project)?.control, project: project, ticket: ticket)
            }
            // The tree is read when the ticket is opened, and again when the owner asks or the
            // worker's session changes. A read spends the credential's allowance for workspace
            // reads, which the whole app shares, so a ledger that moves does not read it again.
            .task(id: "changes/\(project)/\(ticket ?? "")/\(current?.session ?? "")") {
                if let current, let reader { await model.readChanges(of: current, into: reader) }
            }
    }
}

extension AppModel {
    /// The state of the session a ticket's worker runs in, or nil when no daemon lists it.
    func workerState(_ ticket: ProjectTicket) -> SessionState? {
        ticket.session.flatMap { id in sessions.first { $0.id == id }?.state }
    }

    func readChanges(of ticket: ProjectTicket, into reader: TicketReader) async {
        guard let session = ticket.session,
              ProjectRule.changesPrecondition(session: session, state: workerState(ticket)) == nil else { return }
        await reader.readChanges(control: daemon(holding: session)?.control, session: session)
    }

    /// Presses one of a ticket's controls and keeps what it came to. An act the daemon took
    /// settles the ticket in the inbox.
    func press(_ control: TicketControl, of ticket: ProjectTicket, in project: String, reader: TicketReader, answer: String? = nil) {
        let key = ProjectSelection.ticket(project: project, ticket: ticket.id)
        reader.press(
            control, ticket: ticket, daemon: daemon(holdingProject: project), project: project, answer: answer ?? ticketDrafts[key] ?? ""
        ) { [weak self] in
            // An answer that was picked leaves the one being written.
            if answer == nil { self?.ticketDrafts[key] = "" }
        } record: { [weak self] result in
            self?.ticketResults[key] = result
            if result?.isRefusal == false { self?.settled(.ticket(project: project, ticket: ticket.id)) }
        }
    }
}

/// The worker's changes in the app's own diff view, red for what it removed and
/// green for what it added, read-only: a ticket's changes are judged here and
/// acted on with the controls, so there is no verdict, comment or find to stage.
struct TicketChanges: View {
    @Environment(AppModel.self) private var model
    let ticket: ProjectTicket
    let reader: TicketReader

    var body: some View {
        if let words = ProjectRule.changesPrecondition(session: ticket.session, state: model.workerState(ticket)) {
            Text(verbatim: words).font(Theme.caption).foregroundStyle(.secondary)
        } else {
            ReviewThread(
                review: reader.review, words: reader.reviewWords, commandWords: nil, finds: [], reads: [:], acting: false,
                outbox: .constant(ReviewOutbox()),
                readAgain: { Task { await model.readChanges(of: ticket, into: reader) } }
            ) { EmptyView() }
            if let review = reader.review, let words = ProjectRule.cleanTreeWords(review) {
                Text(verbatim: words).font(Theme.caption).foregroundStyle(.secondary)
            }

            // After a good read a failed one would otherwise be invisible, since the thread
            // draws the held review and keeps its own words for a first read only.
            if reader.review != nil, let words = reader.reviewWords {
                Text(verbatim: "The last read failed: \(words)").font(Theme.caption).foregroundStyle(Theme.failure)
            }
            HStack(spacing: 10) {
                if reader.review != nil {
                    Button("Read Changes Again") { Task { await model.readChanges(of: ticket, into: reader) } }.buttonStyle(.quiet).fixedSize()
                }
                Text(verbatim: ProjectRule.changesCaption).font(Theme.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// What the project's check made of the work, with what it printed.
struct TicketCheck: View {
    let check: ProjectCheck

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: checkLine(check)).font(Theme.body).textSelection(.enabled)
            if let note = check.note { Text(verbatim: note).font(Theme.caption).foregroundStyle(.secondary) }
            if let command = check.command {
                Text(verbatim: "$ " + command).font(Theme.code).textSelection(.enabled)
            }
            if let output = check.output, !output.isEmpty {
                // What a process printed while running the worker's code.
                Text("Output, as the check printed it:").font(Theme.caption).foregroundStyle(.secondary)
                Text(verbatim: output).font(Theme.code).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.tint, in: .rect(cornerRadius: Theme.radiusInner))
                    .accessibilityLabel("Check output")
            }
        }
    }

    private func checkLine(_ check: ProjectCheck) -> String {
        let outcome: String
        switch check.outcome {
        case .passed: outcome = "Passed"
        case .failed: outcome = "Failed"
        case .overridden: outcome = "A person published past it"
        case .unfinished: outcome = "Gave no result"
        case .waiting: outcome = "Not run yet"
        case .unknown(let word): outcome = word
        }
        let cause = check.cause.map { ", cause: \($0)" } ?? ""
        let handling = check.handling.map { ", handled by: \($0)" } ?? ""
        let commit = check.commit.isEmpty ? "" : " at \(check.commit.prefix(10))"
        return outcome + cause + handling + commit
    }
}

/// A button for each of `controls`, the question one of them asks before it acts, and what the
/// last act came to.
struct TicketControls: View {
    @Environment(AppModel.self) private var model
    let project: String
    let ticket: ProjectTicket
    let reader: TicketReader
    let controls: [TicketControl]

    private var key: ProjectSelection { .ticket(project: project, ticket: ticket.id) }

    /// Nothing is decided on a board no daemon stands behind.
    private var isConnected: Bool { model.daemon(holdingProject: project)?.state == .connected }

    var body: some View {
        let asking = reader.confirming.flatMap { controls.contains($0) ? $0 : nil }
        VStack(alignment: .leading, spacing: 10) {
            if let asking {
                Text(verbatim: asking.consequence).font(Theme.caption).foregroundStyle(.secondary)
            }
            // The pane beside a conversation is too narrow for every control on one row, and a
            // button that is cut short no longer says what it does.
            WrapLayout(spacing: 8) {
                ForEach(controls, id: \.self) { control in
                    Button(control.title) { model.press(control, of: ticket, in: project, reader: reader) }
                        .buttonStyle(.quiet)

                        // The control that is being asked about is off until the question is
                        // answered, so a double click on it cannot ask and confirm in one gesture.
                        .disabled(reader.sending || !isConnected || isEmptyAnswer(control) || asking == control)
                }
                if let asking {
                    Button("Confirm \(asking.title)") { model.press(asking, of: ticket, in: project, reader: reader) }
                        .buttonStyle(.filled)
                        .disabled(reader.sending || !isConnected)
                    Button("Keep") { reader.cancel() }.buttonStyle(.borderless)
                }
            }
            .onChange(of: ProjectRule.controls(ticket)) { _, now in reader.reconcile(now) }
            if let result = model.ticketResults[key] {
                Text(verbatim: result.words).font(Theme.caption)
                    .foregroundStyle(result.isRefusal ? Theme.failure : .secondary)
                    .accessibilityIdentifier("ticket-notice")
            }
        }
    }

    private func isEmptyAnswer(_ control: TicketControl) -> Bool {
        if case .answer = control { return (model.ticketDrafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return false
    }
}

/// The pane for a row of the inbox: a ticket draws its own, and every session
/// thread draws `InboxPane`.
struct ThreadPane: View {
    let row: InboxRow
    let items: [AttentionItem]
    @Binding var draft: String

    var body: some View {
        if case .ticket(let project, let ticket) = row.subject {
            TicketPane(project: project, ticket: ticket)
        } else {
            InboxPane(row: row, items: items, draft: $draft)
        }
    }
}
