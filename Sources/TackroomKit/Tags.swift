import Foundation

public struct TagBatchReceipt: Equatable, Sendable {
    public struct Assignment: Equatable, Sendable {
        public let skill: String
        public let tag: String
    }

    public fileprivate(set) var assignments: [Assignment] = []
    public fileprivate(set) var createdTags: [String] = []
}

/// The user's tags, in `~/.tackroom/tags.json`, outside the store's git history.
/// Any skill can carry any number of tags, managed by Tackroom or not: tagging
/// only organises the list and never touches a skill's files.
public struct TagBook: Sendable, Equatable {
    public struct Tag: Codable, Sendable, Equatable {
        public var name: String
        /// A palette key: blue, purple, green, orange, red, pink, teal, gray.
        public var color: String
        public init(name: String, color: String) { self.name = name; self.color = color }
    }

    public static let palette = ["blue", "purple", "green", "orange", "red", "pink", "teal", "gray"]
    /// The tags a new book starts with (the round-9 mockup's four).
    public static let starters: [Tag] = [
        Tag(name: L("自動化"), color: "blue"), Tag(name: L("寫作與文件"), color: "purple"),
        Tag(name: L("前端與設計"), color: "green"), Tag(name: L("開發工具"), color: "orange"),
    ]

    public var url: URL
    public private(set) var tags: [Tag] = TagBook.starters
    /// Skill name → its tag names, in the order they were added.
    public private(set) var skills: [String: [String]] = [:]

    /// Lockfile tags were moved over already (done once, so removals stick).
    public private(set) var migrated = false
    /// Stored with the edit so an interrupted approval can be reconciled.
    private(set) var lastApproval: UUID?

    private struct File: Codable {
        var tags: [Tag]
        var skills: [String: [String]]
        var migrated: Bool?
        var lastApproval: UUID?
    }

    public init(url: URL = Paths.home.appendingPathComponent(".tackroom/tags.json")) {
        self.url = url
        if let file = try? Self.load(url) { apply(file) }
    }

    private static func load(_ url: URL) throws -> File? {
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private mutating func apply(_ file: File) {
        tags = file.tags
        skills = file.skills
        migrated = file.migrated ?? false
        lastApproval = file.lastApproval
    }

    public static func == (a: TagBook, b: TagBook) -> Bool { a.tags == b.tags && a.skills == b.skills && a.migrated == b.migrated }

    public func tags(of skill: String) -> [String] { skills[skill] ?? [] }
    public func tag(named name: String) -> Tag? { tags.first { $0.name == name } }
    public func count(of tag: String) -> Int { skills.values.filter { $0.contains(tag) }.count }
    public func skills(tagged tag: String) -> Set<String> { Set(skills.filter { $0.value.contains(tag) }.keys) }

    /// Tags written in the lockfile by older versions; read once, kept here from then on.
    public mutating func adoptLegacy(_ legacy: [String: [String]]) throws {
        try edit { book in
            guard !book.migrated else { return }
            // Nothing to move: don't create a tags.json just for the flag.
            guard legacy.values.contains(where: { !$0.isEmpty }) else { return }
            for (skill, names) in legacy.sorted(by: { $0.key < $1.key }) where book.skills[skill] == nil && !names.isEmpty {
                for name in names { book.addTag(name) }
                book.skills[skill] = names
            }
            book.migrated = true
        }
        if legacy.values.allSatisfy(\.isEmpty) { migrated = true }
    }

    // MARK: Tag list

    /// Adds a tag (trimmed); returns its final name. An existing name is reused.
    @discardableResult
    public mutating func create(_ raw: String, color: String? = nil, assigningTo names: [String] = [],
                                validating: () throws -> Void = {}) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw TagError.emptyName }
        try edit { book in
            try validating()
            book.addTag(name, color: color)
            book.changeAssignment(name, on: true, for: names)
        }
        return name
    }

    public mutating func rename(_ old: String, to raw: String) throws {
        let new = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { throw TagError.emptyName }
        try edit { book in
            guard new != old else { return }
            guard book.tag(named: new) == nil else { throw TagError.exists(new) }
            guard let i = book.tags.firstIndex(where: { $0.name == old }) else { return }
            book.tags[i].name = new
            for (skill, names) in book.skills { book.skills[skill] = names.map { $0 == old ? new : $0 } }
        }
    }

    public mutating func recolor(_ name: String, to color: String) throws {
        try edit { book in
            guard let i = book.tags.firstIndex(where: { $0.name == name }) else { return }
            book.tags[i].color = color
        }
    }

    /// Removes the tag from the list and from every skill.
    public mutating func delete(_ name: String) throws {
        try edit { book in
            book.tags.removeAll { $0.name == name }
            for (skill, names) in book.skills {
                let left = names.filter { $0 != name }
                book.skills[skill] = left.isEmpty ? nil : left
            }
        }
    }

    // MARK: Tagging

    mutating func renameSkill(_ old: String, to new: String) throws {
        try edit { book in
            guard let names = book.skills.removeValue(forKey: old) else { return }
            book.skills[new] = names + (book.skills[new] ?? []).filter { !names.contains($0) }
        }
    }

    mutating func set(_ tagName: String, on: Bool, for names: [String], approval: UUID,
                      validating: (TagBook) throws -> Void = { _ in }) throws {
        try edit { book in
            try validating(book)
            if on { book.addTag(tagName) }
            book.changeAssignment(tagName, on: on, for: names)
            book.lastApproval = approval
        }
    }

    func verify(_ change: ProposalTagEdit) throws {
        guard tags(of: change.name) == change.before,
              (tag(named: change.tag) == nil) == change.createsTag,
              !change.removesTag || skills(tagged: change.tag).isSubset(of: [change.name]) else {
            throw TackroomError.conflict(L("標籤在預覽後有變化，請重新檢視。"))
        }
    }

    mutating func apply(_ change: ProposalTagEdit, replay: Bool) throws {
        try edit { book in
            if replay, book.tags(of: change.name) == change.after,
               (book.tag(named: change.tag) == nil) == change.removesTag { return }
            try book.project(change)
        }
    }

    /// Apply an edit in memory, for previews of edits that depend on each other.
    mutating func project(_ change: ProposalTagEdit) throws {
        try verify(change)
        if change.createsTag { addTag(change.tag) }
        skills[change.name] = change.after.isEmpty ? nil : change.after
        if change.removesTag { tags.removeAll { $0.name == change.tag } }
    }

    /// Adds or removes one tag on several skills at once.
    public mutating func set(_ tagName: String, on: Bool, for names: [String]) throws {
        try edit { book in
            guard !on || book.tag(named: tagName) != nil else { return }
            book.changeAssignment(tagName, on: on, for: names)
        }
    }

    /// Reloads under the tag lock. A skill classified since the preview is left alone.
    public mutating func apply(_ suggestions: [AutoTagger.Suggestion]) throws -> TagBatchReceipt {
        var receipt = TagBatchReceipt()
        try edit { book in
            for suggestion in suggestions where book.tags(of: suggestion.skill).isEmpty {
                if book.tag(named: suggestion.tag) == nil {
                    // A preview for an existing tag did not authorize recreating it.
                    guard suggestion.createsTag else { continue }
                    let preferred = suggestion.preferredColor.flatMap { color in
                        Self.palette.contains(color) && !book.tags.contains(where: { $0.color == color }) ? color : nil
                    }
                    book.addTag(suggestion.tag, color: preferred)
                    receipt.createdTags.append(suggestion.tag)
                }
                book.changeAssignment(suggestion.tag, on: true, for: [suggestion.skill])
                receipt.assignments.append(.init(skill: suggestion.skill, tag: suggestion.tag))
            }
        }
        return receipt
    }

    public mutating func undo(_ receipt: TagBatchReceipt) throws {
        try edit { book in
            for assignment in receipt.assignments where book.tags(of: assignment.skill).contains(assignment.tag) {
                book.changeAssignment(assignment.tag, on: false, for: [assignment.skill])
            }
            let unused = Set(receipt.createdTags).subtracting(book.skills.values.flatMap { $0 })
            book.tags.removeAll { unused.contains($0.name) }
        }
    }

    private mutating func changeAssignment(_ tagName: String, on: Bool, for names: [String]) {
        for skill in names {
            var list = skills[skill] ?? []
            list.removeAll { $0 == tagName }
            if on { list.append(tagName) }
            skills[skill] = list.isEmpty ? nil : list
        }
    }

    /// The first tag is the skill's main one: its icon and color show in the list.
    public mutating func makePrimary(_ tagName: String, for skill: String) throws {
        try edit { book in
            guard var list = book.skills[skill], list.contains(tagName), list.first != tagName else { return }
            list.removeAll { $0 == tagName }
            list.insert(tagName, at: 0)
            book.skills[skill] = list
        }
    }

    private mutating func addTag(_ name: String, color: String? = nil) {
        if tag(named: name) == nil { tags.append(Tag(name: name, color: color ?? nextColor())) }
    }

    private mutating func edit(_ change: (inout TagBook) throws -> Void) throws {
        try FileLock.withFile(at: url.appendingPathExtension("lock"), followSymlinks: false) {
            let fresh = TagBook(url: url, file: try Self.load(url))
            var updated = fresh
            try change(&updated)
            if updated != fresh || updated.lastApproval != fresh.lastApproval { try updated.save() }
            self = updated
        }
    }

    private init(url: URL, file: File?) {
        self.url = url
        if let file { apply(file) }
    }

    private func nextColor() -> String {
        let used = tags.map(\.color)
        return Self.palette.first { !used.contains($0) } ?? Self.palette[tags.count % Self.palette.count]
    }

    private func save() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(File(tags: tags, skills: skills, migrated: migrated, lastApproval: lastApproval))
            .write(to: url, options: .atomic)
    }
}

public enum TagError: LocalizedError, Equatable {
    case emptyName
    case exists(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: return L("標籤名稱不能是空的。")
        case .exists(let n): return L("已有名為「\(n)」的標籤。")
        }
    }
}
