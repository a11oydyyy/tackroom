import Foundation

/// One agent entry a repair changed, with what it was before, so the repair
/// can be undone from Activity.
public struct RepairEntry: Codable, Sendable, Hashable {
    /// The entry in the agent's folder.
    public var path: String
    /// Where the entry pointed before (a link), if it was one.
    public var priorLink: String?
    /// A real folder that was replaced is kept in the store at this path (relative to the store).
    public var backup: String?
    /// Where the entry points after the repair; nil when it was removed.
    public var newLink: String?
}

/// The shortcut repair's receipt change for one agent.
public struct ShortcutRepair: Codable, Sendable, Hashable {
    var harness: String
    var on: Bool
    var before: [String]?
    var after: [String]?
}

/// Fixes for the notices Tackroom shows. Each one only touches entries in
/// agent folders Tackroom may write to, goes through the usual preview and
/// is recorded so it can be undone.
extension Operations {
    /// Removes links whose target is gone.
    public func planRemoveBrokenLinks(_ group: SkillGroup) -> Plan {
        let title = L("移除 \(group.name) 失效的捷徑")
        var entries: [RepairEntry] = []
        var preview: [PreviewLine] = []
        var checks: [Step] = []
        var seen: Set<String> = []
        for p in group.placements where p.copy.isBrokenLink && !p.isHarnessOwned && seen.insert(p.copy.entryPath).inserted {
            guard let target = p.copy.linkTarget, isRemovableLink(p.copy.entryPath) else {
                preview.append(PreviewLine(kind: .keep, text: L("不在 Tackroom 可以修改的資料夾，保持原樣：\(short(p.copy.entryPath))")))
                continue
            }
            let parent = URL(fileURLWithPath: (p.copy.entryPath as NSString).deletingLastPathComponent, isDirectory: true)
            checks.append(.verifyGone(URL(fileURLWithPath: target, relativeTo: parent).standardizedFileURL.path))
            entries.append(RepairEntry(path: p.copy.entryPath, priorLink: target))
            preview.append(PreviewLine(kind: .remove, text: L("移除捷徑 \(short(p.copy.entryPath))（指向已不存在的 \(short(target))）")))
        }
        return repairPlan(title: title, name: group.name, entries: entries, preview: preview, checks: checks,
                          empty: L("沒有 Tackroom 可以移除的失效捷徑。"))
    }

    public func canRepairBrokenLinks(_ group: SkillGroup) -> Bool {
        group.managementEntry == nil && group.placements.contains(where: isPersonalBrokenLink)
    }

    private func isPersonalBrokenLink(_ p: Placement) -> Bool {
        p.scope == .global && !p.isHarnessOwned && p.copy.isBrokenLink && p.copy.linkTarget != nil &&
        p.rootPath != SharedSkills.path(in: home) &&
        p.copy.entryPath == (p.rootPath as NSString).appendingPathComponent(SkillName.folder(p.copy.name)) &&
        adapters.contains { $0.id == p.harnessID && writeDir($0) == p.rootPath }
    }

    public func planRepairBrokenLinks(_ group: SkillGroup, targetPath: String) -> Plan {
        let name = group.name
        let title = L("修復 \(name) 失效的捷徑")
        func blocked(_ reason: String) -> Plan {
            Plan(title: title, op: .repair(name: name, entries: []), actor: actor, preview: [], steps: [], blocker: reason)
        }
        let lock = store.readLock()
        guard group.managementEntry == nil, lock.skills[name] == nil else {
            return blocked(L("無法直接修復已納管的捷徑。請先檢查它的管理設定。"))
        }
        let storeRoot = Paths.resolveAllowingMissing(store.root).path
        let plugins = PluginLocations(home: home, resolvingInstallations: true)
        guard let target = Paths.realpath(targetPath), !plugins.contains(target), !target.hasPrefix(storeRoot + "/"),
              let header = try? SkillReader.lookupHeader(at: target, flat: false),
              let skill = Frontmatter.parse(header), skill.name == name, skill.description?.isEmpty == false,
              let fingerprint = try? Scanner.removalFingerprint(at: target, forInstall: true) else {
            return blocked(L("請選擇含有效 SKILL.md 且名稱為「\(name)」的資料夾。"))
        }
        var entries: [RepairEntry] = []
        var preview: [PreviewLine] = []
        var checks: [Step] = [.verifyRemovedInstallation(name: name, project: nil),
                              .verifyRemovalFingerprint(path: target, fingerprint: fingerprint)]
        var seen = Set<String>()
        for p in group.placements where isPersonalBrokenLink(p) {
            let path = p.copy.entryPath
            let entry = physical(path)
            guard seen.insert(entry).inserted, let prior = p.copy.linkTarget else { continue }
            let parent = URL(fileURLWithPath: p.rootPath, isDirectory: true)
            let missing = URL(fileURLWithPath: prior, relativeTo: parent).standardizedFileURL
            let old = Paths.resolveAllowingMissing(missing).path
            guard !isSymlink(p.rootPath), FileManager.default.isWritableFile(atPath: p.rootPath),
                  !entry.hasPrefix(storeRoot + "/"), !plugins.contains(entry), isRemovableLink(path), !plugins.contains(old),
                  !old.hasPrefix(storeRoot + "/"), !lock.skills.values.contains(where: {
                      $0.entryFolders?[p.harnessID]?.contains(name) == true || $0.linkedPath == old
                  }) else {
                preview.append(.init(kind: .keep, text: L("保留 \(short(path))")))
                continue
            }
            do {
                try verifyEntry(path, expected: prior)
                try verifyEntry(missing.path, expected: nil)
            } catch {
                return blocked(L("入口已變更：\(short(path))"))
            }
            checks += [.verifyNotLink(p.rootPath), .verifyEntry(path: path, link: prior), .verifyEntry(path: missing.path, link: nil)]
            entries.append(RepairEntry(path: path, priorLink: prior, newLink: target))
            preview.append(.init(kind: .change, text: L("將捷徑 \(short(path)) 從 \(short(prior)) 改指向 \(short(target))")))
            let others = readers(of: path).filter { $0.id != p.harnessID && $0.isPresent }
            if !others.isEmpty {
                preview.append(.init(kind: .warning, text: L("\(others.map(\.name).joined(separator: L("、"))) 也會讀取此份")))
            }
        }
        return repairPlan(title: title, name: name, entries: entries, preview: preview, checks: checks,
                          empty: L("沒有可安全修復的失效捷徑。只能修改個別 agent 的全域個人捷徑。"))
    }

    /// What can be done about an agent loading the same skill twice. Nothing is
    /// offered when nothing would change (two real folders, read-only places).
    public enum DuplicateRemedy: Equatable, Sendable {
        /// An extra link of the user's own can go.
        case removeLinks
        /// The extra one is the agent's own managed shortcut: the same content
        /// stays readable in another folder, so its switch can be turned off.
        case turnOff
    }

    /// Looks at the entries only; the plans compare every file before any change.
    public func duplicateRemedy(_ group: SkillGroup, harness: String) -> DuplicateRemedy? {
        duplicateReview(group, harness: harness).remedy
    }

    /// 比較頁沿用修復預覽的保留原因，避免用檔案內容相同推斷捷徑可以移除。
    public func duplicateReview(_ group: SkillGroup, harness: String) -> (remedy: DuplicateRemedy?, reasons: [String: String]) {
        let repeated = group.duplicateGlobalCopies(for: harness).filter { $0.count > 1 }
        guard !repeated.isEmpty else { return (nil, [:]) }
        let lock = store.readLock()
        let throughs = linksPassedThrough(in: group)
        var reasons: [String: String] = [:]
        for same in repeated {
            let keep = duplicateKeeper(same, lock: lock)
            for p in same where p.copy.entryPath != keep.copy.entryPath {
                guard let reason = keepReason(p, harness: harness, in: group, throughs: throughs, removed: [], lock: lock)
                else { return (.removeLinks, [:]) }
                reasons[p.copy.entryPath] = reason
            }
        }
        guard let entry = lock.skills[group.name], entry.harnesses.contains(harness),
              let agent = adapters.first(where: { $0.id == harness }), agent.writeDir != nil else { return (nil, reasons) }
        let own = Set(entryPaths(agent, name: group.name, entry: entry).map(physical))
        let spare = repeated.contains { same in
            same.contains { own.contains(physical($0.copy.entryPath)) && isManagedEntry($0.copy, lock: lock) }
                && same.contains { !own.contains(physical($0.copy.entryPath)) }
        }
        return spare ? (.turnOff, [:]) : (nil, reasons)
    }

    /// Links other entries pass through on the way to their folder must stay.
    private func linksPassedThrough(in group: SkillGroup) -> Set<String> {
        Set(group.placements.flatMap { linkChain($0.copy.entryPath).dropFirst() })
    }

    /// Keep a managed entry, else a real folder, else the first one the agent reads.
    private func duplicateKeeper(_ same: [Placement], lock: Lockfile) -> Placement {
        same.first { isManagedEntry($0.copy, lock: lock) } ?? same.first { !$0.copy.isSymlink } ?? same[0]
    }

    /// Why an extra entry has to stay, or nil when its link can go.
    private func keepReason(_ p: Placement, harness: String, in group: SkillGroup, throughs: Set<String>,
                            removed: Set<String>, lock: Lockfile) -> String? {
        let path = p.copy.entryPath
        guard p.copy.isSymlink, p.copy.linkTarget != nil else { return L("保留原始檔案或資料夾：\(short(path))") }
        if isManagedEntry(p.copy, lock: lock) { return L("保留已納管的捷徑：\(short(path))") }
        if throughs.contains(path) { return L("其他捷徑依賴此路徑，保留 \(short(path))") }
        guard isRemovableLink(path) else { return L("不在 Tackroom 可以修改的資料夾，保持原樣：\(short(path))") }
        // Other agents reading the same folder must keep a copy of their own.
        let stranded = readers(of: path).filter { $0.id != harness && $0.isPresent }.filter { other in
            !group.placements.contains {
                $0.harnessID == other.id && $0.scope == .global && $0.state.isActive &&
                $0.copy.entryPath != path && !removed.contains($0.copy.entryPath)
            }
        }
        guard stranded.isEmpty else {
            return L("\(stranded.map(\.name).joined(separator: L("、"))) 僅從此處讀取，保持不變：\(short(path))")
        }
        return nil
    }

    /// The same agent loads two entries for the same folder or the same
    /// content: removes the extra links and keeps one (the one Tackroom manages, if any).
    public func planRemoveDuplicateLinks(_ group: SkillGroup, harness: String) -> Plan {
        let title = L("移除 \(group.name) 多餘的捷徑")
        // Global entries only: a project's copy does not stand in for a global one.
        let byContent = group.duplicateGlobalCopies(for: harness)
        var preview: [PreviewLine] = []
        var entries: [RepairEntry] = []
        var checks: [Step] = []
        let throughs = linksPassedThrough(in: group), lock = store.readLock()
        // The scan hash is only a candidate filter. Check every byte, link
        // destination and permission before offering to remove a shortcut.
        var fingerprints: [String: String] = [:]
        func fingerprint(_ copy: SkillCopy) -> String? {
            guard let path = copy.resolvedPath, Paths.realpath(copy.entryPath) == path,
                  copy.isSymlink == (copy.linkTarget != nil) else { return nil }
            if let cached = fingerprints[path] { return cached }
            let value = try? Scanner.removalFingerprint(at: path)
            fingerprints[path] = value
            return value
        }
        var verified = Set<String>()
        func verify(_ copy: SkillCopy, _ fingerprint: String) {
            if let link = copy.linkTarget {
                checks.append(.verifyEntry(path: copy.entryPath, link: link))
            } else {
                checks.append(.verifyNotLink(copy.entryPath))
            }
            if let path = copy.resolvedPath, verified.insert(path).inserted {
                checks.append(.verifyUpdateSource(path: path, fingerprint: fingerprint))
            }
        }
        var removed = Set<String>()
        for same in byContent where same.count > 1 {
            let keep = duplicateKeeper(same, lock: lock)
            preview.append(PreviewLine(kind: .keep, text: L("保留 \(short(keep.copy.entryPath))")))
            var checkedKeeper = false
            for p in same where p.copy.entryPath != keep.copy.entryPath {
                let path = p.copy.entryPath
                if let reason = keepReason(p, harness: harness, in: group, throughs: throughs, removed: removed, lock: lock) {
                    preview.append(.init(kind: .keep, text: reason))
                    continue
                }
                let target = p.copy.linkTarget, others = readers(of: path).filter { $0.id != harness && $0.isPresent }
                guard let expected = fingerprint(keep.copy), let candidate = fingerprint(p.copy), expected == candidate else {
                    preview.append(.init(kind: .keep, text: L("無法確認內容與權限完全相同，保留 \(short(path))")))
                    continue
                }
                if !checkedKeeper {
                    verify(keep.copy, expected)
                    checkedKeeper = true
                }
                verify(p.copy, expected)
                removed.insert(path)
                entries.append(RepairEntry(path: path, priorLink: target))
                preview.append(PreviewLine(kind: .remove, text: L("移除內容相同的捷徑 \(short(p.copy.entryPath))")))
                if !others.isEmpty {
                    preview.append(PreviewLine(kind: .warning, text: L("\(others.map(\.name).joined(separator: L("、"))) 也讀這個資料夾，之後改用自己資料夾裡的那一份")))
                }
            }
        }
        let empty: String
        if byContent.contains(where: { $0.count > 1 }) {
            empty = L("沒有可以安全移除的重複捷徑。下方列出保留原因。")
        } else if byContent.count < 2 {
            empty = L("只能移除全域個人資料夾中的重複捷徑。專案與外掛入口會保留。")
        } else if byContent.contains(where: { $0.first?.copy.contentHash == nil }) {
            empty = L("無法確認副本內容相同，已保留所有入口。")
        } else {
            empty = L("副本內容不同，已保留所有入口。")
        }
        if !entries.isEmpty && Set(byContent.compactMap { $0.first?.copy.contentHash }).count > 1 {
            preview.append(.init(kind: .warning, text: L("只移除內容相同的捷徑，保留其他版本。")))
        }
        return repairPlan(title: title, name: group.name, entries: entries, preview: preview, checks: checks,
                          empty: empty)
    }

    /// Managed skills keep their installation and use the chosen files as
    /// their base. For unmanaged skills the chosen folder remains the target.
    public func planUseOneCopy(_ group: SkillGroup, keepPath: String) -> Plan {
        var plan = versionPlan(group, keepPath: keepPath)
        guard plan.blocker == nil, let selected = Paths.realpath(keepPath),
              let hash = group.placements.first(where: { $0.copy.resolvedPath == selected })?.copy.contentHash else { return plan }
        // 只列出實際會改用另一版本的讀取者。保留的第三版、被遮蔽的入口和同內容搬移都不計。
        let writes = Set(plan.steps.compactMap { step -> String? in
            switch step {
            case .link(let path, _), .publishUpdate(_, let path, _, _): return physical(path)
            default: return nil
            }
        })
        let affected = Set(group.placements.compactMap { p -> String? in
            guard p.state.isActive, !p.isHarnessOwned, p.copy.contentHash != hash,
                  linkChain(p.copy.entryPath).contains(where: { writes.contains(physical($0)) }) else { return nil }
            return p.harnessID
        })
        let names = adapters.filter { affected.contains($0.id) }.map(\.name)
        if !names.isEmpty {
            plan.preview.insert(.init(kind: .change, text: L("\(names.joined(separator: L("、"))) 將改用此版本")), at: 0)
        }
        return plan
    }

    private func versionPlan(_ group: SkillGroup, keepPath: String) -> Plan {
        let title = L("變更 \(group.name) 的版本")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: keepPath, isDirectory: &isDir), isDir.boolValue else {
            // A single .md file (DSH's flat form) can't stand in for folder entries.
            return Plan(title: title, op: .repair(name: group.name, entries: []), actor: actor, preview: [], steps: [],
                        blocker: L("這一份是單一檔案格式，其他 agent 需要資料夾格式，無法直接共用。請改選另一份。"))
        }
        let original = store.readLock()
        if let displayed = group.managementEntry, displayed != original.skills[group.name] {
            return Plan(title: title, op: .repair(name: group.name, entries: []), actor: actor,
                        preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
        }
        if let entry = original.skills[group.name] {
            return managedComparison(group, keepPath: keepPath, entry: entry, original: original, title: title)
        }
        guard let pair = group.differingPair, let selected = Paths.realpath(keepPath),
              let winner = [pair.left.copy, pair.right.copy].first(where: { $0.resolvedPath == selected }),
              winner.contentHash == Scanner.hashFolder(selected).0 else {
            return Plan(title: title, op: .repair(name: group.name, entries: []), actor: actor,
                        preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
        }
        let hashes = Set([pair.left.copy, pair.right.copy].compactMap(\.contentHash))
        return redirectCopies(group, keepPath: selected, title: title, compared: hashes)
    }

    func redirectCopies(_ group: SkillGroup, keepPath: String, title: String, compared: Set<String>) -> Plan {
        let keepHash = Scanner.hashFolder(keepPath).0
        var preview: [PreviewLine] = [PreviewLine(kind: .keep, text: L("保留 \(short(keepPath))"))]
        var entries: [RepairEntry] = []
        var checks: [Step] = [.verifyUnchanged(path: keepPath, hash: keepHash)]
        var seen: Set<String> = []
        let id = UUID().uuidString.prefix(8).lowercased()
        for p in group.placements where p.state.isActive && !p.isHarnessOwned && p.scope == .global
            && seen.insert(p.copy.entryPath).inserted {
            let copy = p.copy
            guard let resolved = copy.resolvedPath, resolved != keepPath, copy.contentHash != keepHash else { continue }
            guard let hash = copy.contentHash, compared.contains(hash) else {
                preview.append(.init(kind: .keep, text: L("保留 \(short(copy.entryPath))")))
                continue
            }
            let agent = adapters.first { $0.id == p.harnessID }?.name ?? p.harnessID
            guard isWritableEntry(copy.entryPath), !copy.isFlatFile else {
                preview.append(PreviewLine(kind: .keep, text: L("\(agent) 的資料夾 Tackroom 目前只能查看，保持原樣：\(short(copy.entryPath))")))
                continue
            }
            if isManagedEntry(copy) {
                preview.append(PreviewLine(kind: .keep, text: L("由 Tackroom 管理的那一份保持原樣：\(short(copy.entryPath))")))
                continue
            }
            if copy.isSymlink, let target = copy.linkTarget {
                checks.append(.verifyEntry(path: copy.entryPath, link: target))
                entries.append(RepairEntry(path: copy.entryPath, priorLink: target, newLink: keepPath))
                preview.append(PreviewLine(kind: .change, text: L("捷徑改指向保留的那一份：\(short(copy.entryPath))")))
            } else {
                let backup = "repairs/\(id)/\(entries.count)"
                checks.append(.verifyNotLink(copy.entryPath))
                checks.append(.verifyUnchanged(path: copy.entryPath, hash: hash))
                entries.append(RepairEntry(path: copy.entryPath, backup: backup, newLink: keepPath))
                preview.append(PreviewLine(kind: .change, text: L("原資料夾移到垃圾桶，改成捷徑：\(short(copy.entryPath))")))
            }
        }
        return repairPlan(title: title, name: group.name, entries: entries, preview: preview, checks: checks,
                          empty: L("其他副本都不在 Tackroom 可以修改的資料夾。"))
    }

    func planUndoRepair(name: String, entries: [RepairEntry], commit: String) -> Plan {
        let title = L("恢復 \(name)")
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        for e in entries.reversed() {
            if let link = e.newLink {
                steps.append(.unlinkMatching(path: e.path, link: link))
            } else {
                steps.append(.verifyEntry(path: e.path, link: nil))
            }
            if let backup = e.backup {
                steps.append(.restoreFromGit(commit: commit, path: backup))
                steps.append(.createCopy(from: store.root.appendingPathComponent(backup).path, to: e.path))
                preview.append(PreviewLine(kind: .add, text: L("放回原資料夾 \(short(e.path))")))
            } else if let prior = e.priorLink {
                steps.append(.link(at: e.path, to: prior))
                preview.append(PreviewLine(kind: .add, text: L("放回捷徑 \(short(e.path))")))
            }
        }
        // Named after the commit, so working out the same undo twice gives the same steps.
        steps.append(.writeFile(path: store.root.appendingPathComponent("repairs/undo-\(commit.prefix(12)).json").path,
                                contents: record(entries, undo: true)))
        steps.append(.commit(title))
        // The record names folders as they were then; an agent may have moved
        // to another folder since, and nothing is put back where none reads.
        let folders = adapters.flatMap { a in a.globalRoots.map(\.path) + [a.writeDir, a.ownDir].compactMap { $0 } }
            .map(AdapterConfig.normalized)
        let gone = entries.filter { e in
            let p = AdapterConfig.normalized(e.path)
            return !folders.contains { p.hasPrefix($0 + "/") }
        }
        let blocker = gone.first.map { L("\(short($0.path)) 所在的資料夾已不是 agent 使用的位置，無法恢復。") }
        return Plan(title: title, op: .repair(name: name, entries: entries), actor: actor, preview: preview, steps: steps, blocker: blocker)
    }

    // MARK: Helpers

    func repairPlan(title: String, name: String, entries: [RepairEntry], preview: [PreviewLine],
                            checks: [Step] = [], empty: String) -> Plan {
        // Everything the preview relied on is checked again before the first write.
        var steps: [Step] = checks
        for e in entries {
            if let backup = e.backup {
                steps.append(.copyDir(from: e.path, to: store.root.appendingPathComponent(backup).path))
                steps.append(.trash(e.path))
            } else if let prior = e.priorLink {
                steps.append(.unlinkMatching(path: e.path, link: prior))
            }
            if let link = e.newLink { steps.append(.link(at: e.path, to: link)) }
        }
        steps.append(.writeFile(path: recordPath(), contents: record(entries, undo: false)))
        steps.append(.commit(title))
        return Plan(title: title, op: .repair(name: name, entries: entries), actor: actor, preview: preview, steps: steps,
                    blocker: entries.isEmpty ? empty : nil)
    }

    /// A small file in the store, so every repair is a commit in Activity.
    private func recordPath() -> String {
        store.root.appendingPathComponent("repairs/\(UUID().uuidString.prefix(8).lowercased()).json").path
    }

    private func record(_ entries: [RepairEntry], undo: Bool) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let body = (try? encoder.encode(entries)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "{\"undo\": \(undo), \"entries\": \(body)}\n"
    }

    /// A direct child of a global folder Tackroom may write to.
    func isWritableEntry(_ path: String) -> Bool {
        writable.contains { adapter in
            guard let dir = writeDir(adapter) else { return false }
            return relativeEntry(path, root: dir) != nil
                || relativeEntry(path, root: Paths.realpath(dir) ?? dir) != nil
        }
    }

    /// A link directly inside a global folder that only agents Tackroom may
    /// write for read (on this Mac). Removing such a link leaves its target alone.
    func isRemovableLink(_ path: String) -> Bool {
        let present = readers(of: path).filter(\.isPresent)
        return !present.isEmpty && present.allSatisfy { $0.writeDir != nil }
    }

    /// The entry is the one Tackroom's record for this skill points at
    /// (its store copy or, for a skill kept in your own folder, that folder).
    func isManagedEntry(_ copy: SkillCopy, lock: Lockfile? = nil) -> Bool {
        if pointsIntoStore(copy) { return true }
        guard let entry = (lock ?? store.readLock()).skills[copy.name], let resolved = copy.resolvedPath else { return false }
        let location = store.location(of: copy.name, entry: entry)
        return resolved == (Paths.realpath(location) ?? location)
    }

    /// The entry and every link it passes through on the way to its folder.
    func linkChain(_ path: String) -> [String] {
        var chain = [path], current = path
        while chain.count < 16, let next = try? FileManager.default.destinationOfSymbolicLink(atPath: current) {
            let parent = URL(fileURLWithPath: (current as NSString).deletingLastPathComponent, isDirectory: true)
            current = URL(fileURLWithPath: next, relativeTo: parent).standardizedFileURL.path
            chain.append(current)
        }
        return chain
    }

    /// Agents whose global user folders contain this entry directly.
    func readers(of entry: String) -> [HarnessAdapter] {
        let parent = (entry as NSString).deletingLastPathComponent
        let real = Paths.realpath(parent) ?? parent
        return adapters.filter { adapter in
            adapter.roots.contains { root in
                root.scope == .global && root.role != .builtin && Paths.glob(Paths.expand(root.path)).contains {
                    $0 == parent || (Paths.realpath($0) ?? $0) == real
                }
            }
        }
    }

    private func pointsIntoStore(_ copy: SkillCopy) -> Bool {
        guard copy.isSymlink, let resolved = copy.resolvedPath else { return false }
        let root = Paths.realpath(store.root.path) ?? store.root.path
        return resolved.hasPrefix(root + "/") || resolved.hasPrefix(store.root.path + "/")
    }
}
