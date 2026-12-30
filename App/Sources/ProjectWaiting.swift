import LoomCore
import LoomKit
import MissionKit
import SwiftUI

// What a project's router may not do without its owner, and what it is to be woken for. What a
// press sends and what a row says afterwards are `LoomCore.ProjectRulings`.

/// The held replies and thread starts, then the proposed settings, above the project's threads.
struct ProjectWaiting: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    private var rulings: ProjectRulings { model.projectRulings.rulings(project.id) }

    var body: some View {
        let held = (project.page?.held ?? []).filter { rulings.isShown(.held($0.key)) }
        let proposals = (project.page?.proposals ?? []).filter { rulings.isShown(.proposal($0.id)) }
        if !held.isEmpty {
            PaneSection("To send \u{00B7} \(held.count)") {
                ForEach(held) { row($0) }
            }
            .padding(.horizontal, 4)
            .padding(.top, 10)
            .accessibilityIdentifier("project-held")
        }
        if !proposals.isEmpty {
            PaneSection("Proposed settings \u{00B7} \(proposals.count)") {
                ForEach(proposals) { row($0) }
            }
            .padding(.horizontal, 4)
            .padding(.top, 10)
            .accessibilityIdentifier("project-proposals")
        }
    }

    /// The whole text, never cut: the owner is about to let it go out.
    private func row(_ held: ProjectHeld) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: ProjectRulingRule.heading(held)).font(Theme.body.weight(.medium))
            Text(verbatim: held.text).font(Theme.body).textSelection(.enabled)
            Text(verbatim: "The router wrote this. " + ProjectRulingRule.sending(held))
                .font(Theme.caption).foregroundStyle(.secondary)
            RulingButtons(project: project, item: .held(held.key), accept: "Send", reject: "Discard",
                          subject: ProjectRulingRule.heading(held))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    /// Both values whole, because a check is a program that will run.
    private func row(_ proposal: ProjectSettingProposal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: ProjectRulingRule.changeWords(proposal)).font(Theme.body.weight(.medium))
            if !proposal.now.isEmpty { value("Now", proposal.now) }
            value("Proposed", proposal.value)
            Text(verbatim: proposal.reason).font(Theme.caption).foregroundStyle(.secondary)
            RulingButtons(project: project, item: .proposal(proposal.id), accept: "Approve", reject: "Decline",
                          subject: proposal.setting)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface()
    }

    private func value(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label).font(Theme.caption).foregroundStyle(.secondary)
            Text(verbatim: text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        }
    }
}

/// What the router is woken for, with a button that takes each back. Setting one is a word to the
/// router, or `loom project remind`.
struct ProjectReminders: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState

    var body: some View {
        let rulings = model.projectRulings.rulings(project.id)
        let reminders = (project.page?.reminders ?? []).filter { rulings.isShown(.reminder($0.id)) }
        if !reminders.isEmpty {
            PaneSection("Reminders") {
                ForEach(reminders) { reminder in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: reminder.text).font(Theme.body).textSelection(.enabled)
                        Text(verbatim: ProjectRulingRule.when(reminder)).font(Theme.caption).foregroundStyle(.secondary)
                        RulingButtons(project: project, item: .reminder(reminder.id), accept: nil, reject: "Cancel",
                                      subject: reminder.text)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surface()
                }
            }
            .accessibilityIdentifier("project-reminders")
        }
    }
}

private struct RulingButtons: View {
    @Environment(AppModel.self) private var model
    let project: ProjectState
    let item: ProjectRulings.Item
    let accept: String?
    let reject: String
    /// Which row the buttons are on, for someone who hears them without it.
    let subject: String

    var body: some View {
        let rulings = model.projectRulings.rulings(project.id)
        HStack(spacing: 8) {
            if let accept { button(accept, .accept) }
            button(reject, .reject)
            if let words = rulings.problem(item) {
                Text(verbatim: words).font(Theme.caption).foregroundStyle(Theme.failure)
            }
        }
        .disabled(rulings.isOut(item))
    }

    private func button(_ title: String, _ ruling: ProjectRulings.Ruling) -> some View {
        Button(title) { model.tellRulings(project.id, .rule(item, ruling)) }
            .buttonStyle(.quiet)
            .controlSize(.small)
            .accessibilityLabel("\(title): \(subject)")
    }
}
