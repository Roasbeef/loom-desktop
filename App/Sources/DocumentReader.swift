import AppKit
import LoomCore
import LoomKit
import Markup
import MissionKit
import SwiftUI

// A document drawn as a page to read, whose passages a person can comment on. What the box
// holds, where a comment goes and what became of it are `LoomCore.ProjectRemarks`.
//
// The prose is an AppKit text and not a SwiftUI one, because a SwiftUI text does not say what
// is selected in it. One text holds everything between two blocks that are drawn some other
// way, so a selection crosses from a heading to the list under it. A table, a code block or a
// diagram is commented on whole, with the button beside it.
//
// The words are a model's or a stranger's. They are parsed by the parser the transcripts use,
// nothing is fetched for them, and a link is followed only through the link rule.

struct DocumentReader: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let subject: RemarkSubject
    let text: String
    /// Whether it is drawn as Markdown, or as the lines it holds.
    let isMarkdown: Bool

    /// The document as it is drawn, made once for each text and not at each letter of a comment.
    @State private var parts: [DocumentPart] = []
    /// The part of the document that holds the picked passage, and where the passage is in it.
    @State private var picked: (part: Int, spot: CGRect)?

    private var remarks: ProjectRemarks { model.projectRemarks.remarks(project.id) }
    private var isWriting: Bool { remarks.open == subject.place }

    private static let space: CGFloat = 40

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    view(of: part, at: index)
                        .anchorPreference(key: PickedSpot.self, value: .rect(picked?.spot ?? .zero)) { picked?.part == index ? $0 : nil }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlayPreferenceValue(PickedSpot.self) { spot in
                GeometryReader { place in
                    if isWriting, let draft = remarks.draft {
                        // A box whose passage was not found on the page stands at its top.
                        let at = spot.map { place[$0] } ?? .zero
                        let width = min(420, place.size.width)
                        CommentBox(project: project, draft: draft)
                            .frame(width: width)
                            .offset(x: min(max(0, at.minX), place.size.width - width), y: at.maxY + 8)
                    }
                }
            }
            .padding(.horizontal, Self.space)
            .padding(.top, 28)
            // The box of the last line needs a place under it.
            .padding(.bottom, isWriting ? 240 : 32)
            .frame(maxWidth: Theme.contentWidth + 2 * Self.space, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { SentComments(project: project, subject: subject) }
        .onChange(of: text, initial: true) {
            // A box that is open stays where it is, although its passage may be gone now.
            parts = DocumentPart.parts(of: text, isMarkdown: isMarkdown)
            if !isWriting { picked = nil }
        }
        .onChange(of: isWriting) { if !isWriting { picked = nil } }
        .onDisappear { if isWriting { model.tellRemarks(project.id, .close) } }
    }

    @ViewBuilder
    private func view(of part: DocumentPart, at index: Int) -> some View {
        switch part {
        case .prose(let text):
            ReadingText(
                text: text, holdsSelection: picked.map { $0.part == index } ?? true,
                wanted: isWriting && picked == nil ? remarks.draft?.quote : nil
            ) { passage, spot in pick(passage, spot, in: index) }
        case .block(let block):
            CommentableBlock(words: DocumentPart.words(block)) { spot in
                pick(DocumentPart.words(block), spot, in: index)
            } content: {
                MarkdownView(source: "").view(for: block)
            }
        }
    }

    /// The core may keep the box on the passage it has. Then so does the page.
    private func pick(_ passage: String, _ spot: CGRect, in part: Int) {
        model.tellRemarks(project.id, .select(subject, passage: passage))
        if isWriting, remarks.draft?.quote == ProjectRemarkRule.quote(passage) { picked = (part, spot) }
    }
}

private struct PickedSpot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// A run of a document that is drawn as one view.
private enum DocumentPart {
    case prose(NSAttributedString)
    case block(MarkdownBlock)

    @MainActor
    static func parts(of text: String, isMarkdown: Bool) -> [DocumentPart] {
        guard isMarkdown else { return [.prose(DocumentProse.lines(text))] }
        var parts: [DocumentPart] = []
        var open: [MarkdownBlock] = []
        for block in Markdown.parse(text) {
            switch block {
            case .heading, .paragraph, .list, .quote, .footnote:
                open.append(block)
            case .alert, .code, .table, .rule:
                if !open.isEmpty { parts.append(.prose(DocumentProse.text(open))) }
                open = []
                parts.append(.block(block))
            }
        }
        if !open.isEmpty { parts.append(.prose(DocumentProse.text(open))) }
        return parts
    }

    /// What a comment on the whole block quotes. A rule has nothing to say anything about.
    static func words(_ block: MarkdownBlock) -> String {
        switch block {
        case .code(_, let text, _): text
        case .table(let header, let rows): ([header] + rows).map { $0.joined(separator: " | ") }.joined(separator: "\n")
        case .alert(let kind, let text): "\(kind.title): \(text)"
        default: ""
        }
    }
}

/// A block with a button in the page's margin that comments on all of it.
private struct CommentableBlock<Content: View>: View {
    let words: String
    let pick: (CGRect) -> Void
    @ViewBuilder let content: Content
    @State private var isHovering = false
    @State private var size = CGSize.zero

    var body: some View {
        content
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
            .overlay(alignment: .topTrailing) {
                if !words.isEmpty {
                    Button { pick(CGRect(origin: .zero, size: size)) } label: { Image(systemName: "text.bubble") }
                        .buttonStyle(.icon)
                        .opacity(isHovering ? 1 : 0.35)
                        .offset(x: 34)
                        .help("Comment on this")
                        .accessibilityLabel("Comment on this block")
                }
            }
            .onHover { isHovering = $0 }
    }
}

// MARK: The text

/// A text that says what a person selected in it, and where.
private struct ReadingText: NSViewRepresentable {
    let text: NSAttributedString
    /// Whether what is selected here stays selected: a page has one passage.
    let holdsSelection: Bool
    /// A passage to select if it is here, for a box that was opened by something else.
    let wanted: String?
    let picked: (String, CGRect) -> Void
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        // The older text system, which says where a range of characters is drawn.
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.foregroundColor: NSColor(Theme.link), .cursor: NSCursor.pointingHand]
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.picked = picked
        coordinator.open = { openURL($0) }
        if coordinator.text !== text {
            coordinator.text = text
            coordinator.height = nil
            coordinator.quietly { view.textStorage?.setAttributedString(text) }
        }

        // Only when the passage goes to another part. What is selected later is a copy in the making.
        if coordinator.heldSelection, !holdsSelection { coordinator.quietly { view.setSelectedRange(NSRange(location: 0, length: 0)) } }
        coordinator.heldSelection = holdsSelection
        guard let wanted, wanted != coordinator.sought else {
            if wanted == nil { coordinator.sought = nil }
            return
        }
        coordinator.sought = wanted
        let range = (view.string as NSString).range(of: wanted)

        // Selecting reports a passage, which changes the page this is a part of.
        if range.location != NSNotFound { Task { @MainActor in view.setSelectedRange(range) } }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        // A split view asks for the smallest height by offering no width. See `barWidthFloor`.
        let offered = proposal.width ?? Theme.contentWidth
        let width = max(Theme.barMinWidth, offered.isFinite ? offered : Theme.contentWidth)
        return CGSize(width: width, height: context.coordinator.height(of: text, width: width))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: NSAttributedString?
        var picked: (String, CGRect) -> Void = { _, _ in }
        var open: (URL) -> Void = { _ in }
        var sought: String?
        var heldSelection = true
        var height: (width: CGFloat, height: CGFloat)?
        private var isQuiet = false

        /// Changes the text without reporting a selection that nobody made.
        func quietly(_ change: () -> Void) {
            isQuiet = true
            change()
            isQuiet = false
        }

        /// Measured apart from the view, whose own container keeps the width it is drawn at.
        func height(of text: NSAttributedString, width: CGFloat) -> CGFloat {
            if let height, height.width == width { return height.height }
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            let found = ceil(layout.usedRect(for: container).height)
            height = (width, found)
            return found
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isQuiet, let view = notification.object as? NSTextView, let layout = view.layoutManager,
                  let container = view.textContainer else { return }
            let range = view.selectedRange()
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let spot = range.length > 0 ? layout.boundingRect(forGlyphRange: glyphs, in: container) : .zero
            picked((view.string as NSString).substring(with: range), spot)
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = link as? URL { open(url) }
            return true
        }
    }
}

/// Parsed blocks as an AppKit text.
@MainActor
private enum DocumentProse {
    static func text(_ blocks: [MarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let isLast = index == blocks.count - 1
            switch block {
            case .heading(let level, let text):
                let font: NSFont = switch level {
                case 1: serif(26)
                case 2: serif(20)
                default: .systemFont(ofSize: 15, weight: .semibold)
                }
                result.append(inline(text, font: font, style: paragraph(before: index == 0 ? 0 : level <= 2 ? 14 : 6, after: 8), isLast: isLast))
            case .paragraph(let text):
                result.append(inline(text, style: paragraph(after: 12), isLast: isLast))
            case .list(_, let items):
                for (number, item) in items.enumerated() {
                    let isEnd = number == items.count - 1
                    let start = CGFloat(item.depth) * 18
                    let style = paragraph(after: isEnd ? 12 : 5, first: start, rest: start + 20)
                    let line = NSMutableAttributedString(string: item.marker + "\t", attributes: base(.systemFont(ofSize: 14), NSColor(Theme.inkSoft), style))
                    line.append(inline(item.text, style: style, isLast: isLast && isEnd))
                    result.append(line)
                }
            case .quote(let text):
                result.append(inline(text, color: Theme.inkSoft, style: paragraph(after: 12, first: 20, rest: 20), isLast: isLast))
            case .footnote(let label, let text):
                let style = paragraph(after: 6)
                result.append(NSAttributedString(string: "[\(label)] ", attributes: base(.systemFont(ofSize: 12), NSColor(Theme.inkFaint), style)))
                result.append(inline(text, font: .systemFont(ofSize: 12), color: Theme.inkSoft, style: style, isLast: isLast))
            case .alert, .code, .table, .rule:
                break
            }
        }
        return result
    }

    static func lines(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: base(.monospacedSystemFont(ofSize: 12, weight: .regular), NSColor(Theme.ink), paragraph(after: 0)))
    }

    private static func serif(_ size: CGFloat) -> NSFont {
        let plain = NSFont.systemFont(ofSize: size, weight: .semibold)
        return plain.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
    }

    private static func paragraph(before: CGFloat = 0, after: CGFloat, first: CGFloat = 0, rest: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.firstLineHeadIndent = first
        style.headIndent = rest
        style.tabStops = [NSTextTab(textAlignment: .left, location: rest)]
        return style
    }

    private static func base(_ font: NSFont, _ color: NSColor, _ style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .paragraphStyle: style]
    }

    /// Inline Markdown, parsed where the transcripts' is, so a link passes the same rule.
    private static func inline(
        _ text: String, font: NSFont = .systemFont(ofSize: 14), color: Color = Theme.ink, style: NSParagraphStyle, isLast: Bool
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let parsed = MarkdownView.inline(text)
        for run in parsed.runs {
            var attributes = base(font, NSColor(color), style)
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1.5, weight: .regular)
                attributes[.backgroundColor] = NSColor(Theme.tintStrong)
            } else {
                var traits: NSFontTraitMask = []
                if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
                if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
                if !traits.isEmpty { attributes[.font] = NSFontManager.shared.convert(font, toHaveTrait: traits) }
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        if !isLast { result.append(NSAttributedString(string: "\n", attributes: base(font, NSColor(color), style))) }
        return result
    }
}

// MARK: Comments

/// The box a comment is written in, by the passage it is about. It takes the keyboard when it
/// is pressed and not before, so what is selected can still be copied.
private struct CommentBox: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let draft: ProjectRemarks.Draft

    var body: some View {
        let recipient = ProjectRemarkRule.recipient(draft.subject, project: project.summary, tickets: project.page?.tickets ?? []) { session in
            model.sessions.first { $0.id == session }?.state
        }
        let send = { model.tellRemarks(project.id, .send(to: recipient.to, name: recipient.name)) }
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "\u{201C}\(draft.quote)\u{201D}").font(Theme.caption).foregroundStyle(.secondary).lineLimit(2)
            ComposerField(
                prompt: "Comment on this passage", label: "Comment text",
                text: Binding(get: { draft.text }, set: { model.tellRemarks(project.id, .typed($0)) }), isDisabled: false, send: send
            )
            HStack(spacing: 6) {
                if let problem = ProjectRemarkRule.problem(draft.text) {
                    Text(verbatim: problem).foregroundStyle(Theme.failure)
                } else {
                    Text(verbatim: "Goes to \(recipient.name)").foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { model.tellRemarks(project.id, .close) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.icon)
                    .help("Close. What you wrote is kept for the next passage you pick here.")
                    .accessibilityLabel("Close Comment")
                SendButton(label: "Send Comment", isSending: false, isEnabled: model.projectRemarks.remarks(project.id).canSend, action: send)
            }
            .font(Theme.caption)
        }
        .padding(12)
        .surface(fill: Theme.raised, radius: Theme.radiusFloating)
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        // Escape closes the box and not what it is written about.
        .onExitCommand { model.tellRemarks(project.id, .close) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comment-box")
    }
}

/// The comments on a document that went or did not go.
private struct SentComments: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let subject: RemarkSubject

    var body: some View {
        let listed = model.projectRemarks.remarks(project.id).listed(on: subject)
        if !listed.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(listed.suffix(4)) { row($0) }
                if listed.count > 4 { Text("\(listed.count - 4) more").font(Theme.caption).foregroundStyle(.secondary) }
            }
            .padding(12)
            .surface(fill: Theme.raised, radius: Theme.radiusFloating)
            .frame(maxWidth: Theme.contentWidth)
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
            .barWidthFloor()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("document-comments")
        }
    }

    private func row(_ remark: ProjectRemarks.Remark) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: remark.text).font(Theme.body).lineLimit(1)
                switch remark.state {
                case .sending: Text(verbatim: "Sending to \(remark.name)\u{2026}").foregroundStyle(.secondary)
                case .sent: Text(verbatim: "Sent to \(remark.name)").foregroundStyle(.secondary)
                case .refused(let words), .unsure(let words): Text(verbatim: words).foregroundStyle(Theme.failure).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(Theme.caption)
            Spacer(minLength: 0)
            switch remark.state {
            case .sending:
                ProgressView().controlSize(.mini)
            case .sent:
                if case .worker(_, let ticket, _) = remark.recipient {
                    Button("View Thread") { model.open(.ticket(ticket), in: project.id) }.buttonStyle(.textLink).font(Theme.caption)
                }
                putAway(remark)
            case .refused, .unsure:
                Button("Send Again") { model.tellRemarks(project.id, .retry(id: remark.id)) }.buttonStyle(.quiet).controlSize(.small)
                putAway(remark)
            }
        }
    }

    private func putAway(_ remark: ProjectRemarks.Remark) -> some View {
        Button { model.tellRemarks(project.id, .dismiss(id: remark.id)) } label: { Image(systemName: "xmark") }
            .buttonStyle(.icon)
            .accessibilityLabel("Dismiss Comment")
    }
}

extension AppModel {
    /// Gives a project's comments an event, with the door the composer's messages go through.
    func tellRemarks(_ project: String, _ event: ProjectRemarks.Event) {
        projectRemarks.send(event, to: project, through: courierDoor)
    }
}
