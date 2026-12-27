import LoomKit
import MissionKit

/// The form for a project's name, description, instructions and routing note, as a value.
///
/// The daemon keeps a revision and refuses a write made at an old one, so nothing is lost by
/// accident on its side. What the form owes a person is the other half: a read that arrives
/// while they type leaves what they typed, takes everything they did not touch, and says when
/// someone else changed the very text they are editing, before a save replaces it.
///
/// ## Flow
///
/// `type` → `submit` → `settle`, and `adopt` for each read.
public struct ProjectProfile: Sendable, Equatable {
    /// What the page says about the last save.
    public struct Notice: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case saved, refused, unknown }
        public let kind: Kind
        public let words: String
    }

    /// The project as it was last read, or nil before the first read.
    public private(set) var record: ProjectRecord?
    /// What the form's fields hold.
    public private(set) var draft = ProjectWords()
    /// The fields someone else changed while the person was editing them.
    public private(set) var clashes: Set<ProjectField> = []
    public private(set) var notice: Notice?
    /// The changes that are out.
    private var out: [ProjectField: String]?
    /// The texts that were sent and whose fate the next read tells, of every save since the last
    /// one. A field can have several, when a second save followed a first that was lost.
    private var unsure: [ProjectField: Set<String>] = [:]
    /// The last save, when the notice is still to say what came of it.
    private var asked: [ProjectField: String]?

    public init() {}

    public var isSaving: Bool { out != nil }

    /// Whether a save's fate waits on a read.
    public var isUnsure: Bool { !unsure.isEmpty }

    /// What a save would send: each field that differs from what the project holds.
    public var changes: [ProjectField: String] {
        guard let record else { return [:] }
        let held = record.words
        var changes: [ProjectField: String] = [:]
        for field in record.fields where draft[field] != held[field] {
            let text = ProjectWording.sent(field, draft[field])
            if text != held[field] { changes[field] = text }
        }
        return changes
    }

    /// Why a changed field cannot be sent. A text that was not touched is never judged, since
    /// the daemon already holds it.
    public func problem(_ field: ProjectField) -> String? {
        changes[field] == nil ? nil : ProjectWording.problem(field, draft[field])
    }

    public var canSave: Bool {
        out == nil && !changes.isEmpty && ProjectField.allCases.allSatisfy { problem($0) == nil }
    }

    // MARK: Events

    mutating func type(_ field: ProjectField, _ text: String) {
        // Before the first read there is nothing to edit, and no field is drawn.
        guard let record, record.fields.contains(field) else { return }
        draft[field] = text
        if ProjectWording.sent(field, text) == record.words[field] { clashes.remove(field) }
        if notice?.kind == .saved { notice = nil }
    }

    /// Puts back what the project holds.
    mutating func discard() {
        guard let record, out == nil else { return }
        draft = record.words
        clashes = []
        notice = nil
        unsure = [:]
        asked = nil
    }

    mutating func submit() -> (revision: Int, changes: [ProjectField: String])? {
        guard canSave, let record else { return nil }
        let changes = changes
        out = changes
        asked = nil
        notice = nil
        return (record.revision, changes)
    }

    /// Takes what came of a save, and says whether the project must be read again.
    mutating func settle(_ answer: ProjectCabinet.Written) -> Bool {
        guard let sent = out else { return false }
        out = nil
        switch answer {
        case .done(let fresh):
            // The daemon took this at the revision that was read, so no earlier save of this
            // form had landed, and none can any more.
            unsure = [:]

            // A read can pass this reply and show a later change. It has been taken with this
            // save in mind, so the older record is left out.
            if record.map({ $0.revision <= fresh.revision }) ?? true {
                hold(sent)
                merge(fresh, pending: sent.mapValues { [$0] })
            }
            notice = clashes.isEmpty ? Notice(kind: .saved, words: ProjectWording.savedWords) : clashNotice
            return false
        case .refused("conflict", _):
            // The conflict may be with this form's own earlier save, whose reply was lost.
            doubt(sent, ProjectWording.conflictWords)
            return true
        case .refused("unavailable", _):
            // The daemon says this of a write it may have made, when it was too busy to read
            // the project back.
            doubt(sent, ProjectWording.busyWords)
            return true
        case .refused(let code, let message):
            notice = Notice(kind: .refused, words: ProjectWording.updateRefusal(code: code, message: message))
        case .notSent:
            notice = Notice(kind: .refused, words: ProjectWording.notSentWords)
        case .lost:
            doubt(sent, ProjectWording.lostWords)
            return true
        }
        return false
    }

    /// Leaves a save's fate to the next read.
    private mutating func doubt(_ sent: [ProjectField: String], _ words: String) {
        for (field, text) in sent { unsure[field, default: []].insert(text) }
        asked = sent
        notice = Notice(kind: .unknown, words: words)
    }

    /// Takes a read of the project.
    mutating func adopt(_ fresh: ProjectRecord) {
        var pending = unsure
        let asked = asked
        unsure = [:]
        self.asked = nil

        // A field that holds what was sent was written by that save, so it is not someone
        // else's change. A save may still be out, when the read passed its reply.
        for (field, text) in out ?? [:] { pending[field, default: []].insert(text) }
        hold(Dictionary(uniqueKeysWithValues: pending.filter { $1.contains(fresh.words[$0]) }.map { ($0.key, fresh.words[$0.key]) }))
        merge(fresh, pending: pending)
        if let asked {
            if asked.allSatisfy({ fresh.words[$0] == $1 }) {
                notice = Notice(kind: .saved, words: ProjectWording.savedWords)
            } else if changes.isEmpty {
                // The person has since typed what the project holds, so nothing is left to say.
                notice = nil
            } else {
                notice = Notice(kind: .refused, words: ProjectWording.notHeldWords)
            }
        }
        if !clashes.isEmpty { notice = clashNotice }
    }

    private var clashNotice: Notice {
        Notice(kind: .refused, words: ProjectWording.clashWords(ProjectField.allCases.filter(clashes.contains)))
    }

    /// Notes that the daemon took these fields, before the record that shows it is merged.
    private mutating func hold(_ sent: [ProjectField: String]) {
        guard let record else { return }
        var words = record.words
        for (field, text) in sent {
            // A name typed with a space around it is the name that was sent.
            if ProjectWording.sent(field, draft[field]) == text { draft[field] = text }
            words[field] = text
            clashes.remove(field)
        }
        self.record = record.with(words)
    }

    /// Takes a fresh record: a field the person changed keeps what they typed, every other
    /// field takes what the project holds now. A text put back as it was while a `pending`
    /// save carried another is a change too, since the project may no longer hold it.
    /// A field the daemon does not keep, as after an older one took its place, has nothing to say.
    private mutating func merge(_ fresh: ProjectRecord, pending: [ProjectField: Set<String>]) {
        let base = record?.words
        for field in ProjectField.allCases {
            let isPutBack = pending[field].map { !$0.contains(ProjectWording.sent(field, draft[field])) } ?? false
            let isTouched = isPutBack || (base.map { draft[field] != $0[field] } ?? false)
            guard isTouched, fresh.fields.contains(field), draft[field] != fresh.words[field] else {
                draft[field] = fresh.words[field]
                clashes.remove(field)
                continue
            }
            // The space around a name is not sent, so it is no edit of its own.
            if ProjectWording.sent(field, draft[field]) == fresh.words[field] {
                clashes.remove(field)
            } else if base?[field] != fresh.words[field] {
                clashes.insert(field)
            }
        }
        record = fresh
    }
}
