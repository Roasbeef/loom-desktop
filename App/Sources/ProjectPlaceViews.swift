import LoomCore
import LoomKit
import LoomShell
import MissionKit
import SwiftUI

// What a person does to a project, apart from asking it for work: its name, description and
// instructions, its archive, and which sessions are in it. Each daemon's
// `LoomCore.ProjectCabinet` decides, and these views draw it and hand it what was pressed.
// All of it needs a daemon with loom's protocol-change/138, which `keepsMembers` tells.

/// A sheet about a project as a place.
enum ProjectPlaceSheet: Identifiable, Equatable {
    case details(project: String)
    case archive

    var id: String {
        switch self {
        case .details(let project): "details/\(project)"
        case .archive: "archive"
        }
    }
}

extension AppModel {
    /// Gives a daemon's cabinet an event, with what its effects need from that daemon and from
    /// this window.
    func tellCabinet(_ daemon: DaemonConnection, _ event: ProjectCabinet.Event) {
        projectCabinets.send(event, to: daemon.id, through: ProjectCabinetHost.Door(
            control: daemon.control,
            readProjects: { await daemon.readProjectsNow() },
            readSessions: {
                guard let control = daemon.control else { return }
                try? await daemon.refresh(control)
            },
            open: { [weak self] project in
                self?.projectSheet = nil
                self?.isCreatingProject = false
                self?.openProject(project)
            }
        ))
    }

    func tellCabinet(ofProject project: String, _ event: ProjectCabinet.Event) {
        guard let daemon = daemon(holdingProject: project) else { return }
        tellCabinet(daemon, event)
    }

    /// The projects a session can be put in: those of its own daemon, when that keeps members.
    func homes(for record: SessionRecord) -> [ProjectSummary] {
        guard record.standing == nil else { return [] }
        return (daemon(holding: record.id)?.projects ?? []).map(\.summary).filter(\.keepsMembers)
    }

    /// Puts a session in a project, or in none.
    func place(_ record: SessionRecord, in project: String?) {
        guard let daemon = daemon(holding: record.id) else { return }
        tellCabinet(daemon, .place(session: record.id, from: record.membership, to: project))
    }

    /// The daemons whose archived projects can be read.
    /// One whose projects say nothing of their sessions keeps no archive.
    var archiveDaemons: [DaemonConnection] {
        daemons.filter { daemon in
            daemon.projectsAnswered && daemon.control != nil
                && (daemon.projects.isEmpty || daemon.projects.contains { $0.summary.keepsMembers })
        }
    }

    /// The oldest act on a project or a session that went wrong, with the daemon it was on.
    var cabinetProblem: (daemon: DaemonConnection, problem: ProjectCabinet.Problem)? {
        for daemon in daemons {
            if let problem = projectCabinets.cabinet(daemon.id).problems.first { return (daemon, problem) }
        }
        return nil
    }
}

/// Attaches the sheets, the archive question and the alert to the main window.
struct ProjectPlacePresenter: ViewModifier {
    @Environment(AppModel.self) private var model

    /// A sheet covers the window's alert, and the two that act on projects say it themselves.
    private var isSaidElsewhere: Bool { model.projectSheet == .archive || model.isCreatingProject }

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .sheet(item: $model.projectSheet) { sheet in
                switch sheet {
                case .details(let project): ProjectDetailsSheet(project: project)
                case .archive: ArchivedProjectsSheet()
                }
            }
            .confirmationDialog(
                "Archive \u{201C}\(model.archivingProject?.name ?? "")\u{201D}?",
                isPresented: Binding(get: { model.archivingProject != nil }, set: { if !$0 { model.archivingProject = nil } }),
                titleVisibility: .visible,
                presenting: model.archivingProject
            ) { project in
                Button("Archive Project") {
                    model.archivingProject = nil
                    model.tellCabinet(ofProject: project.id, .archive(project: project.id))
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its router stops and it takes no more requests. Its tickets and its sessions are kept, and you can restore it from Archived Projects.")
            }
            .alert(
                "That didn\u{2019}t work",
                isPresented: Binding(get: { !isSaidElsewhere && model.cabinetProblem != nil }, set: { if !$0 { putAway() } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: model.cabinetProblem?.problem.words ?? "")
            }
    }

    private func putAway() {
        guard let found = model.cabinetProblem else { return }
        model.tellCabinet(found.daemon, .dismissProblem)
    }
}

/// The words of a failed act, inside a sheet.
private struct CabinetProblemLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let found = model.cabinetProblem {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: found.problem.words).font(Theme.caption).foregroundStyle(Theme.failure)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project-act-problem")
                Button("Dismiss") { model.tellCabinet(found.daemon, .dismissProblem) }.controlSize(.small)
            }
        }
    }
}

// MARK: Menus

/// What a project's row and its page offer for the project itself.
struct ProjectPlaceMenuItems: View {
    let model: AppModel
    let project: ProjectSummary

    var body: some View {
        if project.keepsMembers {
            Button("Project Details\u{2026}") { model.projectSheet = .details(project: project.id) }
            Button("Archive Project\u{2026}") { model.archivingProject = project }
        }
    }
}

/// Puts a session in a project, moves it to another or takes it out.
struct SessionProjectMenu: View {
    let model: AppModel
    let record: SessionRecord

    private var isMoving: Bool {
        model.daemon(holding: record.id).map { model.projectCabinets.cabinet($0.id).moving.contains(record.id) } ?? false
    }

    var body: some View {
        let homes = model.homes(for: record)
        if !homes.isEmpty {
            Menu("Project") {
                ForEach(homes) { project in
                    Toggle(isOn: Binding(get: { record.membership == project.id }, set: { _ in model.place(record, in: project.id) })) {
                        Text(verbatim: project.name)
                    }
                }
                Divider()
                Button("Take Out of Project") { model.place(record, in: nil) }
                    .disabled(record.membership == nil)
            }
            .disabled(isMoving)
        }
    }
}

// MARK: Details

/// The editor for what an owner writes about a project.
struct ProjectDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: String

    private var cabinet: ProjectCabinet {
        model.daemon(holdingProject: project).map { model.projectCabinets.cabinet($0.id) } ?? ProjectCabinet()
    }

    private var profile: ProjectProfile { cabinet.profile(project) }

    private func field(_ field: ProjectField) -> Binding<String> {
        Binding(
            get: { profile.draft[field] },
            set: { model.tellCabinet(ofProject: project, .typed(project: project, field, $0)) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Project Details").font(.title2.weight(.semibold))
            if model.daemon(holdingProject: project) == nil {
                Text("This project is no longer listed. It may have been archived, or its daemon is not connected.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if profile.record != nil {
                form
            } else if cabinet.readProblem(project) == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            }
            if let words = cabinet.readProblem(project) {
                HStack(spacing: 8) {
                    Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure)
                    Button("Try Again") { model.tellCabinet(ofProject: project, .show(project: project)) }.controlSize(.small)
                }
            }
            footer
        }
        .padding(24)
        .frame(width: 560)
        .onAppear { model.tellCabinet(ofProject: project, .show(project: project)) }
    }

    @ViewBuilder
    private var form: some View {
        labelled(.name) {
            TextField("Name", text: field(.name)).textFieldStyle(.roundedBorder).accessibilityLabel("Project name")
        }
        labelled(.description) {
            TextField("What the project is for", text: field(.description), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...5).accessibilityLabel("Project description")
        }
        labelled(.instructions) {
            TextEditor(text: field(.instructions))
                .font(Theme.body)
                .scrollContentBackground(.hidden)
                // The editor insets its text by itself, so less is added here to start its
                // words where the fields above start theirs.
                .padding(.vertical, 5)
                .padding(.horizontal, 2)
                .frame(minHeight: 160, idealHeight: 220, maxHeight: 360)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)) }
                .accessibilityLabel("Project instructions")
            Text(ProjectWording.instructionsNote).font(Theme.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let reader = profile.record?.noteReader {
            labelled(.routingNote) {
                TextField("What belongs in this project", text: field(.routingNote), axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...5).accessibilityLabel("Project routing note")
                Text(verbatim: ProjectWording.routingNote(reader)).font(Theme.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func labelled(_ field: ProjectField, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(ProjectWording.title(field)).font(Theme.label)
            content()
            if let problem = profile.problem(field) {
                Text(verbatim: problem).font(Theme.caption).foregroundStyle(Theme.failure)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        // A line of its own, because a clash takes a sentence or two.
        if let notice = profile.notice {
            Text(verbatim: notice.words).font(Theme.caption)
                .foregroundStyle(notice.kind == .refused ? AnyShapeStyle(Theme.failure) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("project-details-result")
        }
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            if !profile.changes.isEmpty, !profile.isSaving {
                Button("Put Back") { model.tellCabinet(ofProject: project, .discard(project: project)) }
                    .help("Show what the project holds and drop what you typed")
            }
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                .help("Close. What is typed and not saved stays here.")
            Button(profile.isSaving ? "Saving\u{2026}" : "Save Details") { model.tellCabinet(ofProject: project, .save(project: project)) }
                .buttonStyle(.filled)
                .keyboardShortcut(.defaultAction)
                .disabled(!profile.canSave)
        }
    }
}

/// The project's instructions on its page, a few lines of them.
struct ProjectInstructionsPreview: View {
    @Environment(AppModel.self) private var model
    let project: ProjectSummary

    private var held: String? {
        model.daemon(holdingProject: project.id)
            .flatMap { model.projectCabinets.cabinet($0.id).profile(project.id).record?.words.instructions }
    }

    var body: some View {
        PaneSection("Instructions") {
            VStack(alignment: .leading, spacing: 10) {
                if let held {
                    if held.isEmpty {
                        Text("None yet. Instructions are given to every session the project starts.")
                            .font(Theme.body).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: held).font(Theme.body).lineSpacing(3).lineLimit(8).textSelection(.enabled)
                    }
                }
                Button("Edit Details\u{2026}") { model.projectSheet = .details(project: project.id) }.buttonStyle(.quiet).controlSize(.small)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface()
        }
        .task(id: project.id) { model.tellCabinet(ofProject: project.id, .show(project: project.id)) }
    }
}

// MARK: Archive

/// The archived projects of every connected daemon, each with a button that restores it.
struct ArchivedProjectsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Archived Projects").font(.title2.weight(.semibold))
                Text("A restored project starts its router again and carries on with the tickets it had.")
                    .font(Theme.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(model.archiveDaemons) { section($0) }
                    if model.archiveDaemons.isEmpty {
                        Text("No daemon with projects is connected.").font(Theme.body).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 360)
            CabinetProblemLine()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        // A daemon that connects while the sheet is open is asked too.
        .onChange(of: model.archiveDaemons.map(\.id), initial: true) { before, now in
            for daemon in model.archiveDaemons where !before.contains(daemon.id) || before == now {
                model.tellCabinet(daemon, .openArchive)
            }
        }
        .onDisappear { for daemon in model.daemons { model.tellCabinet(daemon, .leave) } }
    }

    @ViewBuilder
    private func section(_ daemon: DaemonConnection) -> some View {
        let cabinet = model.projectCabinets.cabinet(daemon.id)
        VStack(alignment: .leading, spacing: 8) {
            if model.archiveDaemons.count > 1 {
                Text(verbatim: daemon.label).font(Theme.caption).foregroundStyle(.secondary)
            }
            if let words = cabinet.archive.problem {
                HStack(spacing: 8) {
                    Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure)
                    Button("Try Again") { model.tellCabinet(daemon, .openArchive) }.controlSize(.small)
                }
            }
            if let rows = cabinet.archive.rows {
                if rows.isEmpty {
                    Text("Nothing is archived.").font(Theme.body).foregroundStyle(.secondary)
                }
                ForEach(rows) { row(daemon, $0, isActing: cabinet.isActing($0.id)) }
            } else if cabinet.archive.problem == nil {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func row(_ daemon: DaemonConnection, _ project: ProjectSummary, isActing: Bool) -> some View {
        HStack(spacing: 10) {
            ProjectMark(name: project.name, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: project.name).font(Theme.body).lineLimit(1)
                Text(verbatim: FolderPicker.abbreviate(project.workspace)).font(Theme.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            Button(isActing ? "Restoring\u{2026}" : "Restore") { model.tellCabinet(daemon, .restore(project: project.id)) }
                .disabled(isActing)
                .accessibilityLabel("Restore \(project.name)")
        }
    }
}

/// The new-project sheet's answer for a folder whose project is archived: the daemon gave that
/// project back and started nothing.
struct ArchivedFolderStep: View {
    @Environment(AppModel.self) private var model
    let daemon: DaemonConnection
    let project: String
    let close: () -> Void

    private var isActing: Bool { model.projectCabinets.cabinet(daemon.id).isActing(project) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This folder already has a project, and it is archived. Restore it to carry on with its tickets and its settings.")
                .font(Theme.caption).foregroundStyle(.secondary)
            CabinetProblemLine()
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(isActing ? "Restoring\u{2026}" : "Restore Project") { model.tellCabinet(daemon, .restore(project: project)) }
                    .keyboardShortcut(.defaultAction).disabled(isActing)
            }
        }
        .onDisappear { model.tellCabinet(daemon, .leave) }
    }
}
