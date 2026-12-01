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
// Markdown, never becomes a link and is never looked up as a localized key. No
// view is identified by session text: each card, group and line has a position
// (`slot`) that the rule gave it.
//
// Nothing here reads a preference, a file or the daemon. The remembered setting for
// "Open now" arrives as the initial state, and a change leaves as an
// `InsightsEvent`, so whatever hosts the page decides where it is kept. Marking a
// card changes the page's state only, and confirming "Mark all caught up" sends one
// event that carries each session's `mark_to` and `view` as they were received.
//
// ## Flow
//
// `InsightsView` owns the state and the one `act` function that runs the reducer.
// Its parts take the board, the state and `act`, and draw: `InsightsOpenNowView`,
// `SessionCardView` (with `CalloutView`, `GroupView`, `InsightCardView` and the
// fold), `OtherSessionsView` and, in a sheet, `InsightsConfirmView`.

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
    let sources: [InsightCardRef: [InsightSourceRecord]]
    let layout: Layout
    let send: (InsightsEvent) -> Void
    @State private var state: InsightsPageState

    init(
        board: InsightsBoard, clock: InsightsClock, sources: [InsightCardRef: [InsightSourceRecord]] = [:],
        initial: InsightsPageState = InsightsPageState(), layout: Layout = .scrolling,
        send: @escaping (InsightsEvent) -> Void = { _ in }
    ) {
        self.board = board
        self.clock = clock
        self.sources = sources
        self.layout = layout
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
                            withAnimation { proxy.scrollTo(reveal.slot, anchor: .top) }
                        }
                }
            case .fullHeight:
                page
            }
        }
        .sheet(isPresented: Binding(get: { state.isConfirming }, set: { if !$0 { act(.cancelConfirm) } })) {
            InsightsConfirmView(marking: board.marking, confirm: { act(.confirm) }, cancel: { act(.cancelConfirm) })
        }
    }

    /// Runs one thing a person did, and tells the host when the reducer says to.
    private func act(_ action: InsightsAction) {
        let outcome = InsightsPage.reduce(state, action, board: board)
        state = outcome.state
        if let event = outcome.event { send(event) }
    }

    private var shownCards: [InsightsSessionCard] {
        guard let filter = state.filter else { return board.cards }
        return board.cards.filter { $0.session == filter }
    }

    private var shownOthers: [InsightsOther] {
        guard let filter = state.filter else { return board.others }
        return board.others.filter { $0.session == filter }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            controls
            if state.showsStrip {
                InsightsOpenNowView(openNow: board.openNow, state: state, act: act)
            }
            if board.isEmpty {
                emptyState
            } else {
                // Columns are as many as fit at 300 points or more, filled across each
                // row and then down. A card sits at the top of its cell and does not
                // stretch to the height of its neighbour.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(shownCards) { card in
                        SessionCardView(card: card, clock: clock, sources: sources, state: state, act: act)
                            .id(card.slot)
                    }
                }
                if !shownOthers.isEmpty {
                    OtherSessionsView(others: shownOthers, state: state, act: act)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: board.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let words = board.uncountedWords {
                Text(verbatim: words).font(Theme.body).foregroundStyle(.secondary)
            }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                filterPicker
                openNowToggle
                Spacer(minLength: 0)
                markAll
            }
            VStack(alignment: .leading, spacing: 8) {
                filterPicker
                HStack(spacing: 10) {
                    openNowToggle
                    markAll
                }
            }
        }
    }

    private var filterSlot: Binding<Int> {
        Binding(
            get: { board.filterChoices.first { $0.session == state.filter }?.slot ?? 0 },
            set: { slot in act(.filter(board.filterChoices.first { $0.slot == slot }?.session)) }
        )
    }

    private var filterPicker: some View {
        Picker("Session", selection: filterSlot) {
            ForEach(board.filterChoices) { choice in
                Text(verbatim: choice.title).tag(choice.slot)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(maxWidth: 260)
        .accessibilityLabel("Show one session")
    }

    private var openNowToggle: some View {
        Toggle(isOn: Binding(get: { state.showsOpenNow }, set: { act(.setOpenNow($0)) })) {
            Text("Open now \(board.openNow.count)")
        }
        .toggleStyle(.button)
        .accessibilityLabel("Open now, \(board.openNow.count) lines")
        .help("Open now is hidden while one session is chosen.")
    }

    private var markAll: some View {
        Button("Mark all caught up") { act(.askToConfirm) }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Mark all caught up")
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No sessions are listed yet.").font(Theme.label)
            Text("Insights appear here once a session has been read.").font(Theme.body).foregroundStyle(.secondary)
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
                Text("Each line opens its card below").font(Theme.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14, alignment: .top)], alignment: .leading, spacing: 12) {
                lane("From Loom's records", lines: openNow.records, list: nil)
                lane("May be waiting on you", lines: openNow.waiting, list: .waiting)
                lane("Open blockers and caveats", lines: openNow.problems, list: .problems)
            }
            if let words = openNow.leftWords {
                Text(verbatim: words).font(Theme.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(fill: Theme.tintStrong)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open now")
    }

    /// What a screen reader says for a line, built as a `String` so that session text
    /// is never read as a localized key.
    private func spoken(_ line: InsightsOpenLine) -> String {
        "Open the card: " + line.text
    }

    /// One list. Loom's records are never cut. A model-written list shows three
    /// lines and then "Show all".
    private func lane(_ title: String, lines: [InsightsOpenLine], list: InsightsList?) -> some View {
        let isAll = list.map { state.showingAll.contains($0) } ?? true
        let shown = isAll ? lines : Array(lines.prefix(InsightsRule.shownLines))
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.label).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            if lines.isEmpty {
                Text("Nothing here.").font(Theme.caption).foregroundStyle(.secondary)
            }
            ForEach(shown) { line in
                Button { act(.pressLine(line.target)) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: line.text).font(Theme.body).lineLimit(4).multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if let tag = line.tagWords { Text(tag).font(Theme.label).foregroundStyle(Theme.attention) }
                            Text(verbatim: line.sessionName).font(Theme.meta).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(spoken(line))
            }
            if let list, lines.count > shown.count {
                Button("Show all \(lines.count)") { act(.showAll(list)) }
                    .buttonStyle(.link)
                    .accessibilityLabel("Show all \(lines.count) lines of \(title)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: A session's card

/// The state glyph. Its shape differs as well as its colour, and the state is also
/// written in words beside it.
private struct InsightStateGlyph: View {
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
    let sources: [InsightCardRef: [InsightSourceRecord]]
    let state: InsightsPageState
    let act: (InsightsAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ForEach(card.callouts) { callout in
                CalloutView(callout: callout, act: act)
            }
            if let words = card.reasonWords {
                note(words)
            }
            ForEach(card.groups) { group in
                GroupView(group: group, clock: clock, sources: sources, state: state, act: act)
            }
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

    /// The name a screen reader says. It is built as a `String`, so it is never read
    /// as a localized key.
    private var spokenName: String { "Session " + card.name }

    private var headLine: String {
        [card.workspaceWords, card.stateWords, card.coversWords, card.newerWords]
            .compactMap { $0 }
            .joined(separator: " \u{00B7} ")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                InsightStateGlyph(run: card.run)
                Text(verbatim: card.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text(verbatim: card.countWords)
                    .font(Theme.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                    .fixedSize()
            }
            Text(verbatim: headLine)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
    }

    private func note(_ words: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            Text(verbatim: words)
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func foldView(_ fold: InsightsFold) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            DisclosureGroup(isExpanded: Binding(
                get: { state.openFolds.contains(card.session) }, set: { _ in act(.toggleFold(card.session)) }
            )) {
                ForEach(fold.groups) { group in
                    GroupView(group: group, clock: clock, sources: sources, state: state, act: act)
                }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: fold.title).font(Theme.label)
                    Text(verbatim: fold.detail).font(Theme.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
        }
    }
}

/// What Loom's own records say needs the reader: an ask, an approval, a stuck strand
/// or a stopped run. Its only control is a link. An ask's options are drawn as text,
/// because nothing in this feed decides anything.
private struct CalloutView: View {
    let callout: InsightsCallout
    let act: (InsightsAction) -> Void

    private var tint: Color {
        callout.kind == .stopped ? Theme.failure : Theme.attention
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
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(tint, lineWidth: 1))
                Text("Loom's records").font(Theme.caption).foregroundStyle(.secondary)
                if let since = callout.sinceWords {
                    Text(verbatim: since).font(Theme.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: callout.text)
                .font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            ForEach(callout.options) { option in
                HStack(spacing: 6) {
                    Text(verbatim: option.label).font(Theme.body)
                    if option.isRecommended { Text("recommended").font(Theme.caption).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(spoken(option))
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
private struct GroupView: View {
    let group: InsightsGroup
    let clock: InsightsClock
    let sources: [InsightCardRef: [InsightSourceRecord]]
    let state: InsightsPageState
    let act: (InsightsAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            Text(verbatim: group.title)
                .font(Theme.label)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(group.cards.enumerated()), id: \.element.slot) { index, card in
                if index > 0 { Divider().padding(.horizontal, 12) }
                InsightCardView(card: card, clock: clock, records: sources[card.ref], state: state, act: act)
            }
            if let words = group.leftWords {
                Text(verbatim: words)
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
    }
}

// MARK: One card

/// One card. It is a native disclosure, and one card in the whole feed is open at
/// a time. U, N and W mark the card that has the keyboard focus, and never with a
/// modifier held.
struct InsightCardView: View {
    let card: InsightsCardModel
    let clock: InsightsClock
    let records: [InsightSourceRecord]?
    let state: InsightsPageState
    let act: (InsightsAction) -> Void

    private var mark: InsightMarkKind? { InsightsRule.mark(of: card, in: state) }

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { state.openCard == card.ref }, set: { _ in act(.toggleCard(card.ref)) }
        )) {
            expanded
        } label: {
            summary
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .focusable()
        .onKeyPress(characters: CharacterSet(charactersIn: "unwUNW")) { press in
            let hasModifier = !press.modifiers.subtracting(.capsLock).isEmpty
            guard card.isMarkable, InsightsRule.markKey(characters: press.characters, hasModifier: hasModifier) != nil else {
                return .ignored
            }
            act(.markKey(card.ref, characters: press.characters, hasModifier: hasModifier))
            return .handled
        }
    }

    /// What a closed card shows: its time and kind, its text, its quote, and a mark
    /// when one is set.
    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let time = card.timeWords { Text(verbatim: time).font(Theme.caption).foregroundStyle(.secondary) }
                Text(verbatim: card.kindWords).font(.system(size: 12, weight: .semibold))
            }
            if card.isSummary {
                Text("Summary").font(Theme.caption).foregroundStyle(.secondary)
            }
            if !card.text.isEmpty {
                Text(verbatim: card.text)
                    .font(Theme.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let quote = card.quote, let label = card.quoteLabel {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                    Text(verbatim: "\u{201C}" + quote + "\u{201D}")
                        .font(Theme.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(fill: Theme.tintStrong, radius: Theme.radiusInner)
            }
            ForEach(card.clippedWords, id: \.self) { words in
                Text(verbatim: words).font(Theme.caption).foregroundStyle(.secondary)
            }
            if let mark {
                Label("Marked \(InsightsRule.markWords(mark).lowercased())", systemImage: "checkmark")
                    .font(Theme.caption.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// What an open card adds: the records it rests on, and the marks.
    private var expanded: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let records, !records.isEmpty {
                Text("Sources").font(Theme.label).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                    recordView(record)
                }
            } else if card.source.hasSources {
                Text("No sources are loaded").font(Theme.caption).foregroundStyle(.secondary)
            }
            if card.isMarkable {
                HStack(spacing: 8) {
                    markButton(.useful)
                    markButton(.noise)
                    markButton(.wrong)
                }
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recordView(_ record: InsightSourceRecord) -> some View {
        var who = InsightsRule.roleWords(record.by)
        if let name = record.name, !name.isEmpty { who += ", " + name }
        if let at = record.at { who += ", " + clock.words(at) }
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: who).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
            Text(verbatim: "\u{201C}" + record.text + "\u{201D}").font(Theme.body).fixedSize(horizontal: false, vertical: true)
            if record.isClipped { Text("This record was cut short.").font(Theme.caption).foregroundStyle(.secondary) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(fill: Theme.tintStrong, radius: Theme.radiusInner)
        .accessibilityElement(children: .combine)
    }

    private func markButton(_ kind: InsightMarkKind) -> some View {
        let words = InsightsRule.markWords(kind)
        let isSet = mark == kind
        return Button { act(.mark(card.ref, kind)) } label: {
            Text(isSet ? "\u{2713} " + words : words)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityLabel("Mark as \(words.lowercased())")
        .accessibilityValue(isSet ? "marked" : "not marked")
        .accessibilityAddTraits(isSet ? .isSelected : [])
    }
}

// MARK: Sessions with no card

/// The one row of sessions that have no card, each with its reason. A session opens
/// to its head line.
struct OtherSessionsView: View {
    let others: [InsightsOther]
    let state: InsightsPageState
    let act: (InsightsAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Other sessions").font(Theme.label).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], alignment: .leading, spacing: 4) {
                ForEach(others) { other in
                    DisclosureGroup(isExpanded: Binding(
                        get: { state.openOthers.contains(other.session) }, set: { _ in act(.toggleOther(other.session)) }
                    )) {
                        Text(verbatim: other.detailWords.joined(separator: " \u{00B7} "))
                            .font(Theme.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: other.name).font(.system(size: 13, weight: .semibold))
                            Text(verbatim: other.reason).font(Theme.caption).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .padding(8)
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

// MARK: The confirmation

/// What "Mark all caught up" would do, for the reader to confirm: each session and
/// the point it would move to, and each session it would leave alone and why. It
/// is shown in a sheet. Confirming sends one event, and this slice stores nothing.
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
                Text("No session has a place to move to.").font(Theme.body).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(marking.targets) { target in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: target.name + " " + target.toWords).font(.system(size: 13, weight: .semibold))
                            if let newer = target.newerWords {
                                Text(verbatim: newer).font(Theme.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !marking.skipped.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Left alone").font(Theme.label).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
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
