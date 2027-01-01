import AppKit
import LoomCore
import LoomKit
import LoomShell
import MissionKit
import SwiftUI
import UniformTypeIdentifiers

// A project's shared files: the section of its context that lists them, the cards that show
// what its threads made, and the page a file is read on. What is read, sent and kept is
// `LoomCore.ProjectShelf`, and the words are `ProjectFileRule`.
//
// A file's name and its contents are a model's or a stranger's, so both are drawn as text, and
// nothing that a file holds is run or fetched.

extension AppModel {
    /// Gives a project's files an event, with the connection its requests go through.
    func tellShelf(_ project: String, _ event: ProjectShelf.Event) {
        let daemon = daemon(holdingProject: project)
        let reach = daemon?.control.flatMap { control in
            daemon?.endpoint.map { ProjectShelfHost.Reach(control: control, transfer: ProjectFileRoutes(endpoint: $0, scope: daemon?.projectScope ?? .local)) }
        }
        projectShelves.send(event, to: project, reach: reach)
    }

    func addFiles(_ urls: [URL], to project: String) {
        tellShelf(project, .add(urls.map { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return ProjectShelf.Local(path: url.path, name: url.lastPathComponent, size: size)
        }))
    }

    /// Asks for a place on this Mac and puts one version of a file there.
    func saveFile(_ name: String, version: Int, of project: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ProjectFileRule.title(name)
        guard panel.runModal() == .OK, let place = panel.url else { return }
        tellShelf(project, .download(file: name, version: version, to: place.path))
    }
}

// MARK: Context

/// The files every session of the project can read, and the room they take.
struct ProjectFilesSection: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    @State private var isChoosing = false
    @State private var isDropTarget = false
    @State private var isAskingToClear = false
    @State private var removing: ProjectFile?

    private var shelf: ProjectShelf { model.projectShelves.shelf(project.id) }

    var body: some View {
        // A daemon that keeps no files for a project is not one to offer them for.
        if shelf.phase != .unsupported {
            PaneSection("Files") {
                VStack(alignment: .leading, spacing: 4) {
                    if shelf.phase == .held, shelf.files.isEmpty, shelf.uploads.isEmpty {
                        Text("None yet. Every thread can read what you add here, and save what it makes.")
                            .font(Theme.body).foregroundStyle(.secondary).padding(8)
                    }
                    ForEach(shelf.uploads) { UploadRow(project: project.id, upload: $0) }
                    ForEach(ProjectFileRule.ordered(shelf.files)) { file in
                        FileRow(project: project, file: file) { removing = file }
                    }
                    if let problem = shelf.problem {
                        Text(verbatim: problem).font(Theme.caption).foregroundStyle(Theme.failure).padding(.horizontal, 8)
                    }
                    HStack {
                        Button("Add Files\u{2026}") { isChoosing = true }.buttonStyle(.quiet).controlSize(.small)
                        Text("or drop them here").font(Theme.caption).foregroundStyle(.tertiary)
                    }
                    .padding(8)
                    if let usage = shelf.usage { storage(usage) }
                }
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(fill: isDropTarget ? Theme.selection : Theme.tint)
                .dropDestination(for: URL.self) { urls, _ in
                    let files = urls.filter(\.isFileURL)
                    model.addFiles(files, to: project.id)
                    return !files.isEmpty
                } isTargeted: { isDropTarget = $0 }
            }
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                model.addFiles((try? result.get()) ?? [], to: project.id)
            }
            .confirmationDialog(
                "Remove \u{201C}\(removing.map { ProjectFileRule.title($0.name) } ?? "")\u{201D} from the project?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
            ) { file in
                Button("Remove", role: .destructive) { model.tellShelf(project.id, .press(.remove, file: file.name)) }
            } message: { _ in
                Text("The project's threads can't read it any more.")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("project-files")
        }
    }

    private func storage(_ usage: ProjectFileUsage) -> some View {
        let storage = ProjectFileRule.storage(usage)
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: storage.share).progressViewStyle(.linear).tint(storage.share > 0.9 ? Theme.attention : Theme.inkFaint)
            Text(verbatim: storage.words)
            if let old = ProjectFileRule.oldWords(usage) {
                Text(verbatim: old)
                Button("Delete Old Versions\u{2026}") { isAskingToClear = true }.buttonStyle(.textLink).disabled(shelf.isClearing)
            }
            if let problem = shelf.clearProblem { Text(verbatim: problem).foregroundStyle(Theme.failure) }
        }
        .font(Theme.caption).foregroundStyle(.secondary)
        .padding(8)
        .confirmationDialog("Delete the old versions of this project's files?", isPresented: $isAskingToClear) {
            Button("Delete Old Versions", role: .destructive) { model.tellShelf(project.id, .clear) }
        } message: {
            Text("The files stay as they are now. What they were before can't be brought back.")
        }
    }
}

private struct UploadRow: View {
    @Environment(AppModel.self) private var model
    let project: String
    let upload: ProjectShelf.Upload

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: ProjectFileRule.icon(upload.file.name)).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: upload.file.name).font(Theme.body).lineLimit(1).truncationMode(.middle)
                switch upload.state {
                case .waiting: Text("Waiting").font(Theme.caption).foregroundStyle(.secondary)
                case .sending: Text("Adding\u{2026}").font(Theme.caption).foregroundStyle(.secondary)
                case .failed(let words):
                    Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure).fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { model.tellShelf(project, .retry(upload: upload.id)) }.buttonStyle(.textLink).font(Theme.caption)
                }
            }
            Spacer(minLength: 0)
            if upload.state == .sending {
                ProgressView().controlSize(.mini)
            } else {
                Button { model.tellShelf(project, .dismiss(upload: upload.id)) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.icon)
                    .accessibilityLabel("Dismiss \(upload.file.name)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }
}

private struct FileRow: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let file: ProjectFile
    let remove: () -> Void
    @State private var isHovering = false

    private var shelf: ProjectShelf { model.projectShelves.shelf(project.id) }
    private var isBusy: Bool { shelf.acting.contains(file.name) || shelf.downloading.contains(file.name) }
    private var showsVersions: Bool { shelf.history?.name == file.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button { model.look(.open(.file(project: project.id, name: file.name), from: .project(project.id))) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: ProjectFileRule.icon(file.name)).foregroundStyle(.secondary).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(verbatim: ProjectFileRule.title(file.name)).font(Theme.body).lineLimit(1).truncationMode(.middle)
                                if file.isPinned { Image(systemName: "pin.fill").imageScale(.small).foregroundStyle(.tertiary).accessibilityLabel("Pinned") }
                            }
                            Text(verbatim: FileWords.line(file, tickets: project.page?.tickets ?? []))
                                .font(Theme.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(file.name)
                .accessibilityLabel("File \(file.name)")
                if isBusy {
                    ProgressView().controlSize(.mini)
                } else {
                    Menu {
                        Button(file.isPinned ? "Unpin" : "Pin") { model.tellShelf(project.id, .press(.pin(!file.isPinned), file: file.name)) }
                        Button(showsVersions ? "Hide Versions" : "Versions") { model.tellShelf(project.id, .history(file: showsVersions ? nil : file.name)) }
                        Button("Save to This Mac\u{2026}") { model.saveFile(file.name, version: file.version.id, of: project.id) }
                        Divider()
                        Button("Remove\u{2026}", role: .destructive, action: remove)
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("A pinned file is named to every thread that starts")
                    .accessibilityLabel("Actions for \(file.name)")
                }
            }
            if let problem = shelf.actProblems[file.name] {
                Text(verbatim: problem).font(Theme.caption).foregroundStyle(Theme.failure).fixedSize(horizontal: false, vertical: true)
            }
            if showsVersions, let history = shelf.history { versions(history) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isHovering ? Theme.tintStrong : .clear, in: .rect(cornerRadius: 8))
        .onHover { isHovering = $0 }
    }

    private func versions(_ history: ProjectShelf.History) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = history.problem { Text(verbatim: problem).foregroundStyle(Theme.failure) }
            ForEach(history.versions ?? []) { version in
                HStack(spacing: 6) {
                    Text(verbatim: FileWords.version(version, tickets: project.page?.tickets ?? [])).lineLimit(1)
                    Spacer(minLength: 0)
                    if version.id == file.version.id {
                        Text("Now")
                    } else {
                        Button("Restore") { model.tellShelf(project.id, .press(.restore(version: version.id), file: file.name)) }
                            .buttonStyle(.textLink).disabled(isBusy)
                    }
                }
            }
        }
        .font(Theme.caption).foregroundStyle(.secondary)
        .padding(.leading, 24)
    }
}

/// The line under a file: who saved it, when, and its size.
private enum FileWords {
    static func line(_ file: ProjectFile, tickets: [ProjectTicket]) -> String {
        ([ProjectFileRule.folder(file.name)].compactMap { $0 } + [version(file.version, tickets: tickets)]).joined(separator: " \u{00B7} ")
    }

    static func version(_ version: ProjectFileVersion, tickets: [ProjectTicket]) -> String {
        [
            "by \(ProjectFileRule.author(version.author, tickets: tickets))", Date(milliseconds: version.savedMs).compactAge,
            ProjectFileRule.size(version.size),
        ].joined(separator: " \u{00B7} ")
    }
}

// MARK: Cards

/// What the project's threads made for the owner to see, over the list of threads.
struct ArtifactStrip: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    @AppStorage("projectArtifactsFolded") private var isFolded = false

    var body: some View {
        let files = ProjectFileRule.artifacts(model.projectShelves.shelf(project.id).files)
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button { isFolded.toggle() } label: {
                    HStack(spacing: 5) {
                        Text("Documents \u{00B7} \(files.count)").fontWeight(.medium).monospacedDigit().foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isFolded ? 0 : 90))
                        Spacer()
                    }
                    .font(Theme.caption)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Documents, \(files.count)")
                .accessibilityHint(isFolded ? "Shows the cards" : "Hides the cards")
                if !isFolded { FileCards(project: project, files: files) }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
        }
    }
}

/// The files one thread saved, in its chat and where the conversation tells of it.
struct ThreadFiles: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let ticket: String

    var body: some View {
        let files = ProjectFileRule.files(of: ticket, in: model.projectShelves.shelf(project.id).files)
        if !files.isEmpty { FileCards(project: project, files: files) }
    }
}

private struct FileCards: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let files: [ProjectFile]
    @Environment(\.viewerChat) private var chat

    var body: some View {
        let since = model.visits.since(project: project.id)
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(files) { file in
                    FileCard(file: file, isNew: ProjectFileRule.isNew(file, since: since), isShown: model.viewer.file?.name == file.name) {
                        model.look(.open(.file(project: project.id, name: file.name), from: chat ?? .project(project.id)))
                    }
                }
            }
            .frame(height: 52)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FileCard: View {
    let file: ProjectFile
    let isNew: Bool
    let isShown: Bool
    let open: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: ProjectFileRule.icon(file.name)).font(.system(size: 16)).foregroundStyle(.secondary)
                    .frame(width: 32, height: 36)
                    .background(Theme.raised, in: .rect(cornerRadius: Theme.radiusInner))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ProjectFileRule.title(file.name)).font(Theme.label).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(Date(milliseconds: file.version.savedMs).compactAge).foregroundStyle(.secondary)
                        if isNew {
                            Text("New").foregroundStyle(Theme.attention)
                                .padding(.horizontal, 5).background(Theme.attentionFill, in: .capsule)
                        }
                    }
                    .font(Theme.caption)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 190)
            .surface(fill: isShown ? Theme.selection : isHovering ? Theme.tintStrong : Theme.tint)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(file.name)
        .accessibilityLabel("Open \(file.name)\(isNew ? ", new" : "")")
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

// MARK: The page

/// One shared file, drawn as a page to read and comment on or as the picture it is.
struct ProjectFilePage: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let name: String

    private var shelf: ProjectShelf { model.projectShelves.shelf(project.id) }

    var body: some View {
        let files = ProjectFileRule.ordered(shelf.files)
        let index = files.firstIndex { $0.name == name }
        let file = index.map { files[$0] }
        let document = shelf.document?.name == name ? shelf.document : nil
        VStack(spacing: 0) {
            PaneHeader(title: ProjectFileRule.title(name)) {
                if let index, files.count > 1 {
                    Text("\(index + 1) of \(files.count)").font(Theme.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    turn("chevron.up", "Previous File", to: index - 1, of: files)
                    turn("chevron.down", "Next File", to: index + 1, of: files)
                }
                if case .text(let text)? = document?.contents { CopyButton(text: text, label: "Copy file") }
                if let version = document?.version ?? file?.version {
                    Button { model.saveFile(name, version: version.id, of: project.id) } label: { Image(systemName: "square.and.arrow.down") }
                        .buttonStyle(.icon)
                        .disabled(shelf.downloading.contains(name))
                        .help("Save to this Mac")
                        .accessibilityLabel("Save to This Mac")
                }
                ViewerButtons()
            }
            Hairline()
            notice(document)
            contents(document, file: file)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-file")
    }

    /// Who saved what is drawn, and what is wrong with it.
    @ViewBuilder
    private func notice(_ document: ProjectShelf.Document?) -> some View {
        HStack(spacing: 8) {
            if let version = document?.version {
                Text(verbatim: "Saved \(FileWords.version(version, tickets: project.page?.tickets ?? []))").foregroundStyle(.secondary).lineLimit(1)
                if version.author.part == .worker, let ticket = version.author.ticket {
                    Button("View Thread") { model.open(.ticket(ticket), in: project.id) }.buttonStyle(.textLink)
                }
            }
            if document?.isGone == true { Text("This file was removed from the project.").foregroundStyle(Theme.attention).lineLimit(1) }
            if let problem = shelf.actProblems[name] ?? (document?.contents == nil ? nil : document?.problem) {
                Text(verbatim: problem).foregroundStyle(Theme.failure).lineLimit(2).help(problem)
            }
            Spacer(minLength: 0)
        }
        .font(Theme.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func contents(_ document: ProjectShelf.Document?, file: ProjectFile?) -> some View {
        if let document, let contents = document.contents {
            switch contents {
            case .text(let text):
                DocumentReader(
                    project: project,
                    subject: RemarkSubject(
                        name: name, ticket: document.version?.author.part == .worker ? document.version?.author.ticket : nil,
                        version: document.version?.id
                    ),
                    text: text, isMarkdown: ProjectFileRule.isMarkdown(name)
                )
                .id(name)
            case .picture(let picture):
                ZoomedPicture(picture: picture)
            case .binary:
                blank("This file is not shown", "Save it to this Mac to open it.")
            }
        } else if let problem = document?.problem {
            blank("This file is not shown", problem)
        } else if document?.isGone == true || (shelf.phase == .held && file == nil) {
            blank("This file is not in the project", "It may have been removed since.")
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func blank(_ title: String, _ words: String) -> some View {
        ContentUnavailableView(title, systemImage: ProjectFileRule.icon(name), description: Text(verbatim: words)).frame(maxHeight: .infinity)
    }

    private func turn(_ icon: String, _ label: String, to index: Int, of files: [ProjectFile]) -> some View {
        Button { model.look(.turn(.file(project: project.id, name: files[index].name))) } label: { Image(systemName: icon) }
            .buttonStyle(.icon)
            .disabled(!files.indices.contains(index))
            .help(label)
            .accessibilityLabel(label)
    }
}
