import Foundation

public extension Store {
    func variantDir(_ name: String, harness: String) -> URL {
        root.appendingPathComponent("variants", isDirectory: true)
            .appendingPathComponent(SkillName.folder(name), isDirectory: true)
            .appendingPathComponent(SkillName.folder(harness), isDirectory: true)
    }

    func location(of name: String, entry: LockEntry, harness: String) -> String {
        guard entry.variants?[harness] != nil else { return location(of: name, entry: entry) }
        return variantDir(name, harness: harness).path
    }

    func isVariant(_ placement: Placement, entry: LockEntry) -> Bool {
        guard let variants = entry.variants, !variants.isEmpty else { return false }
        if placement.scope == .project,
           let deployment = entry.projectDeployments?.first(where: { $0.matches(placement) }),
           let hash = deployment.contentHash {
            return variants[deployment.harness] != nil && !placement.copy.isSymlink && placement.copy.contentHash == hash
        }
        return linkedVariantPath(for: placement, entry: entry) != nil
    }

    func linkedVariantPath(for placement: Placement, entry: LockEntry) -> String? {
        guard let variants = entry.variants, placement.copy.isSymlink, let resolved = placement.copy.resolvedPath else { return nil }
        // A reader can load another agent's variant through a shared root.
        for agent in variants.keys {
            let path = variantDir(placement.copy.name, harness: agent).path
            guard resolved == Paths.realpath(path),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil,
                  (try? ProjectInstallationLocation.checkTarget(path, under: root.path)) != nil else { continue }
            return path
        }
        return nil
    }
}

extension Operations {
    /// A nil source forks the current base. An explicit folder can also replace
    /// an existing variant, e.g. after reviewing an agent's proposed adaptation.
    public func planVariant(_ name: String, harness: String, from source: String? = nil, base: Lockfile? = nil) -> Plan {
        variantPlan(name, harness: harness, source: source, reset: false, original: base ?? store.readLock())
    }

    public func planResetVariant(_ name: String, harness: String, base: Lockfile? = nil, reviewing: LockEntry? = nil) -> Plan {
        let original = base ?? store.readLock()
        if let reviewing, original.skills[name] != reviewing {
            return Plan(title: L("改回共用版"), op: .setting(name: name), actor: actor,
                        preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
        }
        return variantPlan(name, harness: harness, source: nil, reset: true, original: original)
    }

    func variantPlan(_ name: String, harness: String, source: String?, reset: Bool, original: Lockfile,
                     adaptation: VariantAdaptation? = nil, independent: Bool = false) -> Plan {
        let agent = globalTargets.first { $0.id == harness }
        let label = agent?.shortName ?? harness
        let returning = reset && original.skills[name]?.independentBases?[harness] != nil
        let title = returning ? L("讓 \(label) 恢復使用 \(name) 共用版") : independent ? L("為 \(label) 建立 \(name) 獨立版") : reset ? L("將 \(label) 的 \(name) 重設為通用版") : L("為 \(label) 建立 \(name) 適配版")
        func blocked(_ why: String) -> Plan {
            Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [], blocker: why)
        }
        guard let agent, agent.writeDir != nil || agent.projectWriteDir != nil else { return blocked(L("這個 agent 目前唯讀。")) }
        guard let old = original.skills[name] else { return blocked(L("「\(name)」尚未納入 Tackroom 管理。")) }
        if independent && (!old.harnesses.contains(harness) || harness == SharedSkills.id || old.variants?[harness] != nil) {
            return blocked(L("請先啟用共用版。"))
        }
        let basePath = store.location(of: name, entry: old)
        guard !isRegularFile(basePath) else { return blocked(L("適配版需要含有 SKILL.md 的資料夾。")) }
        let target = store.variantDir(name, harness: harness).path
        var entry = old
        var checks: [Step] = []
        var writes: [Step] = []
        var links: [Step] = []
        var preview: [PreviewLine] = []
        do {
            if old.linkedPath == nil {
                try ProjectInstallationLocation.checkTarget(basePath, under: store.root.path)
                guard !isSymlink(basePath) else { throw FoundSkill.changed }
            }
            try ProjectInstallationLocation.checkTarget(target, under: store.root.path)
            let before = try Scanner.removalFingerprint(at: target)
            let exists = old.variants?[harness] != nil
            guard !isSymlink(target), reset ? exists : (exists == (before != nil) && (!exists || source != nil)) else {
                return blocked(L("適配版與記錄不符，請重新掃描或檢查資料夾。"))
            }
            if reset {
                guard let base = try Scanner.removalFingerprint(at: basePath) else { throw FoundSkill.changed }
                checks.append(.verifyUpdateSource(path: basePath, fingerprint: base))
                entry.independentBases?[harness] = nil
                if entry.independentBases?.isEmpty == true { entry.independentBases = nil }
                entry.variants?[harness] = nil
                if entry.variants?.isEmpty == true { entry.variants = nil }
                if before != nil {
                    preview.append(PreviewLine(kind: .remove, text: returning ? L("將獨立版移到垃圾桶：\(short(target))") : L("將適配版移到垃圾桶：\(short(target))")))
                }
                try clearAdaptation(name, harness: harness, entry: &entry, steps: &links, preview: &preview)
            } else {
                guard old.independentBases?[harness] == nil else { throw FoundSkill.changed }
                let path = source ?? basePath
                let verified = try checkedVariant(name, at: path)
                if !exists { checks.append(.verifyEntry(path: target, link: nil)) }
                checks.append(.verifyUpdateSource(path: path, fingerprint: verified.fingerprint))
                var variants = entry.variants ?? [:]
                variants[harness] = verified.hash
                entry.variants = variants
                if independent {
                    try saveAncestor(path, fingerprint: verified.fingerprint, checks: &checks, writes: &writes)
                    var bases = entry.independentBases ?? [:]
                    bases[harness] = verified.fingerprint
                    entry.independentBases = bases
                    preview.append(.init(kind: .keep, text: L("共用版更新時，獨立版保持不變。")))
                }
                writes.append(.publishUpdate(from: path, to: target, previous: before, reviewed: verified.fingerprint))
                preview.append(PreviewLine(kind: exists ? .change : .add, text: independent ? L("獨立版：\(short(target))") : L("適配版：\(short(target))")))
                if let source {
                    for change in Differ.compare(old: exists ? target : basePath, new: source) {
                        preview.append(PreviewLine(kind: change.risks.isEmpty ? .change : .warning, text: change.path))
                    }
                }
                if let adaptation {
                    try recordAdaptation(adaptation, name: name, harness: harness, entry: &entry,
                                         checks: &checks, steps: &writes, preview: &preview)
                }
            }
            try retargetVariant(name, agent: agent, old: old, new: entry, lock: original,
                                checks: &checks, links: &links, preview: &preview)
            try retargetProjectDeployments(name: name, from: old, to: &entry, steps: &links, preview: &preview)
            var lock = original
            lock.skills[name] = entry
            if reset, let before {
                let id = UUID()
                var builder = PackImportBuilder(ops: self, id: id, receipt: .init(previous: Lockfile(skills: [name: old])))
                builder.checks = checks
                builder.writes = links + [.trashPath(path: target, fingerprint: before)]
                let rules = store.adaptationFile(name, harness: harness).path
                let instructions = links.compactMap { step -> String? in
                    if case .trashPath(let path, let fingerprint) = step, path == rules { return fingerprint }
                    return nil
                }.first
                let reset = VariantResetReceipt(harness: harness, version: before, instructions: instructions)
                builder.receipt.variantReset = reset
                try builder.stageReset(reset, name: name, restoring: false)
                var plan = Plan(title: title, op: .versionChange(name: name, receipt: id), actor: actor,
                                preview: preview, steps: [], blocker: nil)
                try builder.finish(&plan, original: original, next: lock)
                return plan
            }
            var steps = checks + writes + links
            steps += [.patchLock(base: original, new: lock), .commit(title)]
            return Plan(title: title, op: .setting(name: name), actor: actor, preview: preview, steps: steps, blocker: nil)
        } catch { return blocked(error.localizedDescription) }
    }

    func retargetVariant(_ name: String, agent: HarnessAdapter, old: LockEntry, new: LockEntry, lock: Lockfile,
                                 checks: inout [Step], links: inout [Step], preview: inout [PreviewLine]) throws {
        let source = store.location(of: name, entry: old, harness: agent.id)
        let target = store.location(of: name, entry: new, harness: agent.id)
        guard source != target, old.harnesses.contains(agent.id) else { return }
        let paths = entryPaths(agent, name: name, entry: old)
        guard !paths.isEmpty else { throw FoundSkill.changed }
        for path in paths {
            guard Paths.pointsTo(path, source),
                  let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
                throw TackroomError.conflict(L("入口已改指別處：\(short(path))"))
            }
            if let child = nestedDependent(in: path, adapter: agent, lock: lock) {
                throw TackroomError.conflict(L("這個入口仍由子 skill「\(child)」使用。"))
            }
            let separate = new.independentBases?[agent.id] != nil
            let possible = separate ? distributionReaders(of: path) : readers(of: path)
            let readers = possible.filter { $0.id != agent.id && (separate || $0.isPresent) }.map(\.name)
            if !readers.isEmpty {
                preview.append(.init(kind: .warning, text: L("\(readers.joined(separator: L("、"))) 也會讀取此份")))
            }
            checks.append(.verifyEntry(path: path, link: raw))
            links += [.unlinkMatching(path: path, link: raw), .link(at: path, to: target)]
            preview.append(.init(kind: .change, text: L("變更捷徑：\(short(path)) → \(short(target))")))
        }
    }

    /// Check the entire tree, including symlinks, before reading the metadata.
    private func checkedVariant(_ name: String, at path: String) throws -> (fingerprint: String, hash: String) {
        guard let fingerprint = try Scanner.removalFingerprint(at: path, forInstall: true),
              !FileManager.default.fileExists(atPath: path + "/.git"),
              let copy = Scanner.readEntry(path, name: name, acceptFlatMarkdown: false),
              copy.name == name, copy.problem == nil, let hash = copy.contentHash,
              try Scanner.removalFingerprint(at: path) == fingerprint else {
            throw TackroomError.invalid(L("適配版需要同名且格式正確的 SKILL.md。"))
        }
        return (fingerprint, hash)
    }
}

extension Operations {
    /// The old base is still on disk. Compute every merge before publication:
    /// one conflicting fork stops the whole update, including its base.
    func variantUpdates(_ name: String, oldBase: String, newBase: String, entry: inout LockEntry,
                        preview: inout [PreviewLine]) throws -> [Step] {
        guard let variants = entry.variants else { return [] }
        var steps: [Step] = []
        for agent in variants.keys.sorted() where entry.independentBases?[agent] == nil {
            let target = store.variantDir(name, harness: agent)
            try ProjectInstallationLocation.checkTarget(target.path, under: store.root.path)
            let current = try checkedVariant(name, at: target.path)
            let output = home.appendingPathComponent("Library/Caches/Tackroom/merges/\(UUID().uuidString)")
            let merge = try Merger.$assistant.withValue(variantMergeAssistant ?? Merger.assistant) {
                try Merger.merge(base: oldBase, local: target.path, new: newBase, into: output)
            }
            guard merge.conflicts.isEmpty else {
                try? FileManager.default.removeItem(at: output)
                let files = merge.conflicts.joined(separator: L("、"))
                throw TackroomError.conflict(L("\(agent) 適配版有衝突，請先合併或重設：\(files)"))
            }
            guard merge.localFingerprint == current.fingerprint, let reviewed = merge.reviewed else { throw FoundSkill.changed }
            preview += merge.assistantPreview(comparedTo: target.path)
            if let approval = entry.readaptations?[agent] {
                try readapt(name, harness: agent, approval: approval, folder: output, reviewed: reviewed, preview: &preview)
            }
            let result = try checkedVariant(name, at: merge.path)
            guard entry.readaptations?[agent] != nil || result.fingerprint == reviewed else { throw FoundSkill.changed }
            steps.append(.publishUpdate(from: merge.path, to: target.path, previous: current.fingerprint, reviewed: result.fingerprint))
            entry.variants?[agent] = result.hash
            preview.append(.init(kind: .change, text: L("合併 \(agent) 的適配版，保留本機修改")))
        }
        return steps
    }

    /// Include uncommitted manual edits in the snapshot preceding an update or
    /// deletion, so its undo can restore the actual files the user had.
    func variantSnapshots(_ name: String, entry: LockEntry) -> [Step] {
        guard let variants = entry.variants else { return [] }
        return variants.keys.sorted().map { .include(store.variantRelativePath(name, harness: $0)) }
    }

    func retireVariants(_ name: String, entry: LockEntry, preview: inout [PreviewLine]) throws -> [Step] {
        guard let variants = entry.variants else { return [] }
        return try variants.keys.sorted().map { agent in
            let path = store.variantDir(name, harness: agent).path
            try ProjectInstallationLocation.checkTarget(path, under: store.root.path)
            guard !isSymlink(path), let fingerprint = try Scanner.removalFingerprint(at: path) else { throw FoundSkill.changed }
            preview.append(.init(kind: .remove, text: entry.independentBases?[agent] != nil ? L("將獨立版移到垃圾桶：\(short(path))") : L("將適配版移到垃圾桶：\(short(path))")))
            return .trashPath(path: path, fingerprint: fingerprint)
        }
    }

    func restoreVariants(_ name: String, entry: LockEntry, before commit: String, replacing: Bool,
                         preview: inout [PreviewLine]) throws -> [Step] {
        guard let variants = entry.variants else { return [] }
        var steps: [Step] = []
        for agent in variants.keys.sorted() {
            let path = store.variantDir(name, harness: agent).path
            try ProjectInstallationLocation.checkTarget(path, under: store.root.path)
            let relative = store.variantRelativePath(name, harness: agent)
            try store.git.run(["cat-file", "-e", "\(commit)^:\(relative)"])
            if !replacing {
                guard !FileManager.default.fileExists(atPath: path), !isSymlink(path) else { throw FoundSkill.changed }
                steps.append(.verifyEntry(path: path, link: nil))
            }
            preview.append(.init(kind: .add, text: L("從紀錄取回 \(agent) 的適配版")))
            steps.append(.createFromGit(commit: commit + "^", path: relative))
        }
        return steps
    }
}

private extension Store {
    func variantRelativePath(_ name: String, harness: String) -> String {
        "variants/\(SkillName.folder(name))/\(SkillName.folder(harness))"
    }
}
