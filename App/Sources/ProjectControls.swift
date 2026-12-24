import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// The forms on a project's page: the composer, which posts work to the router or starts a
// session, and the settings, which are read from the daemon and saved back at the revision
// that was read.

/// What the project's composer does with what is typed.
enum ProjectComposerMode: String, CaseIterable {
    /// The request goes to the router, which decides what becomes work.
    case ask = "Ask the project"
    /// A session starts in the project's folder with the message.
    case session = "New session"
}

/// The composer at the foot of a project's page. It asks the project for work, or starts a
/// session in it. Each keeps its own text, so a change of mode never sends to one what was
/// written for the other.
struct ProjectComposer: View {
    @Environment(AppModel.self) private var model
    @AppStorage("projectComposerMode") private var mode = ProjectComposerMode.ask
    let project: ProjectSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch mode {
            case .ask: RequestField(project: project.id) { modePicker }
            case .session: SessionLauncher(project: project) { modePicker }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.radiusFloating))
    }

    private var modePicker: some View {
        Picker("Send to", selection: $mode) {
            ForEach(ProjectComposerMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel("Send to")
    }
}

/// The round button that sends, the same as a session's composer has.
private struct SendButton: View {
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
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .disabled(!isEnabled || isSending)
        .help("\(label) (\u{21A9})")
        .accessibilityLabel(label)
    }
}

/// The text a person types, which Return sends and Shift-Return breaks.
private struct ComposerField: View {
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

/// A request to the router. It is posted with an id made when it was composed and kept
/// until the daemon accepts it, so a retry after a lost reply cannot post it twice.
private struct RequestField<Mode: View>: View {
    @Environment(AppModel.self) private var model
    let project: String
    @ViewBuilder let modePicker: Mode
    @State private var isSending = false
    @State private var result: TicketResult?

    private var key: String { "post/\(project)" }
    private var idKey: String { "postid/\(project)" }

    /// The text of the request. Changing it makes it a new request, so it drops the id
    /// that an earlier attempt of the old text may still hold.
    private var text: Binding<String> {
        Binding(get: { model.projectFields[key] ?? "" }, set: { model.projectFields[key] = $0; model.projectFields[idKey] = nil })
    }

    /// The id of the request being composed. It is kept beside the text, on the model, so
    /// a sheet or pane that is closed and opened again after a reply was lost still sends
    /// the same id, and the daemon posts the request once.
    private func requestID() -> String {
        if let held = model.projectFields[idKey] { return held }
        let made = ProjectPost.requestID(UUID())
        model.projectFields[idKey] = made
        return made
    }

    var body: some View {
        ComposerField(prompt: "What should the project do?", label: "Request text", text: text, isDisabled: isSending, send: post)
        if let problem = ProjectPost.problem(text.wrappedValue) {
            Text(verbatim: problem).font(Theme.caption).foregroundStyle(Theme.failure)
        }
        HStack(spacing: 10) {
            modePicker
            if let result {
                Text(verbatim: result.words).font(Theme.caption).foregroundStyle(result.isRefusal ? Theme.failure : .secondary)
                    .accessibilityIdentifier("post-result")
            }
            Spacer(minLength: 0)
            SendButton(label: "Post Request", isSending: isSending, isEnabled: ProjectPost.text(text.wrappedValue) != nil, action: post)
        }
    }

    private func post() {
        guard !isSending, let words = ProjectPost.text(text.wrappedValue), let daemon = model.daemon(holdingProject: project),
              let control = daemon.control else { return }
        let id = requestID()
        isSending = true
        result = nil
        Task {
            defer { isSending = false }
            do {
                let receipt = try await control.postToProject(project, requestID: id, text: words)
                result = TicketResult(words: ProjectPost.receiptWords(receipt), isRefusal: false)
                model.projectFields[key] = nil
                model.projectFields[idKey] = nil
                await daemon.readProjectsNow()
            } catch LoomError.server(let code, let message, _) {
                result = TicketResult(words: ProjectPost.refusal(code: code, message: message), isRefusal: true)

                // A refusal means nothing was posted, so the next attempt is a new request.
                model.projectFields[idKey] = nil
            } catch {
                // The id is kept: the request may have been taken, and sending it
                // again with the same id changes nothing if it was.
                result = TicketResult(words: "No reply arrived, so it may have been posted. Press Post Request again to be sure; it cannot post twice.", isRefusal: true)
            }
        }
    }
}

/// Starts a session in the project. The form's rules, and the key that makes a retry safe,
/// are `DispatchForm`, as they are for the New Agent sheet. The form is held by the model,
/// so a message half written, and a dispatch that is out, outlive this view.
private struct SessionLauncher<Mode: View>: View {
    @Environment(AppModel.self) private var model
    let project: ProjectSummary
    @ViewBuilder let modePicker: Mode

    private var daemon: DaemonConnection? { model.daemon(holdingProject: project.id) }
    private var form: DispatchForm { model.projectForms[project.id] ?? DispatchForm(seed: "") }

    private var prompt: Binding<String> {
        Binding(get: { form.fields.prompt }, set: { model.editProjectForm(project, [.prompt($0)]) })
    }

    private var configuration: Binding<String> {
        Binding(get: { form.fields.configuration }, set: { model.editProjectForm(project, [.configuration($0)]) })
    }

    private var ownTree: Binding<Bool> {
        Binding(get: { form.fields.worktree == .ownTree }, set: { model.editProjectForm(project, [.worktree($0 ? .ownTree : .folder)]) })
    }

    private func send() { model.launch(in: project) }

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
                if let id = form.createdID {
                    Button("Open Session") {
                        model.projectForms[project.id] = nil
                        model.destination = .session(id)
                    }
                    .controlSize(.small)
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
                .buttonStyle(.link).font(Theme.caption)
                .disabled(daemon?.isRemote == true)
            SendButton(label: "Start Session", isSending: form.isSending, isEnabled: form.canDispatch, action: send)
        }
        .onAppear { model.editProjectForm(project, []) }
    }
}

extension AppModel {
    /// Applies edits to a project's new-session form, after the facts of the project it is
    /// for: its daemon, its folder as the disk judges it now, the configuration a local
    /// daemon loads, and the membership on a daemon that keeps members.
    func editProjectForm(_ project: ProjectSummary, _ edits: [DispatchForm.Edit]) {
        guard let daemon = daemon(holdingProject: project.id) else { return }
        var form = projectForms[project.id] ?? DispatchForm(seed: UUID().uuidString)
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
        for edit in facts + edits { _ = form.apply(.edit(edit)) }
        if projectForms[project.id] != form { projectForms[project.id] = form }
    }

    /// Submits a project's new-session form and carries out what it decided.
    func launch(in project: ProjectSummary) {
        editProjectForm(project, [])
        guard var form = projectForms[project.id], let daemon = daemon(holdingProject: project.id) else { return }
        let effects = form.apply(.submit)
        projectForms[project.id] = form
        for case .dispatch(let request) in effects {
            Task {
                let result = await daemon.perform(request)
                guard var form = projectForms[project.id] else { return }
                let effects = form.apply(.finished(result))
                projectForms[project.id] = form
                for case .close(let session) in effects {
                    projectForms[project.id] = nil

                    // A person who has gone elsewhere since is not pulled back.
                    if destination == .projects, projectSelection == .project(project.id) { destination = .session(session) }
                }
            }
        }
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
        PaneSection("Settings") {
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
                    .buttonStyle(.bordered).disabled(isSaving)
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
