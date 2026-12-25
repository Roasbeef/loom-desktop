import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// The composer under Now's list, which reaches every project. Who a message is for, whether it
// is one message or two, and what its receipt says are `LoomCore.Courier`'s. This draws the
// destination of each part before anything is sent, with the words it was read from, so a
// person sees where a message goes and can change it.

struct NowComposer: View {
    @Environment(AppModel.self) private var model

    private var courier: Courier { model.courier.courier }

    var body: some View {
        // With no project there is nobody to write to, and the list's empty state offers one.
        if !courier.book.projects.isEmpty || !courier.receipts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(courier.receipts) { ReceiptLine(receipt: $0) }
                field
            }
            .padding(12)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("now-composer")
        }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 8) {
            ComposerField(
                prompt: "Say anything, to any project", label: "Message to any project",
                text: Binding(get: { courier.text }, set: { model.compose(.typed($0)) }),
                isDisabled: false, send: { model.compose(.send) }
            )
            .holdsThePane(while: courier.text)
            ForEach(Array(courier.parts.enumerated()), id: \.offset) { index, part in
                PartLine(index: index, part: part, isOnly: courier.parts.count == 1)
            }
            if let problem = courier.problem {
                Text(problem).font(Theme.caption).foregroundStyle(Theme.failure)
            }
            if !courier.parts.isEmpty {
                HStack(spacing: 8) {
                    if courier.isSplittable {
                        Button(courier.isKeptAsOne ? "Send as Two" : "Keep as One") { model.compose(.keepAsOne(!courier.isKeptAsOne)) }
                            .buttonStyle(.textLink).font(Theme.caption)
                    }
                    Spacer(minLength: 0)
                    SendButton(label: "Send", isSending: false, isEnabled: courier.canSend) { model.compose(.send) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .surface(radius: Theme.radius)
    }
}

/// One message of the draft: where it goes and why, or whom to pick from when its words do
/// not say.
private struct PartLine: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let part: Courier.Part
    let isOnly: Bool

    private var courier: Courier { model.courier.courier }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !isOnly {
                Text(verbatim: "\u{201C}\(part.text)\u{201D}").font(Theme.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if let recipient = part.address.recipient {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // Where it goes is never cut to say why, so the reason gives way first.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            destination(recipient).fixedSize()
                            if let matched = part.address.matched {
                                Text(verbatim: "from \u{201C}\(matched)\u{201D}").font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        destination(recipient).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    choices("Change", courier.choices(for: part))
                }
                if courier.mayPublish(part) {
                    Text("This project opens a pull request by itself when the work is done.")
                        .font(Theme.caption).foregroundStyle(Theme.attention)
                }
            } else {
                let all = courier.choices(for: part)
                let isMore = all.count > 2

                // Two names cut to the same start could not be told apart, so the choices go
                // under each other where they do not fit whole.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text("To which project?").font(Theme.label).fixedSize()
                        picks(all).fixedSize()
                        if isMore { choices("More", Array(all.dropFirst(2))) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("To which project?").font(Theme.label)
                        picks(all)
                        if isMore { choices("More", Array(all.dropFirst(2))) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-part/\(index)")
    }

    private func picks(_ all: [Recipient]) -> some View {
        ForEach(all.prefix(2), id: \.self) { recipient in
            Button { model.compose(.choose(part: index, recipient)) } label: {
                Text(verbatim: words(recipient)).lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.quiet).controlSize(.small)
        }
    }

    private func destination(_ recipient: Recipient) -> Text {
        Text(verbatim: "To \(words(recipient))").font(Theme.label)
    }

    private func choices(_ title: String, _ recipients: [Recipient]) -> some View {
        Menu(title) { items(recipients) }
            .menuStyle(.borderlessButton)
            .tint(Theme.link)
            .fixedSize()
            .font(Theme.caption)
            // `accessibilityLabel` on a menu leaves it with no name, so a menu with the longer name stands for it.
            .accessibilityRepresentation {
                Menu(title == "Change" ? "Change who this goes to" : "More projects") { items(recipients) }
            }
    }

    private func items(_ recipients: [Recipient]) -> some View {
        ForEach(recipients, id: \.self) { recipient in
            Button { model.compose(.choose(part: index, recipient)) } label: { Text(verbatim: words(recipient)) }
        }
    }

    private func words(_ recipient: Recipient) -> String { RecipientWords.of(recipient, name: courier.book.name(of: recipient)) }
}

/// A recipient as the composer names it. A worker is named by its ticket.
private enum RecipientWords {
    static func of(_ recipient: Recipient, name: String?) -> String {
        switch recipient {
        case .project: return name ?? "a project"
        case .worker: return "the agent on \(name ?? "a ticket")"
        }
    }
}

/// What became of a message that was sent.
private struct ReceiptLine: View {
    @Environment(AppModel.self) private var model
    let receipt: Courier.Receipt

    private var courier: Courier { model.courier.courier }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: words).font(Theme.caption).lineLimit(3)
                    .foregroundStyle(isTrouble ? AnyShapeStyle(Theme.failure) : AnyShapeStyle(.secondary))
                Spacer(minLength: 4)
                if receipt.state != .sending {
                    Button { model.compose(.dismiss(id: receipt.id)) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(.tertiary)
                        .accessibilityLabel("Dismiss")
                }
            }
            actions
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-receipt/\(receipt.id)")
    }

    private var isTrouble: Bool {
        switch receipt.state {
        case .refused, .unsure: return true
        case .sending, .delivered: return false
        }
    }

    private var words: String {
        let to = RecipientWords.of(receipt.recipient, name: receipt.name)
        switch receipt.state {
        case .sending: return "Sending to \(to): \(receipt.text)"
        case .delivered: return "Sent to \(to): \(receipt.text)"
        case .refused(let why): return "Not sent to \(to). \(why)"
        case .unsure: return "No answer came, so this may have reached \(to): \(receipt.text)"
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 10) {
            switch receipt.state {
            case .sending: EmptyView()
            case .refused:
                Button("Try Again") { model.compose(.retry(id: receipt.id)) }
                Button("Edit") { model.compose(.edit(id: receipt.id)) }
            case .unsure:
                Button("Send Again") { model.compose(.retry(id: receipt.id)) }
            case .delivered:
                stop
                alsoAsk
            }
        }
        .buttonStyle(.textLink)
        .font(Theme.caption)
    }

    @ViewBuilder
    private var stop: some View {
        switch receipt.stop {
        case .offered?: Button("Stop It") { model.compose(.stop(id: receipt.id)) }
        case .stopping?: Text("Stopping\u{2026}").foregroundStyle(.secondary)
        case .stopped?: Text("Stopped").foregroundStyle(.secondary)
        case .failed(let why)?:
            Button("Stop It") { model.compose(.stop(id: receipt.id)) }
            Text(verbatim: "Not stopped. \(why)").foregroundStyle(Theme.failure).lineLimit(2)
        case nil: EmptyView()
        }
    }

    @ViewBuilder
    private var alsoAsk: some View {
        let others = courier.book.projects.filter { receipt.recipient != .project($0.id) }
        if !others.isEmpty {
            Menu("Also Ask") {
                ForEach(others, id: \.id) { project in
                    Button { model.compose(.alsoAsk(id: receipt.id, project: project.id)) } label: { Text(verbatim: project.name) }
                }
            }
            .menuStyle(.borderlessButton)
            .tint(Theme.link)
            .fixedSize()
        }
    }
}
