import Foundation

extension Operations {
    /// 票根表示實際路徑。內容相同的其他副本不在這次選擇內。
    public func planResolveCopy(_ group: SkillGroup, shared: SkillCopy, selected: SkillCopy, promote: Bool) -> Plan {
        let original = store.readLock()
        let title = promote ? L("用這份當共用版") : L("改回共用版")
        guard let entry = original.skills[group.name], entry == group.managementEntry, group.projectOwner == nil,
              let base = shared.resolvedPath, base == Paths.realpath(store.location(of: group.name, entry: entry)),
              let path = selected.resolvedPath, path != base, selected.name == group.name, shared.name == group.name,
              !selected.isFlatFile, !shared.isFlatFile,
              !(entry.variants ?? [:]).keys.contains(where: { Paths.realpath(store.variantDir(group.name, harness: $0).path) == path }),
              group.placements.contains(where: { $0.scope == .global && $0.state.isActive && !$0.isHarnessOwned && $0.copy == selected }),
              !promote || entry.linkedPath == nil else {
            return Plan(title: title, op: .setting(name: group.name), actor: actor, preview: [], steps: [],
                        blocker: FoundSkill.changed.localizedDescription)
        }
        return managedComparison(group, keepPath: promote ? path : base, entry: entry, original: original,
                                 title: title + " · " + group.name, receiptPair: (shared, selected))
    }

    /// Reuse the reversible import receipt for a single skill. Checks run
    /// before any write, both sources are staged, then the base is published
    /// before its entrances switch. Undo restores entrances before the base.
    func managedComparison(_ group: SkillGroup, keepPath: String, entry: LockEntry,
                           original: Lockfile, title: String, receiptPair: (SkillCopy, SkillCopy)? = nil) -> Plan {
        let name = group.name
        let id = UUID()
        var plan = Plan(title: title, op: .versionChange(name: name, receipt: id),
                        actor: actor, preview: [], steps: [], blocker: nil)
        do {
            let active = group.placements.filter { $0.state.isActive && !$0.isHarnessOwned && $0.scope == .global }
            let compared: [SkillCopy]
            if let (base, stray) = receiptPair {
                compared = [base, stray]
                let affected = Set(active.filter { $0.copy.resolvedPath == stray.resolvedPath ||
                    (keepPath == stray.resolvedPath && $0.copy.resolvedPath == base.resolvedPath) }.map(\.harnessID))
                let readers = adapters.filter { affected.contains($0.id) }.map(\.shortName)
                if !readers.isEmpty { plan.preview.append(.init(kind: .change, text: L("會影響：\(readers.joined(separator: L("、")))"))) }
            } else {
                guard let pair = group.differingPair else { throw FoundSkill.changed }
                compared = [pair.left.copy, pair.right.copy]
                guard compared.allSatisfy({ copy in active.contains { $0.copy.entryPath == copy.entryPath } }) else {
                    throw TackroomError.conflict(L("這是專案獨立副本，請在專案資料夾中管理。"))
                }
            }
            guard SkillName.isSafe(name), entry.removedUpstreamAt == nil, let selected = Paths.realpath(keepPath),
                  let winner = compared.first(where: { $0.resolvedPath == selected }) else { throw FoundSkill.changed }
            let hashes = Set(compared.compactMap(\.contentHash))
            let origin = store.location(of: name, entry: entry)
            let basePath = Paths.realpath(origin)
            let returning = receiptPair != nil && selected == basePath
            let target = returning ? origin : store.skillDir(name).path
            let usesBase = receiptPair != nil || (basePath != nil && active.contains {
                $0.copy.resolvedPath == basePath && hashes.contains($0.copy.contentHash ?? "")
            })
            let variants = (entry.variants ?? [:]).keys.sorted().compactMap { key -> (key: String, path: String, resolved: String)? in
                let path = store.variantDir(name, harness: key).path
                return Paths.realpath(path).map { (key, path, $0) }
            }
            let displayedVariants = variants.filter { variant in compared.contains { $0.resolvedPath == variant.resolved } }
            // An inactive installation may share a name with two external
            // copies. It must neither be overwritten nor prevent their repair.
            if !usesBase && !displayedVariants.contains(where: { $0.resolved != selected }) {
                return redirectCopies(group, keepPath: selected, title: title, compared: hashes)
            }
            var builder = PackImportBuilder(ops: self, id: id, receipt: .init(previous: Lockfile(skills: [name: entry])))
            let chosen = try builder.checkedCopy(selected, name: name)
            guard chosen.contentHash == winner.contentHash, nestedSkill(in: selected) == nil,
                  !PluginLocations(home: home).contains(selected) else { throw FoundSkill.changed }
            builder.checks.append(.verifyUpdateSource(path: selected, fingerprint: chosen.fingerprint))
            plan.preview.append(.init(kind: .keep, text: L("採用版本：\(short(selected))")))
            if winner.hasScripts { plan.preview.append(.init(kind: .warning, text: L("\(name) 含有可以執行的程式"))) }

            var next = entry
            if let (shared, _) = receiptPair, Scanner.hashFolder(origin).0 != shared.contentHash { throw FoundSkill.changed }
            if usesBase && !returning {
                try builder.protect(target)
                if entry.linkedPath != nil {
                    // A linked original can be inside an external repository.
                    // Copy its selected version, never publish into the checkout.
                    guard entry.projectDeployments?.isEmpty != false else {
                        throw TackroomError.conflict(L("請先關閉此 skill 的專案入口。"))
                    }
                    try builder.record(target, before: nil, after: chosen.fingerprint)
                    builder.writes.append(.publishUpdate(from: selected, to: target, previous: nil, reviewed: chosen.fingerprint))
                    builder.preview.append(.init(kind: .change, text: L("將選定版本存入 Tackroom，保留原有的技能包與設定。")))
                    next.source = "adopted"
                } else {
                    try builder.updateComparedFolder(target, name: name, chosen: chosen)
                    if entry.upstreamHash == nil, entry.commit != nil, entry.remoteURL != nil {
                        next.upstreamHash = entry.contentHash
                    }
                }
                next.contentHash = chosen.contentHash
            }

            // Independent variants do not participate unless the comparison
            // itself displayed that variant. Never reset unrelated adaptations.
            for (key, path, _) in displayedVariants {
                guard entry.independentBases?[key] == nil else { throw FoundSkill.changed }
                try builder.protect(path)
                try builder.updateComparedFolder(path, name: name, chosen: chosen)
                if next.variants?[key] != chosen.contentHash { next.setReadaptation(nil, harness: key) }
                next.variants?[key] = chosen.contentHash
            }

            var seen = Set<String>()
            var bindings: [String: [String]] = [:]
            for p in active where seen.insert(physical(p.copy.entryPath)).inserted {
                let copy = p.copy
                let path = copy.entryPath
                if let (_, stray) = receiptPair, copy.resolvedPath != stray.resolvedPath { continue }
                guard hashes.contains(copy.contentHash ?? "") else {
                    builder.preview.append(.init(kind: .keep, text: L("內容不同，保持原樣：\(short(path))")))
                    continue
                }
                guard let resolved = copy.resolvedPath, Paths.realpath(path) == resolved,
                      !copy.isFlatFile, copy.isSymlink == (copy.linkTarget != nil),
                      Scanner.hashFolder(resolved).0 == copy.contentHash else { throw FoundSkill.changed }
                if let raw = copy.linkTarget {
                    builder.checks.append(.verifyEntry(path: path, link: raw))
                    // The final folder can still exist after a parent shortcut
                    // disappears. Re-read through the actual entrance as well.
                    if raw != resolved, let hash = copy.contentHash {
                        builder.checks.append(.verifyUnchanged(path: path, hash: hash))
                    }
                    for via in linkChain(path).dropFirst().dropLast() {
                        let link = try FileManager.default.destinationOfSymbolicLink(atPath: via)
                        builder.checks.append(.verifyEntry(path: via, link: link))
                    }
                }
                if variants.contains(where: { $0.resolved == resolved }) { continue }
                guard usesBase else { continue }
                if resolved == basePath && entry.linkedPath == nil { continue }
                guard let agent = writable.first(where: { writeDir($0) == p.rootPath }),
                      relativeEntry(path, root: p.rootPath) != nil else {
                    if receiptPair == nil && resolved == selected {
                        builder.preview.append(.init(kind: .keep, text: L("唯讀副本保持原樣：\(short(path))")))
                        continue
                    }
                    throw TackroomError.conflict(L("不在 Tackroom 可以修改的資料夾，保持原樣：\(short(path))"))
                }
                guard entry.variants?[agent.id] == nil, nestedDependent(in: path, adapter: agent, lock: original) == nil,
                      !resolved.hasPrefix(store.root.path + "/") else { throw FoundSkill.changed }
                if entry.projectDeployments?.contains(where: { $0.harness == agent.id }) == true {
                    throw TackroomError.conflict(L("\(agent.name) 已在專案啟用 \(name)，請先處理同名的全域副本。"))
                }
                try builder.replaceComparedEntrance(copy, root: p.rootPath, target: target)
                bindings[agent.id, default: []].append(path)
            }
            if usesBase && !returning && entry.linkedPath != nil {
                // Do not leave a hidden or unavailable managed entrance bound
                // to the old source when migrating a linked installation.
                for key in entry.harnesses where entry.variants?[key] == nil {
                    guard let agent = writable.first(where: { $0.id == key }) else { throw FoundSkill.changed }
                    let expected = entryPaths(agent, name: name, entry: entry)
                    guard !expected.isEmpty, Set(expected).isSubset(of: bindings[key] ?? []) else {
                        throw TackroomError.conflict(L("入口已變更：\(agent.name)"))
                    }
                }
            }
            for key in bindings.keys.sorted() {
                guard let agent = writable.first(where: { $0.id == key }), let paths = bindings[key] else { throw FoundSkill.changed }
                let oldPaths = entry.harnesses.contains(key) ? entryPaths(agent, name: name, entry: entry) : []
                rememberPaths(oldPaths + paths, agent: key, name: name, entry: &next)
                if !next.harnesses.contains(key) { next.harnesses.append(key) }
            }
            guard !builder.writes.isEmpty else { throw FoundSkill.changed }
            var updated = original
            updated.skills[name] = next
            try builder.finish(&plan, original: original, next: updated)
        } catch { plan.blocker = error.localizedDescription }
        return plan
    }
}

extension PackImportBuilder {
    mutating func updateComparedFolder(_ path: String, name: String, chosen: Copy) throws {
        guard ops.nestedSkill(in: path) == nil else {
            throw TackroomError.conflict(L("無法接管 Git 工作區、巢狀技能或外掛的檔案：\(ops.short(path))"))
        }
        let local = try checkedCopy(path, name: name)
        guard local.fingerprint != chosen.fingerprint else {
            checks.append(.verifyUpdateSource(path: path, fingerprint: local.fingerprint))
            if let relative = ops.storeRelativePath(path) { writes.append(.include(relative)) }
            return
        }
        try record(path, before: local.fingerprint, after: chosen.fingerprint)
        writes.append(.publishUpdate(from: chosen.path, to: path, previous: local.fingerprint, reviewed: chosen.fingerprint))
        preview.append(.init(kind: .warning, text: L("備份並更新已管理的副本：\(ops.short(path))")))
    }

    mutating func replaceComparedEntrance(_ copy: SkillCopy, root: String, target: String, matching: String? = nil) throws {
        let path = copy.entryPath
        try protect(path, root: root)
        if let raw = copy.linkTarget, let resolved = copy.resolvedPath {
            let peer = try checkedCopy(resolved, name: copy.name)
            if let matching, peer.fingerprint != matching { throw FoundSkill.changed }
            checks.append(.verifyUpdateSource(path: resolved, fingerprint: peer.fingerprint))
            try record(path, before: nil, link: target, priorLink: raw, priorFingerprint: peer.fingerprint)
            writes.append(.unlinkMatching(path: path, link: raw))
            preview.append(.init(kind: .change, text: L("捷徑改指向 Tackroom：\(ops.short(path))")))
        } else {
            guard ops.nestedSkill(in: path) == nil else {
                throw TackroomError.conflict(L("無法接管 Git 工作區、巢狀技能或外掛的檔案：\(ops.short(path))"))
            }
            let local = try checkedCopy(path, name: copy.name)
            if let matching, local.fingerprint != matching { throw FoundSkill.changed }
            try record(path, before: local.fingerprint, link: target)
            writes.append(.trashPath(path: path, fingerprint: local.fingerprint))
            preview.append(.init(kind: .change, text: L("原資料夾移到垃圾桶，改成捷徑：\(ops.short(path))")))
        }
        writes.append(.link(at: path, to: target))
    }
}
