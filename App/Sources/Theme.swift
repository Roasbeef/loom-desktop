import AppKit
import Markup
import MissionKit
import SwiftUI

/// The visual rules the whole app shares.
///
/// The window chrome belongs to the system: the sidebar, toolbar, sheets and menus
/// get Liquid Glass from being left unpainted. Glass here is reserved for what
/// floats above content, such as the composer and the palette. Content surfaces
/// are a quiet tint with a hairline border, with no accent bars and no shadows.
///
/// ## Colour
///
/// The page is a neutral grey, near white or near black, so the only colours on it mean
/// something. Two of them ask for something: amber means a person owes it a decision, an answer
/// or a read, and red means it failed or is down. Teal marks an agent at work, which asks for
/// nothing and so is the calmest of the three. Blue is a link, and a faint blue is behind a
/// person's own words. Clay fills the one button a surface leads with, and nothing else. Green
/// and red fills appear only in diffs. A shape or a word always says the same thing as the
/// colour.
///
/// Every text colour holds a contrast of 4.5 to 1 or more on each surface it is drawn on, in
/// both appearances.
enum Theme {
    // Surfaces, from the page up.
    static let canvas = adaptive(light: 0xFFFFFF, dark: 0x191919)
    /// A card, a quote or a code block on the canvas.
    static let tint = adaptive(light: 0xF6F6F5, dark: 0x212121)
    /// A chip, a tile, or a row under the pointer.
    static let tintStrong = adaptive(light: 0xEBEBE9, dark: 0x2C2C2C)
    /// What stands over the conversation: the reply box, and a card that asks.
    static let raised = adaptive(light: 0xFFFFFF, dark: 0x262626)
    static let selection = adaptive(light: 0xE4E4E1, dark: 0x333333)
    static let hairline = adaptive(light: 0xDEDEDB, dark: 0x363636)

    // Text, in the three steps `inked` hands to `.primary`, `.secondary` and `.tertiary`.
    static let ink = adaptive(light: 0x1A1A19, dark: 0xEFEFEF)
    static let inkSoft = adaptive(light: 0x4D4D4A, dark: 0xBDBDBB)
    static let inkFaint = adaptive(light: 0x5F5F5B, dark: 0xA2A2A0)

    // What asks for a person, and what is only going on.
    static let attention = adaptive(light: 0x8C4A00, dark: 0xF2AB4E)
    static let attentionFill = adaptive(light: 0xFDF0DC, dark: 0x33291A)
    static let failure = adaptive(light: 0xB3261E, dark: 0xFF8377)
    static let working = adaptive(light: 0x0A6875, dark: 0x62C0CC)

    // What a person presses, and what they said.
    static let link = adaptive(light: 0x2F5FAE, dark: 0x8DB4F2)
    /// The fill of the button that a surface leads with, under white words.
    static let accent = adaptive(light: 0xB4532F, dark: 0xB4532F)
    /// The fill of a button that deletes, under white words.
    static let destructive = adaptive(light: 0xB3261E, dark: 0xB83A31)
    static let mine = adaptive(light: 0xE9EEF8, dark: 0x20252D)

    /// Three radii: inner blocks, content surfaces, and what floats over content.
    static let radiusInner: CGFloat = 6
    static let radius: CGFloat = 12
    static let radiusFloating: CGFloat = 16
    static let contentWidth: CGFloat = 740
    /// The narrowest a bar over a transcript measures itself. See `barWidthFloor`.
    static let barMinWidth: CGFloat = 200

    /// Four sizes of type: a page's title, a heading, what is read, and what is glanced at.
    /// Nothing a person reads is smaller than the last.
    ///
    /// Monospaced type marks identifiers only: paths, hosts, commands, model ids.
    /// Words a person reads as prose stay in the system face.
    static let title = Font.system(size: 22, weight: .semibold)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 14)
    static let label = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 12)
    static let meta = Font.system(size: 12).monospaced()
    static let code = Font.system(size: 12).monospaced()

    /// A colour that follows the appearance of whatever draws it.
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light)
        })
    }

    static func color(_ kind: SyntaxKind) -> Color {
        switch kind {
        case .plain: return .primary
        case .keyword: return adaptive(light: 0x9B2393, dark: 0xFF7AB2)
        case .string: return adaptive(light: 0xB3261E, dark: 0xFF8170)
        case .comment: return adaptive(light: 0x5D6C79, dark: 0x7F8C98)
        case .number: return adaptive(light: 0x272AD8, dark: 0xD9C97C)
        case .type: return adaptive(light: 0x0B4F79, dark: 0x6BDFFF)
        case .function: return adaptive(light: 0x326D74, dark: 0x67B7A4)
        }
    }

    static let addedFill = adaptive(light: 0xE0F3EC, dark: 0x15302A)
    static let removedFill = adaptive(light: 0xFBE5E3, dark: 0x3A2023)
    static let addedText = adaptive(light: 0x125A2B, dark: 0xADEB9F)
    static let removedText = adaptive(light: 0x7C0B0E, dark: 0xFFB6AF)
}

extension NSColor {
    fileprivate convenience init(rgb: UInt32) {
        self.init(
            srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension View {
    /// The content surface: a tinted fill and a hairline border.
    func surface(fill: Color = Theme.tint, radius: CGFloat = Theme.radius) -> some View {
        background(fill, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    /// Draws text in the app's inks: `.primary`, `.secondary` and `.tertiary` under this view
    /// are its three steps, over the canvas.
    func inked() -> some View {
        foregroundStyle(Theme.ink, Theme.inkSoft, Theme.inkFaint)
            .background(Theme.canvas)
    }

    /// Stops a bar from being measured narrower than it is ever drawn. A split view finds a
    /// column's smallest height by offering it no width, and a text in the bar that grows
    /// downward then asks for a line to every character. The window cannot be that tall, so the
    /// whole page was drawn past its top and bottom edges.
    func barWidthFloor() -> some View {
        frame(minWidth: Theme.barMinWidth, maxWidth: .infinity)
    }

    /// Keeps the open pane from changing by itself while a person writes in this field.
    func holdsThePane(while text: String) -> some View {
        modifier(HoldsThePane(text: text))
    }
}

/// A line between two parts of one surface. `Divider` draws itself in the text colour it
/// inherits, which `inked` makes as strong as the words, so the hairline covers it.
struct Hairline: View {
    var body: some View { Divider().overlay(Theme.hairline) }
}

/// The app's own buttons. The system's bordered styles take their fill from the tint and their
/// label from the text colour around them, so on a page with its own inks the two can meet at
/// a contrast nobody chose. These state both, and look the same when the window is not active.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.buttonLabel(size)
            .foregroundStyle(configuration.role == .destructive ? Theme.failure : Theme.ink)
            .background(configuration.isPressed ? Theme.hairline : Theme.tintStrong, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The one button a surface leads with.
struct FilledButtonStyle: ButtonStyle {
    var isRound = false
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if isRound {
                configuration.label.frame(width: 26, height: 26)
            } else {
                configuration.label.buttonLabel(size)
            }
        }
        .foregroundStyle(.white)
        .background(configuration.role == .destructive ? Theme.destructive : Theme.accent, in: .capsule)
        .brightness(configuration.isPressed ? -0.08 : 0)
        .contentShape(.capsule)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// A button that is only a glyph, in a header or beside a message. It has no fill until the
/// pointer is over it.
struct IconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isHovered && isEnabled ? Theme.ink : Theme.inkSoft)
            .frame(width: 28, height: 28)
            .background(isHovered && isEnabled ? Theme.tintStrong : .clear, in: .rect(cornerRadius: Theme.radiusInner))
            .contentShape(.rect)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .onHover { isHovered = $0 }
    }
}

/// Words that act, inside or beside other words.
struct TextLinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .underline(isHovered && isEnabled)
            .foregroundStyle(Theme.link)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

extension View {
    fileprivate func buttonLabel(_ size: ControlSize) -> some View {
        let isSmall = size == .small || size == .mini
        return font(isSmall ? Theme.label : .system(size: 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, isSmall ? 9 : 12)
            .padding(.vertical, isSmall ? 3 : 5)
    }
}

extension View {
    /// Draws a menu as the quiet button is drawn. The menu is named by its own label:
    /// `accessibilityLabel` on a menu, wherever it goes, leaves the control with no name.
    func quietMenu() -> some View {
        menuStyle(.borderlessButton)
            .tint(Theme.ink)
            .font(Theme.label)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Theme.tintStrong, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

extension ButtonStyle where Self == FilledButtonStyle {
    static var filled: FilledButtonStyle { FilledButtonStyle() }
    static var filledRound: FilledButtonStyle { FilledButtonStyle(isRound: true) }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var icon: IconButtonStyle { IconButtonStyle() }
}

extension ButtonStyle where Self == TextLinkButtonStyle {
    static var textLink: TextLinkButtonStyle { TextLinkButtonStyle() }
}

private struct HoldsThePane: ViewModifier {
    @Environment(AppModel.self) private var model
    let text: String
    @State private var id = UUID()
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .onChange(of: isFocused && !text.isEmpty) { _, isWriting in model.report(isWriting: isWriting, in: id) }
            .onDisappear { model.report(isWriting: false, in: id) }
    }
}

extension AgentCard.Liveness {
    var color: Color {
        switch self {
        case .needsYou: return Theme.attention
        case .working: return Theme.working
        case .idle, .unknown: return Theme.inkFaint
        case .off: return Theme.inkFaint.opacity(0.6)
        }
    }

    var label: String {
        switch self {
        case .needsYou: return "Needs you"
        case .working: return "Working"
        case .idle: return "Idle"
        case .unknown: return "Not answering"
        case .off: return "Saved"
        }
    }
}

/// The state glyph, the same everywhere. Its shape differs as well as its colour,
/// so state survives colour blindness: a filled dot is active, a hollow ring is
/// at rest, and needing you is a diamond.
struct StatusDot: View {
    let liveness: AgentCard.Liveness

    var body: some View {
        Group {
            switch liveness {
            case .needsYou:
                Rectangle()
                    .fill(liveness.color)
                    .frame(width: 6.5, height: 6.5)
                    .rotationEffect(.degrees(45))
            case .working:
                // Static on purpose. A continuously animating dot redraws at the
                // display's rate for every working row, which costs real CPU for
                // what its shape already says.
                Circle()
                    .fill(liveness.color)
                    .frame(width: 7, height: 7)
            default:
                Circle()
                    .strokeBorder(liveness.color, lineWidth: 1.2)
                    .frame(width: 7, height: 7)
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityLabel(liveness.label)
    }
}

/// What a row of the list is, as a shape. A diamond asks something of a person, filled when it
/// stops an agent and hollow when it only waits to be read. A triangle failed. The rest ask
/// for nothing.
struct WorkGlyph: View {
    let kind: WorkKind

    var body: some View {
        Group {
            switch kind {
            case .approval, .question, .savedNeed: Diamond().fill(Theme.attention)
            case .review: Diamond().stroke(Theme.attention, lineWidth: 1.4).padding(1)
            case .failure, .check: Triangle().fill(Theme.failure)
            case .working: Circle().fill(Theme.working).padding(1.5)
            case .answer: Image(systemName: "arrowshape.turn.up.left").resizable().scaledToFit().foregroundStyle(Theme.inkSoft)
            case .result: Image(systemName: "checkmark").resizable().scaledToFit().foregroundStyle(Theme.inkSoft).padding(0.5)
            case .find: Image(systemName: "exclamationmark").resizable().scaledToFit().foregroundStyle(Theme.inkSoft)
            case .idle, .saved: Circle().stroke(Theme.inkFaint, lineWidth: 1.2).padding(2)
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityLabel(kind.word)
    }

    private struct Diamond: Shape {
        func path(in rect: CGRect) -> Path {
            Path {
                $0.addLines([
                    CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                    CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY),
                ])
                $0.closeSubpath()
            }
        }
    }

    private struct Triangle: Shape {
        func path(in rect: CGRect) -> Path {
            Path {
                $0.addLines([
                    CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
                    CGPoint(x: rect.minX, y: rect.maxY),
                ])
                $0.closeSubpath()
            }
        }
    }
}

/// The pull request a piece of work opened. Its address came from a daemon, so it opens only
/// when it is one a page may open.
struct PullRequestLabel: View {
    let address: String

    var body: some View {
        let words = WorkRule.pullRequestWords(address)
        if let url = LinkRule.destination(address).flatMap(URL.init(string:)) {
            Link(destination: url) { Text(verbatim: words) }
                .font(Theme.caption).foregroundStyle(Theme.link)
                .accessibilityLabel("Open \(words)")
        } else {
            Text(verbatim: words).font(Theme.caption).foregroundStyle(.secondary)
        }
    }
}

/// A small copy control that confirms itself.
struct CopyButton: View {
    let text: String
    var label = "Copy"
    @State private var didCopy = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            didCopy = true
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                didCopy = false
            }
        } label: {
            Image(systemName: didCopy ? "checkmark" : "square.on.square")
                .contentTransition(.symbolEffect(.replace))
                .font(Theme.caption)
                .frame(width: 18, height: 18)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Renders model markdown with native layout.
///
/// Parsing runs in the initializer's body on each change of `source`. It is linear
/// in the reply and the controller paces streamed updates, so this stays well
/// under a frame for any reply a person would read.
/// What the transcript lays out for a reply: a run of paragraphs and lists drawn
/// as one selectable text, or a block that has a shape of its own. A heading keeps
/// its own view, since a text cannot mark part of itself as a heading and a reader
/// who jumps between headings would lose them.
enum MarkdownRun: Equatable {
    case prose([MarkdownBlock])
    case block(MarkdownBlock)

    /// A run is cut at this many blocks, so one row stays a bounded height.
    static let proseLimit = 8

    static func group(_ blocks: [MarkdownBlock]) -> [MarkdownRun] {
        var runs: [MarkdownRun] = []
        var open: [MarkdownBlock] = []
        func close() {
            if !open.isEmpty { runs.append(.prose(open)) }
            open = []
        }
        for block in blocks {
            switch block {
            case .paragraph, .list:
                open.append(block)
                if open.count == proseLimit { close() }
            default:
                close()
                runs.append(.block(block))
            }
        }
        close()
        return runs
    }
}

struct MarkdownView: View {
    let source: String
    var isStreaming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            blocks
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The blocks with no stack of their own. A reply still streaming can grow
    /// without bound, so the live tail places these directly in the transcript's
    /// lazy stack, and only the ones on screen pay for each token. A second lazy
    /// stack nested inside would leave the bottom-anchored scroll view with no
    /// height to measure, and it draws nothing.
    @ViewBuilder
    var blocks: some View {
        ForEach(Array(MarkdownRun.group(Markdown.parse(source)).enumerated()), id: \.offset) { _, run in
            view(forRun: run)
        }
    }

    /// Remembers the blocks of settled replies. The transcript splits a long reply
    /// into one row per block and asks for them on every update of the list, so a
    /// reply that has not changed is parsed once.
    @MainActor private static var parseCache: [String: [MarkdownRun]] = [:]

    @MainActor
    static func parsed(_ source: String) -> [MarkdownRun] {
        if let hit = parseCache[source] { return hit }
        let blocks = MarkdownRun.group(Markdown.parse(source))
        if parseCache.count > 500 { parseCache.removeAll() }
        parseCache[source] = blocks
        return blocks
    }

    /// One run on its own, for a reply the transcript lays out a run per row.
    @ViewBuilder
    func view(forRun run: MarkdownRun) -> some View {
        switch run {
        case .prose(let blocks):
            // One text, so a selection can cross from one paragraph to the next.
            Text(Self.prose(blocks))
                .font(Theme.body)
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .block(let block):
            view(for: block)
        }
    }

    /// Paragraphs and lists as one attributed text, a small gap between them. Lists lose their hanging indent, which a text cannot draw, and keep
    /// their markers and nesting.
    @MainActor
    static func prose(_ blocks: [MarkdownBlock]) -> AttributedString {
        var result = AttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                var gap = AttributedString("\n\n")
                gap.font = .system(size: 6)
                result += AttributedString("\n") + gap
            }
            switch block {
            case .paragraph(let text):
                result += inline(text)
            case .list(_, let items):
                for (number, item) in items.enumerated() {
                    if number > 0 { result += AttributedString("\n") }
                    var marker = AttributedString(String(repeating: "\u{2007}\u{2007}", count: item.depth) + item.marker + "  ")
                    marker.foregroundColor = .secondary
                    result += marker + inline(item.text)
                }
            default:
                break
            }
        }
        return result
    }

    /// One block on its own.
    @ViewBuilder
    func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : Theme.heading)
                .padding(.top, level <= 2 ? 8 : 4)
                .accessibilityAddTraits(.isHeader)
                .textSelection(.enabled)
        case .paragraph(let text):
            Text(Self.inline(text))
                .font(Theme.body)
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .list(_, let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(item.marker == "•" ? Theme.body : Theme.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 12, alignment: .trailing)
                        Text(Self.inline(item.text))
                            .font(Theme.body)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * 16)
                }
            }
        case .quote(let text):
            Text(Self.inline(text))
                .font(Theme.body)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(radius: Theme.radiusInner)
        case .alert(let kind, let text):
            VStack(alignment: .leading, spacing: 4) {
                Text(kind.title)
                    .font(Theme.label)
                    .accessibilityAddTraits(.isHeader)
                Text(Self.inline(text))
                    .font(Theme.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(radius: Theme.radiusInner)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(kind.title): \(text)")
        case .footnote(let label, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("[\(label)]").font(Theme.caption).foregroundStyle(.secondary)
                Text(Self.inline(text)).font(Theme.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        case .code(let language, let text, let closed):
            // A diagram is drawn once its fence closes; while it streams it is code.
            if language?.lowercased() == "mermaid", closed {
                DiagramBlock(source: text)
            } else {
                CodeBlockView(code: text, language: language, isStreaming: isStreaming && !closed)
            }
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows)
        case .rule:
            Hairline().padding(.vertical, 4)
        }
    }

    /// Remembers parsed inline text. While a reply streams, every finished paragraph
    /// is asked for again on each token, and Foundation's markdown parser is by far
    /// the most expensive step on that path.
    @MainActor private static var inlineCache: [String: AttributedString] = [:]

    @MainActor
    static func inline(_ text: String) -> AttributedString {
        if let hit = inlineCache[text] { return hit }
        let result = parseInline(text)
        if inlineCache.count > 4000 { inlineCache.removeAll() }
        inlineCache[text] = result
        return result
    }

    private static func parseInline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var result = try? AttributedString(markdown: Markdown.footnoteReferences(in: text), options: options) else {
            return AttributedString(text)
        }

        // A link is followed only when its destination passes the same rule the web
        // page applies. A refused one stays as its label, and says it was not followed.
        for run in result.runs.reversed() {
            guard let link = run.link, LinkRule.destination(link.absoluteString) == nil else { continue }
            result[run.range].link = nil
            result.insert(AttributedString(" (link not followed)"), at: run.range.upperBound)
        }

        // Inline code gets a monospaced face and a soft fill, not a colour.
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(size: 12).monospaced()
            result[run.range].backgroundColor = Color.primary.opacity(0.08)
        }
        return result
    }
}

private struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(MarkdownView.inline(cell))
                            .font(Theme.label)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Hairline()
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MarkdownView.inline(cell))
                                .font(.system(size: 12))
                                .textSelection(.enabled)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .surface(fill: .clear, radius: Theme.radiusInner)
            .clipShape(.rect(cornerRadius: Theme.radiusInner))
        }
    }
}

/// A code block: a quiet header naming the language, a copy control on hover, and
/// colour by lexical class.
struct CodeBlockView: View {
    let code: String
    let language: String?
    var isStreaming = false
    @State private var isHovering = false

    /// A single text taller than the renderer's layer limit draws nothing, and
    /// takes the rows around it with it, so a block is laid out only up to this
    /// many lines. The copy control still copies all of it.
    private static let previewLines = 200

    private var lineCount: Int { code.reduce(into: 1) { if $1 == "\n" { $0 += 1 } } }
    private var isCut: Bool { lineCount > Self.previewLines }

    private var shown: String {
        guard isCut else { return code }
        return code.split(separator: "\n", maxSplits: Self.previewLines, omittingEmptySubsequences: false)
            .prefix(Self.previewLines).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "text").font(Theme.meta).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: code, label: "Copy code")
                    .opacity(isHovering ? 1 : 0.35)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Theme.tint)
            Hairline()
            ScrollView(.horizontal, showsIndicators: false) {
                HighlightedCode(code: shown, language: language, isStreaming: isStreaming)
                    .padding(12)
            }
            if isCut {
                Hairline()
                Text("Showing the first \(Self.previewLines) of \(lineCount.formatted()) lines. Copy has all of them.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
            }
        }
        .surface(fill: Theme.tint.opacity(0.6))
        .clipShape(.rect(cornerRadius: Theme.radius))
        .onHover { isHovering = $0 }
    }
}

struct HighlightedCode: View {
    let code: String
    let language: String?
    var isStreaming = false

    var body: some View {
        Text(HighlightCache.attributed(code, language: language, isStreaming: isStreaming))
            .font(Theme.code)
            .lineSpacing(2.5)
            .textSelection(.enabled)
            .fixedSize(horizontal: true, vertical: true)
    }
}

/// Remembers highlighted code, because a view body can run many times for text
/// that has not changed. A block still streaming is not stored, since each token
/// makes a new key that would never be read again.
@MainActor
enum HighlightCache {
    private static var cache: [Int: AttributedString] = [:]

    static func attributed(_ code: String, language: String?, isStreaming: Bool) -> AttributedString {
        var hasher = Hasher()
        hasher.combine(code)
        hasher.combine(language)
        let key = hasher.finalize()
        if let hit = cache[key] { return hit }

        var result = AttributedString()
        for token in Syntax.highlight(code, language: language) {
            var run = AttributedString(token.text)
            run.foregroundColor = Theme.color(token.kind)
            result.append(run)
        }
        if !isStreaming {
            if cache.count > 2000 { cache.removeAll() }
            cache[key] = result
        }
        return result
    }
}

/// A numbered patch with full red and green lines.
struct DiffView: View {
    let summary: DiffSummary
    var language: String?

    /// A view drawn under a line, such as a find pinned at it, or nil for none. The
    /// review thread uses it to put what the agent noticed at the line it names.
    var below: (DiffHunk.Line) -> AnyView? = { _ in nil }

    // Lines fill the pane even when shorter than it, so colour runs edge to edge.
    @State private var paneWidth: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(summary.hunks) { hunk in
                    if !hunk.header.isEmpty {
                        Text(hunk.header)
                            .font(Theme.meta)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.tint)
                    }
                    ForEach(hunk.lines) { line in
                        row(line)
                        if let extra = below(line) {
                            // The card keeps to the pane's width and does not scroll
                            // sideways with a long line above it.
                            extra.frame(width: paneWidth > 0 ? paneWidth : nil, alignment: .leading)
                        }
                    }
                }
            }
            .frame(minWidth: paneWidth, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { paneWidth = $0 }
        .surface(fill: .clear, radius: Theme.radiusInner)
        .clipShape(.rect(cornerRadius: Theme.radiusInner))
    }

    /// A new file has no old side, so its gutter does not reserve a column for one.
    private var hasOldSide: Bool { summary.removed > 0 || summary.hunks.contains { $0.lines.contains { $0.kind == .context } } }

    private func row(_ line: DiffHunk.Line) -> some View {
        HStack(spacing: 0) {
            if hasOldSide {
                Text(line.oldNumber.map(String.init) ?? "")
                    .frame(width: 34, alignment: .trailing)
            }
            Text(line.newNumber.map(String.init) ?? "")
                .frame(width: 34, alignment: .trailing)
            Text(marker(line.kind))
                .frame(width: 18)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(textColor(line.kind))
                .padding(.trailing, 12)
                .textSelection(.enabled)
        }
        .font(Theme.code)
        .foregroundStyle(.secondary)
        .padding(.vertical, 0.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill(line.kind))
    }

    private func marker(_ kind: DiffHunk.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "−"
        case .context: return ""
        }
    }

    private func fill(_ kind: DiffHunk.Kind) -> Color {
        switch kind {
        case .added: return Theme.addedFill
        case .removed: return Theme.removedFill
        case .context: return .clear
        }
    }

    private func textColor(_ kind: DiffHunk.Kind) -> Color {
        switch kind {
        case .added: return Theme.addedText
        case .removed: return Theme.removedText
        case .context: return .primary
        }
    }
}
