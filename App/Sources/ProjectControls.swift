import LoomCore
import LoomKit
import LoomShell
import MissionKit
import SwiftUI

// The forms on a project's page: the composer, which posts work to the router or starts a
// session, and the settings, which are read from the daemon and saved back at the revision
// that was read.

/// The composer at the foot of a project's page. It asks the project for work, or starts a
/// session in it. Each keeps its own text, so a change of mode never sends to one what was
/// written for the other.
struct ProjectComposer: View {
    @Environment(AppModel.self) private var model
    let project: ProjectSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.projectDesks.desk(project.id).mode {
            case .ask: RequestField(project: project) { modePicker }
            case .session: SessionLauncher(project: project) { modePicker }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 9)
        .surface(fill: Theme.raised, radius: Theme.radiusFloating)
    }

    private var modePicker: some View {
        Picker("Send to", selection: Binding(
            get: { model.projectDesks.desk(project.id).mode }, set: { model.tell(project, .mode($0)) }
        )) {
            Text("Ask the project").tag(ProjectDesk.Mode.ask)
            Text("New session").tag(ProjectDesk.Mode.session)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel("Send to")
    }
}

/// The round button that sends, the same as a session's composer has.
struct SendButton: View {
    let label: String
    let isSending: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isSending {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
            }
        }
        .buttonStyle(.filledRound)
        .disabled(!isEnabled || isSending)
        .help("\(label) (\u{21A9})")
        .accessibilityLabel(label)
    }
}

/// The text a person types, which Return sends and Shift-Return breaks.
struct ComposerField: View {
    let prompt: String
    let label: String
    @Binding var text: String
    let isDisabled: Bool
    let send: () -> Void

    var body: some View {
        TextField(prompt, text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .lineLimit(1...10)
            .disabled(isDisabled)
            .onKeyPress(keys: [.return]) { press in
                guard press.modifiers.contains(.shift) || press.modifiers.contains(.option) else {
                    send()
                    return .handled
                }

                // A vertical field ends editing on Return, so the line goes in at the caret
                // through the field's own editor.
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.insertText("\n", replacementRange: editor.selectedRange())
                } else {
                    text += "\n"
                }
                return .handled
            }
            .accessibilityLabel(label)
    }
}

/// A request to the router. When it is sent, under which id and what is said of it are the
/// project's desk (`LoomCore.ProjectDesk`).
private struct RequestField<Mode: View>: View {
    @Environment(AppModel.self) private var model
    let project: ProjectSummary
    @ViewBuilder let modePicker: Mode

    private var desk: ProjectDesk { model.projectDesks.desk(project.id) }

    private var text: Binding<String> {
        Binding(get: { desk.text }, set: { model.tell(project, .typed($0)) })
    }

    private func post() { model.tell(project, .submit) }

    var body: some View {
        ComposerField(prompt: "What should the project do?", label: "Request text", text: text, isDisabled: desk.isPosting, send: post)
        if let problem = desk.problem {
            Text(verbatim: problem).font(Theme.caption).foregroundStyle(Theme.failure)
        }
        HStack(spacing: 10) {
            modePicker
            if let notice = desk.notice {
                Text(verbatim: notice.words).font(Theme.caption).foregroundStyle(notice.kind == .posted ? .secondary : Theme.failure)
                    .accessibilityIdentifier("post-result")
            }
            Spacer(minLength: 0)
            SendButton(label: "Post Request", isSending: desk.isPosting, isEnabled: desk.canPost, action: post)
        }
    }
}

/// Starts a session in the project. The form's rules, and the key that makes a retry safe,
/// are `DispatchForm`, as they are for the New Agent sheet, and the project's desk holds it.
private struct SessionLauncher<Mode: View>: View {
    @Environment(AppModel.self) private var model
    let project: ProjectSummary
    @ViewBuilder let modePicker: Mode

    private var daemon: DaemonConnection? { model.daemon(holdingProject: project.id) }
    private var form: DispatchForm { model.projectDesks.desk(project.id).form }

    private var prompt: Binding<String> {
        Binding(get: { form.fields.prompt }, set: { model.editProjectForm(project, [.prompt($0)]) })
    }

    private var configuration: Binding<String> {
        Binding(get: { form.fields.configuration }, set: { model.editProjectForm(project, [.configuration($0)]) })
    }

    private var ownTree: Binding<Bool> {
        Binding(get: { form.fields.worktree == .ownTree }, set: { model.editProjectForm(project, [.worktree($0 ? .ownTree : .folder)]) })
    }

    private func send() {
        model.editProjectForm(project, [])
        model.tell(project, .launch)
    }

    var body: some View {
        ComposerField(prompt: "What should this session do?", label: "Session prompt", text: prompt, isDisabled: form.isSending, send: send)
        if daemon?.isRemote == true {
            TextField("Configuration file on that machine", text: configuration)
                .textFieldStyle(.roundedBorder).font(Theme.code)
                .accessibilityLabel("Configuration file")
        }
        if let error = form.error {
            HStack(spacing: 8) {
                Text(verbatim: error).font(Theme.caption).foregroundStyle(Theme.failure)
                if form.createdID != nil {
                    Button("Open Session") { model.tell(project, .openedUnsent) }.buttonStyle(.quiet).controlSize(.small)
                }
            }
        } else if !form.fields.prompt.isEmpty, !form.canDispatch, !form.isSending {
            Text(form.hint).font(Theme.caption).foregroundStyle(Theme.failure)
        }
        HStack(spacing: 10) {
            modePicker
            Toggle(isOn: ownTree) {
                Label("Worktree", systemImage: "arrow.triangle.branch").font(Theme.caption)
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Work in a Git worktree of the project's folder, on a branch of its own")
            .accessibilityLabel("Worktree")
            Spacer(minLength: 0)
            Button("More options\u{2026}") { model.startSession(in: project) }
                .buttonStyle(.textLink).font(Theme.caption)
                .disabled(daemon?.isRemote == true)
            SendButton(label: "Start Session", isSending: form.isSending, isEnabled: form.canDispatch, action: send)
        }
        .onAppear { model.editProjectForm(project, []) }
    }
}

extension AppModel {
    /// Gives a project's desk an event, with what its effects need from the project's daemon
    /// and from this window.
    func tell(_ project: ProjectSummary, _ event: ProjectDesk.Event) {
        let id = project.id
        let daemon = daemon(holdingProject: id)
        projectDesks.send(event, to: id, through: ProjectDeskHost.Door(
            control: daemon?.control,
            dispatch: { await daemon?.perform($0) ?? .failed(words: "The daemon is not connected.") },
            readBoard: { await daemon?.readProjectsNow() },
            isShowing: { [weak self] in self?.destination == .projects && self?.projectSelection == .project(id) },
            open: { [weak self] in self?.destination = .session($0) }
        ))
    }

    func tellRulings(_ project: String, _ event: ProjectRulings.Event) {
        let daemon = daemon(holdingProject: project)
        projectRulings.send(event, to: project, through: .init(
            control: daemon?.control, readBoard: { await daemon?.readProjectsNow() }
        ))
    }

    /// Applies edits to a project's new-session form, after the facts of the project it is
    /// for: its daemon, its folder as the disk judges it now, the configuration a local
    /// daemon loads, and the membership on a daemon that keeps members.
    func editProjectForm(_ project: ProjectSummary, _ edits: [DispatchForm.Edit]) {
        guard let daemon = daemon(holdingProject: project.id) else { return }
        let isHere = !daemon.isRemote
        let folder = project.workspace
        var facts: [DispatchForm.Edit] = [
            .daemon(daemon.id, disk: isHere ? .thisMac : .elsewhere),
            .workspace(
                folder, folder: isHere ? FolderCheck.judge(folder) : .ok(folder),
                worktreeProblem: isHere ? WorktreeWords.judge(folder: folder) : nil
            ),
            .project(project.keepsMembers ? project.id : nil),
        ]
        if let root = daemon.localRoot { facts.append(.configuration(root.appendingPathComponent("loom.toml").path)) }
        tell(project, .form(facts + edits))
    }
}

/// A project's settings: each key with its value in force and where that value comes
/// from, editable, saved as only the keys that changed.
struct ProjectSettingsView: View {
    @Environment(AppModel.self) private var model
    let project: String
    @State private var read: ProjectSettings?
    @State private var draft = SettingsDraft()

    /// The form as the last read gave it, which says which fields the owner has touched.
    @State private var base = SettingsDraft()
    @State private var isSaving = false
    @State private var result: TicketResult?

    private var daemon: DaemonConnection? { model.daemon(holdingProject: project) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let read {
                form(read)
            } else {
                Text("The settings have not been read.").font(Theme.caption).foregroundStyle(.secondary)
            }
        }
        // Read again whenever the project's ledger moves, so a change made elsewhere, or
        // by the new-project sheet, is not shown as the old value.
        .task(id: "\(project)/\(model.projectStates.first { $0.id == project }?.page?.revision ?? -1)") { await load() }
    }

    private func load() async {
        guard let control = daemon?.control, let settings = try? await control.projectSettings(project) else { return }
        // A field the owner has edited keeps what was typed; every other field takes what
        // is in force now, so a save never sends back another writer's change.
        let fresh = ProjectSetup.draft(settings)
        draft = ProjectSetup.rebase(draft, from: base, onto: fresh)
        base = fresh
        read = settings
    }

    private func source(_ key: String) -> String {
        read?.setting(key).map { ProjectSetup.sourceWords($0.source) } ?? ""
    }

    private func row(_ key: String, _ field: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(ProjectSetup.title(key)).font(Theme.label)
                Text(verbatim: source(key)).font(Theme.caption).foregroundStyle(.secondary)
            }
            TextField(ProjectSetup.title(key), text: field, axis: .vertical)
                .textFieldStyle(.roundedBorder).font(Theme.code).lineLimit(1...4)
                .accessibilityLabel("\(ProjectSetup.title(key)) setting")
        }
    }

    private func fieldBinding(_ keyPath: WritableKeyPath<SettingsDraft, String>) -> Binding<String> {
        Binding(get: { draft[keyPath: keyPath] }, set: { draft[keyPath: keyPath] = $0 })
    }

    private func form(_ settings: ProjectSettings) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            row("check", fieldBinding(\.check))
            row("setup", fieldBinding(\.setup))
            row("max_workers", fieldBinding(\.maxWorkers))
            row("protected_paths", fieldBinding(\.protectedPaths))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(ProjectSetup.title("publish")).font(Theme.label)
                    Text(verbatim: source("publish")).font(Theme.caption).foregroundStyle(.secondary)
                }
                Picker("Publish", selection: $draft.publish) {
                    ForEach(PublishMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Publish mode")
                if draft.publish == .pullRequest {
                    Text(verbatim: settings.publishURL.map { "The host will push branches to \($0) and open pull requests, never merge." }
                        ?? SettingsRefusal.noRemote.words).font(Theme.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(isSaving ? "Saving…" : "Save Settings") { save(settings) }
                    .buttonStyle(.quiet).disabled(isSaving)
                if let result {
                    Text(verbatim: result.words).font(Theme.caption).foregroundStyle(result.isRefusal ? Theme.failure : .secondary)
                        .accessibilityIdentifier("settings-result")
                }
            }
        }
    }

    private func save(_ settings: ProjectSettings) {
        switch ProjectSetup.plan(settings, draft: draft) {
        case .failure(let refusal):
            result = TicketResult(words: refusal.words, isRefusal: true)
        case .success(let plan) where plan.changes.isEmpty:
            result = TicketResult(words: "Nothing changed.", isRefusal: false)
        case .success(let plan):
            guard let control = daemon?.control else { return }
            isSaving = true
            result = nil
            Task {
                defer { isSaving = false }
                do {
                    let now = try await control.setProjectSettings(
                        project, revision: settings.revision, changes: plan.changes, publishTo: plan.publishTo
                    )
                    read = now
                    base = ProjectSetup.draft(now)
                    draft = base
                    result = TicketResult(words: "Saved. A changed check or setup takes effect with no restart.", isRefusal: false)
                } catch LoomError.server(let code, let message, _) {
                    result = TicketResult(words: ProjectSetup.refusal(code: code, message: message), isRefusal: true)

                    // A stale revision is read again, so the next save is made against what is there now.
                    if code == "conflict" { await load() }
                } catch {
                    result = TicketResult(words: error.localizedDescription, isRefusal: true)
                }
            }
        }
    }
}
