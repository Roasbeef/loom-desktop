#if DEBUG
import AppKit
import LoomCore
import LoomKit
import MissionKit
import QuartzCore
import SwiftUI

/// Drives a debug build from a command file, for verifying the app with no
/// person at the keyboard. It exists because an automated check here has neither
/// screen-recording nor accessibility permission, and it compiles out of release
/// builds. Set `LOOM_DEBUG_DRIVER` to a directory, then write commands, one per
/// line, to `<dir>/commands`:
///
///     go inbox | go mission | go machines | go session <id>
///     shot <name>          the composited window, glass included, as PNG
///     click <x> <y>        a real mouse click, in points from the top left
///     rclick <x> <y>       a real right click
///     type <text>          real key events
///     key <name> [mods]    return, escape, up, down, tab, or a letter; cmd,shift,opt
///     resize <w> <h>       the main window's size
///     onscreen | offscreen    where the windows are; they start off the screen
///     focusable            lets the app be made active, until the next onscreen or offscreen
///     activate | deactivate   take and return focus, for a check of clicks
///     menu <title>         invokes a menu item
///     menus                every key equivalent the menu bar claims
///     dark | light
///     hitch start | hitch stop <name>   frame gaps while running
///     ax <name>            the accessibility tree and its unlabeled controls
///     stats <name>         CPU, memory and uptime of this process
///     prompt <id> <text> | approve <id>
///     connect <name> <address>     with the token in <dir>/token
///     dispatch <executor> <workspace> <prompt>
///
/// Prefixing a line with `#<id> ` writes its result to `<dir>/reply-<id>`. `snapshot`
/// returns the app's state as JSON, `tree` returns the accessibility tree as JSON,
/// and `press <label>` presses a control by its accessibility name.
///
/// Clicks and keys go through `NSApp.sendEvent`, so they take the same hit
/// testing and responder chain as a person's. A check that sets state directly
/// would not notice a button that cannot be clicked.
@MainActor
enum DebugDriver {
    private static var hitch: HitchMeter?
    private static var reply = "ok"

    /// How many times the app has become the active app, which `stats` reports. The runner fails a
    /// scenario that did not ask for focus and raised this.
    private static var activations = 0

    /// Gives every menu the update it gets when a person opens it. SwiftUI rebuilds a
    /// menu's items, titles and enabled states then and not before, so a read of the
    /// bar without this one shows what the menu said when it was last opened.
    private static func refreshMenus() {
        func walk(_ menu: NSMenu) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            for item in menu.items { if let sub = item.submenu { walk(sub) } }
        }
        if let main = NSApp.mainMenu { walk(main) }
    }

    /// Counts activations. The app calls it before its first window, because launching is one of the
    /// moments that can make an app active.
    static func countActivations() {
        guard ProcessInfo.processInfo.environment["LOOM_DEBUG_DRIVER"] != nil else { return }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { activations += 1 }
        }
    }

    static func start(model: AppModel) {
        guard let directory = ProcessInfo.processInfo.environment["LOOM_DEBUG_DRIVER"] else { return }
        let commands = URL(fileURLWithPath: directory).appendingPathComponent("commands")
        // Under the driver the app never takes focus: a test run must not pull the owner's keyboard
        // or cover their work. Its activation policy is `.prohibited`, so nothing can make it active.
        // An accessory app is not enough, because AppKit activates the app that shows an alert, and
        // every confirmation here is one. Its windows start off the screen (`onscreen` brings them
        // back for a scenario that reads pixels or a frame). `LOOM_FORCE_ACTIVE` keeps the older
        // behaviour for a run that wants the app active.
        //
        // SwiftUI built its accessibility tree only after the app had been active once, which is why
        // the driver used to activate for a moment at launch. The tree is asked for here instead:
        // every window is ordered in without activating, and the app is told an assistive client is
        // present, which is what makes AppKit build the tree eagerly. If a run shows an empty tree
        // again, `tests/ui/run.py` reports it by name, and the fix belongs here and not in a
        // return to activating.
        if ProcessInfo.processInfo.environment["LOOM_FORCE_ACTIVE"] == nil {
            NSApp.setActivationPolicy(.prohibited)
            NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
            NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXManualAccessibility"))
            keepWindowsOffScreen()
        } else {
            let previous = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                if let previous, previous != NSRunningApplication.current { previous.activate() }
            }
        }
        Task {
            while true {
                try? await Task.sleep(for: .milliseconds(100))
                guard let text = try? String(contentsOf: commands, encoding: .utf8), !text.isEmpty else { continue }
                try? FileManager.default.removeItem(at: commands)
                let root = URL(fileURLWithPath: directory)
                for line in text.split(separator: "\n") {
                    // A line may start with "#<id> ", which asks for a reply file, so
                    // a test waits on its own command rather than on a sleep.
                    var command = String(line)
                    var id: Substring?
                    if command.hasPrefix("#"), let space = command.firstIndex(of: " ") {
                        id = command[command.index(after: command.startIndex)..<space]
                        command = String(command[command.index(after: space)...])
                    }
                    reply = "ok"
                    await run(command, model: model, directory: root)
                    if let id {
                        try? reply.write(to: root.appendingPathComponent("reply-\(id)"), atomically: true, encoding: .utf8)
                    }
                }
                try? "done".write(to: root.appendingPathComponent("ack"), atomically: true, encoding: .utf8)
            }
        }
    }

    /// Whether the windows are where a screen shows them. They start parked off the screen.
    private static var isOnScreen = false

    /// An ordinary window of the app. A sheet, a popover or a menu stays with what it belongs to.
    private static func isParkable(_ window: NSWindow) -> Bool {
        window.canBecomeMain && window.sheetParent == nil && window.parent == nil
    }

    /// Moves every window to a place no display shows, without hiding it, so its accessibility tree and its
    /// state stay live.
    private static func parkWindows() {
        for window in NSApp.windows where isParkable(window) && window.frame.origin.x > -5_000 {
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            window.orderFrontRegardless()
        }
    }

    /// Parks windows as they appear, until a scenario asks for them on screen.
    private static func keepWindowsOffScreen() {
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .milliseconds(200))
                if !isOnScreen { parkWindows() }
            }
        }
    }

    /// Gives up focus and lets nothing make the app active, unless the whole run asked to be active.
    private static func refuseFocus() {
        guard ProcessInfo.processInfo.environment["LOOM_FORCE_ACTIVE"] == nil else { return }
        if NSApp.isActive { NSApp.deactivate() }
        NSApp.setActivationPolicy(.prohibited)
    }

    private static var window: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.frame.width > 400 && $0.canBecomeMain }
    }

    private static func run(_ line: String, model: AppModel, directory: URL) async {
        let parts = line.split(separator: " ", maxSplits: 3).map(String.init)
        let rest = line.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        switch parts.first {
        case "go" where parts.count > 1:
            switch parts[1] {
            case "now": model.destination = .now
            case "machines": model.destination = .machines
            case "session" where parts.count > 2: model.destination = .session(parts[2])
            default: break
            }
        case "shot" where parts.count > 1:
            capture(to: directory.appendingPathComponent("\(parts[1]).png"))
        case "click" where parts.count > 2:
            click(x: Double(parts[1]) ?? 0, y: Double(parts[2]) ?? 0, right: false)
        case "rclick" where parts.count > 2:
            click(x: Double(parts[1]) ?? 0, y: Double(parts[2]) ?? 0, right: true)
        case "type":
            for character in rest { send(key: String(character), code: 0, flags: []) }
        case "key" where parts.count > 1:
            press(parts[1], modifiers: parts.count > 2 ? parts[2] : "")
        case "resize" where parts.count > 2:
            if let window {
                let size = NSSize(width: Double(parts[1]) ?? 1200, height: Double(parts[2]) ?? 800)
                window.setContentSize(size)
            }
        case "state":
            let session = NSApp.keyWindow?.firstResponder.map { "\(type(of: $0))" } ?? "none"
            let text = "destination=\(String(describing: model.destination)) responder=\(session) modal=\(NSApp.modalWindow != nil) sheets=\(NSApp.keyWindow?.sheets.count ?? -1) inspector=\(model.showsInspector) palette=\(model.isPaletteOpen) dispatching=\(model.isDispatching) adding=\(model.isAddingDaemon) current=\(model.currentSession != nil) escalations=\(model.currentSession?.escalations.count ?? -1) canApprove=\(model.currentSession?.escalations.first?.canApprove ?? false) grants=\(model.currentSession?.escalations.first?.grants.count ?? -1) live=\(model.currentSession?.isLive ?? false)\n windows=\(NSApp.windows.filter { $0.isVisible }.map { "\($0.title)|key=\($0.isKeyWindow)|main=\($0.isMainWindow)" }) active=\(NSApp.isActive)\n"
            try? text.write(to: directory.appendingPathComponent("state.txt"), atomically: true, encoding: .utf8)
        case "run" where parts.count > 1:
            // Sends one session command from the current session with a JSON body,
            // for set-up a scenario does not itself test: `run goal_set {...}`.
            let json = rest.dropFirst(parts[1].count).trimmingCharacters(in: .whitespaces)
            let body = (try? JSONValue.parse(Data((json.isEmpty ? "{}" : json).utf8))) ?? .object([:])
            model.currentSession?.run(String(parts[1]), body: body)
        case "shutdown":
            // Asks the first daemon to drain, which hands every held prompt back.
            do { try await model.daemons.first?.control?.shutdown() } catch { reply = "error: \(error.localizedDescription)" }
        case "stopall":
            // Frees every daemon slot, so one scenario cannot starve the next, and
            // closes the inspector, so the next one starts from the default layout.
            model.showsInspector = false
            model.projectSelection = nil
            model.arrange(.search(""))
            model.arrange(.tab(.threads))
            for project in model.projectStates { model.tell(project.summary, .mode(.ask)) }

            // A scenario that failed with a sheet open must not swallow the next one's
            // typing. The flags go first, because a sheet ended underneath SwiftUI
            // leaves its binding set and the next sheet never appears.
            model.isDispatching = false
            model.isAddingDaemon = false
            model.isCreatingProject = false
            model.projectSheet = nil
            model.archivingProject = nil
            model.actions.showsPeople = false
            try? await Task.sleep(for: .milliseconds(400))
            if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
            for daemon in model.daemons {
                for record in daemon.sessions where record.state.isResident {
                    try? await daemon.stop(record.id)
                }
            }
        case "focus":
            // Puts the caret in a text field of the open sheet (or window) by its
            // accessibility label, since a test cannot click without coordinates.
            reply = focusField(labelled: rest) ? "ok" : "not-found"
        case "clear":
            // Empties the focused text field, which a select-all key cannot do
            // reliably in a sheet.
            if let text = inputWindow?.firstResponder as? NSTextView {
                text.selectAll(nil)
                text.delete(nil)
            } else {
                reply = "not-found"
            }
        case "snapshot":
            reply = Snapshot.encode(model)
        case "tree":
            reply = AccessibilityAudit.tree()
        case "press":
            // Presses a control by its accessibility label, through the action a
            // screen reader uses, so it needs neither coordinates nor focus.
            reply = AccessibilityAudit.press(label: rest) ? "ok" : "not-found"
        case "sidebar" where parts.count > 2:
            // Sets the sidebar's grouping or machine filter, which a person sets
            // from a menu the driver cannot open: "sidebar group Project",
            // "sidebar machine box", or "sidebar machine" alone for every machine.
            switch parts[1] {
            case "group": UserDefaults.standard.set(parts[2], forKey: "sidebarGrouping")
            case "machine": UserDefaults.standard.set(parts.count > 2 ? parts[2] : "", forKey: "sidebarMachine")
            default: reply = "not-found"
            }
        case "sidebar" where parts.count == 2 && parts[1] == "machine":
            UserDefaults.standard.set("", forKey: "sidebarMachine")
        case "place":
            // Chooses where a new agent's tools run, by the start of the option's
            // title, for when the form draws the choice as a pop-up menu. Its menu
            // cannot be opened from here without blocking the app.
            model.debugPlacement = rest
            reply = "ok"
        case "onscreen":
            // A scenario that reads pixels or a window's frame needs the window where a screen shows it.
            isOnScreen = true
            refuseFocus()
            for window in NSApp.windows where isParkable(window) && window.frame.origin.x < -5_000 {
                window.setFrameOrigin(NSPoint(x: 80, y: 120))
                window.orderFrontRegardless()
            }
        case "offscreen":
            isOnScreen = false
            refuseFocus()
            parkWindows()
        case "focusable":
            NSApp.setActivationPolicy(.accessory)
        case "activate":
            NSApp.activate()
            window?.makeKeyAndOrderFront(nil)
        case "deactivate":
            NSApp.deactivate()
        case "menu":
            // Invokes a menu item by title, the way a click on it does.
            refreshMenus()
            func find(_ menu: NSMenu) -> (NSMenu, Int)? {
                for (index, item) in menu.items.enumerated() {
                    if item.title == rest { return (menu, index) }
                    if let sub = item.submenu, let hit = find(sub) { return hit }
                }
                return nil
            }
            if let main = NSApp.mainMenu, let (menu, index) = find(main) {
                menu.performActionForItem(at: index)
            } else {
                reply = "not-found"
            }
        case "menuenabled":
            refreshMenus()
            // Says whether the menu item with this title is enabled, or that none has it.
            func locate(_ menu: NSMenu) -> NSMenuItem? {
                for item in menu.items {
                    if item.title == rest { return item }
                    if let sub = item.submenu, let hit = locate(sub) { return hit }
                }
                return nil
            }
            if let main = NSApp.mainMenu, let item = locate(main) {
                reply = item.isEnabled ? "enabled" : "disabled"
            } else {
                reply = "not-found"
            }
        case "menus":
            // Lists every key equivalent the menu bar claims, to find collisions.
            var rows: [String] = []
            func walk(_ menu: NSMenu) {
                for item in menu.items {
                    if !item.keyEquivalent.isEmpty {
                        rows.append("\(item.keyEquivalentModifierMask.rawValue) \(item.keyEquivalent) \(item.title) enabled=\(item.isEnabled)")
                    }
                    if let sub = item.submenu { walk(sub) }
                }
            }
            if let main = NSApp.mainMenu { walk(main) }
            try? rows.joined(separator: "\n").write(to: directory.appendingPathComponent("menus.txt"), atomically: true, encoding: .utf8)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "hitch" where parts.count > 1:
            if parts[1] == "start" {
                hitch = HitchMeter()
                hitch?.start()
            } else if parts[1] == "stop", let meter = hitch {
                let name = parts.count > 2 ? parts[2] : "hitch"
                try? meter.stop().write(to: directory.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
                hitch = nil
            }
        case "ax" where parts.count > 1:
            try? AccessibilityAudit.run().write(to: directory.appendingPathComponent("\(parts[1]).txt"), atomically: true, encoding: .utf8)
        case "stats" where parts.count > 1:
            try? processStats().write(to: directory.appendingPathComponent("\(parts[1]).txt"), atomically: true, encoding: .utf8)
        case "prompt" where parts.count > 2:
            let text = parts.dropFirst(2).joined(separator: " ")
            model.daemon(holding: parts[1])?.attach(parts[1])?.send(text: text)
        case "scrollup":
            // Scrolls the transcript to its top through its own scroll position and
            // marks the reader as no longer following, which is what a person
            // scrolling up does. Moving AppKit's clip view directly went behind
            // SwiftUI's back, and SwiftUI put its own position back on next layout.
            model.debugScrollToTop += 1
        case "sweep":
            model.debugScrollSweep += 1
        case "detach" where parts.count > 1:
            // Ends the session's socket so the daemon connection attaches a fresh
            // lane, which opens on the recent window and not on everything held.
            model.controller(for: parts[1])?.detach()
        case "select" where parts.count > 1:
            // Selects a sidebar row, which sets the destination as a click on it does.
            model.destination = .session(parts[1])
        case "strand" where parts.count > 1:
            model.currentSession?.focusedStrand = parts[1]
        case "inboxpick" where parts.count > 1:
            // Opens the piece of work whose row identity is given, as a click on the row would.
            if let row = model.work.rows.first(where: { $0.id == parts[1] }) { model.chooseInbox(.thread(row.subject)) }
        case "projectpick" where parts.count > 1:
            // Selects a project's page, or one of its tickets, as a click on its row does.
            // The sidebar's rows are not in the accessibility tree.
            model.projectSelection = parts.count > 2 ? .ticket(project: parts[1], ticket: parts[2]) : .project(parts[1])
            model.destination = .projects
        case "ticketdraft" where parts.count > 2:
            // Writes the answer to a ticket's question as typing would, without a key window.
            model.ticketDrafts[.ticket(project: parts[1], ticket: parts[2])] = line.split(separator: " ", maxSplits: 3).dropFirst(3).first.map(String.init) ?? ""
        case "projectfield" where parts.count > 1:
            // Writes a project form's field as typing would, without a key window:
            // `projectfield post/<project> text`, `new/folder`, `new/check` and so on.
            let typed = line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? ""
            if let project = model.projectStates.first(where: { parts[1] == "post/\($0.id)" }) {
                model.tell(project.summary, .typed(typed))
            } else {
                model.projectFields[parts[1]] = typed
            }
        case "projectpane" where parts.count > 1:
            // Turns the pane as its controls do: `projectpane threads`, `context`, `back`, `wide`,
            // `changes`, `narrow`, `search words` or `document path`.
            let words = line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? ""
            switch parts[1] {
            case "back": model.arrange(.back)
            case "wide": model.arrange(.widen(.thread))
            case "changes": model.arrange(.widen(.changes))
            case "document":
                guard case .ticket(let project, let ticket)? = model.projectSelection else { reply = "not-found"; break }
                model.look(.open(.document(project: project, ticket: ticket, path: words), from: .thread(project: project, ticket: ticket)))
            case "narrow": model.arrange(.narrow)
            case "search": model.arrange(.search(words))
            default:
                guard let tab = ProjectWindow.Tab(rawValue: parts[1].lowercased()) else { reply = "not-found"; break }
                model.arrange(.tab(tab))
            }
        case "projectfile" where parts.count > 1:
            // Does what the file panels and menus do, which the driver cannot open:
            // `projectfile add <path>`, `open <name>`, `pin <name>` or `versions <name>`.
            guard let project = model.projectSelection?.project else { reply = "not-found"; break }
            let words = line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? ""
            switch parts[1] {
            case "add": model.addFiles([URL(fileURLWithPath: words)], to: project)
            case "open": model.look(.open(.file(project: project, name: words), from: .project(project)))
            case "pin": model.tellShelf(project, .press(.pin(true), file: words))
            case "versions": model.tellShelf(project, .history(file: words))
            case "remove": model.tellShelf(project, .press(.remove, file: words))
            default: reply = "not-found"
            }
        case "projectcomment" where parts.count > 1:
            // Selects a passage of the open document, or writes in the box as typing would:
            // `projectcomment pick <passage>` or `projectcomment type <words>`.
            guard let project = model.projectSelection?.project else { reply = "not-found"; break }
            let words = line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? ""
            switch parts[1] {
            case "pick": reply = pickPassage(words) ? "ok" : "not-found"
            case "type": model.tellRemarks(project, .typed(words))
            default: reply = "not-found"
            }
        case "projectmode" where parts.count > 1:
            // Sets what the open project's composer does: `projectmode ask` or `projectmode session`.
            guard let project = model.projectStates.first(where: { $0.id == model.projectSelection?.project }) else { reply = "not-found"; break }
            model.tell(project.summary, .mode(parts[1] == "session" ? .session : .ask))
        case "projectdetails" where parts.count > 1:
            // Opens a project's details, or writes one of its fields as typing would:
            // `projectdetails <project>`, `projectdetails <project> instructions text`.
            guard model.daemon(holdingProject: parts[1]) != nil else { reply = "not-found"; break }
            guard parts.count > 2, let field = ProjectField(rawValue: parts[2]) else {
                model.projectSheet = .details(project: parts[1])
                break
            }
            let typed = line.split(separator: " ", maxSplits: 3).dropFirst(3).first.map(String.init) ?? ""
            model.tellCabinet(ofProject: parts[1], .typed(project: parts[1], field, typed))
        case "sessionproject" where parts.count > 1:
            // Chooses a session's project from its context menu, which the driver cannot open:
            // `sessionproject <session> <project>`, or no project to take it out.
            guard let record = model.sessions.first(where: { $0.id == parts[1] }) else { reply = "not-found"; break }
            model.place(record, in: parts.count > 2 ? parts[2] : nil)
        case "projectform" where parts.count > 1:
            // Writes the message of a project's new session as typing would.
            guard let project = model.projectStates.first(where: { $0.id == parts[1] })?.summary else { reply = "not-found"; break }
            model.editProjectForm(project, [.prompt(line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? "")])
        case "palette":
            model.isPaletteOpen = parts.count > 1 && parts[1] == "open"
        case "projectraw" where parts.count > 1:
            // Sends one `projects.*` command with a JSON body through the first daemon
            // that holds a project table, and replies the daemon's answer. It is for
            // set-up a scenario does not itself test, such as posting work.
            let json = rest.dropFirst(parts[1].count).trimmingCharacters(in: .whitespaces)
            let body = (try? JSONValue.parse(Data((json.isEmpty ? "{}" : json).utf8))) ?? .object([:])
            do { reply = try await model.daemons.first?.control?.raw(parts[1], body: body).compactText ?? "error: no daemon" }
            catch { reply = "error: \(error.localizedDescription)" }
        case "inboxstep" where parts.count > 1:
            // Moves the open thread one step through the list as Next Thread and
            // Previous Thread do, without a key window.
            model.stepInbox(parts[1] == "next" ? .next : .previous)
        case "noticeclick" where parts.count > 1:
            // Handles a click on a delivered notification for the row, as the center's delegate does.
            NoticeClicks.shared.open(row: parts[1], session: parts[1].split(separator: "/").dropFirst().first.map(String.init))
        case "nowfilter" where parts.count > 1:
            // Narrows the list by a filter's title, as the menu beside the search does. A
            // menu opens a tracking loop that an accessibility press cannot reach.
            guard let filter = WorkFilter(rawValue: rest) else { reply = "not-found"; break }
            model.act(.filter(filter))
        case "nowsearch":
            model.act(.search(rest))
        case "nowfold" where parts.count > 2:
            // Folds or unfolds a band by its place in the list: `nowfold 3 open`.
            guard let band = Int(parts[1]).flatMap(WorkBand.init(rawValue:)) else { reply = "not-found"; break }
            model.act(.unfold(band, parts[2] == "open"))
        case "nownext":
            // Presses "Open It" on what comes next.
            model.act(.openNext)
        case "nowtype":
            // Writes in the composer that reaches every project, as typing would, without a key window.
            model.compose(.typed(rest))
        case "nowto" where parts.count > 2:
            // Picks who a part of the draft goes to: `nowto 0 <project>`.
            model.compose(.choose(part: Int(parts[1]) ?? 0, .project(parts[2])))
        case "nowone" where parts.count > 1:
            model.compose(.keepAsOne(parts[1] == "on"))
        case "nowsend":
            model.compose(.send)
        case "nowreceipt" where parts.count > 2:
            // Presses a receipt's button, counted from the newest: `nowreceipt 0 retry`.
            guard let index = Int(parts[1]), let receipt = model.courier.courier.receipts.reversed().dropFirst(index).first else { reply = "not-found"; break }
            switch parts[2] {
            case "retry": model.compose(.retry(id: receipt.id))
            case "edit": model.compose(.edit(id: receipt.id))
            case "dismiss": model.compose(.dismiss(id: receipt.id))
            case "stop": model.compose(.stop(id: receipt.id))
            case "also" where parts.count > 3: model.compose(.alsoAsk(id: receipt.id, project: parts[3]))
            default: reply = "not-found"
            }
        case "front" where parts.count > 1:
            // Says whether a person is at the app, which a run without a screen cannot show.
            model.report(isActive: parts[1] == "on")
        case "inboxwatch" where parts.count > 1:
            // Turns the Watch all board on or off, as the toolbar's toggle does.
            model.inboxWatching = parts[1] == "on"
        case "lanedelay" where parts.count > 1:
            // Holds each send before it reaches the lane, so a test can see the
            // pending line that a quick daemon answer would remove at once.
            ComposerModel.debugSendDelay = Int(parts[1]).flatMap { $0 > 0 ? Duration.milliseconds($0) : nil }
        case "pasteimage" where parts.count > 1:
            pasteImage(at: rest)
        case "staleapprove":
            // Answers the pending request with a copy whose sequence is one behind, as a
            // card does when the record moved after it was drawn.
            if let controller = model.currentSession, let record = controller.escalations.first {
                controller.approve(Escalation(
                    id: record.id, seq: record.seq - 1, status: record.status, strand: record.strand, tool: record.tool,
                    action: record.action, preview: record.preview, reason: record.reason, source: record.source, grants: record.grants
                ))
            }
        case "attachfile" where parts.count > 1:
            // Attaches a file through the same vetting a drop uses, whatever its name says.
            if let data = FileManager.default.contents(atPath: rest) {
                model.currentSession?.composer.attach(data, name: URL(fileURLWithPath: rest).lastPathComponent)
            } else {
                reply = "error: cannot read \(rest)"
            }
        case "peerlink" where parts.count > 2:
            // Lets the first session message the second one's main strand and wake it.
            do {
                try await model.daemons.first?.control?.linkPeers(sessionID: parts[1], strand: "main", targetSession: parts[2], targetStrand: "main", wakes: true)
            } catch {
                reply = "error: \(error.localizedDescription)"
            }
        case "asrole" where parts.count > 1:
            // Draws the open session as an attachment of this role would see it.
            model.currentSession?.debugRole = parts[1] == "none" ? nil : parts[1]
        case "approve" where parts.count > 1:
            if let controller = model.controller(for: parts[1]), let record = controller.escalations.first {
                controller.approve(record)
            }
        case "connect" where parts.count > 2:
            let token = (try? String(contentsOf: directory.appendingPathComponent("token"), encoding: .utf8)) ?? ""
            try? model.addDaemon(name: parts[1], address: parts[2], token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        case "attach" where parts.count > 2:
            // Connects another daemon without saving it. The token file is the one
            // `connect` reads.
            let token = (try? String(contentsOf: directory.appendingPathComponent("token"), encoding: .utf8)) ?? ""
            do {
                try model.attachForTest(name: parts[1], address: parts[2], token: token.trimmingCharacters(in: .whitespacesAndNewlines))
            } catch {
                reply = "error: \(error.localizedDescription)"
            }
        case "unattach" where parts.count > 1:
            model.detachForTest(name: parts[1])
        case "dispatch" where parts.count > 3:
            guard let daemon = model.daemons.first else { return }
            do {
                let id = try await daemon.dispatch(
                    workspace: parts[2],
                    name: parts[3],
                    prompt: parts[3],
                    placement: parts[1] == "local" ? .local : .executor(parts[1]),
                    configuration: daemon.localRoot?.appendingPathComponent("loom.toml").path ?? "",
                    requestKey: UUID().uuidString
                )
                model.destination = .session(id)
            } catch {
                reply = "error: \(error.localizedDescription)"
            }
        default:
            break
        }
    }

    // MARK: Paste

    /// Pastes an image file through the real Edit > Paste path. The general
    /// pasteboard is borrowed for the moment of the paste and restored after, so
    /// a person's clipboard is not left holding a test image.
    private static func pasteImage(at path: String) {
        guard let data = FileManager.default.contents(atPath: path), let image = NSImage(data: data) else {
            reply = "error: cannot read an image at \(path)"
            return
        }
        let board = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (board.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        board.clearContents()
        board.writeObjects([image])

        // The window is key but the app is not active, so the responder is addressed
        // directly instead of through the application's own search for a target.
        let responder = window?.firstResponder
        let handled = NSApp.sendAction(#selector(NSText.paste(_:)), to: responder, from: nil)
        reply = "handled=\(handled) responder=\(responder.map { "\(type(of: $0))" } ?? "none") target=\(PasteBridge.target != nil)"
        board.clearContents()
        for item in saved {
            let restored = NSPasteboardItem()
            for (type, data) in item { restored.setData(data, forType: type) }
            board.writeObjects([restored])
        }
    }

    // MARK: Capture

    private typealias WindowListCreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// Captures this process's own window from the window server, so glass and
    /// vibrancy appear as a person sees them. `cacheDisplay` would redraw the
    /// views offscreen, which skips the compositor and shows flat fills. The call
    /// is looked up at run time because the SDK no longer exposes it, and a
    /// process may always read its own windows without screen-recording access.
    private static func capture(to url: URL) {
        // An open sheet is its own window, and it is what a person is looking at.
        guard let window = window?.attachedSheet ?? window else { return }
        guard let base = snapshot(of: window) else { return }

        // An open popover is a window of its own too. It is drawn onto the sheet
        // where it sits, on a canvas that holds both, so the capture shows what a
        // person sees and not a sheet with a hole where the picker is.
        let popovers = (window.childWindows ?? []).filter { $0.isVisible && NSStringFromClass(type(of: $0)).contains("Popover") }
        var frame = window.frame
        for popover in popovers { frame = frame.union(popover.frame) }
        let scale = CGFloat(base.width) / window.frame.width
        let canvas = NSImage(size: NSSize(width: frame.width * scale, height: frame.height * scale))
        canvas.lockFocus()
        func draw(_ image: CGImage, _ at: NSRect) {
            NSImage(cgImage: image, size: at.size).draw(in: NSRect(
                x: (at.minX - frame.minX) * scale, y: (at.minY - frame.minY) * scale,
                width: at.width * scale, height: at.height * scale
            ))
        }
        draw(base, window.frame)
        for popover in popovers { if let image = snapshot(of: popover) { draw(image, popover.frame) } }
        canvas.unlockFocus()
        guard let tiff = canvas.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// One window's pixels, below nothing else and with no shadow.
    private static func snapshot(of window: NSWindow) -> CGImage? {
        let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
        guard let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: WindowListCreateImage.self)
        let optionIncludingWindow: UInt32 = 1 << 3
        let imageBoundsIgnoreFraming: UInt32 = 1 << 0
        return create(.null, optionIncludingWindow, UInt32(window.windowNumber), imageBoundsIgnoreFraming)?.takeRetainedValue()
    }

    /// Finds an accessibility element of the open sheet (or window) by role and name.
    private static func element(role wanted: [String], named label: String) -> NSObject? {
        guard let target = inputWindow else { return nil }
        var found: NSObject?
        AccessibilityAudit.visitElements(of: target) { node, role, name in
            guard found == nil, wanted.contains(role), name == label || name.hasPrefix(label + ",") else { return }
            found = node
        }
        return found
    }

    /// Selects a passage where a page draws it, as a drag over it does.
    private static func pickPassage(_ words: String) -> Bool {
        func texts(_ view: NSView) -> [NSTextView] { ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap(texts) }
        for text in window?.contentView.map(texts) ?? [] where !text.isEditable {
            let range = (text.string as NSString).range(of: words)
            guard range.location != NSNotFound else { continue }
            text.setSelectedRange(range)
            return true
        }
        return false
    }

    /// Where typing and focus go: an open popover first, then the sheet, then the
    /// window, which is the order a person's keystrokes would find them in. A
    /// popover is a child window of the sheet (or the window) that opened it.
    private static var inputWindow: NSWindow? {
        let owner = window?.attachedSheet ?? window
        if let popover = owner?.childWindows?.last(where: { $0.isVisible && NSStringFromClass(type(of: $0)).contains("Popover") }) { return popover }
        return owner
    }

    private static func focusField(labelled label: String) -> Bool {
        guard let field = element(role: ["AXTextField", "AXTextArea"], named: label) else { return false }
        let setter = Selector(("setAccessibilityFocused:"))
        guard field.responds(to: setter) else { return false }
        _ = field.perform(setter, with: NSNumber(value: true))
        return true
    }

    // MARK: Input

    private static func click(x: Double, y: Double, right: Bool) {
        guard let window, let content = window.contentView else { return }
        let point = NSPoint(x: x, y: content.frame.height - y)

        // Deliberately no activation: a check must not take focus from a person
        // working in another app. The event still takes the normal hit testing.
        window.makeKey()
        let events: [NSEvent.EventType] = right ? [.rightMouseDown, .rightMouseUp] : [.mouseMoved, .leftMouseDown, .leftMouseUp]
        for type in events {
            if let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) {
                // Queued rather than delivered directly, because a table's mouse
                // tracking waits for the matching mouse-up from the event queue.
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    private static func press(_ name: String, modifiers: String) {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains("cmd") { flags.insert(.command) }
        if modifiers.contains("shift") { flags.insert(.shift) }
        if modifiers.contains("opt") { flags.insert(.option) }
        if modifiers.contains("ctrl") { flags.insert(.control) }
        let table: [String: (String, UInt16)] = [
            "return": ("\r", 36), "escape": ("\u{1B}", 53), "tab": ("\t", 48), "space": (" ", 49),
            "up": (String(UnicodeScalar(NSUpArrowFunctionKey)!), 126),
            "down": (String(UnicodeScalar(NSDownArrowFunctionKey)!), 125),
            "left": (String(UnicodeScalar(NSLeftArrowFunctionKey)!), 123),
            "right": (String(UnicodeScalar(NSRightArrowFunctionKey)!), 124),
            "delete": ("\u{7F}", 51),
        ]
        let (characters, code) = table[name] ?? (name, 0)
        send(key: characters, code: code, flags: flags)
    }

    private static func send(key: String, code: UInt16, flags: NSEvent.ModifierFlags) {
        // Typing goes to a sheet when one is up, as it does for a person.
        guard let window = inputWindow else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
            ) else { continue }

            // A key equivalent goes to the menu first, as it would for a person.
            if type == .keyDown, flags.contains(.command), NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                continue
            }
            NSApp.sendEvent(event)
        }
    }

    private static func processStats() -> String {
        var info = rusage()
        getrusage(RUSAGE_SELF, &info)
        let cpu = Double(info.ru_utime.tv_sec + info.ru_stime.tv_sec)
            + Double(info.ru_utime.tv_usec + info.ru_stime.tv_usec) / 1_000_000
        let key = NSApp.keyWindow != nil
        return "cpu_seconds=\(cpu) max_rss_mb=\(info.ru_maxrss / 1_048_576) uptime=\(ProcessInfo.processInfo.systemUptime) active=\(NSApp.isActive) key=\(key) activations=\(activations)\n"
    }
}

/// The app's state as JSON, for assertions that do not depend on pixels.
@MainActor
enum Snapshot {
    static func encode(_ model: AppModel) -> String {
        let destination: String
        switch model.destination {
        case .now: destination = "now"
        case .machines: destination = "machines"
        case .projects: destination = "projects"
        case .session(let id): destination = "session:\(id)"
        case nil: destination = "none"
        }
        var body: [String: Any] = [
            "destination": destination,
            "isDispatching": model.isDispatching,
            "isAddingDaemon": model.isAddingDaemon,
            "pendingAction": model.actions.summary,
            "actionError": model.actions.error ?? "",
            "isPaletteOpen": model.isPaletteOpen,
            "showsInspector": model.showsInspector,
            // Whether any window is drawn. SwiftUI draws nothing in a window no display shows, and a view that
            // changes its own state then changes nothing a test can read.
            "windowDrawn": NSApp.windows.contains { $0.occlusionState.contains(.visible) },
            "transcriptGeometry": TranscriptDebug.geometry,
            "windowFrame": NSApp.windows.first { $0.isVisible && $0.frame.width > 400 && $0.canBecomeMain }.map { w in
                let frame = w.accessibilityFrame()
                return [frame.origin.x, frame.origin.y, frame.width, frame.height]
            } ?? [0, 0, 0, 0],
            "appearance": model.appearance.rawValue,
            "effectiveAppearance": NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light",
            "showsSidebar": model.sidebarVisibility != .detailOnly,
            "dockBadge": NSApp.dockTile.badgeLabel ?? "",
            "isMultiMachine": model.isMultiMachine,
            "isDaemonMissing": model.isDaemonMissing,
            "attention": model.attention.map { ["id": $0.id, "kind": $0.kind.title, "agent": $0.agent, "title": $0.title] },
            "cards": model.cards.map { ["name": $0.name, "liveness": $0.liveness.label, "placement": $0.placement?.label ?? ""] },
            "daemons": model.daemons.map { daemon -> [String: Any] in
                let state: String
                switch daemon.state {
                case .connecting: state = "connecting"
                case .connected: state = "connected"
                case .unavailable: state = "unavailable"
                }
                return [
                    "label": daemon.label,
                    "state": state,
                    "deployment": daemon.deployment?.state ?? "",
                    "lastCreation": daemon.lastCreation,
                    "nodes": (daemon.deployment?.nodes ?? []).map { ["name": $0.name, "state": $0.state] },
                    "sessions": daemon.sessions.map { record -> [String: Any] in
                        ["id": record.id, "title": record.title, "state": record.state.label,
                         "activity": daemon.activity[record.id]?.state.rawValue ?? "",
                         "workspace": record.workspace, "executor": record.executor ?? "", "moving": record.movingTo ?? "",
                         "worktreeBranch": record.worktree?.branch ?? "", "worktreeBase": record.worktree?.base ?? ""]
                    },
                ]
            },
        ]
        if let session = model.currentSession {
            body["session"] = [
                "isLive": session.isLive,
                // Names the attachment, so a test can tell a lane that ended and was replaced from one that never ended.
                "lane": "\(ObjectIdentifier(session).hashValue)",
                "thinkingLevel": session.strand?.thinkingLevel ?? "",
                "profile": session.surfaces["profile"]?["profile"]?.string ?? "",
                "isBusy": session.isBusy,
                "isAdopted": session.isAdopted,
                "blocks": session.blocks.count,
                "escalations": session.escalations.map(\.id),
                "lastError": session.lastError ?? "",
                "hasStream": session.stream != nil,
                "context": session.context?.footer ?? "",
                "todo": session.todo?.progress ?? "",
                "strandLines": session.strandLines.map { "\($0.name): \($0.statusLine(elapsed: nil))" },
                "goal": GoalBoard(session.surfaces["goal"]?["board"])?.statusWord ?? "",
                "readFailures": session.readFailures,
                "endedWords": session.ended?.headline ?? "",
                "side": session.showsSideQuestion,
                "focused": session.focusedStrand,
                "strands": session.strands.map(\.id),
                "transcript": session.blocks.map { block -> String in
                    switch block {
                    case .fold(let fold):
                        return fold.title + ": " + ToolSummary.describe(fold.rows.filter { if case .tool = $0.kind { return true }; return false })
                    case .row(let row):
                        switch row.kind {
                        case .user(let text, _), .assistant(let text), .thinking(let text), .notice(let text), .failure(let text): return text
                        case .tool(let name, _, _, _): return name
                        case .spawned(let child, let purpose): return "spawned \(child) \(purpose)"
                        case .agentReport(let child, let outcome, let report): return "report \(child) \(outcome) \(report)"
                        case .decision(let tool, let summary, let outcome): return "decision \(outcome) \(tool) \(summary)"
                        case .memory(let lines, _): return MemoryContext.summary(lines: lines)
                        case .peer(let session, let strand, let text): return "peer \(session.prefix(8)) \(strand) \(text)"
                        case .sibling(let strand, let text, _): return "sibling \(strand) \(text)"
                        case .advisor(let frame, let body): return "\(frame.label) \(body)"
                        }
                    }
                },
                "folds": session.blocks.compactMap { block -> [String: Any]? in
                    guard case .fold(let fold) = block else { return nil }
                    return ["title": fold.title, "steps": fold.steps, "files": fold.files, "failed": fold.failed, "live": fold.isLive,
                            "added": fold.added, "removed": fold.removed, "rows": fold.rows.count, "interrupted": fold.isInterrupted,
                            "details": fold.rows.compactMap { $0.details?.compactText }]
                },
                "focusedStrand": session.focusedStrand,
                "hasOlder": session.hasOlder,
                "isLoadingOlder": session.isLoadingOlder,
                "turnStartedAt": session.turnStartedAt != nil,
                "streamThinking": session.stream?.thinking.count ?? 0,
                "pendingInputs": session.pendingInputs.map { ["text": $0.text, "kind": $0.kind, "editable": $0.editable] as [String: Any] },
                "pendingDrafts": session.composer.ledger.lines.map(\.text),
                "draft": session.composer.draft,
                "images": session.composer.images.map(\.name),
                "pictures": session.blocks.flatMap { block -> [String] in
                    switch block {
                    case .row(let row): return row.pictures.map(\.caption)
                    case .fold(let fold): return fold.rows.flatMap { $0.pictures.map(\.caption) }
                    }
                },
                "userImages": session.blocks.reduce(0) { total, block in
                    if case .row(let row) = block { return total + row.images }
                    return total
                },
                "notice": session.composer.notice?.text ?? "",
                "noticeIsWarning": session.composer.notice?.tone == .warning,
                "slashRows": session.composer.suggestions(catalogue: session.catalogue).map(\.command),
                "slashSelected": session.composer.selection,
                "btwStatus": session.showsSideQuestion ? session.surfaces["btw"]?["board"]?["status"]?.string ?? "" : "",
                "editing": session.composer.editing?.text ?? "",
                "models": session.catalogue.models,
                "outputRate": session.outputRate ?? 0,
                "pushedEvents": session.pushedEvents,
                "isObserver": session.isObserver,
                "senders": session.blocks.compactMap { block -> String? in
                    if case .row(let row) = block, case .user(_, let author) = row.kind { return author }
                    return nil
                },
                "summaries": session.surfaces["block_summaries"]?.compactText ?? "",
                "thinkingIDs": session.blocks.flatMap { block -> [String] in
                    guard case .fold(let fold) = block else { return [] }
                    return fold.rows.compactMap { if case .thinking = $0.kind { return $0.id }; return nil }
                },
                "to": StrandName.display(session.focusedStrand),
                "who": session.who ?? "",
                "cacheOutlook": session.cacheOutlook(at: Date()) ?? "",
                "peers": session.peers.map { "\($0.name) · \($0.role)" },
            ]

            // Kept out of the literal above, which the compiler already type-checks slowly.
            if case .session(let id) = model.destination, let record = model.sessions.first(where: { $0.id == id }) {
                var fields = body["session"] as? [String: Any] ?? [:]
                fields["placeLine"] = record.placeLine(liveBranch: session.branch)
                body["session"] = fields
            }
        }
        body["sidebar"] = SidebarSnapshot.encode(model)
        body["inbox"] = InboxSnapshot.encode(model)
        body["projects"] = ProjectsSnapshot.encode(model)
        body["now"] = NowSnapshot.encode(model)

        // The session panel's own feed and Now's: the panel's phase and offer, and Now's readers
        // and the badge counts.
        body["inspectorInsights"] = ["phase": model.inspectorInsightsPhase]
        body["inboxInsights"] = [
            "phase": model.inboxInsights.feed.phase.word, "readers": model.inboxReaders.count, "newCards": model.insightsNewCards,
        ]
        body["notices"] = [
            "posted": Announcer.shared.posted, "removed": Announcer.shared.removed, "checked": model.board.checked.sorted(),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Now's list and composer, as the core holds them. The view draws the same values.
@MainActor
enum NowSnapshot {
    static func encode(_ model: AppModel) -> [String: Any] {
        let work = model.work
        let courier = model.courier.courier
        return [
            "headline": WorkRule.headline(model.board, rows: work.rows), "subline": WorkRule.subline(model.board, rows: work.rows),
            "unlisted": WorkRule.unlisted(model.board, rows: work.rows), "hiddenWaiting": work.hiddenWaiting, "lastKnown": model.lastKnown ?? 0,
            "since": model.visits.since ?? 0, "projectsSince": model.visits.projects.mapValues(\.line),
            "filter": work.filter.rawValue, "query": work.query, "next": work.next?.key ?? "", "listWidth": model.debugNowListWidth,
            "sections": work.sections.map { section -> [String: Any] in
                [
                    "title": section.band.title, "open": work.isUnfolded(section.band),
                    "rows": section.rows.map { row -> [String: Any] in
                        [
                            "id": row.id, "kind": row.kind.word, "title": row.title, "detail": row.detail,
                            "project": row.project ?? "", "pullRequest": row.pullRequest ?? "", "unread": work.isUnread(row),
                        ]
                    },
                ]
            },
            "composer": [
                "text": courier.text, "canSend": courier.canSend, "splittable": courier.isSplittable, "problem": courier.problem ?? "",
                "parts": courier.parts.map { part -> [String: Any] in
                    [
                        "text": part.text, "to": part.address.recipient.map(encode) ?? "", "matched": part.address.matched ?? "",
                        "choices": courier.choices(for: part).map(encode), "mayPublish": courier.mayPublish(part),
                    ]
                },
                "receipts": courier.receipts.map { receipt -> [String: Any] in
                    [
                        "text": receipt.text, "to": encode(receipt.recipient), "state": String(describing: receipt.state),
                        "stop": receipt.stop.map { String(describing: $0) } ?? "",
                    ]
                },
            ] as [String: Any],
        ]
    }

    private static func encode(_ recipient: Recipient) -> String {
        switch recipient {
        case .project(let id): return "project/\(id)"
        case .worker(let project, let ticket, _): return "worker/\(project)/\(ticket)"
        }
    }
}

/// What waits, as `InboxRule` decides it, with the open thread and what each surface counts.
enum InboxSnapshot {
    @MainActor
    static func encode(_ model: AppModel) -> [String: Any] {
        let threads = model.inboxThreads
        let board = model.board.aged(now: Int(Date().timeIntervalSince1970 * 1000))
        let sections = board.sections
        let tally = board.tally
        let openKey: String = switch model.inboxOpening.selection {
        case .thread(let subject)?: subject.key
        case .machine(let id)?: "machine/\(id)"
        case nil: ""
        }
        // The running sessions' part alone, so a scenario can tell its own threads
        // from saved sessions other scenarios left in the catalogue.
        let live = InboxRule.tally(threads: threads, feed: model.attentionRows)
        // What each surface draws, so a scenario can hold them against one another.
        let windowSubtitle = NSApp.windows.first { $0.isVisible && $0.frame.width > 400 && $0.canBecomeMain }?.subtitle ?? ""
        return [
            "groups": sections.map { section -> [String: Any] in
                [
                    "title": section.title, "count": section.count,
                    "rows": section.rows.map { ["id": $0.id, "kind": $0.kind.chip, "name": $0.name, "head": $0.head, "age": $0.age?.words ?? ""] },
                ]
            },
            // What each row's context menu draws, from the same list the menus use.
            // A session two daemons both list has two rows with one id, so a repeat
            // keeps the first.
            "contextMenus": Dictionary(InboxRule.selectable(sections).map { row in
                (row.id, InboxCommands.contextActions(for: model.commandContext(for: row)).map { $0.title() })
            }, uniquingKeysWith: { first, _ in first }),
            "headline": InboxRule.headline(tally),
            "needing": tally.needing,
            "surfaces": [
                "sidebarBadge": board.needing, "windowSubtitle": windowSubtitle, "boardSubtitle": board.subtitle,
                "dockBadge": NSApp.dockTile.badgeLabel ?? "", "menuBar": board.needing,
                "needsYouRows": board.needsYou.count, "needingSessions": board.needingSessions,
                "sidebarNeedsYou": model.sidebarSections(grouping: .status, machineFilter: nil)
                    .first { $0.title == "Needs You" }?.rows.map(\.id) ?? [],
            ] as [String: Any],
            "liveNeeding": live.needing,
            "liveFinds": live.finds,
            "fromCatalogue": tally.fromCatalogue,
            "note": InboxRule.countNote(running: threads.filter { $0.activity != nil }.count, fromCatalogue: tally.fromCatalogue),
            "drawn": model.debugInboxDrawn,
            "open": openKey,
            "highlighted": model.debugInboxHighlighted,
            "resolved": model.inboxOpening.isResolved,
            "paneWidth": model.debugInboxPaneWidth,
            "cards": sections.filter { $0.group == .updates }.flatMap(\.rows).filter { !$0.isTicket }.map { row -> [String: Any] in
                let card = model.updateCard(for: row, digest: model.updateWatcher.digests[row.sessionID], now: Int(Date().timeIntervalSince1970 * 1000))
                return [
                    "id": card.id, "name": card.name, "state": card.state, "message": card.message ?? "",
                    "step": card.step.map { "\($0.tool.text) \($0.words.text) \($0.outcome.rawValue)" } ?? "",
                    "steps": card.steps.map { "\($0.tool.text) \($0.words.text)" }, "strands": card.strandsLine ?? "",
                    "failure": card.failure ?? "", "machine": card.machine ?? "",
                ]
            },
            "watching": model.inboxWatching,
            "board": model.debugBoard,
        ]
    }
}

/// The sidebar's rows, which the accessibility tree does not list, in each grouping.
/// The view draws these same values.
enum SidebarSnapshot {
    @MainActor
    static func encode(_ model: AppModel) -> [String: Any] {
        func rows(_ rows: [SidebarRow]) -> [[String: Any]] {
            rows.map { row -> [String: Any] in
                var entry: [String: Any] = ["id": row.id, "title": row.title, "subtitle": row.subtitle ?? ""]
                entry["standing"] = row.standing
                entry["created"] = row.created
                entry["worktree"] = row.worktree ?? ""
                entry["ownBranch"] = row.ownBranch ?? ""
                entry["ownWorktreeHelp"] = row.ownWorktreeHelp ?? ""
                entry["machine"] = row.machine
                entry["project"] = row.project
                return entry
            }
        }
        let defaults = UserDefaults.standard
        let filter = defaults.string(forKey: "sidebarMachine") ?? ""
        var out: [String: Any] = [:]
        for grouping in SidebarGrouping.allCases {
            out[grouping.rawValue] = model.sidebarSections(grouping: grouping, machineFilter: filter.isEmpty ? nil : filter)
                .map {
                    [
                        "title": $0.title, "count": $0.count, "rows": rows($0.rows),
                        "project": $0.project ?? "", "needing": $0.needing,
                    ] as [String: Any]
                }
        }
        out["saved"] = rows(model.sidebarSaved(machineFilter: filter.isEmpty ? nil : filter))
        out["savedOpen"] = defaults.bool(forKey: "sidebarSavedOpen")
        out["filter"] = filter
        out["machines"] = model.machineCounts.map { ["name": $0.name, "count": $0.count] as [String: Any] }
        return out
    }
}

/// Records the gap between display refreshes on the main thread. A gap well over
/// one refresh is a frame the person saw drop.
@MainActor
final class HitchMeter: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var gaps: [Double] = []

    func start() {
        guard let view = NSApp.windows.first(where: \.isVisible)?.contentView else { return }
        link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        if last > 0 { gaps.append((link.timestamp - last) * 1000) }
        last = link.timestamp
    }

    func stop() -> String {
        link?.invalidate()
        let sorted = gaps.sorted()
        guard !sorted.isEmpty else { return "no frames\n" }
        func percentile(_ fraction: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))] }
        let over25 = sorted.filter { $0 > 25 }.count
        let over50 = sorted.filter { $0 > 50 }.count
        return String(
            format: "frames=%d p50=%.1fms p95=%.1fms p99=%.1fms max=%.1fms over25ms=%d over50ms=%d\n",
            sorted.count, percentile(0.5), percentile(0.95), percentile(0.99), sorted.last ?? 0, over25, over50
        )
    }
}

/// Walks the window's accessibility tree, the way VoiceOver reads it.
@MainActor
enum AccessibilityAudit {
    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.attachedSheet != nil } ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    }

    /// Reads an accessibility property only if the object answers it. SwiftUI's nodes
    /// answer these selectors without declaring the protocol, and a key-value read
    /// of a key an object lacks raises an exception that ends this task silently.
    private static func read(_ node: NSObject, _ key: String) -> Any? {
        node.responds(to: Selector(key)) ? node.value(forKey: key) : nil
    }

    /// Walks the tree once per node. It can hold cycles through its window and
    /// toolbar references, so a plain recursion would never finish.
    private static func visit(_ root: Any, _ body: (NSObject, Int) -> Void) {
        var seen = Set<ObjectIdentifier>()
        func walk(_ element: Any, _ depth: Int) {
            guard depth < 60, seen.count < 6000, let node = element as? NSObject,
                  seen.insert(ObjectIdentifier(node)).inserted else { return }
            body(node, depth)
            for child in read(node, "accessibilityChildren") as? [Any] ?? [] {
                walk(child, depth + 1)
            }
        }
        walk(root, 0)
    }

    /// Calls `body` with every element under `root`, its role and its name.
    static func visitElements(of root: Any, _ body: (NSObject, String, String) -> Void) {
        visit(root) { node, _ in body(node, role(node), name(node)) }
    }

    private static func name(_ node: NSObject) -> String {
        let label = read(node, "accessibilityLabel") as? String ?? ""
        return label.isEmpty ? read(node, "accessibilityTitle") as? String ?? "" : label
    }

    private static func role(_ node: NSObject) -> String {
        read(node, "accessibilityRole") as? String ?? ""
    }

    /// Every element as JSON: role, name, value, frame and whether it is enabled.
    static func tree() -> String {
        guard let window = mainWindow else { return "[]" }
        var rows: [[String: Any]] = []
        let roots = searchRoots(window)
        for root in roots {
            visit(root) { node, depth in
                let frame = (read(node, "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
                rows.append([
                    "role": role(node),
                    "name": name(node),
                    "value": read(node, "accessibilityValue").map { "\($0)" } ?? "",
                    "enabled": (node as? NSControl)?.isEnabled ?? (read(node, "isAccessibilityEnabled") as? Bool) ?? true,
                    "depth": depth,
                    // A detached element reports an infinite frame, which JSON cannot hold.
                    "frame": [frame.origin.x, frame.origin.y, frame.width, frame.height].map { $0.isFinite ? $0 : 0 },
                ])
            }
        }
        guard JSONSerialization.isValidJSONObject(rows),
              let data = try? JSONSerialization.data(withJSONObject: rows) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The window, its sheet and their child windows. A popover is a child window,
    /// of the sheet when it opens from one, so its controls are part of what a
    /// person sees.
    private static func searchRoots(_ window: NSWindow) -> [Any] {
        var roots: [Any] = [window]
        if let sheet = window.attachedSheet {
            roots.append(sheet)
            roots.append(contentsOf: (sheet.childWindows ?? []) as [Any])
        }
        roots.append(contentsOf: (window.childWindows ?? []) as [Any])
        return roots
    }

    /// Whether a control accepts a press. A disabled control reports false, so a
    /// scenario that presses it waits for it to arm instead of pressing nothing.
    private static func isEnabled(_ node: NSObject) -> Bool {
        guard node.responds(to: Selector(("isAccessibilityEnabled"))) else { return true }
        return (node.value(forKey: "accessibilityEnabled") as? Bool) ?? true
    }

    static func press(label: String) -> Bool {
        guard let window = mainWindow else { return false }
        var target: NSObject?
        for root in searchRoots(window) {
            visit(root) { node, _ in
                guard target == nil, name(node) == label, isEnabled(node) else { return }
                if ["AXButton", "AXLink", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXRow", "AXCell", "AXDisclosureTriangle"].contains(role(node)) {
                    target = node
                }
            }
        }
        let press = Selector(("accessibilityPerformPress"))
        guard let target, target.responds(to: press) else { return false }
        _ = target.perform(press)
        return true
    }

    static func run() -> String {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return "no window\n" }
        var lines: [String] = []
        var controls = 0
        var unlabeled: [String] = []

        func walk(_ element: Any, depth: Int) {
            guard depth < 40, let node = element as? NSAccessibilityElementProtocol as? NSObject else { return }
            let role = node.value(forKey: "accessibilityRole") as? String ?? ""
            let label = node.value(forKey: "accessibilityLabel") as? String ?? ""
            let title = node.value(forKey: "accessibilityTitle") as? String ?? ""
            let value = node.value(forKey: "accessibilityValue").map { "\($0)" } ?? ""
            let isControl = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXTextArea", "AXSlider"].contains(role)
            if isControl {
                controls += 1
                if label.isEmpty && title.isEmpty {
                    unlabeled.append("\(role) value=\(value.prefix(40))")
                }
            }
            if !role.isEmpty && !(role == "AXGroup" && label.isEmpty) {
                lines.append(String(repeating: " ", count: depth) + "\(role) \(label.isEmpty ? title : label)".prefix(120))
            }
            for child in node.value(forKey: "accessibilityChildren") as? [Any] ?? [] {
                walk(child, depth: depth + 1)
            }
        }
        walk(window, depth: 0)
        return "controls=\(controls) unlabeled=\(unlabeled.count)\n"
            + unlabeled.map { "UNLABELED \($0)" }.joined(separator: "\n") + "\n---\n"
            + lines.joined(separator: "\n") + "\n"
    }
}
/// Project mode as the rule reads it: each project with its counts, its router and
/// its tickets with the daemon's own words, which the list's rows do not put in the
/// accessibility tree.
enum ProjectsSnapshot {
    private static func files(_ shelf: ProjectShelf) -> [String: Any] {
        [
            "phase": "\(shelf.phase)", "problem": shelf.problem ?? "",
            "rows": shelf.files.map { ["name": $0.name, "pinned": $0.isPinned, "version": $0.version.id, "by": "\($0.version.author.part)"] as [String: Any] },
            "uploads": shelf.uploads.map { ["name": $0.file.name, "state": "\($0.state)"] },
            "versions": (shelf.history?.versions ?? []).map(\.id),
            "open": shelf.document?.name ?? "", "problems": shelf.actProblems,
        ]
    }

    private static func viewer(_ viewer: ProjectViewer) -> [String: Any] {
        [
            "item": viewer.shown.map { "\($0.item)" } ?? "", "chat": viewer.shown.map { "\($0.chat)" } ?? "",
            "chatOpen": viewer.shown?.isChatOpen == true, "zoom": viewer.shown?.zoom ?? 0,
        ]
    }

    private static func comments(_ remarks: ProjectRemarks) -> [String: Any] {
        [
            "open": remarks.open ?? "", "quote": remarks.draft?.quote ?? "", "text": remarks.draft?.text ?? "",
            "sent": remarks.remarks.map { ["text": $0.text, "quote": $0.quote, "to": $0.name, "state": "\($0.state)"] },
        ]
    }

    private static func talk(_ talk: ProjectTalk) -> [String: Any] {
        [
            "reading": "\(talk.reading)", "hasOlder": talk.hasOlder, "problem": talk.problem ?? "",
            "entries": talk.entries.map { entry -> [String: Any] in
                switch entry.kind {
                case .post(let trigger, let text, _, let outcome, let ticket):
                    return ["kind": "post", "trigger": trigger, "text": text, "outcome": "\(outcome)", "ticket": ticket ?? ""]
                case .answer(let trigger, let text, _):
                    return ["kind": "answer", "trigger": trigger, "text": text]
                case .message(let message):
                    return ["kind": "message", "id": message.id, "text": message.text, "want": "\(message.want)", "options": message.options]
                case .ticket(let id, let title, _, let stage):
                    return ["kind": "ticket", "ticket": id, "title": title, "stage": stage.word]
                }
            },
        ]
    }

    @MainActor
    static func encode(_ model: AppModel) -> [String: Any] {
        let selection: String = switch model.projectSelection {
        case .project(let id)?: "project/\(id)"
        case .ticket(let project, let ticket)?: "ticket/\(project)/\(ticket)"
        case nil: ""
        }
        return [
            "selection": selection, "creating": model.isCreatingProject, "offered": model.offersProjects,
            "pane": model.showsProjectPane, "beside": "\(model.projectWindow.pane)", "middle": "\(model.projectWindow.middle)", "viewer": viewer(model.viewer), "sheet": model.projectSheet?.id ?? "",
            "problem": model.cabinetProblem?.problem.words ?? "",
            "archived": model.daemons.flatMap { model.projectCabinets.cabinet($0.id).archive.rows ?? [] }.map(\.id),
            "cards": model.projectCards.map { card -> [String: Any] in
                ["id": card.id, "name": card.name, "about": card.about, "words": card.words, "needing": card.needing]
            },
            "results": Dictionary(uniqueKeysWithValues: model.ticketResults.compactMap { key, value -> (String, String)? in
                guard case .ticket(let project, let ticket) = key else { return nil }
                return ("\(project)/\(ticket)", value.words)
            }),
            "projects": model.projectStates.map { project -> [String: Any] in
                [
                    "id": project.id, "name": project.summary.name, "router": project.summary.routerSession ?? "",
                    "counts": project.summary.counts, "countWords": ProjectRule.countWords(project.summary),
                    "keepsMembers": project.summary.keepsMembers, "about": project.summary.about ?? "",
                    "needing": ProjectRule.needing(project.summary), "read": project.page != nil,
                    "talk": talk(model.projectTalks.talk(project.id)),
                    "files": files(model.projectShelves.shelf(project.id)),
                    "comments": comments(model.projectRemarks.remarks(project.id)),
                    "held": (project.page?.held ?? []).filter { model.projectRulings.rulings(project.id).isShown(.held($0.key)) }.map(\.key),
                    "reminders": (project.page?.reminders ?? []).filter { model.projectRulings.rulings(project.id).isShown(.reminder($0.id)) }.map(\.text),
                    "work": model.projectWork(project).map { section -> [String: Any] in
                        ["title": section.group.title, "count": section.items.count, "rows": section.items.map { ["id": $0.id, "title": $0.title, "detail": $0.detail] }]
                    },
                    "tickets": (project.page?.tickets ?? []).map { ticket -> [String: Any] in
                        [
                            "id": ticket.id, "title": ProjectRule.titleWords(ticket), "stage": ticket.stage.word,
                            "session": ticket.session ?? "", "actions": ProjectRule.controls(ticket).map(\.title),
                            "check": ticket.check.map { "\($0.outcome)" } ?? "", "question": ticket.question?.seq ?? -1,
                        ]
                    },
                ]
            },
        ]
    }
}
#endif
