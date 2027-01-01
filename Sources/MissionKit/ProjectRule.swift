import Foundation
import LoomKit

// The rule behind project mode on the desktop: which tickets are threads in the
// inbox, which lane a ticket sits in, which controls a ticket draws, and the words
// the Projects destination and a ticket's pane say. It mirrors the web view's rule
// (loom packages/web_view/src/web_view/ticket_rule.gleam and
// packages/session_view/src/session_view/project_board.gleam), so the same ticket
// sits in the same group on both clients.
//
// The rule is pure. It reads no clock, calls no daemon and draws nothing, so a test
// states every decision with a fixed `now`.
//
// Three rules shape it.
//
// - A control exists only for an action the daemon listed for that ticket. The
//   stage is never read to decide one, because the daemon lists actions from the
//   engine's own rules, and a stage this client does not know would otherwise get
//   none or the wrong ones. An action word the client does not know has no control.
// - A stage is drawn with the daemon's own word, `person/check` included. This
//   client words what each stage means in a gloss beside it and never in place of it.
// - Every string in a ticket is external text. The decoders made it safe to draw,
//   and a view draws it with `Text(verbatim:)`.
//
// ## Flow
//
// `waiting` → `lane` → `controls` → `press` → `refusal`
//
// 1. `waiting` picks the tickets that need a person out of the boards, in the
//    board's own order.
// 2. `lane` says which inbox group a waiting ticket sits in.
// 3. `controls` says which controls the daemon's list leaves for one ticket.
// 4. `press` says whether a control asks again before it is sent.
// 5. `refusal` words the daemon's answer to an act that did not go through.

/// A project the app has read: the list's row, and the last page zero of its board
/// when one has answered. A project whose board did not read has no tickets here,
/// which is not the same as having none.
public struct ProjectState: Sendable, Equatable, Identifiable {
    public var summary: ProjectSummary
    public let page: ProjectPage?
    public var id: String { summary.id }

    public init(summary: ProjectSummary, page: ProjectPage?) {
        self.summary = summary
        self.page = page
    }
}

extension ProjectState {
    /// The projects of every machine in one list. A name that is used on two machines says which
    /// one it is on, in each place a name is drawn and in the words a message can name it by. A
    /// name used twice on one machine is left alone, since the machine would tell nothing.
    public static func merged(_ machines: [(name: String, projects: [ProjectState])]) -> [ProjectState] {
        var holders: [String: Set<Int>] = [:]
        for (index, machine) in machines.enumerated() {
            for project in machine.projects { holders[project.summary.ownName.lowercased(), default: []].insert(index) }
        }
        return machines.flatMap { machine in
            machine.projects.map { project in
                guard holders[project.summary.ownName.lowercased(), default: []].count > 1 else { return project }
                var project = project
                project.summary.machine = ProjectText.safe(machine.name, limit: 64)
                return project
            }
        }
    }
}

/// A ticket with the address that opens it.
public struct ProjectTicketRef: Sendable, Equatable {
    public let project: String
    public let projectName: String
    public let ticket: ProjectTicket

    public init(project: String, projectName: String, ticket: ProjectTicket) {
        self.project = project
        self.projectName = projectName
        self.ticket = ticket
    }
}

/// Which inbox group a waiting ticket sits in.
public enum TicketLane: Sendable, Equatable {
    /// The worker waits for an answer or a decision the person owes it: "Needs you".
    case answering
    /// The work is finished and waits to be read, `person/review` or `person/check`:
    /// "To review".
    case reviewing
}

/// One thing a person can do to a ticket.
public enum TicketControl: Sendable, Equatable, Hashable {
    /// Answer the open question. The sequence number is the question's as the pane
    /// was drawn, and the daemon refuses an answer to any other.
    case answer(seq: Int)
    case recheck, retry, close, publish, stop

    /// The word on the button.
    public var title: String {
        switch self {
        case .answer: return "Answer"
        case .recheck: return "Check Again"
        case .retry: return "Retry"
        case .close: return "Close Ticket"
        case .publish: return "Publish"
        case .stop: return "Stop"
        }
    }

    /// The act that needs no text, or nil for an answer.
    public var act: TicketAct? {
        switch self {
        case .answer: return nil
        case .recheck: return .recheck
        case .retry: return .retry
        case .close: return .close
        case .publish: return .publish
        case .stop: return .stop
        }
    }

    /// Whether a first press only asks. Close and Stop end work and cannot be
    /// undone, and Publish pushes a branch and opens a pull request, so each asks
    /// once on a button that names the act. Retry, Check Again and Answer are sent.
    public var needsConfirmation: Bool {
        switch self {
        case .close, .stop, .publish: return true
        case .answer, .recheck, .retry: return false
        }
    }

    /// What the confirmation says the act does.
    public var consequence: String {
        switch self {
        case .close: return "Accepts the work and ends the ticket. A later message can reopen it."
        case .stop: return "Withdraws the ticket's mandate. The ticket can never resume."
        case .publish: return "Pushes the ticket's head to the project's remote and opens a pull request, whatever the check said."
        case .answer, .recheck, .retry: return ""
        }
    }
}

public enum ProjectRule {
    // MARK: The sidebar entry

    /// Whether the sidebar draws a Projects entry. It is drawn when any project
    /// exists, and also when a daemon has answered `projects.list` with none, because
    /// a person with no project can only find New Project through this entry's empty
    /// state. A daemon that has no project table never answers, so it stays hidden.
    public static func offersEntry(projectCount: Int, daemonsAnswering: Int) -> Bool {
        projectCount > 0 || daemonsAnswering > 0
    }

    // MARK: Waiting tickets

    /// The tickets that need a person, project by project in the order given and
    /// within a project in the board's order. A project whose board did not read has
    /// none.
    public static func waiting(_ projects: [ProjectState]) -> [ProjectTicketRef] {
        projects.flatMap { project -> [ProjectTicketRef] in
            guard let page = project.page else { return [] }
            return ordered(page.tickets).filter(\.stage.needsPerson)
                .map { ProjectTicketRef(project: project.id, projectName: project.summary.name, ticket: $0) }
        }
    }

    /// Needs-a-person tickets first, by the web view's stage order, then the newest
    /// opened first, a ticket with no time after those with one, then by id.
    public static func ordered(_ tickets: [ProjectTicket]) -> [ProjectTicket] {
        tickets.sorted { left, right in
            let (a, b) = (left.stage.urgency, right.stage.urgency)
            if a != b { return a < b }
            switch (left.openedMs, right.openedMs) {
            case (let x?, let y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return left.id.utf8.lexicographicallyPrecedes(right.id.utf8)
            }
        }
    }

    /// The lane of a waiting ticket. A review or a check is read, and every other
    /// stage that needs a person is a question or a failure the person answers.
    public static func lane(of ticket: ProjectTicket) -> TicketLane { lane(at: ticket.stage) }

    private static func lane(at stage: ProjectStage) -> TicketLane {
        switch stage {
        case .personReview, .personCheck: return .reviewing
        default: return .answering
        }
    }

    // MARK: Words

    /// What a stage means, in a few words beside the daemon's own word. The word is
    /// never replaced: a client that renamed `person/check` would hide the open
    /// question of what to call it.
    public static func gloss(_ stage: ProjectStage) -> String {
        switch stage {
        case .personDelivery: return "a message never reached the worker"
        case .personAnswer: return "the worker asked a question"
        case .personReview: return "the work waits for your review"
        case .personBlocked: return "the worker reported itself blocked"
        case .personFailed: return "the worker could not start"
        case .personCheck: return "the check failed and nobody is handling it"
        case .queued: return "waiting for a session"
        case .idle: return "nothing is running and nothing is wanted"
        case .working: return "a worker is on it"
        case .ended(let outcome): return "ended: \(outcome)"
        case .unknown: return "a stage this app does not know"
        }
    }

    /// The ticket's name on a row: its title, or "Untitled ticket".
    public static func titleWords(_ ticket: ProjectTicket) -> String {
        ticket.title.map(InboxRule.oneLine) ?? "Untitled ticket"
    }

    /// The one line a ticket row says under its name: the daemon's stage word, then
    /// the first thing the ticket has to say, which is the open question, the
    /// reason a worker could not start, the check's own sentence or the host's
    /// reason it waits for review. The line is cut like a session row's.
    public static func head(_ ref: ProjectTicketRef) -> String {
        let ticket = ref.ticket
        let detail: String?
        if let question = ticket.question {
            detail = question.text
        } else if let failure = ticket.failure {
            detail = failure
        } else if let check = ticket.check, check.outcome == .failed {
            detail = "Check failed" + (check.cause.map { " (\($0))" } ?? "")
        } else {
            detail = ticket.review
        }
        let line = detail.flatMap { text in
            text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        let lead = "\(ref.projectName) \u{00B7} \(ticket.stage.word)"
        return InboxRule.cut(line.map { "\(lead) \u{00B7} \(InboxRule.oneLine($0))" } ?? lead)
    }

    /// How long ago a ticket's opening message arrived, or nothing when the daemon
    /// no longer holds that message. An age is never taken from when this app first
    /// saw the ticket.
    public static func age(_ ticket: ProjectTicket, now: Int) -> InboxAge? {
        InboxRule.age(since: ticket.openedMs, now: now)
    }

    /// Why the ticket was allowed to exist, as a sentence, or nothing when the
    /// daemon did not say.
    public static func mandateWords(_ mandate: ProjectMandate?) -> String? {
        guard let mandate else { return nil }
        let who = mandate.actor.isEmpty ? mandate.source : "\(mandate.actor) via \(mandate.source)"
        let how: String
        switch mandate.via {
        case "composer": how = "asked for it"
        case "addressed": how = "addressed the router"
        case "follow_up": how = "followed up"
        case "overheard": how = "was overheard"
        case "automation": how = "an automation started it"
        case "rule": how = "a rule matched"
        default: how = mandate.via.isEmpty ? "started it" : mandate.via
        }
        let strength: String?
        switch mandate.strength {
        case "explicit": strength = "Explicit"
        case "inferred": strength = "Inferred"
        default: strength = mandate.strength.isEmpty ? nil : mandate.strength
        }
        let sentence = who.isEmpty ? how : "\(who) \(how)"
        return strength.map { "\($0): \(sentence)" } ?? sentence
    }

    /// The count of tickets by stage as the project row says it: the daemon's words
    /// with their counts, such as "2 person/answer \u{00B7} 1 working", or "No tickets".
    public static func countWords(_ summary: ProjectSummary) -> String {
        let stages = summary.stages
        guard !stages.isEmpty else { return "No tickets" }
        return stages.map { "\($0.count) \($0.stage.word)" }.joined(separator: " \u{00B7} ")
    }

    /// How many of a project's tickets need a person, from the list's counts.
    public static func needing(_ summary: ProjectSummary) -> Int {
        // The engine's own count, from a daemon that sends it, before one derived from stage words.
        if let told = summary.needsPerson { return told }
        return summary.stages.filter(\.stage.needsPerson).reduce(0) { $0 + $1.count }
    }

    /// The waiting tickets a project's counts hold and its board does not carry, by lane, as
    /// the inbox tells them apart. The engine's own count can exceed the stages it named, and
    /// what it does not explain is taken to need the owner. Before a board has read, that is
    /// every waiting ticket.
    static func unlistedWaiting(_ project: ProjectState) -> (answering: Int, reviewing: Int) {
        let reviewing = project.summary.stages
            .filter { $0.stage.needsPerson && lane(at: $0.stage) == .reviewing }.reduce(0) { $0 + $1.count }
        let listed = (project.page?.tickets ?? []).filter(\.stage.needsPerson)
        let read = listed.filter { lane(of: $0) == .reviewing }.count
        return (
            max(0, needing(project.summary) - reviewing - (listed.count - read)),
            max(0, reviewing - read)
        )
    }

    /// How many tickets that need a person the list's counts hold and page zero of the
    /// board does not carry. The inbox says so, so its badge and its rows do not
    /// silently disagree. A board that has not read leaves out nothing it knows of.
    public static func leftOutWaiting(_ project: ProjectState) -> Int {
        guard let page = project.page else { return 0 }
        return max(0, needing(project.summary) - page.tickets.filter(\.stage.needsPerson).count)
    }

    // MARK: Project sessions in the inbox

    /// Whether the inbox lists a session. A session that is not a project's is always
    /// listed. A project's router or worker is left out of the conversation list, but
    /// when its activity reports an approval, or the attention feed holds an ask or a
    /// stuck strand for it, it waits on the owner under the owner's policy and nothing
    /// else would show it, so it is listed.
    public static func listsThread(standing: ProjectStanding?, activity: SessionActivity?, feed: AttentionRow?) -> Bool {
        guard standing != nil else { return true }
        let approving = (activity?.approvals ?? 0) > 0
        let asking = feed.map { $0.asks.count > 0 || $0.stuck.count > 0 } ?? false
        return approving || asking
    }

    /// The name such a thread is drawn under: the project's worker for a ticket, or its
    /// router, so the row says whose session is asking.
    public static func threadName(standing: ProjectStanding, projects: [ProjectState]) -> String {
        switch standing {
        case .router(let project):
            return "Router of \(projects.first { $0.id == project }?.summary.name ?? "a project")"
        case .worker(let project, let ticket):
            let found = projects.first { $0.id == project }?.page?.tickets.first { $0.id == ticket }
            return "Worker for ticket \(found?.title.map(InboxRule.oneLine) ?? ticket)"
        }
    }

    // MARK: Router

    /// What a session is doing, in a word, from the daemon's activity read. A session
    /// the daemon gave no report for reads as not read, never as idle.
    public static func activityWords(_ activity: SessionActivity?) -> String {
        guard let activity else { return "not read" }
        switch activity.state {
        case .needsYou: return "needs you"
        case .working: return "working"
        case .idle: return "idle"
        case .unknown: return "not read"
        }
    }

    /// How long ago the router declined a message, or nothing when the daemon sent no
    /// time.
    public static func declinedAge(_ item: ProjectUnrouted, now: Int) -> String? {
        InboxRule.age(since: item.atMs, now: now)?.words
    }

    /// The words for offering a declined message again.
    public static func requeueRefusal(code: String, message: String) -> String {
        switch code {
        case "bad_request":
            let said = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return said.isEmpty || said == "request refused" ? "That message is not waiting." : ProjectText.safe(said, limit: 600)
        case "forbidden": return "Only the owner can offer a message again."
        case "not_found": return "The project or message is gone."
        default: return "The daemon refused it (\(ProjectText.safe(code, limit: 32)))."
        }
    }

    // MARK: A ticket's changes

    /// What the Changes section can say before a read: nothing without a worker
    /// session, and a saved session's tree is not read, since reading it would mean
    /// resuming a session the owner did not choose to resume.
    public static func changesPrecondition(session: String?, state: SessionState?) -> String? {
        guard session != nil else { return "No worker session is bound to this ticket yet." }
        guard let state else { return "The worker's session is not listed on this daemon." }
        guard state.isResident else { return "The worker's session is \(state.label.lowercased()), so its working tree is not read." }
        return nil
    }

    /// The caption under the changes. The files and lines are the worker's own work and
    /// are drawn as text, so the caption says whose they are and what reports them. Measured
    /// against a daemon, the read lists the files a worker committed as well as those it
    /// left uncommitted, so the caption claims no more than the daemon's own report.
    public static let changesCaption =
        "Untrusted text from the worker. The daemon reports its session's working tree; this is not a check of the work."

    /// The words for a session that reports no change.
    public static func cleanTreeWords(_ review: ReviewRead) -> String? {
        review.files.isEmpty ? "The worker's session reports no change." : nil
    }

    /// What the router's session is doing, in a few words, from the session list's
    /// record of it. A router the list does not hold reads as not running, never as
    /// healthy.
    public static func routerWords(_ state: SessionState?) -> String {
        guard let state else { return "Router session not listed" }
        return state.isResident ? "Router running" : "Router saved"
    }

    // MARK: Controls

    /// The controls a ticket draws, in a fixed order: Answer, Check Again, Retry,
    /// Close, Publish, Stop. Each is there only when the daemon lists its action. An
    /// answer also needs the open question whose number it carries. Publish is
    /// listed by the daemon only while the project's publish setting is on, and an
    /// action this client does not know has no control.
    public static func controls(_ ticket: ProjectTicket) -> [TicketControl] {
        var controls: [TicketControl] = []
        if ticket.offers(.answer), let question = ticket.question { controls.append(.answer(seq: question.seq)) }
        if ticket.offers(.recheck) { controls.append(.recheck) }
        if ticket.offers(.retry) { controls.append(.retry) }
        if ticket.offers(.close) { controls.append(.close) }
        if ticket.offers(.publish) { controls.append(.publish) }
        if ticket.offers(.stop) { controls.append(.stop) }
        return controls
    }

    // MARK: Words for an act

    /// What an act came to once the ticket was read again: what was done, and the
    /// stage the ticket is in now, so a pane that outlives the act's row still says
    /// what happened. The stage is the daemon's word.
    public static func done(_ control: TicketControl, stage: ProjectStage?) -> String {
        let did: String
        switch control {
        case .answer: did = "Answered"
        case .recheck: did = "Check started"
        case .retry: did = "New worker asked for"
        case .close: did = "Closed"
        case .publish: did = "Publishing asked for"
        case .stop: did = "Stopped"
        }
        guard let stage else { return did }
        return "\(did) \u{00B7} the ticket is now \(stage.word)"
    }

    /// The words for an act the daemon refused. A `bad_request` carries the
    /// project's own sentence, which is shown as it came; every other code is made
    /// into a sentence here, and nothing a person or a worker wrote is used.
    public static func refusal(code: String, message: String, control: TicketControl) -> String {
        switch code {
        case "conflict":
            if case .answer = control { return "The question changed. Read it again before answering." }
            return "The ticket changed. Read it again."
        case "forbidden": return "Only the owner can do that."
        case "not_found": return "The project or ticket is gone."
        case "bad_request":
            let said = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return said.isEmpty || said == "request refused" ? "The daemon refused it." : ProjectText.safe(said, limit: 600)
        case "unavailable": return "The daemon could not take it now. Try again."
        default: return "The daemon refused it (\(ProjectText.safe(code, limit: 32)))."
        }
    }
}
