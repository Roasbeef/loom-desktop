import LoomKit
import MissionKit
import SwiftUI

// The Projects destination. With nothing chosen it is the gallery, a card for each
// project. A chosen project is its page (`ProjectPage.swift`), and a chosen ticket is read
// in the middle of that page with the project's work still beside it.
//
// What is in a project, how its work is grouped and what a card counts are
// `MissionKit/ProjectPlaces.swift`. These views draw those values.

struct ProjectsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let id = model.projectSelection?.project, let project = model.projectStates.first(where: { $0.id == id }) {
            ProjectPage(project: project).id(id)
        } else {
            ProjectGallery()
        }
    }
}

/// Every project as a card, most recent activity first.
private struct ProjectGallery: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        let cards = model.projectCards
        let shown = ProjectPlaces.matching(cards, query: query)

        // A stack, so the search field stays the same field when nothing matches.
        ZStack {
            if cards.isEmpty {
                ContentUnavailableView {
                    Label("No projects", systemImage: "square.stack")
                } description: {
                    Text(model.daemons.contains { $0.projectsAnswered }
                        ? "A project is one router for one repository. Choose a folder and Loom proposes how to check its work."
                        : "No connected daemon has project mode on.")
                } actions: {
                    Button("New Project") { model.isCreatingProject = true }
                        .buttonStyle(.borderedProminent)
                }
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                // Ages count on while nothing else on the page changes.
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 290, maximum: 460), spacing: 14)], spacing: 14) {
                            ForEach(shown) { ProjectCardView(card: $0) }
                        }
                        .padding(24)
                        .frame(maxWidth: 1180)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { model.isCreatingProject = true } label: { Label("New Project", systemImage: "plus") }
                    .help("Make a project for a folder")
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search projects")
        .navigationTitle("Projects")
        .accessibilityIdentifier("projects-view")
    }
}

private struct ProjectCardView: View {
    @Environment(AppModel.self) private var model
    let card: ProjectCard
    @State private var isHovering = false

    var body: some View {
        Button { model.openProject(card.id) } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 11) {
                    ProjectMark(name: card.name, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: card.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(verbatim: card.about).font(Theme.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if card.needing > 0 { NeedsBadge(count: card.needing) }
                }
                HStack(spacing: 6) {
                    if card.working > 0 { StatusDot(liveness: .working) }
                    Text(card.words)
                    Spacer(minLength: 4)
                    if let last = card.lastMs { Text(Date(milliseconds: last).compactAge).monospacedDigit().foregroundStyle(.tertiary) }
                }
                .font(Theme.caption)
                .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(fill: isHovering ? Theme.tintStrong : Theme.tint, radius: 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel("Open project \(card.name), \(card.needing > 0 ? "\(card.needing) need you, " : "")\(card.words)")
        .accessibilityIdentifier("project/\(card.id)")
    }
}

/// A project's mark: its initial on a quiet tile. It is grey, because colour in this app
/// says that something needs a person.
struct ProjectMark: View {
    let name: String
    let size: CGFloat

    private var initial: String { name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "\u{2022}" }

    var body: some View {
        Text(verbatim: initial)
            .font(.system(size: size * 0.52, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(Theme.tintStrong, in: .rect(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

/// How many things wait on the owner, in the one colour that means so.
struct NeedsBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
            .foregroundStyle(Theme.attention)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Theme.attention.opacity(0.14), in: .capsule)
            .accessibilityLabel("\(count) need you")
    }
}

extension Date {
    init(milliseconds: Int) { self.init(timeIntervalSince1970: Double(milliseconds) / 1000) }
}
