import LoomCore
import LoomKit
import LoomShell
import MissionKit
import SwiftUI

// The Insights tab of a session's panel (docs/design-notes/session-insights.md in Loom,
// section 9.2), and the same cards above an inbox timeline (section 9.3). Which words and
// which cards the tab shows is `MissionKit.SessionInsightsPage`, worked out from the feed's
// reads for this one session. This file draws, and it draws with the views the Insights page
// already has: `CalloutView`, `GroupView` and `InsightCardView`. It adds nothing to a card.
//
// Every word a session wrote is drawn with `Text(verbatim:)` by those views, so a model's
// text is plain text here too: never Markdown, never a link.
//
// ## Flow
//
// `SessionInsightsView` owns the page's `InsightsPageState` and runs the same reducer the
// feed does for a card, a fold and a mark. A press of "Mark caught up" leaves through
// `catchUp`, which the host sends, and the tab changes only when the next read shows it. The
// menu's two commands leave through `turnOff` and `deleteInsights`, which answer with words
// when they failed. `SessionInsightsThread` draws the thread of an inbox row from the same page.

/// What the tab's menu can do. Each answers nil when it worked, and the words when it did not.
struct SessionInsightsMenu {
    /// Nil when there is nothing to turn off, so the menu does not offer it.
    let turnOff: (() async -> String?)?
    let deleteInsights: () async -> String?
}

struct SessionInsightsView: View {
    enum Layout {
        case scrolling
        case fullHeight
    }

    let page: SessionInsightsPage
    let clock: InsightsClock
    let sources: [InsightCardRef: InsightsSourceReading]
    let menu: SessionInsightsMenu?
    let saveMark: ((InsightsCardMark) async -> InsightsMarkAnswer)?
    let catchUp: (InsightsMarkRequest) -> Void
    let open: (InsightsOpen) -> Void

    /// Reports that a card was opened, so its records are read. Nil in a view with no daemon.
    let wantSources: ((InsightCardRef) -> Void)?

    @State private var state: InsightsPageState
    @State private var isSettledOpen = false
    @State private var isConfirmingDelete = false
    @State private var notice: String?

    init(
        page: SessionInsightsPage, clock: InsightsClock, sources: [InsightCardRef: InsightsSourceReading] = [:],
        initial: InsightsPageState = InsightsPageState(), menu: SessionInsightsMenu? = nil,
        saveMark: ((InsightsCardMark) async -> InsightsMarkAnswer)? = nil,
        catchUp: @escaping (InsightsMarkRequest) -> Void = { _ in }, open: @escaping (InsightsOpen) -> Void = { _ in },
        settledOpen: Bool = false, wantSources: ((InsightCardRef) -> Void)? = nil
    ) {
        self.page = page
        self.clock = clock
        self.sources = sources
        self.menu = menu
        self.saveMark = saveMark
        self.catchUp = catchUp
        self.open = open
        self.wantSources = wantSources
        _state = State(initialValue: initial)
        _isSettledOpen = State(initialValue: settledOpen)
    }

    private var card: InsightsSessionCard { page.card }

    private func act(_ action: InsightsAction) {
        let outcome = InsightsPage.reduce(state, action, board: page.board)
        state = outcome.state
        guard let event = outcome.event else { return }
        switch event {
        case .cardMark(let mark):
            guard let saveMark else { return }
            let ref = InsightCardRef(session: mark.session, id: mark.card)
            Task { act(.markAnswered(ref, await saveMark(mark))) }
        case .open(let target):
            open(target)
        case .cardOpened(let ref):
            wantSources?(ref)
        case .openNowChanged, .markAllCaughtUp:
            break
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let notice {
                Text(verbatim: notice).font(Theme.caption.weight(.semibold))
            }
            markRow
            if let words = page.emptyWords {
                Text(verbatim: words)
                    .font(Theme.body)
                    .foregroundStyle(InsightsText.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if hasBody { content }
        }
        .sheet(isPresented: $isConfirmingDelete) {
            DeleteInsightsConfirmView(
                confirm: {
                    guard isConfirmingDelete else { return }
                    isConfirmingDelete = false
                    Task { notice = await menu?.deleteInsights() }
                },
                cancel: { isConfirmingDelete = false }
            )
        }
    }

    private var hasBody: Bool {
        !card.callouts.isEmpty || !card.notes.isEmpty || !page.groups.isEmpty || page.fold != nil || page.settled != nil
    }

    // MARK: Header

    /// The name, the state, what the Insights cover, and the menu.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                InsightStateGlyph(run: card.run)
                Text(verbatim: card.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if let words = card.workspaceWords {
                    Text(verbatim: words).font(Theme.caption).foregroundStyle(InsightsText.quiet).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(SessionInsightsPage.trialWords)
                    .font(Theme.caption.weight(.semibold))
                    .foregroundStyle(InsightsText.quiet)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                    .accessibilityLabel("Trial feature")
                if menu != nil { actions }
            }
            InsightsHeadLine(card: card, parts: .withoutWorkspace)
                .padding(.leading, 18)
        }
    }

    private var actions: some View {
        Menu {
            if let turnOff = menu?.turnOff { Button("Turn off for this session") { Task { notice = await turnOff() } } }
            Button("Delete insights\u{2026}", role: .destructive) { isConfirmingDelete = true }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Insights for this session")
        .accessibilityLabel("Insights menu")
    }

    /// "5 new since Mon 18:00", and the one press that moves the mark.
    @ViewBuilder
    private var markRow: some View {
        if card.pillWords != nil || page.markWords != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { markParts }
                VStack(alignment: .leading, spacing: 6) { markParts }
            }
        }
        if let words = page.staysNewWords {
            Text(verbatim: words)
                .font(Theme.caption)
                .foregroundStyle(InsightsText.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var markParts: some View {
        HStack(spacing: 8) {
            if let pill = card.pillWords {
                Text(verbatim: pill)
                    .font(Theme.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                    .fixedSize()
            }
            if let since = page.sinceWords {
                Text(verbatim: since).font(Theme.body).foregroundStyle(InsightsText.quiet)
            }
        }
        if let words = page.markWords, let request = page.mark {
            Spacer(minLength: 0)
            Button { catchUp(request) } label: { Text(verbatim: words) }
                .buttonStyle(.quiet)
                .controlSize(.small)
                .help("Moves your place to here. Opening the tab never does.")
        }
    }

    // MARK: Cards

    private var content: some View {
        let openCard = page.board.openCard(state)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(card.callouts) { callout in
                CalloutView(callout: callout, act: act)
            }
            ForEach(card.notes, id: \.self) { words in note(words) }
            ForEach(page.groups) { group in
                GroupView(group: group, clock: clock, sources: sources, state: state, openCard: openCard, act: act)
            }
            if let fold = page.fold {
                folded(fold, isOpen: Binding(get: { state.openFolds.contains(card.id) }, set: { _ in act(.toggleFold(card.id)) }), openCard: openCard)
            }
            if let settled = page.settled {
                folded(settled, isOpen: $isSettledOpen, openCard: openCard)
            }
            if let words = card.incompleteWords { note(words) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .surface()
        .clipShape(.rect(cornerRadius: Theme.radius))
        .accessibilityElement(children: .contain)
    }

    private func note(_ words: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            Text(verbatim: words)
                .font(Theme.caption)
                .foregroundStyle(InsightsText.quiet)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func folded(_ fold: InsightsFold, isOpen: Binding<Bool>, openCard: InsightCardRef?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            DisclosureGroup(isExpanded: isOpen) {
                ForEach(fold.groups) { group in
                    GroupView(group: group, clock: clock, sources: sources, state: state, openCard: openCard, act: act)
                }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: fold.title).font(Theme.label)
                    Text(verbatim: fold.detail).font(Theme.caption).foregroundStyle(InsightsText.quiet)
                }
            }
            .padding(12)
        }
    }
}

/// The confirmation before a session's insights are deleted. It says what goes and what stays, and
/// the button is the only way through: nothing is deleted by opening the menu.
struct DeleteInsightsConfirmView: View {
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(SessionInsightsWords.DeleteConfirmation.title).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 4) {
                Text("This removes").font(Theme.label).foregroundStyle(InsightsText.quiet)
                ForEach(SessionInsightsWords.DeleteConfirmation.removes, id: \.self) { words in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "\u{2022}").foregroundStyle(InsightsText.quiet)
                        Text(verbatim: words).font(Theme.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(SessionInsightsWords.DeleteConfirmation.keeps).font(Theme.body).fixedSize(horizontal: false, vertical: true)
            Text(SessionInsightsWords.DeleteConfirmation.afterwards)
                .font(Theme.caption)
                .foregroundStyle(InsightsText.quiet)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { cancel() }
                    .keyboardShortcut(.cancelAction)

                // Return does not delete: the destructive button is pressed on purpose.
                Button(SessionInsightsWords.DeleteConfirmation.button, role: .destructive) { confirm() }
                    .buttonStyle(.filled)
                    .accessibilityLabel("Delete this session's insights")
            }
        }
        .padding(20)
        .frame(minWidth: 300, idealWidth: 440, maxWidth: 440)
    }
}

/// The thread an inbox update or review opens with: "Where it stands" and the cards that are
/// new, drawn with the same card views as the tab, and nothing else of it.
struct SessionInsightsThread: View {
    let page: SessionInsightsPage
    let clock: InsightsClock
    let saveMark: ((InsightsCardMark) async -> InsightsMarkAnswer)?

    @State private var state = InsightsPageState()

    private func act(_ action: InsightsAction) {
        let outcome = InsightsPage.reduce(state, action, board: page.board)
        state = outcome.state
        guard case .cardMark(let mark)? = outcome.event, let saveMark else { return }
        let ref = InsightCardRef(session: mark.session, id: mark.card)
        Task { act(.markAnswered(ref, await saveMark(mark))) }
    }

    var body: some View {
        let groups = page.thread
        let openCard = page.board.openCard(state)
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups) { group in
                    GroupView(group: group, clock: clock, sources: [:], state: state, openCard: openCard, act: act)
                }
            }
            .padding(.bottom, 4)
            .surface()
            .clipShape(.rect(cornerRadius: Theme.radius))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Insights for this session")
        }
    }
}

/// The count of new Insights cards on an Updates row. It is information and not a need, so it is a
/// quiet outlined capsule and never the colour of a need.
struct NewCardsBadge: View {
    let words: String

    var body: some View {
        Text(verbatim: words)
            .font(Theme.caption.weight(.semibold))
            .foregroundStyle(InsightsText.quiet)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .fixedSize()
            .accessibilityLabel(words)
    }
}

/// The offer to turn a session's Insights on, which names who would read the session before the
/// owner approves. What it shows and when is `LoomCore.InsightsTurnOn`; this view draws it.
struct TurnOnOffer: View {
    let host: InsightsTurnOnHost
    let session: InsightSessionID
    let control: ControlClient

    var body: some View {
        TurnOnOfferView(
            phase: host.core.phase, isBusy: host.core.isBusy,
            ask: { host.ask(session: session, control: control) },
            approve: { host.approve(session: session, control: control) },
            dismiss: { host.dismiss(session: session, control: control) }
        )
    }
}

/// The offer drawn from a phase, so the debug preview draws the same view with no daemon.
struct TurnOnOfferView: View {
    let phase: InsightsTurnOn.Phase
    let isBusy: Bool
    let ask: () -> Void
    let approve: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch phase {
            case .idle:
                Button("Turn on Insights for this session…", action: ask).buttonStyle(.quiet)
            case .done:
                // On, and the next read has not yet moved the status. No second press is offered.
                Text("Insights are on. Reading…").font(Theme.body).foregroundStyle(InsightsText.quiet)
            case .probing:
                ProgressView().controlSize(.small)
            case .offering(let recipient), .approving(let recipient):
                Text("Turn on Insights?").font(Theme.label)
                Text(verbatim: recipient.words).font(Theme.body).foregroundStyle(InsightsText.quiet)
                HStack {
                    Button("Approve and turn on", action: approve).buttonStyle(.filled).disabled(isBusy)
                    Button("Not now", action: dismiss).buttonStyle(.quiet).disabled(isBusy)
                }
            case .declined(let words), .failed(let words):
                Text(verbatim: words).font(Theme.body).foregroundStyle(InsightsText.quiet)
                Button("Try again", action: ask).buttonStyle(.quiet)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(fill: Theme.tint, radius: Theme.radius)
    }
}
