import Foundation

/// 一個入口可有多位讀取者，一個原件也可有多個入口。這裡只讀取掃描結果和路徑，不重新雜湊內容。
public struct SkillDistribution: Encodable, Equatable, Sendable {
    public enum Version: String, Encodable, Sendable {
        case shared, independent, adaptation, project, separate, bundled, broken
    }

    public struct Entrance: Encodable, Equatable, Sendable {
        public let path: String
        public let resolvedPath: String?
        public let version: Version
        public let versionOwner: String?
        public let readers: [String]
        public let indirectReaders: [String]
        public let candidates: [String]
        public let projectID: UUID?
        public let contentHash: String?
    }

    public let original: String?
    public let configured: [String]
    public let entrances: [Entrance]
    public let readers: [String]
    public let candidates: [String]
    public let physicalCopies: Int
    public let differentContents: Bool

    public init(group: SkillGroup, global: LockEntry?, store: Store, adapters: [HarnessAdapter]) {
        let name = group.name
        let base = global.map { store.location(of: name, entry: $0) }
        original = base
        configured = global?.harnesses.sorted() ?? []
        let directories = Dictionary(grouping: adapters, by: { $0.mainDir.map(Paths.expand) })
        let versions = (global?.variants?.keys.sorted() ?? []).compactMap { key in
            Paths.realpath(store.variantDir(name, harness: key).path).map { ($0, key) }
        }
        let grouped = Dictionary(grouping: group.placements, by: { $0.copy.entryPath })
        let items: [Entrance] = grouped.keys.sorted().compactMap { path in
            guard let observed = grouped[path], let p = observed.first else { return nil }
            let copy = p.copy
            let deployment = global?.projectDeployments?.first(where: { $0.matches(p) })
            let owner = global.flatMap { entry -> String? in
                guard store.isVariant(p, entry: entry) else { return nil }
                return versions.first { $0.0 == copy.resolvedPath }?.1 ?? deployment?.harness
            }
            let version: Version
            if copy.isBrokenLink { version = .broken }
            else if p.isHarnessOwned { version = .bundled }
            else if let owner {
                version = global?.independentBases?[owner] == nil ? .adaptation : .independent
            } else if p.scope == .project {
                version = deployment != nil && copy.isSymlink && base.map {
                    store.isManagedLink(path, name: name, source: $0)
                } == true ? .shared : .project
            } else if let global, store.managesGlobalCopy(p, entry: global) { version = .shared }
            else { version = .separate }
            let active = Set(observed.filter { $0.state.isActive }.map(\.harnessID))
            let direct: Set<String>
            if let deployment { direct = [deployment.harness] }
            else if p.isHarnessOwned { direct = active }
            else if p.scope == .project { direct = Set(adapters.filter { $0.projectWriteDir == p.root.path }.map(\.id)) }
            else { direct = Set((directories[p.rootPath] ?? []).map(\.id)) }
            return Entrance(path: path, resolvedPath: copy.resolvedPath, version: version, versionOwner: owner,
                            readers: active.sorted(), indirectReaders: active.subtracting(direct).sorted(),
                            candidates: Set(observed.filter { $0.state == .runtimeCandidate }.map(\.harnessID)).sorted(),
                            projectID: p.projectID, contentHash: copy.contentHash)
        }
        entrances = items
        let active = Set(items.flatMap(\.readers))
        readers = active.sorted()
        candidates = Set(items.flatMap(\.candidates)).subtracting(active).sorted()
        physicalCopies = Set(items.compactMap(\.resolvedPath)).count
        differentContents = Set(items.compactMap(\.contentHash)).count > 1
    }
}

extension Operations {
    /// 排他性依據所有設定的讀取規則判定，包含被隱藏的 agent。只調整受管的全域入口。
    public func planOnly(_ name: String, harness: String) -> Plan {
        Paths.$scopedHome.withValue(home) { exclusivePlan(name, harness: harness) }
    }

    private func exclusivePlan(_ name: String, harness: String) -> Plan {
        let agent = adapters.first { $0.id == harness }
        let title = L("僅供 \(agent?.shortName ?? harness) 使用")
        let original = store.readLock()
        do {
            guard let agent, agent.writeDir != nil, let entry = original.skills[name], SkillName.isSafe(name) else {
                throw TackroomError.conflict(L("找不到有效的 agent 入口。"))
            }
            guard entry.projectDeployments?.isEmpty != false else {
                throw TackroomError.conflict(L("請先關閉此 skill 的專案入口。"))
            }
            let changes = [ToggleChange(name: name, harness: harness, on: true)] +
                entry.harnesses.filter { $0 != harness }.map { ToggleChange(name: name, harness: $0, on: false) }
            var plan = planToggleMany(changes, title: title, strict: true, base: original)
            if plan.blocker != nil && !plan.preview.isEmpty { return plan }
            plan.exclusiveTarget = changes[0]
            try verifyExclusive(plan)
            // 每個開關的提示只考慮自己的入口。整批切換要以最後留下的讀取者為準。
            plan.preview.removeAll { $0.kind == .warning }
            let removedReaders = Set(plan.steps.flatMap { step -> [String] in
                guard case .unlinkMatching(let path, _) = step else { return [] }
                return distributionReaders(of: path).map(\.id)
            })
            let affected = adapters.filter { $0.id != harness && removedReaders.contains($0.id) }.map(\.shortName)
            if !affected.isEmpty {
                plan.preview.append(.init(kind: .warning, text: L("會影響：\(affected.joined(separator: L("、")))")))
            }
            plan.preview.insert(.init(kind: .keep, text: L("\(agent.name) 使用 \(name)")), at: 0)
            return plan
        } catch {
            return Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
    }

    // 入口可能尚未建立，既有 Inventory 也看不到它。遞迴讀取的上層目錄同樣需要核對。
    func distributionReaders(of path: String) -> [HarnessAdapter] {
        let parent = Paths.resolveAllowingMissing(URL(fileURLWithPath: path).deletingLastPathComponent()).path
        return adapters.filter { agent in
            agent.globalRoots.contains { root in
                let recursive = (root.searchDepth ?? .direct) != .direct
                return Paths.glob(Paths.expand(root.path)).contains { folder in
                    let source = Paths.resolveAllowingMissing(URL(fileURLWithPath: folder)).path
                    return parent == source || (recursive && parent.hasPrefix(source + "/"))
                }
            }
        }
    }

    func verifyExclusive(_ plan: Plan) throws {
        guard let selection = plan.exclusiveTarget else { return }
        try Paths.$scopedHome.withValue(home) { try verifyExclusive(plan, selection: selection) }
    }

    private func verifyExclusive(_ plan: Plan, selection: ToggleChange) throws {
        let name = selection.name, harness = selection.harness
        guard case .toggleMany = plan.op,
              case .patchLock(let before, let after, nil)? = plan.steps.dropLast().last,
              let prior = before.skills[name], store.readLock().skills[name] == prior,
              let entry = after.skills[name], entry.harnesses == [harness],
              let agent = adapters.first(where: { $0.id == harness }) else { throw FoundSkill.changed }
        let wanted = entryPaths(agent, name: name, entry: entry, discoverExisting: false)
        let target = store.location(of: name, entry: entry, harness: harness)
        guard !wanted.isEmpty, let source = Paths.realpath(target),
              let skill = Scanner.readEntry(source, name: name, acceptFlatMarkdown: false),
              skill.name == name, skill.problem == nil, !skill.isFlatFile else { throw FoundSkill.changed }
        var removed = Set<String>()
        var added = Set<String>()
        for step in plan.steps {
            switch step {
            case .unlinkMatching(let path, _): removed.insert(physical(path))
            case .link(let path, _): added.insert(physical(path))
            default: break
            }
        }
        for path in wanted {
            if added.contains(physical(path)) {
                guard !isSymlink(path), !FileManager.default.fileExists(atPath: path) else { throw FoundSkill.changed }
            } else if !Paths.pointsTo(path, target) { throw FoundSkill.changed }
            let potential = distributionReaders(of: path)
            guard potential.contains(where: { $0.id == harness }) else {
                throw TackroomError.conflict(L("找不到有效的 agent 入口。"))
            }
            let other = potential.filter { $0.id != harness }.map(\.shortName)
            if !other.isEmpty {
                throw TackroomError.conflict(L("\(other.joined(separator: L("、"))) 也會讀取 \(short(path))，無法單獨啟用。"))
            }
            if harness == DefaultAdapters.codex.id {
                let disabled = CodexConfig.disabledSkillFiles()
                if disabled.contains(path + "/SKILL.md") || disabled.contains(source + "/SKILL.md") {
                    throw TackroomError.conflict(L("已在 agent 設定中停用"))
                }
            }
        }
        let kept = Set(wanted.map(physical))
        guard kept.isDisjoint(with: removed) else { throw FoundSkill.changed }
        func check(_ results: [HarnessResult], project: Bool) throws {
            for result in results {
                guard !result.roots.contains(where: { $0.error != nil && $0.root.role != .builtin }) else {
                    throw TackroomError.conflict(L("無法核對 \(result.adapter.name) 的技能目錄。"))
                }
                for p in result.placements where p.copy.name == name && (p.scope == .project) == project {
                    let path = physical(p.copy.entryPath)
                    if !project && (removed.contains(path) || (result.id == harness && kept.contains(path))) { continue }
                    throw TackroomError.conflict(L("\(result.adapter.name) 仍有同名入口：\(short(p.copy.entryPath))"))
                }
            }
        }
        try check(Inventory.scan(adapters: adapters, forReading: true), project: false)
        let projects = projectList.load()
        let known = projects + ProjectReceipts(store: store, adapters: adapters, registered: projects).knownProjects
        var seen = Set<String>()
        for project in known where seen.insert(project.path).inserted {
            let (access, results) = Inventory.scan(project: project, adapters: adapters, forReading: true)
            guard access == .ok else { throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation) }
            try check(results, project: true)
        }
    }
}
