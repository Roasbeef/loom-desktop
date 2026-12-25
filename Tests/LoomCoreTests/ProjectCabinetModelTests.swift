import XCTest
@testable import LoomKit
import MissionKit
@testable import LoomCore

/// The simulation of what a person does to their projects: they edit the words of two, archive
/// and restore them and move three sessions between them, while another writer (the web page,
/// say) does the same.
///
/// The production `ProjectCabinet` runs against `FakeProjects`, whose replies are JSON that the
/// production decoders read. A command waits on the wire, the daemon takes it, and its answer
/// waits again, so another command's answer can pass it. Faults, one bit each: 0 the reply is
/// lost after the command was applied, 1 the command is lost before it arrives, 2 the daemon
/// refuses, 3 no daemon is connected, 4 the other writer acts, 5 the daemon says `unavailable`
/// of an archive or a save that it then finishes, 6 a read fails.
///
/// Rules: K1 what is typed is the person's until the daemon holds it or they put it back, and a
/// field they did not touch shows what was read. K2 a save replaces someone else's change only
/// after the form has said so, and the form says so of nothing else. K3 what the form says of a
/// save is true of the daemon. K4 one read of a thing, one save and one act on a project, and
/// one move of a session are out at a time, and all are settled after the heal. K5 the lists and
/// the forms end up as the daemon is, with no reload, when nobody else wrote. K6 a restored
/// project takes the window only for a person who is still where they restored it, and once.
/// K7 an act that did not succeed is said, one that did is not, and a session that was moved is
/// where the person put it.
struct ProjectCabinetModel: SimSpec {
    static let modes = 1
    static let maxSteps = 64

    enum Fault: Int {
        case replyLost = 0, requestLost, refused, notSent, otherWriter, unavailable, readFails
    }

    /// One press of Save, and whether the daemon applied it.
    struct Press: Equatable {
        let changes: [ProjectField: String]
        var isApplied = false
    }

    struct World {
        var cabinet = ProjectCabinet()
        var faults: Sim.FaultMask
        var daemon = FakeProjects()
        /// Commands the app sent that the daemon has not taken.
        var wire: [ProjectCabinet.Effect] = []
        /// Answers the app has not taken, each with what it answers.
        var answers: [(effect: ProjectCabinet.Effect, event: ProjectCabinet.Event)] = []
        /// What the person typed and the daemon does not hold.
        var typed: [String: [ProjectField: String]] = [:]
        /// The values of a field the person knows of: what it held when they began, and what
        /// they sent themselves.
        var known: [String: [ProjectField: Set<String>]] = [:]
        var presses: [String: Press] = [:]
        /// The texts of saves whose fate nothing has told since. The model keeps its own account,
        /// so a form that forgets one is seen.
        var doubted: [String: [ProjectField: Set<String>]] = [:]
        /// The texts of the person's own that the daemon took.
        var applied: [String: [ProjectField: Set<String>]] = [:]
        var otherWrites = 0
        var wantsOpen: String?
        var opened: [String] = []
        /// Where the person last asked for each session to be, while the move is out.
        var asked: [String: String?] = [:]
        var nextFault: Fault?
        var writes = 0
        var census: [String: Int] = [:]

        mutating func count(_ key: String) { census[key, default: 0] += 1 }
        func project(_ id: String) -> FakeProjects.Project { daemon.projects.first { $0.id == id }! }
    }

    static let ids = ["p0", "p1"]

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(faults: faults)
        world.daemon.projects = Self.ids.map { .init(id: $0, words: ProjectWords(name: $0)) }
        world.daemon.keepsNote = rng.next() % 4 != 0
        return world
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let project = Self.ids[arg % 2]
        switch kind {
        case 0: try tell(&world, .show(project: project))
        case 1, 2:
            // A person who gets no answer often goes back to the very field they saved.
            let doubted = ProjectField.allCases.first { world.doubted[project]?[$0] != nil }
            let field = arg % 3 == 0 ? doubted : nil
            try type(&world, project, field ?? ProjectField.allCases[(arg / 2) % 4], blank: arg % 5 == 4, rng: &rng)
        case 3: try save(&world, project)
        case 4:
            guard arg < 4 else { return try save(&world, project) }
            let isSaving = world.cabinet.profile(project).isSaving
            if !isSaving {
                world.typed[project] = nil
                world.doubted[project] = nil
            }
            try tell(&world, .discard(project: project))
        case 5, 6: try take(&world)
        case 7, 8: try deliver(&world, at: arg)
        case 9: try other(&world, project, arg)
        case 10: try tell(&world, .archive(project: project))
        case 11:
            world.wantsOpen = world.cabinet.isActing(project) ? world.wantsOpen : project
            try tell(&world, .restore(project: project))
        case 12:
            if arg % 3 == 0 {
                world.wantsOpen = nil
                try tell(&world, .leave)
            } else {
                try tell(&world, .openArchive)
            }
        case 13: try place(&world, "s\(arg % 3)", to: [nil, "p0", "p1"][(arg / 3) % 3])
        case 14:
            let fault = [Fault.replyLost, .requestLost, .refused, .notSent, .unavailable, .readFails][arg % 6]
            if world.faults.has(fault.rawValue) { world.nextFault = fault }
        default:
            let before = world.cabinet.problems.count
            try tell(&world, .dismissProblem)
            guard world.cabinet.problems.count == max(0, before - 1) else { throw Sim.Violation("K7", "a dismissal put away \(before) problems") }
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        world.nextFault = nil
        try drain(&world)
        guard Self.ids.allSatisfy({ !world.cabinet.isActing($0) && !world.cabinet.profile($0).isSaving }), world.cabinet.moving.isEmpty else {
            throw Sim.Violation("K4", "something is still out once everything was answered")
        }

        // Nothing is reloaded here, so this sees a stale answer that was believed. A read that
        // failed says so and is excused.
        if world.otherWrites == 0 {
            if let rows = world.cabinet.archive.rows, world.cabinet.archive.problem == nil {
                try agree(rows, world)
            }
            for id in Self.ids where world.cabinet.readProblem(id) == nil {
                guard let record = world.cabinet.profile(id).record else { continue }
                guard record.words == world.project(id).words, record.revision == world.project(id).revision else {
                    throw Sim.Violation("K5", "\(id) reads \(record.words) and the daemon holds \(world.project(id).words)")
                }
            }
        }

        // A person who looks again sees the daemon as it is, whoever wrote.
        for id in Self.ids { try tell(&world, .show(project: id)) }
        try tell(&world, .openArchive)
        try drain(&world)
        try agree(world.cabinet.archive.rows ?? [], world)
        for id in Self.ids {
            guard world.cabinet.profile(id).record?.words == world.project(id).words, world.cabinet.readProblem(id) == nil else {
                throw Sim.Violation("K5", "\(id) was read again and is not what the daemon holds")
            }

            // Whatever is still typed can be saved now, over whatever anyone else did.
            guard world.cabinet.profile(id).canSave else { continue }
            let changes = world.cabinet.profile(id).changes
            try save(&world, id)
            try drain(&world)
            for (field, text) in changes where world.project(id).words[field] != text {
                throw Sim.Violation("K3", "\(field) of \(id) was saved at last and the daemon holds something else")
            }
        }
        try invariants(world)
    }

    func snapshot(_ world: World) -> String {
        let forms = Self.ids.map { id -> String in
            let profile = world.cabinet.profile(id)
            return "\(profile.draft)|\(profile.record?.revision ?? -1)|\(profile.clashes.map(\.rawValue).sorted())|\(profile.notice?.words ?? "-")"
        }
        return "forms=\(forms) archive=\(world.cabinet.archive.rows?.map(\.id) ?? []) problems=\(world.cabinet.problems.map(\.words)) "
            + "members=\(world.daemon.members.sorted { $0.key < $1.key }) opened=\(world.opened) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The app

    /// Hands the cabinet an event and puts what it asks for on the wire.
    private func tell(_ world: inout World, _ event: ProjectCabinet.Event) throws(Sim.Violation) {
        for effect in world.cabinet.apply(event) {
            if case .open(let project) = effect {
                guard world.wantsOpen == project else { throw Sim.Violation("K6", "\(project) took the window and \(world.wantsOpen ?? "nothing") was wanted") }
                world.wantsOpen = nil
                world.opened.append(project)
                world.count("opened")
                continue
            }
            if let thing = Self.thing(effect), (world.wire + world.answers.map(\.effect)).contains(where: { Self.thing($0) == thing }) {
                throw Sim.Violation("K4", "\(effect) went out while another for \(thing) was out")
            }
            world.wire.append(effect)
        }
    }

    /// What there may be only one of at a time, or nil for a read of a whole list, which the
    /// daemon connection already runs one at a time.
    private static func thing(_ effect: ProjectCabinet.Effect) -> String? {
        switch effect {
        case .read(let project): "read \(project)"
        case .update(let project, _, _): "save \(project)"
        case .archive(let project), .restore(let project): "act \(project)"
        case .readArchive: "archive"
        case .add(let session, _), .remove(let session, _): "move \(session)"
        case .readProjects, .readSessions, .open: nil
        }
    }

    // MARK: The person

    private func type(_ world: inout World, _ project: String, _ field: ProjectField, blank: Bool, rng: inout SimRandom) throws(Sim.Violation) {
        if let record = world.cabinet.profile(project).record, !record.fields.contains(field) {
            let before = world.cabinet
            try tell(&world, .typed(project: project, field, "nowhere"))
            guard world.cabinet == before else { throw Sim.Violation("K1", "\(field) took a keystroke and the daemon does not keep it") }
            return
        }
        guard let held = world.cabinet.profile(project).record?.words[field] else {
            try tell(&world, .typed(project: project, field, "early"))
            guard world.cabinet.profile(project) == ProjectProfile() else { throw Sim.Violation("K1", "a project nobody read took a keystroke") }
            return
        }

        // Each text is new, so a value on the daemon names who wrote it. A name may carry a
        // space, which is not sent, and a text may be put back as it was. That is likelier while
        // a save of the field is unsettled.
        world.writes += 1
        let put = rng.next() % (isPending(world, project, field) ? 3 : 12)
        let text = put < 2 ? held : put == 2 && field == .name ? held + " " : blank ? "" : "mine\(world.writes)" + (field == .name && world.writes % 3 == 0 ? " " : "")
        if world.typed[project]?[field] == nil { world.known[project, default: [:]][field] = [held] }

        // Someone who types the very text the project holds knows of it, whoever wrote it.
        if ProjectWording.sent(field, text) == held { world.known[project, default: [:]][field, default: []].insert(held) }

        // Put back as it was, a field is untouched, unless a save of it may have arrived.
        world.typed[project, default: [:]][field] = text == held && !isPending(world, project, field) ? nil : text
        try tell(&world, .typed(project: project, field, text))
    }

    private func save(_ world: inout World, _ project: String) throws(Sim.Violation) {
        let profile = world.cabinet.profile(project)
        let before = world.wire.count
        try tell(&world, .save(project: project))
        guard world.wire.count > before else { return }
        guard case .update(_, let revision, let changes)? = world.wire.last, revision == profile.record?.revision else {
            throw Sim.Violation("K3", "a press of Save sent \(world.wire.suffix(1))")
        }
        for (field, text) in changes {
            guard let mine = world.typed[project]?[field], ProjectWording.sent(field, mine) == text else {
                throw Sim.Violation("K2", "\(field) was sent as \(text) and the person typed \(world.typed[project]?[field] ?? "nothing")")
            }
            world.known[project, default: [:]][field, default: []].insert(text)
        }
        world.presses[project] = Press(changes: changes)
        world.count("save")
        if world.doubted[project] != nil { world.count("saveInDoubt") }
        if !profile.clashes.isEmpty { world.count("saveOverClash") }
    }

    private func place(_ world: inout World, _ session: String, to: String?) throws(Sim.Violation) {
        let from = world.daemon.members[session]
        let before = world.wire.count
        try tell(&world, .place(session: session, from: from, to: to))
        if world.wire.count > before { world.asked[session] = .some(to) }
    }

    // MARK: The other writer

    private func other(_ world: inout World, _ project: String, _ arg: Int) throws(Sim.Violation) {
        guard world.faults.has(Fault.otherWriter.rawValue) else { return try take(&world) }
        world.otherWrites += 1
        world.writes += 1
        let index = world.daemon.projects.firstIndex { $0.id == project }!
        switch arg / 2 % 5 {
        case 0, 1, 2:
            world.daemon.projects[index].words[ProjectField.allCases[(arg / 2 % 5) + (world.daemon.keepsNote && arg % 3 == 0 ? 1 : 0)]] = "other\(world.writes)"
            world.daemon.projects[index].revision += 1
        case 3: world.daemon.projects[index].isArchived.toggle()
        default: world.daemon.members["s0"] = project
        }
        world.count("other")
    }

    // MARK: The daemon

    /// The daemon takes the oldest command and answers it.
    private func take(_ world: inout World) throws(Sim.Violation) {
        guard !world.wire.isEmpty else { return }
        let effect = world.wire.removeFirst()

        // A fault waits for a command it can strike, or the many reads would use up the ones
        // that are meant for a save.
        let isRead = switch effect {
        case .read, .readArchive, .readProjects, .readSessions, .open: true
        case .update, .archive, .restore, .add, .remove: false
        }
        let fault = world.nextFault.flatMap { ($0 == .readFails) == isRead ? $0 : nil }
        if fault != nil { world.nextFault = nil }
        world.answers.append((effect, answer(&world, effect, fault)))
    }

    private func answer(_ world: inout World, _ effect: ProjectCabinet.Effect, _ fault: Fault?) -> ProjectCabinet.Event {
        func reply(_ command: String, _ body: JSONValue) -> Result<JSONValue, FakeProjects.Refusal> { world.daemon.receive(command, body: body) }
        func write(_ command: String, _ body: JSONValue) -> ProjectCabinet.Written {
            switch fault {
            case .requestLost: return .lost
            case .notSent: return .notSent
            case .refused: return .refused(code: "bad_request", message: "a ticket is still being worked")
            default: break
            }
            switch reply(command, body) {
            case .success(let body):
                if fault == .replyLost { return .lost }
                if fault == .unavailable, ["projects.archive", "projects.update"].contains(command) {
                    return .refused(code: "unavailable", message: "the project did not answer; it may still stop, so archive it again")
                }
                return .done(ProjectRecord(body)!)
            case .failure(let refusal): return .refused(code: refusal.code, message: refusal.message)
            }
        }
        switch effect {
        case .read(let project):
            if fault == .readFails { return .read(project: project, .failed(words: "no")) }
            guard case .success(let body) = reply("projects.get", ["project": .string(project)]) else { return .read(project: project, .failed(words: "gone")) }
            return .read(project: project, .held(ProjectRecord(body)!))
        case .update(let project, let revision, let changes):
            var body: [String: JSONValue] = ["project": .string(project), "revision": .int(Int64(revision))]
            for (field, text) in changes { body[field.rawValue] = .string(text) }
            let before = world.project(project).revision
            let written = write("projects.update", .object(body))
            if world.project(project).revision != before {
                world.presses[project]?.isApplied = true
                for (field, text) in changes { world.applied[project, default: [:]][field, default: []].insert(text) }
            }
            return .saved(project: project, written)
        case .archive(let project): return .acted(project: project, write("projects.archive", ["project": .string(project)]))
        case .restore(let project): return .acted(project: project, write("projects.restore", ["project": .string(project)]))
        case .readArchive:
            if fault == .readFails { return .archiveRead(.failed(words: "no")) }
            return .archiveRead(.held(list(&world, isArchived: true)))
        case .readProjects, .readSessions, .open:
            return .listed(list(&world, isArchived: false))
        case .add(let session, let project), .remove(let session, let project):
            let command = if case .add = effect { "projects.add_session" } else { "projects.remove_session" }
            switch fault {
            case .requestLost: return .placed(session: session, .lost)
            case .notSent: return .placed(session: session, .notSent)
            case .refused: return .placed(session: session, .refused(code: "bad_request", message: "this session is a project's router or worker"))
            default: break
            }
            switch reply(command, ["project": .string(project), "session": .string(session)]) {
            case .success: return .placed(session: session, fault == .replyLost ? .lost : .done)
            case .failure(let refusal): return .placed(session: session, .refused(code: refusal.code, message: refusal.message))
            }
        }
    }

    private func list(_ world: inout World, isArchived: Bool) -> [ProjectSummary] {
        guard case .success(let body) = world.daemon.receive("projects.list", body: isArchived ? ["state": "archived"] : [:]) else { return [] }
        return ProjectList.decode(body)
    }

    // MARK: Answers

    /// One waiting answer reaches the app, not always the oldest.
    private func deliver(_ world: inout World, at arg: Int) throws(Sim.Violation) {
        guard !world.answers.isEmpty else { return try take(&world) }
        let event = world.answers.remove(at: arg % min(3, world.answers.count)).event
        let problems = world.cabinet.problems

        // What the person typed is theirs until a read or a reply shows the daemon holding it.
        let wasUnsure: Bool
        switch event {
        case .read(let project, _): wasUnsure = world.cabinet.profile(project).isUnsure
        default: wasUnsure = false
        }
        try tell(&world, event)
        switch event {
        case .saved(let project, .lost), .saved(let project, .refused("conflict", _)), .saved(let project, .refused("unavailable", _)):
            for (field, text) in world.presses[project]?.changes ?? [:] { world.doubted[project, default: [:]][field, default: []].insert(text) }
        case .saved(let project, .done):
            world.doubted[project] = nil
        case .read(let project, .held) where !world.wire.contains(.read(project: project)):
            // A read that something passed is dropped and made again, and tells nothing.
            world.doubted[project] = nil
        default: break
        }
        switch event {
        case .read(let project, .held), .saved(let project, .done), .saved(let project, .refused), .saved(let project, .notSent):
            settleTyped(&world, project)
        default: break
        }

        switch event {
        case .saved(let project, let answer):
            world.count("save \("\(answer)".prefix { $0 != "(" })")
            try checkNotice(world, project)
        case .read(let project, .held) where wasUnsure && !world.cabinet.profile(project).isUnsure && !world.cabinet.profile(project).isSaving:
            world.count("resolved")
            try checkNotice(world, project)
        case .acted(let project, let answer):
            try checkProblem(world, project, before: problems, isDone: isDone(answer))
            world.count("act \("\(answer)".prefix { $0 != "(" })")
        case .placed(let session, let answer):
            try checkProblem(world, session, before: problems, isDone: answer == .done)
            world.count("move \("\(answer)".prefix { $0 != "(" })")
            let wanted = world.asked.removeValue(forKey: session) ?? nil
            if answer == .done, world.otherWrites == 0, world.daemon.members[session] != wanted {
                throw Sim.Violation("K7", "\(session) was moved to \(wanted ?? "no project") and is in \(world.daemon.members[session] ?? "none")")
            }
        case .archiveRead(.failed): world.count("archiveReadFailed")
        default: break
        }
    }

    private func isDone(_ answer: ProjectCabinet.Written) -> Bool { if case .done = answer { true } else { false } }

    /// The texts of this field that a save may still put on the project.
    private func pending(_ world: World, _ project: String, _ field: ProjectField) -> Set<String> {
        var texts = world.doubted[project]?[field] ?? []
        if world.cabinet.profile(project).isSaving, let out = world.presses[project]?.changes[field] { texts.insert(out) }
        return texts
    }

    private func isPending(_ world: World, _ project: String, _ field: ProjectField) -> Bool {
        !pending(world, project, field).isEmpty
    }

    /// Forgets what the person typed where the project now holds it.
    private func settleTyped(_ world: inout World, _ project: String) {
        guard let held = world.cabinet.profile(project).record?.words else { return }
        for (field, text) in world.typed[project] ?? [:] where ProjectWording.sent(field, text) == held[field] {
            // The space around a name is not sent, so the name that comes back is the one typed,
            // also while an older save of it is unsettled.
            if world.cabinet.profile(project).draft[field] == held[field] { world.typed[project]?[field] = held[field] }
            guard pending(world, project, field).subtracting([held[field]]).isEmpty else { continue }
            if world.cabinet.profile(project).draft[field] == held[field] { world.typed[project]?[field] = nil }
        }
    }

    private func checkProblem(_ world: World, _ subject: String, before: [ProjectCabinet.Problem], isDone: Bool) throws(Sim.Violation) {
        let isSaid = world.cabinet.problems.count == before.count + 1 && world.cabinet.problems.last?.subject == subject
        guard isDone ? world.cabinet.problems == before : isSaid else {
            throw Sim.Violation("K7", "an act on \(subject) that \(isDone ? "succeeded" : "failed") left \(world.cabinet.problems.map(\.words))")
        }
    }

    private func checkNotice(_ world: World, _ project: String) throws(Sim.Violation) {
        // A form that holds what the project holds has nothing to say of a save that was undone.
        let form = world.cabinet.profile(project)
        if form.notice == nil, form.changes.isEmpty { return }
        guard let notice = form.notice, let press = world.presses[project] else {
            throw Sim.Violation("K3", "the form says nothing of a save of \(project)")
        }
        let isTrue = switch notice.kind {
        // The same text pressed twice is there by the first press when only its reply was lost.
        case .saved: press.isApplied || press.changes.allSatisfy { world.applied[project]?[$0]?.contains($1) == true }
        case .refused: !press.isApplied || !world.cabinet.profile(project).clashes.isEmpty
        case .unknown: world.cabinet.profile(project).isUnsure
        }
        guard isTrue else { throw Sim.Violation("K3", "the form says '\(notice.words)' of a save the daemon \(press.isApplied ? "applied" : "did not apply")") }
    }

    private func drain(_ world: inout World) throws(Sim.Violation) {
        for _ in 0..<400 where !(world.wire.isEmpty && world.answers.isEmpty) {
            try take(&world)
            try deliver(&world, at: 0)
            try invariants(world)
        }
        guard world.wire.isEmpty, world.answers.isEmpty else { throw Sim.Violation("K4", "the reads never end: \(world.wire)") }
    }

    // MARK: Rules

    private func agree(_ rows: [ProjectSummary], _ world: World) throws(Sim.Violation) {
        let held = world.daemon.projects.filter(\.isArchived).map(\.id)
        guard rows.map(\.id) == held else { throw Sim.Violation("K5", "the archive lists \(rows.map(\.id)) and the daemon holds \(held)") }
    }

    private func invariants(_ world: World) throws(Sim.Violation) {
        for project in Self.ids {
            let profile = world.cabinet.profile(project)
            guard let held = profile.record?.words else { continue }
            for field in ProjectField.allCases {
                let wanted = world.typed[project]?[field] ?? held[field]
                guard profile.draft[field] == wanted else {
                    throw Sim.Violation("K1", "\(field) of \(project) shows '\(profile.draft[field])' for '\(wanted)'")
                }

                // A value the person neither began from nor sent is someone else's.
                let isForeign = profile.changes[field] != nil && world.known[project]?[field]?.contains(held[field]) == false
                guard profile.clashes.contains(field) == isForeign else {
                    throw Sim.Violation("K2", "\(field) of \(project) holds '\(held[field])', which is \(isForeign ? "" : "not ")someone else's, and the form \(isForeign ? "is silent" : "says it is")")
                }
            }
        }
    }
}

final class ProjectCabinetModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheProjects() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectCabinetModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 71)
        for _ in 0..<3_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectCabinetModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectCabinetModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        let outcomes = ["done", "refused", "lost", "notSent"]
        let wanted = ["save", "saveOverClash", "saveInDoubt", "resolved", "other", "opened", "archiveReadFailed"]
            + ["save", "act", "move"].flatMap { kind in outcomes.map { "\(kind) \($0)" } }
        for key in wanted where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    /// `SIM_REPLAY=<hex> swift test --filter ProjectCabinetModelTests/testReplay` prints one seed step by step.
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(ProjectCabinetModel(), seed: seed) { print($0) }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 73)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectCabinetModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectCabinetModel(), seeds: seeds), [])
    }

    func testAFormThatIsUntouchedIsNeverJudged() {
        // The daemon may hold a text this build would refuse, and it is not the person's to fix.
        var profile = ProjectProfile()
        let long = String(repeating: "x", count: ProjectField.description.limit + 1)
        profile.adopt(ProjectRecord(["id": "p", "name": "a", "description": .string(long), "revision": 1])!)
        XCTAssertNil(profile.problem(.description))
        profile.type(.name, " ")
        XCTAssertEqual(profile.problem(.name), "A project needs a name.")
        XCTAssertFalse(profile.canSave)
        profile.type(.name, "b ")
        XCTAssertEqual(profile.changes, [.name: "b"])
        XCTAssertTrue(profile.canSave)
    }
}
