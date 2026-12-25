import LoomKit
import Markup
import MissionKit
import SwiftUI

// MARK: Command palette

/// ⌘K: go anywhere and do anything by typing a few letters. It is the fastest route
/// through the app and the one thing a keyboard user reaches for first.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var query = ""
    /// The result the highlight is on, by id. Results re-sort as sessions change, so
    /// an index would run a different row than the one the person was looking at.
    /// A highlight whose result left the list falls back to the first row.
    @State private var highlightedID: String?
    @FocusState private var isFocused: Bool

    struct Command: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let liveness: AgentCard.Liveness?
        let hint: String?
        let action: @MainActor () -> Void
    }

    private var commands: [Command] {
        var all: [Command] = [
            .init(id: "new", title: "New Agent", subtitle: "Dispatch work to a new session", icon: "plus", liveness: nil, hint: "⌘N") { model.isDispatching = true },
            .init(id: "now", title: "Now", subtitle: "\(model.board.needing) waiting on you", icon: "tray", liveness: nil, hint: "⌘1") { model.destination = .now },
            .init(id: "machines", title: "Machines", subtitle: "Where everything runs", icon: "server.rack", liveness: nil, hint: "⌘2") { model.destination = .machines },
            .init(id: "newproject", title: "New Project", subtitle: "Make a project for a folder", icon: "folder.badge.plus", liveness: nil, hint: nil) {
                model.isCreatingProject = true
            },
            .init(id: "archivedprojects", title: "Archived Projects", subtitle: "Restore a project", icon: "archivebox", liveness: nil, hint: nil) {
                model.projectSheet = .archive
            },
            .init(id: "connect", title: "Connect a Daemon", subtitle: "Reach a daemon on another machine", icon: "network", liveness: nil, hint: "⇧⌘N") {
                model.daemonSuggestion = nil
                model.isAddingDaemon = true
            },
            .init(id: "settings", title: "Settings", subtitle: "Daemons and notifications", icon: "gearshape", liveness: nil, hint: "⌘,") { openSettings() },
        ]
        for card in model.projectCards {
            all.append(.init(
                id: "project/\(card.id)", title: card.name, subtitle: "Project \u{00B7} \(card.words)", icon: "square.stack",
                liveness: card.needing > 0 ? .needsYou : nil, hint: nil
            ) { model.openProject(card.id) })
        }
        for record in model.sessions {
            let state = Mission.liveness(session: record, activity: model.activity[record.id])
            all.append(.init(
                id: "session/\(record.id)",
                title: record.title,
                subtitle: {
                    if let placement = model.placement(of: record), placement.isSplit { return placement.label }
                    return record.workspaceName
                }(),
                icon: "text.bubble",
                liveness: state,
                hint: nil
            ) { model.destination = .session(record.id) })
        }
        return all
    }

    /// Fuzzy matches, best first. With no query, sessions needing attention lead
    /// and the commands follow, since that is usually why the palette was opened.
    private var results: [Command] {
        guard !query.isEmpty else {
            let rank: (Command) -> Int = { command in
                switch command.liveness {
                case .needsYou?: return 0
                case .working?: return 1
                case nil: return 2
                default: return 3
                }
            }
            return commands.enumerated()
                .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
                .map(\.element)
        }
        return commands
            .compactMap { command -> (Command, Int)? in
                let title = Fuzzy.score(query: query, candidate: command.title)
                let subtitle = Fuzzy.score(query: query, candidate: command.subtitle).map { $0 / 2 }
                guard let score = [title, subtitle].compactMap({ $0 }).max() else { return nil }
                return (command, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    var body: some View {
        let results = results
        let highlighted = highlightedIndex(in: results)
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { close() }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search sessions and commands", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16))
                        .focused($isFocused)
                        .onSubmit { run(results) }
                        .accessibilityLabel("Search sessions and commands")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Hairline()

                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(results.prefix(40).enumerated()), id: \.element.id) { index, command in
                                PaletteRow(command: command, isHighlighted: index == highlighted)
                                    .id(command.id)
                                    .onTapGesture {
                                        highlightedID = command.id
                                        run(results)
                                    }
                            }
                            if results.isEmpty {
                                Text("No matches").foregroundStyle(.secondary).padding(20)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 360)
                    .onChange(of: highlighted) { _, next in
                        if results.indices.contains(next) { reader.scrollTo(results[next].id) }
                    }
                }
            }
            .frame(width: 580)
            .fixedSize(horizontal: false, vertical: true)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .padding(.top, 72)
        }
        .onAppear { isFocused = true }
        .onChange(of: query) { highlightedID = nil }
        .onKeyPress(.upArrow) {
            highlightedID = id(at: highlighted - 1, in: results)
            return .handled
        }
        .onKeyPress(.downArrow) {
            highlightedID = id(at: highlighted + 1, in: results)
            return .handled
        }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
    }

    /// The id of the result at `index`, clamped to the results, so an arrow key at
    /// either end stays on the first or last row.
    private func id(at index: Int, in results: [Command]) -> String? {
        results.isEmpty ? nil : results[min(max(index, 0), results.count - 1)].id
    }

    /// Where the highlight is in the current results.
    private func highlightedIndex(in results: [Command]) -> Int {
        results.firstIndex { $0.id == highlightedID } ?? 0
    }

    private func run(_ results: [Command]) {
        let index = highlightedIndex(in: results)
        guard results.indices.contains(index) else { return }
        let command = results[index]
        close()
        command.action()
    }

    private func close() {
        model.isPaletteOpen = false
    }
}

private struct PaletteRow: View {
    let command: CommandPalette.Command
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let liveness = command.liveness {
                    StatusDot(liveness: liveness)
                } else {
                    Image(systemName: command.icon)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 18)
            Text(command.title).font(.system(size: 13)).lineLimit(1)
            Text(command.subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            if let hint = command.hint {
                Text(hint).font(Theme.meta).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isHighlighted ? Theme.selection : .clear, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }
}
