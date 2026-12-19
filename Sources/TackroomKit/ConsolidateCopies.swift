import Foundation

extension Operations {
    /// 只統一全域受管原件與逐檔、權限和連結都相同的入口。選擇不同版本另走 planUseOneCopy。
    public func planConsolidateCopies(_ group: SkillGroup) -> Plan {
        let name = group.name
        let id = UUID()
        let original = store.readLock()
        var plan = Plan(title: L("統一 \(name) 的相同副本"), op: .versionChange(name: name, receipt: id),
                        actor: actor, preview: [], steps: [], blocker: nil)
        do {
            guard SkillName.isSafe(name), let entry = original.skills[name], entry.removedUpstreamAt == nil,
                  group.managementEntry == nil || group.managementEntry == entry,
                  group.projectOwner == nil, !group.isHarnessOwned else { throw FoundSkill.changed }
            let path = store.location(of: name, entry: entry)
            var builder = PackImportBuilder(ops: self, id: id, receipt: .init(previous: Lockfile(skills: [name: entry])))
            if entry.linkedPath == nil { try builder.protect(path) }
            guard let base = Paths.realpath(path), !isSymlink(path), nestedSkill(in: base) == nil else { throw FoundSkill.changed }
            let common = try builder.checkedCopy(path, name: name)
            builder.checks.append(.verifyUpdateSource(path: path, fingerprint: common.fingerprint))
            var next = entry
            var seen = Set<String>()
            let variants = Set((entry.variants?.keys.sorted() ?? []).compactMap { Paths.realpath(store.variantDir(name, harness: $0).path) })
            for p in group.placements where p.scope == .global && !p.isHarnessOwned && p.copy.name == name {
                let copy = p.copy
                let location = copy.entryPath
                guard let resolved = copy.resolvedPath, resolved != base, !variants.contains(resolved),
                      seen.insert(physical(location)).inserted else { continue }
                guard let agent = writable.first(where: { writeDir($0) == p.rootPath }),
                      relativeEntry(location, root: p.rootPath) != nil,
                      !copy.isFlatFile, !copy.isBrokenLink, copy.contentHash == common.contentHash,
                      !entry.harnesses.contains(agent.id), entry.variants?[agent.id] == nil,
                      entry.projectDeployments?.contains(where: { $0.harness == agent.id }) != true,
                      Paths.realpath(location) == resolved, !resolved.hasPrefix(store.root.path + "/"),
                      !base.hasPrefix(resolved + "/"), !resolved.hasPrefix(base + "/"),
                      !PluginLocations(home: home).contains(resolved), nestedDependent(in: location, adapter: agent, lock: original) == nil,
                      try Scanner.removalFingerprint(at: resolved, forInstall: true) == common.fingerprint else {
                    builder.preview.append(.init(kind: .keep, text: L("保留 \(short(location))")))
                    continue
                }
                try builder.replaceComparedEntrance(copy, root: p.rootPath, target: path, matching: common.fingerprint)
                let paths = next.harnesses.contains(agent.id) ? entryPaths(agent, name: name, entry: next, discoverExisting: false) : []
                rememberPaths(paths + [location], agent: agent.id, name: name, entry: &next)
                if !next.harnesses.contains(agent.id) { next.harnesses.append(agent.id) }
            }
            guard !builder.writes.isEmpty else { throw TackroomError.conflict(L("沒有可統一的相同副本。")) }
            plan.preview.append(.init(kind: .keep, text: L("保留原件：\(short(path))")))
            var lock = original
            lock.skills[name] = next
            try builder.finish(&plan, original: original, next: lock)
        } catch { plan.blocker = error.localizedDescription }
        return plan
    }
}
