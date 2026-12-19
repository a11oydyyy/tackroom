import Foundation
import Darwin

extension Operations {
    // MARK: Toggle

    public func planToggle(_ name: String, harness: String, on: Bool, base: Lockfile? = nil) -> Plan {
        let plan = planToggle(name, harness: harness, on: on, base: base, projectCache: nil)
        return recordShortcutRepair(plan, name: name, harness: harness, on: on)
    }

    private func recordShortcutRepair(_ original: Plan, name: String, harness: String, on: Bool) -> Plan {
        if case .scope = original.op { return original }
        guard case .patchLock(let base, let next, _)? = original.steps.dropLast().last,
              let before = base.skills[name], let after = next.skills[name],
              before.harnesses.contains(harness) == after.harnesses.contains(harness) else { return original }
        let shortcut = ShortcutRepair(harness: harness, on: on, before: before.entryFolders?[harness],
                                      after: after.entryFolders?[harness])

        var paths: [String] = []
        var entries: [String: RepairEntry] = [:]
        for step in original.steps {
            switch step {
            case .unlinkMatching(let path, let target):
                paths.append(path)
                entries[path] = RepairEntry(path: path, priorLink: target)
            case .link(let path, let target):
                if entries[path] == nil {
                    paths.append(path)
                    entries[path] = RepairEntry(path: path)
                }
                entries[path]?.newLink = target
            default: break
            }
        }
        let changes = paths.compactMap { entries[$0] }
        guard !changes.isEmpty || before != after else { return original }
        var plan = original
        plan.op = .repair(name: name, entries: changes, shortcut: shortcut)
        let checks: [Step] = changes.map { .verifyEntry(path: $0.path, link: $0.priorLink) }
        plan.steps = checks + [.verifySwitch(name: name, harness: harness, on: on)] + original.steps
        plan.recordEmptyCommit = true
        return plan
    }

    func planToggle(_ name: String, harness: String, on: Bool, base: Lockfile?, projectCache: ProjectScanCache?) -> Plan {
        let original = base ?? store.readLock()
        var lock = original
        let agent = globalTargets.first { $0.id == harness }
        let label = agent?.shortName ?? harness
        let title = on ? L("開啟 \(name)（\(label)）") : L("關閉 \(name)（\(label)）")
        func blocked(_ why: String) -> Plan {
            Plan(title: title, op: .toggle(name: name, harness: harness, on: on), actor: actor, preview: [], steps: [], blocker: why)
        }
        guard var entry = lock.skills[name] else { return blocked(L("「\(name)」尚未納入 Tackroom 管理。")) }
        if on, entry.removedUpstreamAt != nil { return blocked(L("請先將已下架的 skill 保留為本機副本。")) }
        guard let agent, agent.writeDir != nil else { return blocked(L("這個 agent 目前唯讀。")) }
        let target = store.location(of: name, entry: entry, harness: harness)
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        var operation = JournalOp.toggle(name: name, harness: harness, on: on)
        if on, let deployments = entry.projectDeployments, deployments.contains(where: { $0.harness == harness }) {
            let prior = entry
            let remaining = deployments.filter { $0.harness != harness }
            entry.projectDeployments = remaining.isEmpty ? nil : remaining
            do {
                try retargetProjectDeployments(name: name, from: prior, to: &entry, steps: &steps, preview: &preview)
                operation = .scope(names: [name])
            } catch { return blocked(error.localizedDescription) }
        }
        let paths = entryPaths(agent, name: name, entry: entry)
        guard !paths.isEmpty else { return blocked(L("找不到有效的 agent 入口。")) }
        // 舊版可能在原入口旁多建了一個以名稱命名的捷徑；重新開啟只需要原入口。
        let canonical = linkPath(agent, name)
        let hasLegacyDuplicate = entry.entryFolders?[harness] == nil && paths.count > 1 && paths.contains { $0 == canonical }
        let wanted = hasLegacyDuplicate ? paths.filter { $0 != canonical } : paths
        rememberPaths(wanted, agent: harness, name: name, entry: &entry)
        let flat = isRegularFile(target)
        if on && wanted.contains(where: { needsFolder(agent, link: $0, flat: flat) }) {
            steps.append(flatFolderStep(name: name, entry: entry))
        }
        for link in paths {
            let destination = needsFolder(agent, link: link, flat: flat) ? store.flatFolder(name) : target
            if on && wanted.contains(link) {
                if FileManager.default.fileExists(atPath: link) || isSymlink(link) {
                    if Paths.pointsTo(link, destination) { continue }
                    if destination != target, Paths.pointsTo(link, target),
                       let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: link) {
                        steps.append(.unlinkMatching(path: link, link: raw))
                        steps.append(.link(at: link, to: destination))
                    } else {
                        return blocked(L("\(agent.name) 已經有另一個同名的 skill：\(short(link))"))
                    }
                } else {
                    steps.append(.link(at: link, to: destination))
                    preview.append(PreviewLine(kind: .add, text: L("新增捷徑 \(short(link))")))
                }
            } else {
                if isSymlink(link) {
                    if let child = nestedDependent(in: link, adapter: agent, lock: original) {
                        return blocked(L("這個入口仍由子 skill「\(child)」使用。"))
                    }
                    guard store.isManagedLink(link, name: name, source: target), let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else {
                        return blocked(L("\(short(link)) 指向別的地方，Tackroom 不會動它。"))
                    }
                    steps.append(.unlinkMatching(path: link, link: raw))
                    preview.append(PreviewLine(kind: .remove, text: L("移除捷徑 \(short(link))")))
                } else if FileManager.default.fileExists(atPath: link) {
                    return blocked(L("\(short(link)) 是一般資料夾，不是 Tackroom 建的捷徑。"))
                }
            }
        }
        if let why = sharedLinkBlocker(steps[...], cache: projectCache) { return blocked(why) }
        if on {
            if !entry.harnesses.contains(harness) { entry.harnesses.append(harness) }
        } else {
            entry.harnesses.removeAll { $0 == harness }
        }
        if on, hasFlatCopy(agent, name: name), !wanted.contains(linkPath(agent, name)! + ".md") {
            return blocked(L("\(agent.name) 已經有另一個同名的 skill：\(short((writeDir(agent)! as NSString).appendingPathComponent(SkillName.folder(name) + ".md")))"))
        }
        preview += otherCopyLines(agent, name: name, on: on, entry: entry)
        if !on, !steps.isEmpty, harness != SharedSkills.id {
            let removed = Set(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
            for (project, all) in projectPlacements(agent, cache: projectCache) {
                let placements = all.filter { $0.copy.name == name }
                let remaining = Inventory.afterRemoving(removed, from: placements, adapter: agent)
                for p in remaining where p.scope == .project && (p.state.isActive || p.state == .runtimeCandidate) {
                    preview.append(PreviewLine(kind: .warning,
                        text: L("關閉後，專案「\(project.name)」仍可使用同名副本：\(short(p.copy.entryPath))")))
                }
            }
        }
        let readers = sharedReaders(of: agent).joined(separator: L("、"))
        if !steps.isEmpty && harness == SharedSkills.id {
            preview.append(sharedImpact(on: on))
        } else if !steps.isEmpty && !readers.isEmpty {
            preview.append(PreviewLine(kind: .warning, text: on ? L("\(readers) 也會讀取此份") : L("\(readers) 也將無法讀取此份")))
        }
        lock.skills[name] = entry
        steps += [.patchLock(base: original, new: lock), .commit(title)]
        return Plan(title: title, op: operation, actor: actor,
                    preview: preview, steps: steps, blocker: nil)
    }

    /// 舊版把不支援單檔的 agent 直接連到 Markdown。只修復有登記且仍指向原件的捷徑。
    public func repairLegacyFlatLinks() throws {
        func candidates(_ lock: Lockfile) -> [(String, String)] {
            var result: [(String, String)] = []
            for (name, entry) in lock.skills {
                let source = store.location(of: name, entry: entry)
                guard isRegularFile(source) else { continue }
                for agent in writable where entry.harnesses.contains(agent.id) {
                    if entryPaths(agent, name: name, entry: entry).contains(where: {
                        needsFolder(agent, link: $0, flat: true) && isSymlink($0) && Paths.pointsTo($0, source)
                    }) { result.append((name, agent.id)) }
                }
            }
            return result
        }
        guard !candidates(store.readLock()).isEmpty else { return }
        try withWriter {
            guard !FileManager.default.fileExists(atPath: pendingURL.path) else { return }
            for (name, agent) in candidates(store.readLock()) {
                var plan = planToggle(name, harness: agent, on: true)
                if let blocker = plan.blocker { throw TackroomError.conflict(blocker) }
                plan.op = .setting(name: name)
                plan.title = L("修復單檔 skill 入口：\(name)")
                plan.steps[plan.steps.count - 1] = .commit(plan.title)
                try run(Pending(plan: plan, done: 0), resuming: false)
            }
        }
    }

    /// Each known project's skills for one agent, scanned once per batch.
    private func projectPlacements(_ agent: HarnessAdapter, cache: ProjectScanCache?) -> [(Project, [Placement])] {
        if let hit = cache?.byAgent[agent.id] { return hit }
        let projects = ProjectList(url: home.appendingPathComponent("Library/Application Support/Tackroom/projects.json")).load()
        let known = projects + ProjectReceipts(store: store, adapters: adapters, registered: projects).knownProjects
        var visited = Set<String>()
        var out: [(Project, [Placement])] = []
        for project in known where visited.insert(Paths.realpath(project.path) ?? project.path).inserted {
            let (_, results) = Inventory.scan(project: project, adapters: [agent], forReading: true)
            out.append((project, results.flatMap(\.placements)))
        }
        cache?.byAgent[agent.id] = out
        return out
    }

    /// Many switches in one confirmation and one Activity entry. Switches
    /// already as asked (entries in place) are left out; ones that can't be
    /// made (not managed, read-only agent, an entry another switch in the
    /// batch also uses) are listed and skipped. `strict` (undo): any skip
    /// stops the whole plan, so a partial undo is never recorded as done.
    public func planToggleMany(_ changes: [ToggleChange], title: String? = nil, strict: Bool = false) -> Plan {
        planToggleMany(changes, title: title, strict: strict, base: nil)
    }

    func planToggleMany(_ changes: [ToggleChange], title: String? = nil, strict: Bool, base: Lockfile?) -> Plan {
        let original = base ?? store.readLock()
        var lock = original
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        var skipped: [String] = []
        var done: [ToggleChange] = []
        var claimed: [String: String] = [:]
        let cache = ProjectScanCache()
        func isLockStep(_ s: Step) -> Bool {
            switch s { case .patchLock, .commit, .commitAs: return true; default: return false }
        }
        var repaired: [String] = []
        var tidied: [String] = []
        var verifies: [Step] = []
        for change in changes {
            let agent = globalTargets.first { $0.id == change.harness }?.shortName ?? change.harness
            let plan = planToggle(change.name, harness: change.harness, on: change.on, base: lock, projectCache: cache)
            if let blocker = plan.blocker {
                skipped.append(L("略過 \(change.name)（\(agent)）：\(blocker)"))
                continue
            }
            guard case .patchLock(_, let next, _)? = plan.steps.first(where: { if case .patchLock = $0 { return true }; return false }) else { continue }
            let fileSteps = plan.steps.filter { !isLockStep($0) }
            // Already as asked with its entries in place. A single-file skill's
            // wrapper step changes nothing when its SKILL.md already points home.
            // Its target is written relative to the wrapper folder, as the step reads it.
            var occupied = false
            let changesFiles = fileSteps.contains { step in
                if case .ensureFlatDocument(let folder, let target) = step {
                    // The same test the step itself makes: only SKILL.md, linked
                    // with exactly this target. Anything else there can't be fixed.
                    let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                    if contents == ["SKILL.md"],
                       (try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/SKILL.md")) == target { return false }
                    if !contents.isEmpty { occupied = true }
                    return true
                }
                return true
            }
            if occupied {
                skipped.append(L("略過 \(change.name)（\(agent)）：單檔 skill 的 SKILL.md 已被別的檔案佔用。"))
                continue
            }
            if !changesFiles && next == lock { continue }
            // Two switches in one batch writing the same entry would clash half
            // way. Compared the way the disk compares names (most Mac disks
            // ignore case).
            let touched = Set(fileSteps.flatMap(\.writtenPaths).map(Self.clashKey))
            if let other = touched.compactMap({ claimed[$0] }).first(where: { $0 != change.name }) {
                skipped.append(L("略過 \(change.name)（\(agent)）：和 \(other) 用到同一個入口，請分開處理。"))
                continue
            }
            for path in touched { claimed[path] = change.name }
            // Was the switch itself flipped, or only its entries tidied (a
            // missing one put back, a stray one taken away)?
            let wasOn = lock.skills[change.name]?.harnesses.contains(change.harness) == true
            let repairOnly = wasOn == change.on
            if repairOnly {
                // Done only if the switch is still so when confirmed; never undone as a switch.
                verifies.append(.verifySwitch(name: change.name, harness: change.harness, on: change.on))
                repaired.append(L("整理 \(change.name) 的入口（\(agent)）"))
                tidied.append(change.name)
            }
            steps += fileSteps
            let lines = plan.preview.filter { $0.kind != .warning }
            preview += lines.isEmpty
                ? [PreviewLine(kind: .change, text: change.on ? L("開啟 \(change.name)（\(agent)）") : L("關閉 \(change.name)（\(agent)）"))]
                : lines
            preview += plan.preview.filter { $0.kind == .warning }
            lock = next
            if !repairOnly { done.append(change) }
        }
        let onCount = done.filter(\.on).count
        let title = title ?? (done.isEmpty ? L("整理 \(tidied.count) 個 skill 的入口")
                              : onCount == done.count ? L("開啟 \(done.count) 個 skill 開關")
                              : onCount == 0 ? L("關閉 \(done.count) 個 skill 開關") : L("切換 \(done.count) 個 skill 開關"))
        // Entries put back leave the record unchanged; a small note in the
        // store keeps them in History all the same.
        if !repaired.isEmpty {
            let note = store.root.appendingPathComponent("repairs/\(UUID().uuidString.prefix(8).lowercased()).json").path
            let body = (try? JSONEncoder().encode(repaired)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            steps.append(.writeFile(path: note, contents: body))
        }
        // Every switch check first, so a stale preview stops before any write.
        steps = verifies + steps
        // One record update for the whole batch.
        steps += [.patchLock(base: original, new: lock), .commit(title)]
        preview += skipped.map { PreviewLine(kind: .keep, text: $0) }
        // Warnings repeat when many skills share a folder; keep each once.
        var seen = Set<String>()
        preview = preview.filter { seen.insert($0.id).inserted }
        let blocker: String? = strict && !skipped.isEmpty ? L("無法完整復原：") + skipped[0]
            : done.isEmpty && repaired.isEmpty ? (skipped.first ?? L("沒有需要切換的開關。")) : nil
        // Only entries put back: kept in History, nothing to undo.
        let op: JournalOp = steps.contains(where: { if case .projectScope = $0 { return true }; return false })
            ? .scope(names: Set(done.map(\.name)).sorted())
            : .toggleMany(changes: done, tidied: tidied.isEmpty ? nil : tidied)
        return Plan(title: title, op: op, actor: actor, preview: preview, steps: steps, blocker: blocker)
    }
}

extension Operations {
    /// A path as its disk tells names apart: without case unless the disk
    /// is case-sensitive (asked of the nearest folder that exists).
    static func clashKey(_ path: String) -> String {
        let standard = URL(fileURLWithPath: path).standardizedFileURL
        var probe = standard.deletingLastPathComponent()
        while probe.path != "/" && !FileManager.default.fileExists(atPath: probe.path) { probe = probe.deletingLastPathComponent() }
        let sensitive = (try? probe.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? false
        return sensitive ? standard.path : standard.path.lowercased()
    }
}

/// Scans reused across one batch of switches.
final class ProjectScanCache {
    var byAgent: [String: [(Project, [Placement])]] = [:]
    var sharedDependencies: [Bool: [String: Set<String>]] = [:]
}
