import Foundation

// MARK: - 建立新 skill (E6)

/// A skill written in Tackroom: a name, what it is for, and its instructions.
public enum NewSkill {
    /// What every agent accepts: lowercase letters, digits and single hyphens,
    /// up to 64 characters (the Agent Skills naming rule).
    public static func nameProblem(_ name: String, taken: Set<String> = []) -> String? {
        if name.isEmpty { return L("請輸入名稱。") }
        if name.count > 64 { return L("名稱最多 64 個字元。") }
        let allowed = name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        if !allowed || name.hasPrefix("-") || name.hasSuffix("-") || name.contains("--") {
            return L("名稱只能用小寫英文字母、數字和單一的連字號（-），例如 meeting-notes。")
        }
        if taken.contains(name) { return L("已有名為「\(name)」的 skill。") }
        return nil
    }

    public static func descriptionProblem(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return L("請填寫用途：說明功能與使用時機。") }
        if t.count > 1024 { return L("用途最多 1,024 個字元。") }
        return nil
    }

    /// Instructions to start from.
    public static func starterBody(name: String, description: String) -> String {
        let title = name.isEmpty ? L("新 skill") : name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        let when = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return "# \(title)\n\n## " + L("什麼時候使用") + "\n" + when + "\n\n## " + L("步驟") + "\n1. \n2. \n3. \n\n## "
            + L("注意事項") + "\n- \n"
    }

    /// The whole SKILL.md: front matter with the name and description (quoted,
    /// so any punctuation is safe), then the instructions.
    public static func document(name: String, description: String, body: String) -> String {
        let one = description.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        let quoted = "\"" + one.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        var text = "---\nname: \(name)\ndescription: \(quoted)\n---\n\n" + body.trimmingCharacters(in: .newlines)
        if !text.hasSuffix("\n") { text += "\n" }
        return text
    }

    /// Writes the skill into a new temporary folder and reads it back the way
    /// an install would, so it goes through the same checks and plan.
    public static func stage(name: String, document: String, parent: URL = FileManager.default.temporaryDirectory) throws -> FoundSkill {
        let folder = parent.appendingPathComponent("tackroom-new-" + UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try document.write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        guard let found = SkillFinder.find(in: folder.path).first, found.name == name else {
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
            throw TackroomError.invalid(L("SKILL.md 開頭的名稱或說明格式不正確。"))
        }
        return found
    }

    /// Where created skills say they came from.
    public static let source = "created"
}

// MARK: - 分享一組 skill (E5)

/// Where one skill to install comes from.
public struct SkillOrigin: Sendable, Hashable {
    public var source: String
    public var commit: String?
    public init(source: String, commit: String?) { self.source = source; self.commit = commit }
}

extension SkillSet {
    /// Downloads every repo the list names and finds each skill in it. Skills
    /// that can't be found are returned as notes; so is a version that moved on
    /// since the friend's.
    public func fetch(using download: (String) throws -> (folder: URL, source: String, commit: String) = SkillFinder.fetchGitHub)
        -> (found: [FoundSkill], origins: [String: SkillOrigin], notes: [String]) {
        var found: [FoundSkill] = []
        var origins: [String: SkillOrigin] = [:]
        var notes: [String] = []
        for repo in repos {
            let wanted = skills.filter { $0.source == repo }
            guard let fetched = try? download(repo) else {
                notes.append(L("無法下載 \(String(repo.dropFirst("github:".count)))：\(wanted.map(\.name).joined(separator: L("、")))"))
                continue
            }
            let root = Paths.realpath(fetched.folder.path) ?? fetched.folder.path
            lazy var inRepo = SkillFinder.find(in: fetched.folder.path)
            for item in wanted {
                let repoName = String(repo.dropFirst("github:".count))
                // The recorded folder first, read directly (it may be deeper or hidden).
                var skill: FoundSkill?
                if let rel = item.path {
                    let folder = fetched.folder.appendingPathComponent(rel).path
                    if let real = Paths.realpath(folder), real == root || real.hasPrefix(root + "/"),
                       var found = SkillFinder.find(in: folder).first(where: { $0.path == folder && $0.name == item.name }) {
                        found.pathInSource = rel
                        skill = found
                    }
                } else {
                    skill = inRepo.first { $0.pathInSource == nil && $0.name == item.name }
                }
                // Moved: only when exactly one skill of that name is found, and say where.
                if skill == nil {
                    let same = inRepo.filter { $0.name == item.name }
                    if same.count == 1 {
                        skill = same[0]
                        notes.append(L("\(item.name) 在 \(repoName) 裡換了位置：\(same[0].pathInSource ?? "/")"))
                    } else if same.count > 1 {
                        notes.append(L("\(item.name) 在 \(repoName) 裡有 \(same.count) 個同名的，原本的位置已不在；請對方重新匯出清單。"))
                        continue
                    }
                }
                guard let skill else {
                    notes.append(L("\(item.name) 已不在 \(repoName) 裡"))
                    continue
                }
                found.append(skill)
                origins[skill.path] = SkillOrigin(source: fetched.source, commit: fetched.commit)
                if let theirs = item.commit, !fetched.commit.hasPrefix(theirs), !theirs.hasPrefix(fetched.commit) {
                    notes.append(L("\(item.name)：對方使用 \(theirs) 版，此處將安裝最新的 \(fetched.commit) 版"))
                }
            }
        }
        return (found, origins, notes)
    }
}

/// A small file listing skills by where they come from, to hand to a friend.
/// It holds no skill files: whoever opens it downloads each one and sees a
/// preview first. Kept simple so syncing between Macs can use it later.
public struct SkillSet: Codable, Sendable, Hashable {
    public struct Item: Codable, Sendable, Hashable {
        public var name: String
        /// `github:owner/repo`.
        public var source: String
        /// Folder inside the repo, if not the top.
        public var path: String?
        /// The version the sender had (short commit), for the preview.
        public var commit: String?

        public init(name: String, source: String, path: String?, commit: String?) {
            self.name = name; self.source = source; self.path = path; self.commit = commit
        }
    }

    public var format = "tackroom-skill-set"
    public var version = 1
    public var name: String
    public var skills: [Item]

    public static let fileExtension = "tackroomset"

    public init(name: String, skills: [Item]) {
        self.name = name
        self.skills = skills
    }

    /// From managed skills: the ones that come from GitHub go in; the rest
    /// (your own, a folder on this Mac) can't be fetched by someone else and
    /// are returned apart.
    /// `entries`: each skill with the record of the copy being shared (the
    /// one the page shows, global or a project's), not looked up by name.
    public static func make(name: String, entries: [(name: String, entry: LockEntry?)]) -> (set: SkillSet, left: [String]) {
        var items: [Item] = []
        var left: [String] = []
        for (n, entry) in entries {
            guard let entry, entry.source.hasPrefix("github:") else { left.append(n); continue }
            items.append(Item(name: entry.upstreamName ?? n, source: entry.source, path: entry.path, commit: entry.commit))
        }
        return (SkillSet(name: name, skills: items), left)
    }

    /// Most skills one list may hold (reading refuses more).
    public static let limit = 200

    public func encoded() throws -> Data {
        guard skills.count <= Self.limit else {
            throw TackroomError.invalid(L("一份清單最多 \(Self.limit) 個 skill，請分成幾份匯出。"))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Reads a set file, refusing anything that isn't one or that names
    /// something other than a GitHub repo.
    public static func read(_ data: Data) throws -> SkillSet {
        let bad = TackroomError.invalid(L("這不是 Tackroom 的 skill 清單檔。"))
        guard data.count < 1_000_000, let set = try? JSONDecoder().decode(SkillSet.self, from: data),
              set.format == "tackroom-skill-set", set.version == 1, set.skills.count <= limit else { throw bad }
        for item in set.skills {
            guard SkillName.isSafe(item.name), item.source.hasPrefix("github:"),
                  item.path.map({ !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }) ?? true else { throw bad }
        }
        return set
    }

    /// Repos to download, each once.
    public var repos: [String] {
        skills.map(\.source).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

// MARK: - 指令文件保持一致 (E7)

/// One global instruction file is the main one; the others chosen follow it.
/// Off until set. Kept in `~/.tackroom/docsync.json`, outside the store.
public struct DocSync: Codable, Sendable, Hashable {
    public var primary: String
    public var followers: [String]

    public init(primary: String, followers: [String]) {
        self.primary = primary
        self.followers = followers
    }

    public static var defaultURL: URL { Paths.home.appendingPathComponent(".tackroom/docsync.json") }

    /// Only the global instruction files Tackroom knows may take part.
    public var isValid: Bool {
        let allowed = Set(AgentDocs.globalFiles)
        return allowed.contains(primary) && followers.allSatisfy(allowed.contains)
    }

    public static func load(from url: URL = defaultURL) -> DocSync? {
        guard let data = try? Data(contentsOf: url), let sync = try? JSONDecoder().decode(DocSync.self, from: data),
              sync.isValid else { return nil }
        return sync
    }

    /// Saves the choice; nil turns it off.
    public static func save(_ sync: DocSync?, to url: URL = defaultURL) throws {
        guard let sync else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        guard sync.isValid else { throw TackroomError.invalid(L("只能選 agent 的全域指令文件。")) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(sync).write(to: url, options: .atomic)
    }

    /// A file's text; nil when it does not exist. Throws when it exists but
    /// can't be read as text, so it is never mistaken for missing or empty.
    /// `~/…` under `home` (tests pass their own folder, never the real one).
    static func expand(_ path: String, home: URL) -> String {
        if path == "~" { return home.path }
        return path.hasPrefix("~/") ? home.appendingPathComponent(String(path.dropFirst(2))).path : path
    }

    static func text(_ path: String, home: URL = Paths.home) throws -> String? {
        let full = expand(path, home: home)
        guard FileManager.default.fileExists(atPath: full) else { return nil }
        do { return try String(contentsOfFile: full, encoding: .utf8) }
        catch { throw TackroomError.invalid(L("無法讀取 \(Paths.abbreviate(full))（不是 UTF-8 文字或沒有權限）。")) }
    }

    /// Followers whose text differs from the main file's (a missing one counts,
    /// when the folder it goes in exists). nil: they can't be compared (the
    /// main file is missing or unreadable, or a follower is unreadable).
    public func outOfStep(home: URL = Paths.home) -> [String]? {
        do {
            guard let main = try Self.text(primary, home: home) else { return nil }
            var out: [String] = []
            for path in followers {
                let full = Self.expand(path, home: home)
                guard FileManager.default.fileExists(atPath: (full as NSString).deletingLastPathComponent) else { continue }
                if try Self.text(path, home: home) != main { out.append(path) }
            }
            return out
        } catch {
            return nil
        }
    }
}

extension Operations {
    /// Copies the main instruction file's text over each follower that
    /// differs. Every file is checked again before anything is written; each
    /// is its own History entry, undone on its own (a file made here is
    /// taken away again).
    public func planSyncDocs(_ sync: DocSync, home: URL = Paths.home) -> Plan {
        let title = L("依 \((sync.primary as NSString).lastPathComponent) 同步指令文件")
        func blocked(_ why: String) -> Plan {
            Plan(title: title, op: .setting(name: ""), actor: actor, preview: [], steps: [], blocker: why)
        }
        guard sync.isValid else { return blocked(L("只能選 agent 的全域指令文件。")) }
        let mainPath = DocSync.expand(sync.primary, home: home)
        let followers = sync.followers.map { DocSync.expand($0, home: home) }
        var targets: [String: String] = [:]
        for path in [mainPath] + followers {
            let file = path as NSString
            let target = Paths.realpath(path) ?? Paths.realpath(file.deletingLastPathComponent).map {
                ($0 as NSString).appendingPathComponent(file.lastPathComponent)
            } ?? path
            if let previous = targets.updateValue(path, forKey: target) {
                return blocked(L("同步清單中的 \(short(previous)) 和 \(short(path)) 指向同一份文件。請移除重複的選項。"))
            }
        }
        let main: String
        do {
            guard let text = try DocSync.text(mainPath, home: home) else { return blocked(L("找不到主要文件 \(short(mainPath))。")) }
            main = text
        } catch { return blocked(error.localizedDescription) }
        var checks: [Step] = [.verifyText(path: mainPath, text: main)]
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        for full in followers {
            guard FileManager.default.fileExists(atPath: (full as NSString).deletingLastPathComponent) else { continue }
            // A link that leads nowhere: not missing, not ours to replace.
            if !FileManager.default.fileExists(atPath: full), (try? FileManager.default.destinationOfSymbolicLink(atPath: full)) != nil {
                return blocked(L("\(short(full)) 是指向不存在位置的捷徑，請先處理它。"))
            }
            let old: String?
            do { old = try DocSync.text(full, home: home) } catch { return blocked(error.localizedDescription) }
            guard old != main else { continue }
            let name = (full as NSString).lastPathComponent
            checks.append(.verifyText(path: full, text: old))
            // A note of its own, so each entry is in History even when the
            // "before" text matches an earlier one.
            let note = store.root.appendingPathComponent("docsync/\(UUID().uuidString.prefix(8).lowercased()).txt").path
            steps += [.verifyText(path: mainPath, text: main), .verifyText(path: full, text: old),
                      .writeFile(path: store.root.appendingPathComponent(AgentDocs.backupPath(for: full)).path, contents: old ?? AgentDocs.absent),
                      .writeFile(path: note, contents: full + "\n"),
                      .replaceText(path: full, expected: old, main: mainPath, mainText: main, text: main),
                      .commitAs(title: L("讓 \(short(full)) 跟上 \(short(mainPath))"), op: .editDoc(path: full, project: nil))]
            let lines = old.map { $0.components(separatedBy: "\n").count } ?? 0
            preview.append(PreviewLine(kind: old == nil ? .add : .change,
                                       text: old == nil ? L("建立 \(short(full))") : L("以主要文件取代 \(name) 目前的 \(lines) 行（可在紀錄裡復原）")))
        }
        return Plan(title: title, op: .setting(name: ""), actor: actor, preview: preview, steps: checks + steps,
                    blocker: steps.isEmpty ? L("其他文件已與主要文件一致。") : nil)
    }
}
