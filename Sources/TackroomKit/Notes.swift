import Foundation

/// The user's own notes on skills, in `~/.tackroom/notes.json`: a line or
/// two pencilled beside a skill, for nobody but the user. Like tags, a note
/// lives outside the store's git history and never touches a skill's files.
///
/// Every change re-reads the file under a lock and changes only its own key,
/// so two windows, a rename running in the background, or another process
/// never write each other's notes back. A file that can't be read is never
/// replaced: changes fail until it reads again.
public struct SkillNotes: Sendable, Equatable {
    public struct Note: Codable, Sendable, Equatable {
        public var text: String
        /// When it was last written.
        public var date: Date
        public init(text: String, date: Date) { self.text = text; self.date = date }
    }

    /// Long enough for a few lines in the margin; anything longer belongs in a document.
    public static let maxLength = 280

    public var url: URL
    public private(set) var notes: [String: Note] = [:]

    /// Reads what can be read; an unreadable file shows no notes (and stays as it is).
    public init(url: URL = Paths.home.appendingPathComponent(".tackroom/notes.json")) {
        self.url = url
        notes = (try? Self.load(url)) ?? [:]
    }

    public static func == (a: SkillNotes, b: SkillNotes) -> Bool { a.url == b.url && a.notes == b.notes }

    public func note(of skill: String) -> Note? { notes[skill] }

    /// Writes the note (trimmed, at most `maxLength` characters, or as long as
    /// the note already was); empty text rubs it out. With `expecting`, the
    /// text the editor started from: if the note was changed elsewhere in the
    /// meantime, the newer note is kept and this text is added below it, so an
    /// old draft never overwrites a newer note and nothing typed is lost.
    public mutating func set(_ raw: String, for skill: String, expecting: String?? = .none, now: Date = Date()) throws {
        do {
            try edit { notes in
                if case .some(let original) = expecting, let newer = notes[skill]?.text, newer != original {
                    let added = Self.clean(raw, limit: Int.max)
                    if !added.isEmpty, added != newer { notes[skill] = Note(text: newer + "\n\n" + added, date: now) }
                    return
                }
                // As long as the note was when writing began, even if it was rubbed out meanwhile.
                let started: String? = if case .some(let original) = expecting { original } else { nil }
                let text = Self.clean(raw, limit: max(Self.limit(for: notes[skill]?.text), Self.limit(for: started)))
                if text.isEmpty {
                    notes[skill] = nil
                } else if notes[skill]?.text != text {
                    notes[skill] = Note(text: text, date: now)
                }
            }
        } catch is DecodingError {
            throw NotesError.unreadable(url.path)
        }
    }

    /// Moves a note to the skill's new name. If the new name already has a
    /// different note (left by a skill removed earlier), both are kept, the
    /// older first, so nothing is lost. An unreadable file is left alone:
    /// a rename never fails over a note.
    mutating func renameSkill(_ old: String, to new: String) throws {
        guard old != new else { return }
        do {
            try edit { notes in
                guard let moved = notes.removeValue(forKey: old) else { return }
                if let there = notes[new], there.text != moved.text {
                    let (first, second) = there.date <= moved.date ? (there, moved) : (moved, there)
                    notes[new] = Note(text: first.text + "\n\n" + second.text, date: max(there.date, moved.date))
                } else {
                    notes[new] = moved
                }
            }
        } catch {
            // Unreadable, locked away or full disk: the note stays under the
            // old name, untouched, and the rename itself goes on.
            return
        }
    }

    /// Trims the ends, folds runs of blank lines into one, and cuts at `limit`.
    public static func clean(_ raw: String, limit: Int = maxLength) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return String(text.prefix(limit))
    }

    /// How long a note may be: `maxLength`, or longer if it already is (two
    /// notes joined by a rename), so opening and saving it never cuts it.
    public static func limit(for existing: String?) -> Int { max(maxLength, existing?.count ?? 0) }

    private mutating func edit(_ change: (inout [String: Note]) throws -> Void) throws {
        let url = url
        // A bounded wait: a stuck process holding the lock must not freeze the window.
        notes = try FileLock.withFile(at: url.appendingPathExtension("lock"), followSymlinks: false,
                                      wait: .bounded(.seconds(2), onTimeout: NotesError.busy)) {
            let fresh = try Self.load(url) ?? [:]
            var updated = fresh
            try change(&updated)
            if updated != fresh { try Self.save(updated, to: url) }
            return updated
        }
    }

    /// nil when there is no file yet; throws when there is one that can't be read.
    private static func load(_ url: URL) throws -> [String: Note]? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        return try decoder.decode([String: Note].self, from: data)
    }

    private static func save(_ notes: [String: Note], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(notes).write(to: url, options: .atomic)
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

public enum NotesError: LocalizedError, Equatable {
    case unreadable(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path): L("無法讀取備註檔，為免覆蓋已保留原檔：\(Paths.abbreviate(path))")
        case .busy: L("備註檔正由另一個 Tackroom 視窗或程式使用中。")
        }
    }
}
