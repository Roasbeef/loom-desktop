import AppKit
import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// The large view that a file, a document or a picture opens in, over the whole window, with the
// chat it came from docked beside it. What is in it, which chat is beside it and how close a
// picture is are `LoomCore.ProjectViewer`. This file draws them.
//
// The page under it stays as it was, scroll and all, so closing the view needs no way back.

extension EnvironmentValues {
    /// The chat that this is drawn in, which is docked beside whatever is opened from it. None on
    /// a sheet, which would cover the view.
    @Entry var viewerChat: ProjectViewer.Chat?
}

extension AppModel {
    /// Opens a picture of a transcript beside the others of its message.
    func look(at picture: ImageBlock, of pictures: [ImageBlock], from chat: ProjectViewer.Chat) {
        viewedPictures = pictures.filter(\.isDrawable)
        look(.open(.picture(id: picture.id), from: chat))
    }
}

struct ViewerOverlay: View {
    @Environment(AppModel.self) private var model
    let shown: ProjectViewer.Shown

    /// Escape reaches a view through whatever has the keyboard. The page under this one is
    /// disabled and gives it up, so this takes it, or nothing would hear the key.
    @FocusState private var hasKeyboard: Bool

    /// The project whose comment box is open over what is read, if one is.
    private var commenting: String? {
        let project: String? = switch shown.item {
        case .file(let project, _), .document(let project, _, _): project
        case .picture: nil
        }
        return project.flatMap { model.projectRemarks.remarks($0).open == nil ? nil : $0 }
    }

    var body: some View {
        GeometryReader { room in
            ZStack {
                Color.black.opacity(0.45)
                    .contentShape(.rect)
                    .onTapGesture { model.look(.close) }
                    .accessibilityHidden(true)
                HStack(spacing: 0) {
                    item.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if shown.isChatOpen {
                        Rectangle().fill(Theme.hairline).frame(width: 1)
                        ViewerDock(chat: shown.chat)
                            .frame(width: min(440, max(320, room.size.width * 0.34)))
                            .environment(\.conversationPlace, .dock)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("viewer-chat")
                    }
                }
                .inked()
                .clipShape(.rect(cornerRadius: Theme.radiusFloating))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusFloating).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding(12)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($hasKeyboard)
        .defaultFocus($hasKeyboard, true)
        .onAppear { hasKeyboard = true }
        // A reply box or a comment box that goes away takes the keyboard with it.
        .onChange(of: shown.isChatOpen) { _, isOpen in if !isOpen { hasKeyboard = true } }
        .onChange(of: commenting) { _, open in if open == nil { hasKeyboard = true } }
        // A comment box is closed before what it is written about, wherever the keyboard is.
        .onExitCommand {
            if let commenting { model.tellRemarks(commenting, .close) } else { model.look(.close) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("viewer")
    }

    @ViewBuilder
    private var item: some View {
        switch shown.item {
        case .file(let project, let name):
            if let project = held(project) { ProjectFilePage(project: project, name: name) }
        case .document(let project, let ticket, let path):
            if let project = held(project) { ThreadDocumentPage(project: project, ticketID: ticket, path: path) }
        case .picture(let id):
            PicturePage(id: id)
        }
    }

    private func held(_ project: String) -> ProjectState? { model.projectStates.first { $0.id == project } }
}

/// The chat beside what is read, with its reply box.
private struct ViewerDock: View {
    @Environment(AppModel.self) private var model
    let chat: ProjectViewer.Chat

    var body: some View {
        switch chat {
        case .project(let id):
            if let project = model.projectStates.first(where: { $0.id == id }) {
                VStack(spacing: 0) {
                    PaneHeader(title: project.summary.name) {}
                    Hairline()
                    ProjectChat(project: project)
                }
            }
        case .thread(let id, let ticket):
            if let project = model.projectStates.first(where: { $0.id == id }) {
                ProjectThread(project: project, ticketID: ticket).id(ticket)
            }
        case .session(let id):
            VStack(spacing: 0) {
                PaneHeader(title: model.sessions.first { $0.id == id }?.title ?? "Session") {}
                Hairline()
                if let controller = model.controller(for: id) {
                    SessionChat(session: id, controller: controller, takesReplies: true) { EmptyView() } reply: { EmptyView() }
                        .environment(\.viewerChat, chat)
                } else {
                    Spacer()
                }
            }
        }
    }
}

/// The buttons that every page of the view ends its header with.
struct ViewerButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let isOpen = model.viewer.shown?.isChatOpen == true
        Button { model.look(.chat(isOpen: !isOpen)) } label: { Image(systemName: "sidebar.trailing") }
            .buttonStyle(.icon)
            .help(isOpen ? "Hide the chat" : "Show the chat it came from")
            .accessibilityLabel(isOpen ? "Hide Chat" : "Show Chat")
        Button { model.look(.close) } label: { Image(systemName: "xmark") }
            .buttonStyle(.icon)
            .help("Close (Esc)")
            .accessibilityLabel("Close Viewer")
    }
}

// MARK: Pictures

/// A picture that a message or a tool's result carried.
private struct PicturePage: View {
    @Environment(AppModel.self) private var model
    let id: String

    var body: some View {
        let pictures = model.viewedPictures
        let index = pictures.firstIndex { $0.id == id }
        VStack(spacing: 0) {
            PaneHeader(title: "Image") {
                if let index {
                    if pictures.count > 1 {
                        Text("\(index + 1) of \(pictures.count)").font(Theme.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        turn("chevron.up", "Previous Image", to: index - 1, of: pictures)
                        turn("chevron.down", "Next Image", to: index + 1, of: pictures)
                    }
                    Button { save(pictures[index]) } label: { Image(systemName: "square.and.arrow.down") }
                        .buttonStyle(.icon)
                        .help("Save to this Mac")
                        .accessibilityLabel("Save to This Mac")
                }
                ViewerButtons()
            }
            Hairline()
            if let index {
                ZoomedPicture(picture: pictures[index])
            } else {
                ContentUnavailableView("This image is not here any more", systemImage: "photo").frame(maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("viewer-picture")
    }

    private func turn(_ icon: String, _ label: String, to index: Int, of pictures: [ImageBlock]) -> some View {
        Button { model.look(.turn(.picture(id: pictures[index].id))) } label: { Image(systemName: icon) }
            .buttonStyle(.icon)
            .disabled(!pictures.indices.contains(index))
            .help(label)
            .accessibilityLabel(label)
    }

    private func save(_ picture: ImageBlock) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "image." + (picture.mimeType.split(separator: "/").last.map(String.init) ?? "png")
        guard panel.runModal() == .OK, let place = panel.url else { return }
        do { try picture.data.write(to: place) } catch { NSAlert(error: error).runModal() }
    }
}

/// A picture fitted to its room, or closer, where the room scrolls over it.
struct ZoomedPicture: View {
    @Environment(AppModel.self) private var model
    let picture: ImageBlock

    /// Unpacked once for each picture and not at each step of the zoom.
    @State private var image: NSImage?

    private var zoom: Int { model.viewer.shown?.zoom ?? 0 }

    var body: some View {
        GeometryReader { room in
            let size = fitted(in: room.size)
            ScrollView([.horizontal, .vertical]) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().interpolation(.high)
                            .accessibilityLabel("Image, \(picture.caption)")
                    } else {
                        Color.clear
                    }
                }
                .frame(width: size.width * model.viewer.scale, height: size.height * model.viewer.scale)
                .frame(minWidth: room.size.width, minHeight: room.size.height)
            }
            .defaultScrollAnchor(.center)
        }
        .background(Theme.tint)
        .overlay(alignment: .bottom) { controls.padding(.bottom, 16) }
        .onChange(of: picture.id, initial: true) { image = NSImage(data: picture.data) }
    }

    /// No larger than its own size, since a small picture made large is only blurred.
    private func fitted(in room: CGSize) -> CGSize {
        let own = picture.pixelSize.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 800, height: 600)
        let space = CGSize(width: max(1, room.width - 32), height: max(1, room.height - 32))
        let scale = min(1, space.width / max(1, own.width), space.height / max(1, own.height))
        return CGSize(width: own.width * scale, height: own.height * scale)
    }

    private var controls: some View {
        HStack(spacing: 4) {
            button("minus.magnifyingglass", "Zoom Out", .wider, key: "-").disabled(zoom == 0)
            Button { model.look(.zoom(.fitted)) } label: { Text("\(Int((model.viewer.scale * 100).rounded()))%").font(Theme.caption).monospacedDigit().frame(minWidth: 40) }
                .buttonStyle(.plain)
                .keyboardShortcut("0")
                .help("Fit the image (\u{2318}0)")
                .accessibilityLabel("Fit Image")
            button("plus.magnifyingglass", "Zoom In", .closer, key: "=").disabled(zoom == ProjectViewer.closest)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .surface(fill: Theme.raised, radius: Theme.radius)
    }

    private func button(_ icon: String, _ label: String, _ zoom: ProjectViewer.Zoom, key: KeyEquivalent) -> some View {
        Button { model.look(.zoom(zoom)) } label: { Image(systemName: icon) }
            .buttonStyle(.icon)
            .keyboardShortcut(key)
            .help("\(label) (\u{2318}\(key == "=" ? "+" : "\u{2212}"))")
            .accessibilityLabel(label)
    }
}
