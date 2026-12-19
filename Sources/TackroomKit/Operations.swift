import Foundation
import Darwin

public struct Operations: Sendable {
    public var store: Store
    public var adapters: [HarnessAdapter]
    public var actor: String
    /// Only update flows in the app can run the user's saved adaptation rules.
    public var permitsReadaptation = false
    public var variantMergeAssistant: SkillAssistant?
    /// Where renamed member copies wait for confirmation. Tests keep them in their own folder.
    var memberParent = FileManager.default.temporaryDirectory
    let home: URL
    let mcp: MCPEditor
    var projectList: ProjectList {
        ProjectList(url: home.appendingPathComponent("Library/Application Support/Tackroom/projects.json"))
    }
    /// Moves a path to the Trash. Tests swap in a folder of their own.
    public var trash: @Sendable (URL) throws -> Void

    public init(store: Store = Store(), adapters: [HarnessAdapter] = AdapterConfig.load(), actor: String = "gui", home: URL = Paths.home,
                trash: @escaping @Sendable (URL) throws -> Void = Operations.defaultTrash) {
        self.init(store: store, adapters: adapters, actor: actor, home: home, trash: trash, mcpSecrets: nil)
    }

    init(store: Store, adapters: [HarnessAdapter], actor: String = "gui", home: URL,
         trash: @escaping @Sendable (URL) throws -> Void = Operations.defaultTrash,
         mcpSecrets: (any SecretStore)?, claudeMCP: (any ClaudeMCPCLI)? = nil,
         makeSecretStore: (URL, Bool) -> any SecretStore = { KeychainSecretStore(home: $0, isolated: $1) }) {
        self.store = store
        self.adapters = adapters
        self.actor = actor
        self.home = home
        // macOS 的 Foundation 暫存目錄可能忽略 TMPDIR。驗收副本由同一次 cleanup 回收。
        if let verify = ProcessInfo.processInfo.environment["TACKROOM_VERIFY_DIR"],
           URL(fileURLWithPath: verify).appendingPathComponent("home").standardizedFileURL.path == home.standardizedFileURL.path,
           Paths.isIsolatedStandInHome(home) {
            memberParent = home
        }
        self.trash = trash
        mcp = MCPEditor(home: home, secrets: mcpSecrets ?? makeSecretStore(home, Paths.isStandInHome(home)), claude: claudeMCP ?? LocalClaudeMCPCLI(home: home))
    }

    /// The system Trash; with a stand-in home (`TACKROOM_HOME`), that home's `.Trash`
    /// instead, so trying things out never fills the real Trash.
    public static let defaultTrash: @Sendable (URL) throws -> Void = { url in
        if let home = Paths.standInHome() {
            let dir = home.appendingPathComponent(".Trash")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: dir.appendingPathComponent(url.lastPathComponent + "-" + UUID().uuidString.prefix(6)))
        } else {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    var writable: [HarnessAdapter] { globalTargets.filter { $0.writeDir != nil } }

    func writeDir(_ adapter: HarnessAdapter) -> String? { adapter.writeDir.map(Paths.expand) }

    func linkPath(_ adapter: HarnessAdapter, _ name: String) -> String? {
        writeDir(adapter).map { ($0 as NSString).appendingPathComponent(SkillName.folder(name)) }
    }

    // DSH 的單檔保留原件。只讀取資料夾的 agent 共用一個含 SKILL.md 捷徑的入口。
    func flatDocumentTarget(name: String, entry: LockEntry) -> String {
        entry.linkedPath ?? "../../skills/" + SkillName.folder(name)
    }

    func flatFolderStep(name: String, entry: LockEntry) -> Step {
        .ensureFlatDocument(folder: store.flatFolder(name), target: flatDocumentTarget(name: name, entry: entry))
    }

    func removeFlatDocument(name: String, entry: LockEntry) -> [Step] {
        let path = store.flatFolder(name) + "/SKILL.md"
        let expected = flatDocumentTarget(name: name, entry: entry)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == expected else { return [] }
        return [.unlinkMatching(path: path, link: expected)]
    }

    func needsFolder(_ adapter: HarnessAdapter, link: String, flat: Bool) -> Bool {
        flat && !(adapter.acceptsFlatMarkdown && link.hasSuffix(".md"))
    }

    func isRegularFile(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    /// 僅管理根目錄內的實際入口；經由中途的資料夾捷徑讀到的技能仍可列在清單。
    func relativeEntry(_ path: String, root: String) -> String? {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let relative = String(path.dropFirst(prefix.count))
        let parts = relative.components(separatedBy: "/")
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        var parent = root
        for part in parts.dropLast() {
            parent = (parent as NSString).appendingPathComponent(part)
            if isSymlink(parent) { return nil }
        }
        return relative
    }

    /// 舊版沒有保存入口名稱；仍啟用的捷徑可從實際目的地辨認。
    func entryPaths(_ adapter: HarnessAdapter, name: String, entry: LockEntry, discoverExisting: Bool = true) -> [String] {
        guard let root = writeDir(adapter) else { return [] }
        let target = store.location(of: name, entry: entry, harness: adapter.id)
        let folders: [String]
        if let saved = entry.entryFolders?[adapter.id] {
            guard saved.allSatisfy({ relativeEntry(root + "/" + $0, root: root) == $0 }) else { return [] }
            folders = saved
        } else if discoverExisting {
            let fm = FileManager.default
            let live = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted().filter { folder in
                let p = (root as NSString).appendingPathComponent(folder)
                return !folder.hasPrefix(".") && isSymlink(p) && store.isManagedLink(p, name: name, source: target)
            }
            folders = live.isEmpty ? [SkillName.folder(name)] : live
        } else {
            folders = [SkillName.folder(name)]
        }
        return folders.map { (root as NSString).appendingPathComponent($0) }
    }

    func rememberPaths(_ paths: [String], agent: String, name: String, entry: inout LockEntry) {
        guard let adapter = globalTargets.first(where: { $0.id == agent }), let root = writeDir(adapter) else { return }
        let names = Array(Set(paths.compactMap { relativeEntry($0, root: root) })).sorted()
        var map = entry.entryFolders ?? [:]
        map[agent] = names == [name] || names.isEmpty ? nil : names
        entry.entryFolders = map.isEmpty ? nil : map
    }

    func short(_ path: String) -> String { Paths.abbreviate(path) }

    /// A single-file `<name>.md` skill in the agent's own folder (DSH reads those too).
    func hasFlatCopy(_ adapter: HarnessAdapter, name: String) -> Bool {
        guard adapter.acceptsFlatMarkdown, let dir = writeDir(adapter) else { return false }
        return FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(SkillName.folder(name) + ".md"))
    }

    /// Same-name copies in the agent's other global folders, which it still
    /// reads whatever Tackroom does with its own folder.
    func otherCopies(_ adapter: HarnessAdapter, name: String, entry: LockEntry?, removingAll: Bool) -> [(path: String, rank: Int)] {
        guard let own = writeDir(adapter) else { return [] }
        let fm = FileManager.default
        return adapter.globalRoots.filter { $0.role != .builtin && !$0.path.contains("*") }.compactMap { root in
            let dir = Paths.expand(root.path)
            guard (Paths.realpath(dir) ?? dir) != (Paths.realpath(own) ?? own) else { return nil }
            if dir == SharedSkills.path(in: home), let entry, entry.harnesses.contains(SharedSkills.id),
               let shared = sharedTarget {
                let paths = entryPaths(shared, name: name, entry: entry, discoverExisting: false)
                let source = store.location(of: name, entry: entry, harness: shared.id)
                if let live = paths.first(where: { fm.fileExists(atPath: $0) && store.isManagedLink($0, name: name, source: source) }) {
                    return removingAll ? nil : (live, root.rank)
                }
            }
            var names = [SkillName.folder(name)]
            if adapter.acceptsFlatMarkdown { names.append(SkillName.folder(name) + ".md") }
            let hit = names.map { (dir as NSString).appendingPathComponent($0) }.first { fm.fileExists(atPath: $0) }
            return hit.map { ($0, root.rank) }
        }
    }

    /// Other agents that also read the folder this agent's links go into
    /// (Cursor and OpenCode read ~/.claude/skills, for example).
    func sharedReaders(of adapter: HarnessAdapter, besides chosen: [String] = []) -> [String] {
        guard let dir = writeDir(adapter) else { return [] }
        let real = Paths.realpath(dir) ?? dir
        return adapters.filter { other in
            other.id != adapter.id && !chosen.contains(other.id) && other.globalRoots.contains { root in
                let path = Paths.expand(root.path)
                return root.role != .builtin && (Paths.realpath(path) ?? path) == real
            }
        }.map(\.shortName)
    }

    /// What the agent reads after the switch, when another copy is involved.
    func otherCopyLines(_ adapter: HarnessAdapter, name: String, on: Bool,
                        entry: LockEntry? = nil, removingAll: Bool = false) -> [PreviewLine] {
        let ownRank = adapter.globalRoots.first { Paths.expand($0.path) == writeDir(adapter) }?.rank ?? 0
        return otherCopies(adapter, name: name, entry: entry, removingAll: removingAll).compactMap { other in
            let at = short(other.path)
            if adapter.id == DefaultAdapters.opencode.id {
                return PreviewLine(kind: .warning, text: L("同名副本由 OpenCode 啟動時擇一載入") + " · " + at)
            }
            switch (adapter.sameName, on) {
            case (.listsAll, false): return PreviewLine(kind: .warning, text: L("關閉後 \(adapter.shortName) 仍會讀取 \(at)"))
            case (.listsAll, true): return PreviewLine(kind: .warning, text: L("\(adapter.shortName) 也會讀取 \(at)，兩份將同時載入"))
            case (.lowestRankWins, false): return PreviewLine(kind: .warning, text: L("關閉後 \(adapter.shortName) 會改用 \(at)"))
            case (.lowestRankWins, true):
                return other.rank < ownRank
                    ? PreviewLine(kind: .warning, text: L("\(adapter.shortName) 仍會優先使用 \(at)")) : nil
            }
        }
    }
}
