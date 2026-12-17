import AppKit
import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// The Insights feed: one page of cards, a card for each session that has something
// to say and one row for the rest. What each card says, in what order and under
// which words is `MissionKit.InsightsRule`, which is pure and decides everything
// here. What the page remembers while it is open (the filter, the open card, "Open
// now", "Show all", the marks, the confirmation) is `InsightsPageState`, and
// `InsightsPage.reduce` is the one function that changes it. This file draws.
//
// Every word a session wrote (a name, a workspace, a card's text, a quote, an ask
// and its options) is drawn with `Text(verbatim:)`, so it is never read as
// Markdown, never becomes a link and is never looked up as a localized key. A view is
// identified by the daemon's opaque ids (a card's session and card id, a session's
// id), which are never drawn, so new data cannot move what the reader is using.
// Nothing a session wrote is an identity, and nothing is identified by its position
// on the page. Only an ask's options, which have no identity of their own, are
// identified by their position inside their ask.
//
// Nothing here reads a preference, a file or the daemon. The remembered setting for
// "Open now" arrives as the initial state, and a change leaves as an
// `InsightsEvent`, so whatever hosts the page decides where it is kept. Marking a
// card changes the page's state and sends one event. Confirming "Mark all caught up"
// sends one event with the list that was fixed when the confirmation opened.
//
// The answer to a card's mark (`InsightsAction.markAnswered`) is applied here, because
// the state is this view's own `@State` and an answer applied from outside it could be
// lost when the view is removed and added again, or applied to a state that is not the
// one that was waiting. The host gives the view `saveMark`, which performs the save and
// returns the answer, and the view runs the reducer on that answer exactly once. A host
// that gives none (the preview) receives the mark as an ordinary event.
//
// ## Flow
//
// `InsightsView` owns the state and the one `act` function that runs the reducer.
// Its parts take the board, the state and `act`, and draw: `InsightsOpenNowView`,
// `SessionCardView` (with `CalloutView`, `GroupView`, `InsightCardView` and the
// fold), `ExpandedSessionView` (one session across the page, its groups flowed into
// columns by `InsightsFeedLayout`), `OtherSessionsView` and, in a sheet,
// `InsightsConfirmView`. The number of columns follows the width the page measures
// for itself: `InsightsFeedLayout.columnCount`, and the columns share that width.

/// The colours of text on this page. The system's secondary text is about 3.9 to 1 on
/// a light background, under the 4.5 to 1 that small text needs, so this page does not
/// use it.
///
/// `quiet` is quieter than the main text, which is the label colour. The label colour
/// is black (light) or white (dark) at an alpha of about 0.85 (a card, which is
/// `Theme.tint` over the window, is 246 of 255 over a window of 255, and 0.04 of 0.85
/// gives that). Quiet text is black at 0.612 in the light theme and white at 0.714 in
/// the dark one, which are the label colour at 0.72 and at 0.84. At 0.9, as it was
/// before, it was 10.9 to 1 on the light window, which is hardly quieter than the
/// main text.
///
/// The contrast worked by hand over each background, from the colours measured in the
/// pictures (red, green and blue in brackets where they differ), with `Theme`'s
/// opacities taken at 0.85 of their value. Light theme: the window (255) 6.0 to 1; a
/// card (246) 5.9; the Open now strip (240) 5.8; a quote or a record on a card (231)
/// 5.6; the needs-you tint (234, 227, 221) 5.6; the stopped tint (234, 223, 223) 5.5;
/// an option on the needs-you tint (220, 214, 208) 5.3, which is the lowest. Dark
/// theme: the window (23) 9.8; a card (31) 9.0; the strip (37) 8.5; a quote or a
/// record on a card (44) 7.9; the needs-you tint (52, 43, 33) 7.8; the stopped tint
/// (53, 40, 39) 8.0; an option on the needs-you tint (64, 56, 46) 6.8, which is the
/// lowest. All are over 5 to 1, and none was measured by a program.
enum InsightsText {
    static let quiet = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark ? NSColor(white: 1, alpha: 0.714) : NSColor(white: 0, alpha: 0.612)
    })

    /// The newer records that are not covered. `Theme.attention` is 4.6 to 1 or more on
    /// a card in the light theme and 5.8 to 1 in the dark one, so it is used as it is.
    static let uncovered = Theme.attention

    /// The words of a Loom record, in the colour of its tone. `Theme.attention` and
    /// `Theme.failure` are fine on the window, but fall under 4.5 to 1 on the tints
    /// under a record (needs-you in the light theme, stopped in the dark one). These
    /// are a darker amber for the light theme and a lighter red for the dark one.
    static func tone(_ tone: InsightsCallout.Tone) -> Color {
        switch tone {
        case .needsYou: return Theme.adaptive(light: 0x7A4000, dark: 0xFCB860)
        case .stopped: return Theme.adaptive(light: 0x800C10, dark: 0xFFA89E)
        }
    }
}

/// The page.
struct InsightsView: View {
    /// Whether the page scrolls itself, or is laid out at its full height, which is
    /// how a picture of the whole page is drawn.
    enum Layout {
        case scrolling
        case fullHeight
    }

    let board: InsightsBoard
    let clock: InsightsClock

    /// The records behind a card, for the cards the host has read them for.
    let sources: [InsightCardRef: InsightsSourceReading]
    let layout: Layout

    /// Takes each event the page sends. It has no default, because a mark whose event
    /// is never answered would keep that card's buttons disabled.
    let send: (InsightsEvent) -> Void

    /// Saves one card's mark and says how it went. When it is given, a mark's event is
    /// not sent: the view saves the mark and applies the answer to its own state.
    let saveMark: ((InsightsCardMark) async -> InsightsMarkAnswer)?

    /// A "Mark all caught up" the daemon is still working on. The button says so and
    /// takes no second press, so a press never looks like it did nothing.
    let markingAll: Bool
    @State private var state: InsightsPageState

    /// The width the page was given, measured, from which the column count follows.
    @State private var width: CGFloat = 0

    init(
        board: InsightsBoard, clock: InsightsClock, sources: [InsightCardRef: InsightsSourceReading] = [:],
        initial: InsightsPageState = InsightsPageState(), layout: Layout = .scrolling,
        saveMark: ((InsightsCardMark) async -> InsightsMarkAnswer)? = nil, markingAll: Bool = false,
        send: @escaping (InsightsEvent) -> Void
    ) {
        self.board = board
        self.clock = clock
        self.sources = sources
        self.layout = layout
        self.saveMark = saveMark
        self.markingAll = markingAll
        self.send = send
        _state = State(initialValue: initial)
    }

    var body: some View {
        Group {
            switch layout {
            case .scrolling:
                ScrollViewReader { proxy in
                    ScrollView { page }
                        .onChange(of: state.reveal) { _, reveal in
                            guard let reveal else { return }
                            withAnimation { proxy.scrollTo(reveal.session, anchor: .top) }
                        }
                }
            case .fullHeight:
                page
            }
        }
        .sheet(isPresented: Binding(get: { state.confirmation != nil }, set: { if !$0 { act(.cancelConfirm) } })) {
            // The list in the sheet is the one fixed when it opened, and only that list
            // is confirmed, even if newer data has arrived since.
            if let fixed = state.confirmation {
                InsightsConfirmView(marking: fixed, confirm: { act(.confirm) }, cancel: { act(.cancelConfirm) })
            }
        }
    }

    /// Runs one thing a person did, and tells the host when the reducer says to.
    private func act(_ action: InsightsAction) {
        let outcome = InsightsPage.reduce(state, action, board: board)
        state = outcome.state
        guard let event = outcome.event else { return }

        // The answer comes back through the same reducer, which ignores it unless this
        // mark is still the one being saved for the card.
        if case .cardMark(let mark) = event, let saveMark {
            let ref = InsightCardRef(session: mark.session, id: mark.card)
            Task { act(.markAnswered(ref, await saveMark(mark))) }
        } else {
            send(event)
        }
    }

    private var page: some View {
        let openCard = board.openCard(state)
        return VStack(alignment: .leading, spacing: 14) {
            header
            controls
            if board.showsStrip(state) {
                InsightsOpenNowView(openNow: board.openNow, state: state, act: act)
            }
            if board.isEmpty {
                emptyState
            } else if let filling = board.expandedCard(state) {
                ExpandedSessionView(
                    card: filling, clock: clock, sources: sources, state: state, openCard: openCard,
                    columns: InsightsFeedLayout.columnCount(items: filling.groups.count, width: available, minColumn: InsightsFeedLayout.minGroupColumnWidth),
                    available: available, act: act
                )
                .id(filling.id)
            } else {
                boardColumns(openCard: openCard)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// The width the content has, inside the page's padding.
    private var available: Double { InsightsFeedLayout.contentWidth(pageWidth: Double(width)) }

    /// The sessions with cards, as columns that share the width equally, and the strip of
    /// the rest. The columns are as many as fit at the narrowest column width, so the
    /// page has no empty band. More sessions than columns go under the column with the
    /// least in it so far, and the page scrolls as a whole.
    @ViewBuilder
    private func boardColumns(openCard: InsightCardRef?) -> some View {
        let sessions = board.columnCards(state)
        let count = InsightsFeedLayout.columnCount(items: sessions.count, width: available)
        let columnWidth = InsightsFeedLayout.sessionColumnWidth(sessions: sessions.count, pageWidth: Double(width))
        let lists = InsightsFeedLayout.masonry(weights: sessions.map(\.weight), columns: count)
        if !sessions.isEmpty {
            HStack(alignment: .top, spacing: InsightsFeedLayout.gap) {
                ForEach(Array(lists.enumerated()), id: \.offset) { _, positions in
                    VStack(alignment: .leading, spacing: InsightsFeedLayout.gap) {
                        ForEach(positions, id: \.self) { position in
                            let card = sessions[position]
                            SessionCardView(
                                card: card, clock: clock, sources: sources, state: state, openCard: openCard, act: act,
                                groupColumns: InsightsFeedLayout.groupColumnCount(groups: card.groups.count, columnWidth: columnWidth),
                                columnWidth: columnWidth,
                                expand: { act(.expand(card.id)) }
                            )
                            .id(card.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        }
        let rows = board.stripRows(state)
        if !rows.isEmpty {
            OtherSessionsView(rows: rows, state: state, width: available, act: act)
        }
    }

    /// The headline and the sentence of counts on the left, and on the right the place the
    /// reader last caught up and the control that moves it. They stack when the page is narrow.
    private var header: some View {
        let words = board.header
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                headline(words)
                Spacer(minLength: 0)
                ledger(words)
            }
            VStack(alignment: .leading, spacing: 12) {
                headline(words)
                ledger(words)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headline(_ words: InsightsHeader) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: words.headline)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: words.summary).font(Theme.body).foregroundStyle(InsightsText.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "Last caught up", the button, and, when nothing can be marked, the one sentence
    /// that says why, under the button. An unavailable button is plain and disabled, so
    /// it never looks like a working one that did nothing.
    private func ledger(_ words: InsightsHeader) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 12) {
                if let caught = words.caughtUp {
                    Text(verbatim: caught).font(Theme.body).foregroundStyle(InsightsText.quiet)
                }
                markAll(words.mark)
            }
            if case .unavailable(let reason) = words.mark {
                Text(verbatim: reason)
                    .font(Theme.caption)
                    .foregroundStyle(InsightsText.quiet)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 340, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }

    /// The filter and "Open now", in one row when they fit and in two when they do not.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                filterPicker
                openNowToggle
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                filterPicker
                openNowToggle
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filterChoice: Binding<InsightsFilterID> {
        Binding(
            get: { board.filter(state).map { .session($0) } ?? .all },
            set: { choice in
                if case .session(let session) = choice { act(.filter(session)) } else { act(.filter(nil)) }
            }
        )
    }

    private var filterPicker: some View {
        Picker("Session", selection: filterChoice) {
            ForEach(board.filterChoices) { choice in
                Text(verbatim: choice.title).tag(choice.id)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()

        // The filter is as wide as its longest name needs, and never wider than 260
        // points. The frame comes first, so the ideal width it reports is clamped.
        .frame(maxWidth: 260, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Show one session")
    }

    /// The toggle works under a filter and is remembered as usual, but the strip it
    /// turns on stays hidden. `InsightsRule.openNowButton` words the button, its help
    /// and its label for each of the four cases.
    private var openNowToggle: some View {
        let words = InsightsRule.openNowButton(board: board, state: state)
        return Toggle(isOn: Binding(get: { state.showsOpenNow }, set: { act(.setOpenNow($0)) })) {
            Text(verbatim: words.title)
        }
        .toggleStyle(.button)
        .accessibilityLabel(words.label)
        .help(words.help)
    }

    /// The button. Available, it is the prominent one and a press opens the confirmation
    /// at once. Unavailable, it is a plain disabled button, and the reason is drawn under it
    /// (see `ledger`) and spoken in its label. While a catch-up is under way it says so
    /// and is disabled.
    @ViewBuilder
    private func markAll(_ control: InsightsMarkControl) -> some View {
        switch control {
        case .available where markingAll:
            Button {
            } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Marking caught up\u{2026}")
                }
            }
            .buttonStyle(.bordered)
            .disabled(true)
            .accessibilityLabel("Marking all caught up, in progress")
        case .available:
            Button("Mark all caught up") { act(.askToConfirm) }
                .buttonStyle(.borderedProminent)
                .help("Shows which sessions would be marked, to confirm.")
        case .unavailable(let reason):
            Button("Mark all caught up") { act(.askToConfirm) }
                .buttonStyle(.bordered)
                .disabled(true)
                .help(reason)
                .accessibilityLabel("Mark all caught up, unavailable. " + reason)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No sessions are listed yet.").font(Theme.label)
            Text("Insights appear here once a session has been read.").font(Theme.body).foregroundStyle(InsightsText.quiet)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }
}

// MARK: Open now

/// The strip of what is open now: Loom's records, what may be waiting on the
/// reader, and the open blockers and caveats. A line opens its card.
struct InsightsOpenNowView: View {
    let openNow: InsightsOpenNow
    let state: InsightsPageState
    let act: (InsightsAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Open now").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Each line opens its card below").font(Theme.caption).foregroundStyle(InsightsText.quiet)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14, alignment: .top)], alignment: .leading, spacing: 12) {
                lane("Loom's records", lines: openNow.records, list: nil)
                lane("May be waiting on you", lines: openNow.waiting, list: .waiting)
                lane("Open blockers and caveats", lines: openNow.problems, list: .problems)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(fill: Theme.tintStrong)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open now")
    }

    /// One list. Loom's records are never cut. A model-written list shows three
    /// lines and then "Show all".
    private func lane(_ title: String, lines: [InsightsOpenLine], list: InsightsList?) -> some View {
        let isAll = list.map { state.showingAll.contains($0) } ?? true
        let shown = isAll ? lines : Array(lines.prefix(InsightsRule.shownLines))
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.label).foregroundStyle(InsightsText.quiet).accessibilityAddTraits(.isHeader)
            if lines.isEmpty {
                Text("Nothing here.").font(Theme.caption).foregroundStyle(InsightsText.quiet)
            }
            ForEach(shown) { line in
                Button { act(.pressLine(line.target)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: line.text).font(Theme.body).lineLimit(4).multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if let tag = line.tagWords {
                                Text(tag).font(Theme.label).foregroundStyle(line.tone.map(InsightsText.tone) ?? InsightsText.quiet)
                            }
                            Text(verbatim: line.sessionName).font(Theme.meta).foregroundStyle(InsightsText.quiet).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(line.spoken)
            }
            if let list, lines.count > shown.count {
                Button("Show all \(lines.count)") { act(.showAll(list)) }
                    .buttonStyle(.link)
                    .accessibilityLabel("Show all \(lines.count) lines of \(title)")
            }

            // The open problems that are not shown are said under the list they belong to.
            if list == .problems, let words = openNow.notShownWords {
                Text(verbatim: words).font(Theme.caption).foregroundStyle(InsightsText.quiet)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: A session's card

/// The state glyph. Its shape differs as well as its colour, and the state is also
/// written in words beside it.
struct InsightStateGlyph: View {
    let run: InsightsRun

    var body: some View {
        Group {
            switch run {
            case .running:
                Circle().fill(.primary).frame(width: 8, height: 8)
            case .idle, .unknown:
                Circle().strokeBorder(.secondary, lineWidth: 1.4).frame(width: 8, height: 8)
            case .stopped:
                Rectangle().fill(Theme.failure).frame(width: 8, height: 8)
            case .saved:
                Rectangle().strokeBorder(.secondary, lineWidth: 1.4).frame(width: 7, height: 7).rotationEffect(.degrees(45))
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityHidden(true)
    }
}

/// One session's card: its head line, what Loom's records say, its groups of cards
/// and the fold of older ones.
struct SessionCardView: View {
    let card: InsightsSessionCard
    let clock: InsightsClock
    let sources: [InsightCardRef: InsightsSourceReading]
    let state: InsightsPageState
    let openCard: InsightCardRef?
    let act: (InsightsAction) -> Void

    /// How many columns the groups flow into inside this card: one in a narrow column, and
    /// several when few sessions leave the card wide.
    var groupColumns = 1

    /// The width of this card, from which the width of each group column follows.
    var columnWidth = 0.0

    /// Fills the page with this session's cards.
    let expand: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ForEach(card.callouts) { callout in
                CalloutView(callout: callout, act: act)
            }
            ForEach(card.notes, id: \.self) { words in
                note(words)
            }
            groups
            if let fold = card.fold {
                foldView(fold)
            }
            if let words = card.incompleteWords {
                note(words)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .surface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spokenName)
    }

    /// The groups, one under another in a narrow card, and in panels side by side, flowed by
    /// weight, in a wide one. No column is wider than a line of text should be.
    @ViewBuilder
    private var groups: some View {
        if groupColumns <= 1 {
            ForEach(card.groups) { group in
                GroupView(group: group, clock: clock, sources: sources, state: state, openCard: openCard, act: act)
                    .frame(maxWidth: InsightsFeedLayout.maxTextColumnWidth, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            let lists = InsightsFeedLayout.masonry(weights: card.groups.map { $0.cards.count + 1 }, columns: groupColumns)
            let each = InsightsFeedLayout.groupColumnWidth(columnWidth: columnWidth, columns: groupColumns, inset: 24)
            HStack(alignment: .top, spacing: InsightsFeedLayout.gap) {
                ForEach(Array(lists.enumerated()), id: \.offset) { _, positions in
                    VStack(alignment: .leading, spacing: InsightsFeedLayout.gap) {
                        ForEach(positions, id: \.self) { position in
                            GroupView(
                                group: card.groups[position], clock: clock, sources: sources, state: state, openCard: openCard,
                                act: act, hasTopRule: false
                            )
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .surface()
                        }
                    }
                    .frame(width: each, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(12)
        }
    }

    /// The name a screen reader says. It is built as a `String`, so it is never read
    /// as a localized key.
    private var spokenName: String { "Session " + card.name }

    /// The session's name, its pill and the control that fills the page with it. Return on
    /// the focused header does the same, and a card inside the column keeps Return for itself.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                InsightStateGlyph(run: card.run)
                Text(verbatim: card.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let pill = card.pillWords {
                    Text(verbatim: pill)
                        .font(Theme.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                        .fixedSize()
                }
                ExpandButton(name: card.name, isExpanded: false, action: expand)
            }
            InsightsHeadLine(card: card)
        }
        .padding(12)
        .focusable()
        .onKeyPress(.return) {
            expand()
            return .handled
        }
    }

    private func note(_ words: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            Text(verbatim: words)
                .font(Theme.caption)
                .foregroundStyle(InsightsText.quiet)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func foldView(_ fold: InsightsFold) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            DisclosureGroup(isExpanded: Binding(
                get: { state.openFolds.contains(card.id) }, set: { _ in act(.toggleFold(card.id)) }
            )) {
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

/// A session's head line: its workspace, its state, what its Insights cover and the records
/// newer than that, which the session card and the session tab both draw.
struct InsightsHeadLine: View {
    /// Which parts the line holds. The tab draws the workspace beside the name instead.
    enum Parts { case all, withoutWorkspace }

    let card: InsightsSessionCard
    var parts: Parts = .all

    /// How a part of the head line is drawn. The state is in medium weight, and a count
    /// of records the Insights do not cover is in the attention colour. "Covers
    /// everything" is not coloured.
    private enum HeadRole {
        case plain, state, uncovered
    }

    private var headParts: [(words: String, role: HeadRole)] {
        var found: [(words: String, role: HeadRole)] = []
        if parts == .all, let words = card.workspaceWords { found.append((words, .plain)) }
        found.append((card.stateWords, .state))
        if let words = card.coversWords { found.append((words, .plain)) }
        if let note = card.newer {
            if case .uncovered = note { found.append((note.words, .uncovered)) } else { found.append((note.words, .plain)) }
        }
        return found
    }

    /// The head line. A line breaks between its parts and never inside one, so "at
    /// least 14 newer records" stays whole when it can. Each part but the first is
    /// preceded by a dot that is a subview of its own, and `HeadLineLayout` draws it
    /// only when the part is on the same line as the part before, so a dot never ends
    /// a line. The dots are hidden from a screen reader, which reads the parts as one
    /// line.
    var body: some View {
        let shown = headParts
        return HeadLineLayout(spacing: 4) {
            ForEach(Array(shown.enumerated()), id: \.offset) { position, part in
                if position > 0 {
                    HeadLineDot().layoutValue(key: HeadLineRoleKey.self, value: .dot)
                }
                Text(verbatim: part.words)
                    .font(part.role == .state ? Theme.caption.weight(.medium) : Theme.caption)
                    .foregroundStyle(part.role == .uncovered ? InsightsText.uncovered : InsightsText.quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Lays its children out in a row and starts a new row only when one will not fit.
private struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: ProposedViewSize(width: bounds.width, height: nil)
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        var origins: [CGPoint] = []
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}

/// What a subview of a head line is: a part, or the dot that goes before a part.
private enum HeadLineRole {
    case part, dot
}

/// How `HeadLineLayout` tells a dot from a part, by what the subview says and not by
/// its position.
private struct HeadLineRoleKey: LayoutValueKey {
    static let defaultValue = HeadLineRole.part
}

/// The separator before a part of the head line. It is a subview of its own, so the
/// layout can leave it out where a line would end with it. Inside a frame of no size
/// it draws nothing, which is how the layout leaves it out.
private struct HeadLineDot: View {
    var body: some View {
        Text("\u{00B7}")
            .font(Theme.caption)
            .foregroundStyle(InsightsText.quiet)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .accessibilityHidden(true)
    }
}

/// Lays out a session's head line: its parts from left to right, and a new line when
/// the next part will not fit. A dot goes before a part only when the part is on the
/// same line as the part before it, so no line ends with a dot and none begins with
/// one.
///
/// A part is not broken unless it alone is wider than the line, and then it wraps.
/// Every subview is placed. A dot that is not needed is placed with a proposal of no
/// size, and it draws nothing there, so it cannot be drawn over another subview.
private struct HeadLineLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // `bounds` has the width of the widest line, which can be rounded down. The
        // width proposed is the one the height was worked out for, so no part moves to
        // a line that the height has no room for.
        let result = arrange(width: max(bounds.width, proposal.width ?? bounds.width), subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            guard let frame = result.frames[index] else {
                subview.place(at: bounds.origin, proposal: .zero)
                continue
            }
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    /// A part at its natural width, or wrapped to the line when it is wider than that.
    private func fitted(_ part: LayoutSubview, in width: CGFloat) -> CGSize {
        let natural = part.sizeThatFits(.unspecified)
        guard width.isFinite, natural.width > width else { return natural }
        return part.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    /// The frame of each subview, or nil for a dot that is not drawn, and the size of
    /// the whole line.
    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect?]) {
        var frames = [CGRect?](repeating: nil, count: subviews.count)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        var dot: Int?
        var isLineStart = true
        for (index, subview) in subviews.enumerated() {
            if subview[HeadLineRoleKey.self] == .dot {
                dot = index
                continue
            }
            let size = fitted(subview, in: width)

            // A part after another on the line follows a dot and the space around it.
            // If it does not fit there, it starts a new line and the dot is not drawn.
            if !isLineStart {
                let dotSize = dot.map { subviews[$0].sizeThatFits(.unspecified) }
                let gap = dotSize.map { spacing + $0.width + spacing } ?? spacing
                if x + gap + size.width <= width {
                    if let dot, let dotSize { frames[dot] = CGRect(origin: CGPoint(x: x + spacing, y: y), size: dotSize) }
                    x += gap
                } else {
                    y += rowHeight + spacing
                    x = 0
                    rowHeight = 0
                }
            }
            frames[index] = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x)
            dot = nil
            isLineStart = false
        }
        return (CGSize(width: widest, height: y + rowHeight), frames)
    }
}

/// What Loom's own records say needs the reader: an ask, an approval, a stuck strand
/// or a stopped run. Its only control is a link. An ask's options are plain text in a
/// tinted shape, side by side, and never buttons, because nothing in this feed decides
/// anything.
struct CalloutView: View {
    let callout: InsightsCallout
    let act: (InsightsAction) -> Void

    private var tint: Color {
        switch callout.tone {
        case .stopped: return Theme.failure
        case .needsYou: return Theme.attention
        }
    }

    /// What a screen reader says for an option, built as a `String` so that session
    /// text is never read as a localized key.
    private func spoken(_ option: InsightsOption) -> String {
        "Option: " + option.label + (option.isRecommended ? ", recommended" : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(callout.tagWords)
                    .font(Theme.label)
                    .foregroundStyle(InsightsText.tone(callout.tone))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tint, lineWidth: 1))
                Text("Loom's records").font(Theme.caption).foregroundStyle(InsightsText.quiet)
                if let since = callout.sinceWords {
                    Text(verbatim: since).font(Theme.caption).foregroundStyle(InsightsText.quiet)
                }
            }
            Text(verbatim: callout.text)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if !callout.options.isEmpty {
                WrapLayout(spacing: 6) {
                    ForEach(callout.options) { option in
                        HStack(spacing: 6) {
                            Text(verbatim: option.label).font(Theme.body)
                            if option.isRecommended { Text("recommended").font(Theme.caption).foregroundStyle(InsightsText.quiet) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Theme.tintStrong, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(spoken(option))
                    }
                }
            }
            HStack {
                Spacer(minLength: 0)
                Button(callout.controlTitle) { act(.open(callout.control)) }
                    .buttonStyle(.link)
                    .accessibilityLabel(callout.controlTitle)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1))
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
    }
}

/// A titled group of cards, and the count of cards the row left out of it.
struct GroupView: View {
    let group: InsightsGroup
    let clock: InsightsClock
    let sources: [InsightCardRef: InsightsSourceReading]
    let state: InsightsPageState
    let openCard: InsightCardRef?
    let act: (InsightsAction) -> Void

    /// Whether a rule is drawn above the group, which a group on a card has and a group in
    /// its own panel does not.
    var hasTopRule = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasTopRule { Divider() }
            Text(verbatim: group.title)
                .font(Theme.label)
                .foregroundStyle(InsightsText.quiet)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            ForEach(group.cards) { card in
                if card.ref != group.cards.first?.ref { Divider().padding(.horizontal, 12) }
                InsightCardView(card: card, clock: clock, reading: sources[card.ref], state: state, openCard: openCard, act: act)
            }
            if let words = group.leftWords {
                Text(verbatim: words)
                    .font(Theme.caption)
                    .foregroundStyle(InsightsText.quiet)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
    }
}

// MARK: One card

/// The buttons inside a card that can hold keyboard focus. A card records which one
/// does in a `FocusState`, so that it can leave Return and Space to that button. The
/// value is nil when focus is on the card itself or is outside it.
enum CardButton: Hashable {
    case toggle, useful, noise, wrong

    init(_ kind: InsightMarkKind) {
        switch kind {
        case .useful: self = .useful
        case .noise: self = .noise
        case .wrong: self = .wrong
        }
    }
}

/// A disclosure whose arrow sits on the card's first line and not at the middle of
/// its text. The arrow is an ordinary button, so it keeps the keyboard and VoiceOver
/// behaviour of one, and it says whether the card is open.
struct InsightDisclosureStyle: DisclosureGroupStyle {
    /// Which button of the card holds focus, written by this arrow and read by the card.
    let focus: FocusState<CardButton?>.Binding

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(InsightsText.quiet)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    configuration.label
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focused(focus, equals: .toggle)
            .accessibilityValue(configuration.isExpanded ? "open" : "closed")
            if configuration.isExpanded {
                configuration.content.padding(.leading, 18)
            }
        }
    }
}

/// One card. It is a disclosure, and one card in the whole feed is open at a time.
/// On a focused card U, N and W mark it, and Return and Space open and close it. A
/// held key acts once, and nothing happens with a modifier held.
///
/// A key acts once. With focus on the card itself, its handler is the only thing that
/// can act on Return and Space. With focus on a button inside it (the arrow, Useful,
/// Noise or Wrong), `buttonFocus` is not nil and the handler leaves Return and Space
/// alone, so only that button acts on them. U, N and W are no button's key, so the
/// handler acts on them wherever focus is inside the card.
struct InsightCardView: View {
    let card: InsightsCardModel
    let clock: InsightsClock
    let reading: InsightsSourceReading?
    let state: InsightsPageState
    let openCard: InsightCardRef?
    let act: (InsightsAction) -> Void

    /// The button inside the card that has focus, or nil when none has. Each button
    /// sets it with `focused(_:equals:)`, so it is never set by the card's own focus.
    @FocusState private var buttonFocus: CardButton?

    private var mark: InsightMarkKind? { InsightsRule.mark(of: card, in: state) }

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { openCard == card.ref }, set: { _ in act(.toggleCard(card.ref)) }
        )) {
            expanded
        } label: {
            summary
        }
        .disclosureGroupStyle(InsightDisclosureStyle(focus: $buttonFocus))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .focusable()
        .onKeyPress(phases: .down) { press in
            // Shift, Control, Option and Command are modifiers. Caps Lock is not, and
            // neither are the flags the system adds to arrow and function keys.
            let hasModifier = !press.modifiers.isDisjoint(with: [.shift, .control, .option, .command])
            guard let key = InsightsRule.key(characters: press.characters, hasModifier: hasModifier, card: card, state: state) else {
                return .ignored
            }

            // A button with focus handles Return and Space itself, so the card must not
            // act on them as well. Returning `.ignored` hands the key on to that button.
            if buttonFocus != nil, key == .toggle { return .ignored }
            act(.key(card.ref, characters: press.characters, hasModifier: hasModifier))
            return .handled
        }
    }

    /// The time, the kind and, when it fits, "Summary", on one line. When it does not
    /// fit, "Summary" goes on the next.
    private var firstLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                kindAndTime
                if card.isSummary { summaryTag }
            }
            VStack(alignment: .leading, spacing: 2) {
                kindAndTime
                if card.isSummary { summaryTag }
            }
        }
    }

    private var kindAndTime: some View {
        HStack(spacing: 8) {
            if let time = card.timeWords { Text(verbatim: time).font(Theme.caption).foregroundStyle(InsightsText.quiet) }
            Text(verbatim: card.kindWords).font(.system(size: 12, weight: .semibold))
            if card.isNew { Text("New").font(Theme.caption).foregroundStyle(InsightsText.quiet) }
        }
    }

    private var summaryTag: some View {
        Text("Summary").font(Theme.caption).foregroundStyle(InsightsText.quiet)
    }

    /// What a closed card shows: its time and kind, its text, its quote, and a mark
    /// when one is set.
    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            firstLine
            if !card.text.isEmpty {
                Text(verbatim: card.text)
                    .font(Theme.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let quote = card.quote, let label = card.quoteLabel {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(InsightsText.quiet)
                    Text(verbatim: "\u{201C}" + quote + "\u{201D}")
                        .font(Theme.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(fill: Theme.tintStrong, radius: Theme.radiusInner)
            }
            ForEach(card.clippedWords, id: \.self) { words in
                Text(verbatim: words).font(Theme.caption).foregroundStyle(InsightsText.quiet)
            }
            if let mark {
                Label("Marked \(InsightsRule.markWords(mark).lowercased())", systemImage: "checkmark")
                    .font(Theme.caption.weight(.semibold))
            }

            // After a failed save the card says so, open or closed, in plain text.
            if let words = InsightsRule.failureWords(of: card, in: state) {
                Text(verbatim: words).font(Theme.caption.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What an open card adds: the records it rests on, and the marks.
    private var expanded: some View {
        VStack(alignment: .leading, spacing: 8) {
            sources
            if card.canMark {
                HStack(spacing: 8) {
                    markButton(.useful)
                    markButton(.noise)
                    markButton(.wrong)
                }

                // The disabled buttons alone do not say that a save is going on. A
                // screen reader hears it from their labels.
                if state.saving[card.ref] != nil {
                    Text("Saving\u{2026}")
                        .font(Theme.caption)
                        .foregroundStyle(InsightsText.quiet)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The records the card rests on. The daemon is asked once each time the card is opened, so
    /// the block says it is reading, shows what came back, or says in words why nothing did.
    @ViewBuilder
    private var sources: some View {
        switch reading {
        case .reading?:
            Text("Reading the sources\u{2026}").font(Theme.caption).foregroundStyle(InsightsText.quiet)
        case .read(let read)?:
            if read.records.isEmpty {
                sourcesNote(InsightsSourceWords.empty)
            } else {
                sourcesHeader
                ForEach(Array(read.records.enumerated()), id: \.offset) { _, record in
                    recordView(record)
                }
                if read.skipped > 0 { sourcesNote(InsightsSourceWords.skipped(read.skipped)) }
            }
        case .refused(let words)?:
            sourcesHeader
            Text(verbatim: words).font(Theme.caption).foregroundStyle(InsightsText.quiet).fixedSize(horizontal: false, vertical: true)
        case nil:
            if card.source.hasSources { sourcesNote(InsightsSourceWords.notLoaded) }
        }
    }

    private var sourcesHeader: some View {
        Text("Sources")
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(InsightsText.quiet)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func sourcesNote(_ words: String) -> some View {
        Text(verbatim: words).font(Theme.caption).foregroundStyle(InsightsText.quiet)
    }

    private func recordView(_ record: InsightSourceRecord) -> some View {
        let who = InsightsRule.recordLabel(record, clock: clock)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: who).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(InsightsText.quiet)
            Text(verbatim: "\u{201C}" + record.text + "\u{201D}").font(Theme.body).fixedSize(horizontal: false, vertical: true)
            if record.isClipped { Text("This record was cut short.").font(Theme.caption).foregroundStyle(InsightsText.quiet) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(fill: Theme.tintStrong, radius: Theme.radiusInner)
        .accessibilityElement(children: .combine)
    }

    private func markButton(_ kind: InsightMarkKind) -> some View {
        let words = InsightsRule.markWords(kind)
        let isSet = mark == kind

        // While the card's mark is being saved the buttons are disabled, and their help
        // text and label say why.
        let works = InsightsRule.controlsWork(card, in: state)
        let label = "Mark as \(words.lowercased())"
        return Button { act(.mark(card.ref, kind)) } label: {
            Text(isSet ? "\u{2713} " + words : words)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!works)
        .help(works ? "" : InsightsRule.savingWords)
        .focused($buttonFocus, equals: CardButton(kind))
        .accessibilityLabel(works ? label : label + ", unavailable. " + InsightsRule.savingWords)
        .accessibilityValue(isSet ? "marked" : "not marked")
        .accessibilityAddTraits(isSet ? .isSelected : [])
    }
}

// MARK: Sessions with no card

/// The strip at the bottom of the feed: every session with no cards to read, each as one
/// row with its name and a one-line state. A session whose records say it needs the reader
/// shows that need in its row, with a link to the session, so a need is never hidden
/// behind a chevron. The chevron opens the row to the session's head line.
struct OtherSessionsView: View {
    let rows: [InsightsStripRow]
    let state: InsightsPageState
    let width: Double
    let act: (InsightsAction) -> Void

    var body: some View {
        let count = InsightsFeedLayout.columnCount(items: rows.count, width: width - 20, minColumn: 320)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Other sessions").font(Theme.label).foregroundStyle(InsightsText.quiet).accessibilityAddTraits(.isHeader)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 14, alignment: .top), count: count),
                alignment: .leading, spacing: 6
            ) {
                ForEach(rows) { row in
                    StripRowView(row: row, isOpen: state.openOthers.contains(row.id), act: act).id(row.id)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Other sessions")
    }
}

/// One row of the strip: the session's name and state, its need with a link when it has
/// one, and a chevron on the right that opens the row to the session's head line.
struct StripRowView: View {
    let row: InsightsStripRow
    let isOpen: Bool
    let act: (InsightsAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        InsightStateGlyph(run: row.run)
                        Text(verbatim: row.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    }
                    Text(verbatim: row.stateWords).font(Theme.caption).foregroundStyle(InsightsText.quiet)
                    ForEach(row.needs) { need in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: need.text)
                                .font(Theme.caption.weight(.semibold))
                                .foregroundStyle(InsightsText.tone(need.tone))
                                .lineLimit(2)
                            Button(need.controlTitle) { act(.open(need.control)) }
                                .buttonStyle(.link)
                                .font(Theme.caption)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                Button { act(.toggleOther(row.id)) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(InsightsText.quiet)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel((isOpen ? "Close " : "Open ") + row.name)
                .accessibilityValue(isOpen ? "open" : "closed")
            }
            if isOpen {
                Text(verbatim: row.detailWords.joined(separator: " \u{00B7} "))
                    .font(Theme.caption)
                    .foregroundStyle(InsightsText.quiet)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
    }
}

/// The control that fills the page with one session's cards, and the one that takes it back.
struct ExpandButton: View {
    let name: String
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(InsightsText.quiet)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Back to all sessions (Esc)" : "Show only this session, across the page (Return)")
        .accessibilityLabel(isExpanded ? "Back to all sessions" : "Show only " + name + " across the page")
    }
}

/// One session's cards across the whole page: its header, Loom's records, and its groups
/// flowed into as many columns as fit, in the same order as on its card. Each group stays
/// whole, and a group goes under the column with the least in it so far, so the columns end
/// near the same height. Escape, or the control in the header, goes back to the board.
struct ExpandedSessionView: View {
    let card: InsightsSessionCard
    let clock: InsightsClock
    let sources: [InsightCardRef: InsightsSourceReading]
    let state: InsightsPageState
    let openCard: InsightCardRef?
    let columns: Int

    /// The width the page has for this session, from which each group column's follows.
    let available: Double
    let act: (InsightsAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: InsightsFeedLayout.gap, alignment: .top), count: max(1, min(columns, card.callouts.count))),
                alignment: .leading, spacing: InsightsFeedLayout.gap
            ) {
                ForEach(card.callouts) { callout in
                    CalloutView(callout: callout, act: act).surface()
                }
            }
            ForEach(card.notes, id: \.self) { words in
                Text(verbatim: words).font(Theme.caption).foregroundStyle(InsightsText.quiet)
            }
            masonry
            if let fold = card.fold {
                foldView(fold).surface()
            }
            if let words = card.incompleteWords {
                Text(verbatim: words).font(Theme.caption).foregroundStyle(InsightsText.quiet)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session " + card.name)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                InsightStateGlyph(run: card.run)
                Text(verbatim: card.name).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let pill = card.pillWords {
                    Text(verbatim: pill)
                        .font(Theme.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                }
                Spacer(minLength: 4)
                Button { act(.collapse) } label: {
                    Label("All sessions", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .help("Back to all sessions (Esc)")
                .accessibilityLabel("Back to all sessions")
            }
            InsightsHeadLine(card: card)
        }
    }

    /// The groups in their order, split into columns by their size.
    private var masonry: some View {
        let lists = InsightsFeedLayout.masonry(weights: card.groups.map { $0.cards.count + 1 }, columns: columns)
        let each = InsightsFeedLayout.groupColumnWidth(columnWidth: available, columns: columns)
        return HStack(alignment: .top, spacing: InsightsFeedLayout.gap) {
            ForEach(Array(lists.enumerated()), id: \.offset) { _, positions in
                VStack(alignment: .leading, spacing: InsightsFeedLayout.gap) {
                    ForEach(positions, id: \.self) { position in
                        GroupView(
                            group: card.groups[position], clock: clock, sources: sources, state: state, openCard: openCard, act: act,
                            hasTopRule: false
                        )
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .surface()
                    }
                }
                .frame(width: each, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func foldView(_ fold: InsightsFold) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { state.openFolds.contains(card.id) }, set: { _ in act(.toggleFold(card.id)) }
        )) {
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

// MARK: The confirmation

/// What "Mark all caught up" would do, for the reader to confirm: each session and
/// the point it would move to, and each session it would leave alone and why. The
/// list is the one fixed when the confirmation opened. It is shown in a sheet.
/// Confirming sends one event, and the host sends the press to the daemon.
struct InsightsConfirmView: View {
    let marking: InsightsMarking
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Mark all caught up?").font(.headline).accessibilityAddTraits(.isHeader)
            Text("This moves your place in each session below to the point its Insights cover. Records newer than that stay new. Opening this page moves nothing.")
                .font(Theme.body)
                .fixedSize(horizontal: false, vertical: true)
            if marking.targets.isEmpty {
                Text("No session can be marked yet. The reasons are below.").font(Theme.body).foregroundStyle(InsightsText.quiet)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(marking.targets) { target in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: target.name + " " + target.toWords).font(.system(size: 13, weight: .semibold))
                            if let newer = target.newerWords {
                                Text(verbatim: newer).font(Theme.caption).foregroundStyle(InsightsText.quiet)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !marking.skipped.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Left alone").font(Theme.label).foregroundStyle(InsightsText.quiet).accessibilityAddTraits(.isHeader)
                    ForEach(marking.skipped) { skipped in
                        Text(verbatim: skipped.name + ": " + skipped.reason)
                            .font(Theme.body)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityElement(children: .combine)
                    }
                }
            }
            HStack {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { cancel() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel")
                Button("Move my place") { confirm() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(marking.targets.isEmpty)
                    .accessibilityLabel("Move my place in every session listed")
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
