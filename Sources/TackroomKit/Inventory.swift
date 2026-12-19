import Foundation

/// A project folder the user registered.
public struct Project: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var path: String
    /// Security-scoped bookmark, so the folder can be reopened after a relaunch.
    public var bookmark: Data?

    public init(id: UUID = UUID(), name: String, path: String, bookmark: Data? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.bookmark = bookmark
    }
}

/// What an agent does with one copy of a skill.
public enum LoadState: Sendable, Hashable {
    case loaded
    /// Codex: loaded, but other copies with the same name are loaded too.
    case runtimeCandidate
    case loadedDuplicate
    /// Another copy with the same name wins; this one is ignored.
    case shadowed(byEntry: String)
    /// DSH: a same-name stub with both switches off wins, so the skill is hidden.
    case hiddenByStub(stubEntry: String)
    /// This copy is such a stub.
    case disabledStub
    /// Turned off in the agent's own settings (`[[skills.config]]` for Codex).
    case disabledInConfig
    /// The agent cannot load it (for example a broken link).
    case notLoadable(String)

    public var isActive: Bool {
        switch self {
        case .loaded, .loadedDuplicate: return true
        default: return false
        }
    }
}

/// One copy of a skill as one agent sees it.
public struct Placement: Sendable, Hashable, Identifiable {
    public var id: String { harnessID + "|" + copy.entryPath }
    public var harnessID: String
    public var copy: SkillCopy
    public var root: SkillRoot
    public var rootPath: String
    public var state: LoadState
    /// The registered project this copy lives in (nil for global folders).
    public var projectID: UUID? = nil
    public var plugin: SkillPlugin?
    public var isHarnessOwned: Bool { root.role == .builtin || plugin != nil }
    public var declaredName: String {
        guard let plugin else { return copy.name }
        return String(copy.name.dropFirst(plugin.qualified("").count))
    }
    /// Claude loads plugin-qualified names. Codex can load both the personal
    /// and the plugin entry under the same unqualified name.
    var loadName: String { harnessID == DefaultAdapters.claudeCode.id ? copy.name : declaredName }
    /// Whether the agent's AI can pick this skill on its own. When false the
    /// skill only runs when you ask for it by name.
    public var modelCanUse: Bool {
        copy.modelInvocable && !(harnessID == DefaultAdapters.codex.id && copy.codexImplicitOff)
    }
    public var scope: RootScope { root.scope }
}

/// A folder an agent reads, and what Tackroom found there.
public struct RootReport: Sendable, Hashable, Identifiable {
    public var id: String { harnessID + "|" + path }
    public var harnessID: String
    public var root: SkillRoot
    public var path: String
    public var exists: Bool
    public var error: String?
    /// Set when this folder is the same folder as another root of the same agent
    /// (for example Antigravity's old path pointing at the new one).
    public var sameFolderAs: String?
    public var skillCount: Int
}

public struct HarnessResult: Sendable, Hashable, Identifiable {
    public var id: String { adapter.id }
    public var adapter: HarnessAdapter
    public var placements: [Placement]
    public var roots: [RootReport]

    public var activeCount: Int {
        let user = placements.filter { !$0.isHarnessOwned }
        return user.filter { $0.state.isActive }.count + Set(user.filter { $0.state == .runtimeCandidate }.map(\.copy.name)).count
    }
    public var isInstalled: Bool {
        if !adapter.markers.isEmpty { return adapter.isPresent }
        return roots.contains { $0.exists } || adapter.appPath.map { FileManager.default.fileExists(atPath: $0) } == true
    }
}

public enum Inventory {
    /// Reads every folder every agent uses, for the global scope or one project.
    public static func scan(adapters: [HarnessAdapter] = AdapterConfig.load(),
                            project: Project? = nil,
                            codexDisabled: Set<String> = CodexConfig.disabledSkillFiles(),
                            forReading: Bool = false) -> [HarnessResult] {
        FolderHashMemo.$current.withValue(FolderHashMemo.current ?? FolderHashMemo()) {
            scanOnce(adapters: adapters, project: project, codexDisabled: codexDisabled, forReading: forReading)
        }
    }

    private static func scanOnce(adapters: [HarnessAdapter], project: Project?, codexDisabled: Set<String>, forReading: Bool) -> [HarnessResult] {
        struct Job: Hashable {
            let path: String
            let flat: Bool
            let depth: SkillSearchDepth
        }
        // 展開路徑只做一次，掃描與報告共用同一次外掛清單和目錄快照。
        let locations = PluginLocations(resolvingInstallations: true)
        var plugins: [String: SkillPlugin] = [:]
        let roots = adapters.map { adapter in
            adapter.roots.sorted { $0.rank < $1.rank }.flatMap { root in
                let paths: [String]
                if let owners = pluginRoots(root, adapter: adapter) {
                    paths = owners.map { $0.directory + "/skills" }
                    for (path, owner) in zip(paths, owners) {
                        plugins[path] = owner
                        if let real = Paths.realpath(path) { plugins[real] = owner }
                    }
                } else {
                    paths = absolutePaths(for: root, adapter: adapter, project: project)
                }
                return paths.map { path in
                    (root, Job(path: path, flat: adapter.acceptsFlatMarkdown, depth: root.searchDepth ?? .direct))
                }
            }
        }
        let jobs = Array(Set(roots.flatMap { $0.map(\.1) }))
        let memo = FolderHashMemo.current ?? FolderHashMemo()
        let lock = NSLock()
        nonisolated(unsafe) var scanned: [Job: RootScan] = [:]
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
            let job = jobs[i]
            let result = FolderHashMemo.$current.withValue(memo) {
                Scanner.scanRoot(job.path, acceptFlatMarkdown: job.flat, depth: job.depth, forReading: forReading)
            }
            lock.lock(); scanned[job] = result; lock.unlock()
        }
        return zip(adapters, roots).map { adapter, expanded in
            let trusted = adapter.id != DefaultAdapters.geminiCLI.id || project.map { GeminiTrust.allows($0.path) } != false
            var reports: [RootReport] = []
            var placements: [Placement] = []
            var seenReal: [String: String] = [:]

            for (root, job) in expanded {
                let path = job.path
                guard let scan = scanned[job] else { continue }
                var report = RootReport(harnessID: adapter.id, root: root, path: path, exists: scan.exists,
                                        error: scan.error, sameFolderAs: nil, skillCount: scan.copies.count)
                if let real = scan.realPath {
                    if let first = seenReal[real] {
                        report.sameFolderAs = first
                        reports.append(report)
                        continue
                    }
                    seenReal[real] = path
                }
                reports.append(report)
                for var copy in scan.copies {
                    let plugin = plugins[path] ?? copy.resolvedPath.flatMap { real in
                        plugins[(real as NSString).deletingLastPathComponent] ?? locations.owner(of: real)
                            ?? locations.linkedHeaderOwner(in: real)
                    }
                    if let plugin { copy.name = plugin.qualified(copy.name) }
                    placements.append(Placement(harnessID: adapter.id, copy: copy, root: root, rootPath: path,
                                             state: root.scope == .project && !trusted ? .notLoadable(L("Gemini 尚未信任此專案")) : .loaded,
                                             projectID: root.scope == .project ? project?.id : nil, plugin: plugin))
                }
            }
            resolve(&placements, adapter: adapter, codexDisabled: codexDisabled)
            return HarnessResult(adapter: adapter, placements: placements, roots: reports)
        }
    }

    private static func pluginRoots(_ root: SkillRoot, adapter: HarnessAdapter) -> [SkillPlugin]? {
        guard root.role == .builtin else { return nil }
        if ClaudePlugins.isPluginRoot(root) {
            let installed = ClaudePlugins.load()
            let paths = Set(Paths.glob(Paths.expand(root.path)).compactMap { Paths.realpath($0) })
            return installed.plugins.compactMap { plugin in
                guard paths.contains(plugin.path + "/skills") else { return nil }
                return SkillPlugin(harnessID: adapter.id, name: plugin.name, marketplace: plugin.marketplace,
                                   version: plugin.version, enabled: true, directory: plugin.path)
            }
        }
        if adapter.id == DefaultAdapters.codex.id, root.path.hasSuffix("/plugins/cache/*/*/*/skills") {
            let cache = String(Paths.expand(root.path).dropLast("/*/*/*/skills".count))
            let config = URL(fileURLWithPath: cache).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("config.toml")
            return SkillPlugin.codex(cache: cache, config: config.path)
        }
        if adapter.id == DefaultAdapters.antigravity.id, root.path.hasSuffix("/plugins/*/skills") {
            return Paths.glob(Paths.expand(root.path)).map { SkillPlugin.antigravity(directory: ($0 as NSString).deletingLastPathComponent) }
        }
        return nil
    }

    static func absolutePaths(for root: SkillRoot, adapter: HarnessAdapter, project: Project?) -> [String] {
        switch root.scope {
        case .global:
            if let plugins = pluginRoots(root, adapter: adapter) { return plugins.map { $0.directory + "/skills" } }
            return Paths.glob(Paths.expand(root.path))
        case .project:
            guard let project else { return [] }
            var base = project.path
            if adapter.projectRoot == .nearestGitRoot, let git = Paths.gitRoot(above: project.path) { base = git }
            guard root.walkUpToGitRoot, let git = Paths.gitRoot(above: project.path) else {
                return [(base as NSString).appendingPathComponent(root.path)]
            }
            // From the project folder up to (and including) the git root.
            var dirs: [String] = []
            var url = URL(fileURLWithPath: project.path).standardizedFileURL
            while true {
                dirs.append(url.appendingPathComponent(root.path).path)
                if url.path == git { break }
                let parent = url.deletingLastPathComponent()
                if parent.path == url.path { break }
                url = parent
            }
            return dirs
        }
    }

    static func afterRemoving(_ paths: Set<String>, from placements: [Placement], adapter: HarnessAdapter) -> [Placement] {
        var remaining = placements.filter { !paths.contains(URL(fileURLWithPath: $0.copy.entryPath).standardizedFileURL.path) }
        for i in remaining.indices {
            switch remaining[i].state {
            case .notLoadable, .disabledInConfig: break
            default: remaining[i].state = .loaded
            }
        }
        resolve(&remaining, adapter: adapter, codexDisabled: [])
        return remaining
    }

    static func resolve(_ placements: inout [Placement], adapter: HarnessAdapter, codexDisabled: Set<String>) {
        // Copies the agent can't use don't compete for the name.
        for i in placements.indices {
            let copy = placements[i].copy
            if copy.isBrokenLink {
                placements[i].state = .notLoadable(L("捷徑失效"))
            } else if adapter.id == DefaultAdapters.codex.id, let file = copy.skillFile,
                      codexDisabled.contains(file) || codexDisabled.contains(Paths.realpath(file) ?? file)
                        || codexDisabled.contains((copy.entryPath as NSString).appendingPathComponent("SKILL.md")) {
                placements[i].state = .disabledInConfig
            }
        }

        let byName = Dictionary(grouping: placements.indices.filter { placements[$0].state == .loaded },
                                by: { placements[$0].loadName })
        for (_, indices) in byName {
            let ordered = indices.sorted { placements[$0].root.rank < placements[$1].root.rank }
            if adapter.id == DefaultAdapters.opencode.id,
               Set(indices.map { placements[$0].copy.resolvedPath ?? placements[$0].copy.entryPath }).count > 1 {
                for i in indices { placements[i].state = .runtimeCandidate }
                continue
            }
            switch adapter.sameName {
            case .listsAll:
                if ordered.count > 1 { for i in ordered { placements[i].state = .loadedDuplicate } }
            case .lowestRankWins:
                guard let winner = ordered.first else { continue }
                let w = placements[winner].copy
                let isStub = adapter.hidesFullyDisabledSkills && !w.modelInvocable && !w.userInvocable
                if isStub { placements[winner].state = .disabledStub }
                for i in ordered.dropFirst() {
                    placements[i].state = isStub ? .hiddenByStub(stubEntry: w.entryPath) : .shadowed(byEntry: w.entryPath)
                }
            }
        }
    }
}

public extension Inventory {
    /// Scans one project (plus the global folders), opening its bookmark first.
    static func scan(project: Project, adapters: [HarnessAdapter] = AdapterConfig.load(),
                     forReading: Bool = false) -> (ProjectAccess, [HarnessResult]) {
        project.withAccess { path, access in
            var resolved = project
            resolved.path = path
            let results = scan(adapters: adapters, project: access == .ok ? resolved : nil, forReading: forReading)
            return (access, results)
        }
    }
}
