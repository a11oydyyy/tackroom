import Foundation

/// A global deployment destination, never an agent. Inventory still records
/// one observation per real reader. The lock owns each shared entry once.
public enum SharedSkills {
    public static let id = "shared-skills"
    public static let folder = "~/.agents/skills"

    public static func path(in home: URL) -> String {
        home.appendingPathComponent(".agents/skills").path
    }

    public static func target(in home: URL, adapters: [HarnessAdapter]) -> HarnessAdapter? {
        let root = path(in: home)
        guard !adapters.contains(where: { $0.id == id || $0.writeDir.map(Paths.expand) == root }),
              adapters.contains(where: { agent in
                  agent.globalRoots.contains { $0.role != .builtin && Paths.expand($0.path) == root }
              }) else { return nil }
        return HarnessAdapter(id: id, name: L("共用目錄"), roots: [SkillRoot(root, .global, rank: 0)],
                              sameName: .listsAll, accentHex: "#737780", writeDir: root)
    }
}

extension Operations {
    var sharedTarget: HarnessAdapter? { SharedSkills.target(in: home, adapters: adapters) }
    var globalTargets: [HarnessAdapter] { adapters + [sharedTarget].compactMap { $0 } }

    /// Collapse all observations of the same physical entry before adoption.
    func adoptionPlacements(_ placements: [Placement]) -> [Placement] {
        let shared = sharedTarget
        var seen = Set<String>()
        return placements.compactMap { placement in
            var p = placement
            guard p.scope == .global, !p.isHarnessOwned, !p.copy.isBrokenLink,
                  relativeEntry(p.copy.entryPath, root: p.rootPath) != nil else { return nil }
            if p.rootPath == shared?.writeDir {
                p.harnessID = SharedSkills.id
            } else {
                guard let agent = adapters.first(where: { $0.id == p.harnessID }), let root = writeDir(agent),
                      (Paths.realpath(p.rootPath) ?? p.rootPath) == (Paths.realpath(root) ?? root) else { return nil }
            }
            guard seen.insert(physical(p.copy.entryPath)).inserted else { return nil }
            return p
        }
    }

    func sharedImpact(on: Bool) -> PreviewLine {
        let readers = adapters.filter { agent in
            agent.globalRoots.contains { $0.role != .builtin && Paths.expand($0.path) == SharedSkills.path(in: home) }
        }.map(\.shortName).joined(separator: L("、"))
        let message = on ? L("共用目錄的變更會影響 \(readers)。") : L("移除共用入口後，\(readers) 都將無法從這裡讀取。")
        return PreviewLine(kind: .warning, text: message)
    }

    /// An agent can have a manually created link through the shared folder,
    /// or a shared link can pass through a private folder. Inspect the actual
    /// chains once per batch and again under the writer lock at confirmation.
    func sharedLinkBlocker(_ steps: ArraySlice<Step>, cache: ProjectScanCache? = nil) -> String? {
        var removed = Set<String>()
        for step in steps {
            switch step {
            case .unlinkMatching(let path, _): removed.insert(physical(path))
            case .link(let path, _), .publishUpdate(_, let path, _, _), .copyDir(_, let path):
                if !removed.isEmpty { removed.remove(physical(path)) }
            default: break
            }
        }
        let root = SharedSkills.path(in: home)
        guard !removed.isEmpty, FileManager.default.fileExists(atPath: root) else { return nil }
        let shared = (Paths.realpath(root) ?? root) + "/"
        let includePrivate = removed.contains { $0.hasPrefix(shared) }
        let dependencies: [String: Set<String>]
        if let known = cache?.sharedDependencies[includePrivate] {
            dependencies = known
        } else {
            var observed: [String: Set<String>] = [:]
            let sources = adapters.map { adapter in
                var agent = adapter
                agent.roots = agent.globalRoots.filter {
                    $0.role != .builtin && (includePrivate || Paths.expand($0.path) == root)
                }
                return agent
            }
            let results = Paths.$scopedHome.withValue(home) {
                Inventory.scan(adapters: sources, codexDisabled: [], forReading: true)
            }
            let links = Set(results.flatMap(\.placements).filter { $0.copy.isSymlink }.map(\.copy.entryPath))
            for link in links {
                let source = physical(link)
                for target in linkChain(link).dropFirst() {
                    observed[physical(target), default: []].insert(source)
                }
            }
            dependencies = observed
            cache?.sharedDependencies[includePrivate] = observed
        }
        for path in removed.sorted() {
            if let dependent = dependencies[path]?.subtracting(removed).sorted().first {
                return L("其他捷徑依賴此路徑，保留 \(short(path))") + "\n" + short(dependent)
            }
        }
        return nil
    }
}
