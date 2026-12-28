import XCTest
@testable import LoomKit
@testable import LoomCore

/// A project's shared files as the daemon keeps them (`client/project_store`): versions that
/// are never changed, a name that stands for at most one, and a list in pages by name.
///
/// It is strict where the real daemon is. Saving what the name already stands for makes no
/// version. A file over the limit is refused. A name nothing has is `not_found`.
struct FakeShelf: Equatable {
    struct Version: Equatable {
        let id: Int
        let name: String
        let text: String
        let author: String
        var ended: Int?
    }

    static let pageSize = 3
    static let fileLimit = 40
    var revision = 0
    var versions: [Version] = []
    /// A number is never used twice, also when the version that had it is forgotten.
    private var last = 0
    var pins: Set<String> = []

    var current: [Version] { versions.filter { $0.ended == nil }.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) } }

    mutating func save(_ name: String, _ text: String, by author: String = "owner") {
        if let index = versions.firstIndex(where: { $0.name == name && $0.ended == nil }) {
            if versions[index].text == text { return }
            versions[index].ended = revision
        }
        revision += 1
        last += 1
        versions.append(Version(id: last, name: name, text: text, author: author))
    }

    mutating func act(_ act: ProjectFileAct, on name: String) -> Bool {
        switch act {
        case .pin(let isPinned):
            guard current.contains(where: { $0.name == name }) else { return false }
            if isPinned { pins.insert(name) } else { pins.remove(name) }
            revision += 1
        case .remove:
            guard let index = versions.firstIndex(where: { $0.name == name && $0.ended == nil }) else { return false }
            versions[index].ended = revision
            pins.remove(name)
            revision += 1
        case .restore(let id):
            guard let old = versions.first(where: { $0.id == id }) else { return false }
            save(old.name, old.text)
        }
        return true
    }

    mutating func clear() {
        versions.removeAll { $0.ended != nil }
        revision += 1
    }

    func page(after: String) -> JSONValue {
        let rest = current.filter { after.utf8.lexicographicallyPrecedes($0.name.utf8) }
        let page = Array(rest.prefix(Self.pageSize))
        return [
            "project": "p", "revision": .int(Int64(revision)), "files": .array(page.map(row)),
            // A full page may be the last one, which the reader finds out by asking.
            "next": page.count == Self.pageSize ? .string(page.last!.name) : .null,
            "usage": usage,
        ]
    }

    var usage: JSONValue {
        let stored = versions.reduce(0) { $0 + $1.text.utf8.count }
        return [
            "stored": .int(Int64(stored)), "current": .int(Int64(current.reduce(0) { $0 + $1.text.utf8.count })),
            "limit": 1_000_000, "file_limit": .int(Int64(Self.fileLimit)),
        ]
    }

    func history(_ name: String) -> JSONValue? {
        let kept = versions.filter { $0.name == name }.reversed()
        return kept.isEmpty ? nil : ["project": "p", "name": .string(name), "versions": .array(kept.map(row))]
    }

    private func row(_ version: Version) -> JSONValue {
        [
            "name": .string(version.name), "pinned": .bool(pins.contains(version.name)), "version": .int(Int64(version.id)),
            "digest": .string("d-\(version.text)"), "size": .int(Int64(version.text.utf8.count)), "saved_ms": .int(Int64(version.id)),
            "saved_by": ["part": .string(version.author), "session": .null, "ticket": .null],
            "ended_ms": version.ended.map { .int(Int64($0)) } ?? .null,
        ]
    }
}

/// The simulation of a page of files while threads save over them.
///
/// The production `ProjectShelf` runs against `FakeShelf`, whose replies the production decoder
/// reads. Every answer lands some steps after it was made, so the files change under a list, a
/// text and an act that are on their way. Faults, one bit each: 0 a read fails, 1 an answer is
/// lost after the daemon did what was asked, 2 a request never arrives, 3 the daemon is replaced
/// by one that keeps no files, and later by one that does.
///
/// Rules: F1 one read of the list is out at a time, and none begins while the page is hidden.
/// F2 a read that fails takes nothing away, and is said until one succeeds. F3 the
/// page holds one whole list, each name once. It has what this app changed as soon as the reads
/// are done, and what others changed after the board's next read.
/// F4 an added file goes up in its turn, one at a time, once for each time a person asked, and
/// ends in the project or is said to have failed. F5 the open document's text is always the text
/// of the version it names, and in the end of the current one. F6 an act goes out once, and what
/// went wrong is said against its file. F7 the versions shown are in the end the daemon's.
struct ProjectShelfModel: SimSpec {
    static let modes = 1
    static let maxSteps = 64
    /// One is spelt as macOS spells an accent, which Swift and the daemon put in different places.
    static let names = ["a.md", "b.md", "e\u{301}.md", "f.md", "g.md", "h.md", "i/plan.md"]

    /// Something that is out, and its answer once the daemon has made one.
    struct Sent {
        let effect: ProjectShelf.Effect
        var answer: ProjectShelf.Event?
        /// The daemon's revision once it had done what was asked.
        var doneAt = 0
    }

    struct World {
        var shelf = ProjectShelf()
        let faults: Sim.FaultMask
        var daemon = FakeShelf()
        var isOld = false
        var isShown = false
        var out: [Sent] = []
        /// How many times a person asked for each upload, and how many times it was sent.
        var asked: [Int: Int] = [:]
        var sent: [Int: Int] = [:]
        var added = 0
        /// The uploads the daemon answered for, and the ones a person put away.
        var landed: Set<Int> = []
        var dismissed: Set<Int> = []
        /// The revision this app's own last change made, once it was told that it was done.
        var changedAt = 0
        var census: [String: Int] = [:]
        mutating func count(_ key: String) { census[key, default: 0] += 1 }
    }

    func makeWorld(mode: Int, faults: Sim.FaultMask, rng: inout SimRandom) -> World {
        var world = World(faults: faults)
        for name in Self.names.prefix(4) { world.daemon.save(name, "0", by: "worker") }
        return world
    }

    func step(_ world: inout World, kind: Int, arg: Int, rng: inout SimRandom) throws(Sim.Violation) {
        let name = Self.names[arg % Self.names.count]
        switch kind {
        case 0, 1:
            world.daemon.save(name, "w\(arg % 5)", by: "worker")
            if world.shelf.document?.name == name { world.count("savedOverOpen") }
        case 2: try tell(&world, arg % 5 == 0 ? .hide : .show)
        case 3, 4: try tell(&world, .board)
        case 5:
            // One in four is over the limit, which the daemon would refuse too.
            let size = arg % 4 == 0 ? FakeShelf.fileLimit + 1 : 3
            let locals = (0...(arg % 2)).map { ProjectShelf.Local(path: "u\(world.added + $0)", name: Self.names[(arg + $0) % Self.names.count], size: size) }
            world.added += locals.count
            for id in (world.added - locals.count + 1)...world.added { world.asked[id] = 1 }
            try tell(&world, .add(locals))
        case 6:
            guard let failed = world.shelf.uploads.first(where: { if case .failed = $0.state { true } else { false } }) else { return }
            if arg % 2 == 0 {
                world.asked[failed.id, default: 0] += 1
                try tell(&world, .retry(upload: failed.id))
                world.count("retried")
            } else {
                world.dismissed.insert(failed.id)
                try tell(&world, .dismiss(upload: failed.id))
            }
        case 7:
            let acts: [ProjectFileAct] = [.pin(true), .pin(false), .remove, .restore(version: 1 + arg % 6)]
            try tell(&world, .press(acts[arg % 4], file: name))
        case 8: try tell(&world, .open(file: arg % 6 == 0 ? nil : name))
        case 9: try tell(&world, .history(file: arg % 6 == 0 ? nil : name))
        case 10:
            if arg % 3 == 0 { return try tell(&world, .clear) }
            guard let version = world.shelf.file(name)?.version.id else { return }
            let wasOut = world.shelf.downloading.contains(name)
            let place = "place \(arg)"
            let count = world.out.count
            try tell(&world, .download(file: name, version: version, to: place))
            guard world.out.count == count + (wasOut ? 0 : 1) else { throw Sim.Violation("F6", "a press saved \(world.out.count - count) copies of \(name)") }
            if !wasOut, world.out.last?.effect != .download(file: name, version: version, to: place) { throw Sim.Violation("F6", "another file was saved") }
            world.count("downloaded")
        case 11: if arg % 4 == 0, world.faults.has(3) { world.isOld.toggle() }
        case 12: serve(&world, at: arg, isFaulty: true)
        case 13: serve(&world, at: arg, isFaulty: false)
        default: try deliver(&world, at: arg)
        }
        try invariants(world)
    }

    func finish(_ world: inout World, rng: inout SimRandom) throws(Sim.Violation) {
        world.isOld = false
        try drain(&world)
        try tell(&world, .show)
        try drain(&world)

        // What failed is asked for again by the board's next read, and by nothing else.
        try tell(&world, .board)
        try drain(&world)
        try agree(world)
    }

    func snapshot(_ world: World) -> String {
        "\(world.shelf.phase) \(world.shelf.files.map { "\($0.name)#\($0.version.id)" }) up=\(world.shelf.uploads.map(\.id)) doc=\(world.shelf.document?.version?.id ?? 0) at=\(world.daemon.revision) census=\(world.census.sorted { $0.key < $1.key })"
    }

    func tallies(_ world: World) -> [String: Int] { world.census }

    // MARK: The shell

    private func tell(_ world: inout World, _ event: ProjectShelf.Event) throws(Sim.Violation) {
        if event == .show { world.isShown = true }
        if event == .hide { world.isShown = false }
        for effect in world.shelf.apply(event) {
            switch effect {
            case .read:
                guard !world.out.contains(where: { if case .read = $0.effect { true } else { false } }) else { throw Sim.Violation("F1", "a second read went out at \(event)") }
                guard world.isShown else { throw Sim.Violation("F1", "a hidden page read at \(event)") }
            case .send(let id, let local):
                guard !world.out.contains(where: { if case .send = $0.effect { true } else { false } }) else { throw Sim.Violation("F4", "two files went up at once") }
                guard local.path == "u\(id - 1)" else { throw Sim.Violation("F4", "\(local.path) went up as \(id)") }
                world.sent[id, default: 0] += 1
                guard world.sent[id]! <= world.asked[id] ?? 0 else { throw Sim.Violation("F4", "\(id) went up again unasked") }
                world.count("sent")
            case .act(_, let name):
                guard !world.out.contains(where: { if case .act(_, name) = $0.effect { true } else { false } }) else { throw Sim.Violation("F6", "two acts on \(name) at once") }
            case .clear, .versions, .contents, .download:
                break
            }
            world.out.append(Sent(effect: effect))
        }
    }

    private func serve(_ world: inout World, at arg: Int, isFaulty: Bool) {
        let waiting = world.out.indices.filter { world.out[$0].answer == nil }
        guard !waiting.isEmpty else { return }
        let index = waiting[arg % waiting.count]
        let effect = world.out[index].effect
        let neverArrives = isFaulty && world.faults.has(2)
        let isLost = isFaulty && !neverArrives && world.faults.has(1)
        let fails = isFaulty && world.faults.has(0) || isLost || neverArrives
        let refusal = world.isOld ? "old" : nil

        /// What became of a change, which the daemon may have made although the answer was lost.
        func outcome(_ change: () -> Bool) -> ProjectShelf.Outcome {
            if neverArrives { return .failed(words: "not sent") }
            if let refusal { return .failed(words: refusal) }
            let isDone = change()
            if isLost { return .failed(words: "lost") }
            return isDone ? .done : .failed(words: "not_found")
        }

        let answer: ProjectShelf.Event
        switch effect {
        case .read(let after):
            answer = .read(after: after, fails ? .failed(words: "no") : world.isOld ? .unsupported : .page(ProjectFilePage(world.daemon.page(after: after))!))
        case .send(let id, let local):
            answer = .sent(upload: id, outcome {
                guard local.size <= FakeShelf.fileLimit else { return false }
                world.daemon.save(local.name, local.path)
                return true
            })
        case .act(let act, let name):
            answer = .acted(file: name, outcome { world.daemon.act(act, on: name) })
        case .download(let name, let id, _):
            answer = .downloaded(file: name, outcome { world.daemon.versions.contains { $0.id == id } })
        case .clear:
            answer = .cleared(outcome { world.daemon.clear(); return true })
        case .versions(let name):
            let rows = world.daemon.history(name)?["versions"]?.array?.compactMap(ProjectFileVersion.init)
            answer = .versions(file: name, fails || world.isOld ? .failed(words: "no") : rows.map { .versions($0) } ?? .failed(words: "not_found"))
        case .contents(let id):
            let text = world.daemon.versions.first { $0.id == id }?.text
            answer = .contents(version: id, fails || world.isOld ? .failed(words: "no") : text.map { .contents(.text($0)) } ?? .failed(words: "not_found"))
        }
        world.out[index].answer = answer
        world.out[index].doneAt = world.daemon.revision
        if fails { world.count(isLost ? "lost" : neverArrives ? "neverArrived" : "failed") }
    }

    private func deliver(_ world: inout World, at arg: Int) throws(Sim.Violation) {
        let ready = world.out.indices.filter { world.out[$0].answer != nil }
        guard !ready.isEmpty, let answer = world.out[ready[arg % ready.count]].answer else { return }
        let sent = world.out.remove(at: ready[arg % ready.count])
        switch answer {
        case .sent(_, .done), .acted(_, .done), .cleared(.done): world.changedAt = max(world.changedAt, sent.doneAt)
        default: break
        }
        let before = world.shelf
        if case .sent(let id, .done) = answer { world.landed.insert(id) }
        try tell(&world, answer)
        switch answer {
        case .read(_, .failed(let words)):
            guard world.shelf.files == before.files, world.shelf.problem == words else { throw Sim.Violation("F2", "a failed read left \(world.shelf.files.count) of \(before.files.count) files") }
        case .read(_, .page) where world.out.contains(where: { if case .read(let after) = $0.effect { !after.isEmpty } else { false } }):
            guard world.shelf.files == before.files else { throw Sim.Violation("F3", "half of a list is shown") }
        case .read(_, .unsupported):
            world.count("unsupported")
        case .sent(let id, .failed(let words)):
            guard world.shelf.uploads.contains(where: { $0.id == id && $0.state == .failed(words) }) else { throw Sim.Violation("F4", "\(id) failed and nothing says so") }
        case .downloaded(let name, .failed(let words)):
            guard world.shelf.actProblems[name] == words else { throw Sim.Violation("F6", "\(name) was not saved and nothing says so") }
        case .acted(let name, .failed(let words)):
            guard world.shelf.actProblems[name] == words else { throw Sim.Violation("F6", "an act on \(name) failed and nothing says so") }
            world.count("actFailed")
        default: break
        }
        if case .read(let after, .page) = answer, !after.isEmpty { world.count("secondPage") }
    }

    private func drain(_ world: inout World) throws(Sim.Violation) {
        for _ in 0..<400 where !world.out.isEmpty {
            serve(&world, at: 0, isFaulty: false)
            try deliver(&world, at: 0)
            try invariants(world)
        }
        guard world.out.isEmpty else { throw Sim.Violation("F1", "the reads never end") }
    }

    private func invariants(_ world: World) throws(Sim.Violation) {
        let names = world.shelf.files.map(\.name)
        guard names == Array(Set(names)).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) else { throw Sim.Violation("F3", "the files are out of order or shown twice: \(names)") }
        let isReading = world.out.contains { if case .read = $0.effect { true } else { false } }
        if world.isShown, !isReading, world.shelf.phase == .held, world.shelf.problem == nil {
            guard (world.shelf.revision ?? 0) >= world.changedAt else { throw Sim.Violation("F3", "the list does not show what this app changed") }
        }
        if let document = world.shelf.document, case .text(let text)? = document.contents {
            guard document.version?.digest == "d-\(text)" else { throw Sim.Violation("F5", "\(document.version?.digest ?? "no version") is drawn as \(text)") }
        }
        let listed = Set(world.shelf.uploads.map(\.id))
        for id in world.asked.keys where !listed.contains(id) && !world.landed.contains(id) && !world.dismissed.contains(id) {
            throw Sim.Violation("F4", "\(id) is neither in the project nor said to have failed")
        }
    }

    private func agree(_ world: World) throws(Sim.Violation) {
        let shelf = world.shelf
        if let problem = shelf.problem { throw Sim.Violation("F2", "the page still says \(problem)") }
        let held = ProjectShelfModel.whole(world.daemon)
        guard shelf.phase == .held, shelf.files == held.files, shelf.usage == held.usage else {
            throw Sim.Violation("F3", "the page holds \(shelf.files.map(\.name)) and the daemon \(held.files.map(\.name))")
        }
        guard !shelf.uploads.contains(where: { $0.state == .waiting || $0.state == .sending }) else { throw Sim.Violation("F4", "a file never went up") }
        guard shelf.acting.isEmpty, shelf.downloading.isEmpty, !shelf.isClearing else { throw Sim.Violation("F6", "an act never ended") }
        if let document = shelf.document {
            let current = world.daemon.current.first { $0.name == document.name }
            guard document.isGone == (current == nil) else { throw Sim.Violation("F5", "\(document.name) is gone and the page does not say so, or the other way round") }
            if let current { guard document.contents == .text(current.text) else { throw Sim.Violation("F5", "the page draws an old \(document.name)") } }
        }
        if let history = shelf.history, let kept = world.daemon.history(history.name)?["versions"]?.array {
            guard history.versions == kept.compactMap(ProjectFileVersion.init) else { throw Sim.Violation("F7", "the versions of \(history.name) are not the daemon's") }
        }
    }

    private static func whole(_ daemon: FakeShelf) -> (files: [ProjectFile], usage: ProjectFileUsage?) {
        var files: [ProjectFile] = []
        var after = ""
        while let page = ProjectFilePage(daemon.page(after: after)) {
            files += page.files
            guard let next = page.next else { return (files, page.usage) }
            after = next
        }
        return (files, nil)
    }
}

final class ProjectShelfModelTests: XCTestCase {
    func testTheSwarmKeepsEveryRuleOfTheFiles() {
        for generator in [Sim.generator(default: 1), Sim.generator(default: 1) + 1] {
            if let failure = Sim.check(ProjectShelfModel(), runs: Sim.runs(default: 3_000), generator: generator) {
                XCTFail("generator \(generator): \(failure)")
            }
        }
    }

    func testTheSwarmReachesEveryOutcome() {
        var seen: [String: Int] = [:]
        var rng = SimRandom(seed: 91)
        for _ in 0..<2_000 {
            let length = 3 + Int(rng.next() % UInt64(ProjectShelfModel.maxSteps))
            let seed = Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
            if case .success(let outcome) = Sim.run(ProjectShelfModel(), seed: seed) {
                for (key, value) in outcome.tallies { seen[key, default: 0] += value }
            }
        }
        for key in ["savedOverOpen", "sent", "retried", "secondPage", "unsupported", "failed", "lost", "neverArrived", "actFailed", "downloaded"] where (seen[key] ?? 0) == 0 {
            XCTFail("no run reached \(key); reached \(seen.sorted { $0.key < $1.key })")
        }
    }

    func testTheCorpusIsDeterministicOnTwoRuns() {
        var rng = SimRandom(seed: 93)
        let seeds = (0..<300).map { _ -> Sim.Seed in
            let length = 3 + Int(rng.next() % UInt64(ProjectShelfModel.maxSteps))
            return Sim.Seed(bytes: (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        }
        XCTAssertEqual(Sim.corpus(ProjectShelfModel(), seeds: seeds), [])
    }

    /// `SIM_REPLAY=<hex> swift test --filter ProjectShelfModelTests/testReplay` prints one seed step by step.
    func testReplay() throws {
        guard let hex = ProcessInfo.processInfo.environment["SIM_REPLAY"], let seed = Sim.Seed(hex: hex) else { throw XCTSkip("set SIM_REPLAY") }
        Sim.replay(ProjectShelfModel(), seed: seed) { print($0) }
    }
}
