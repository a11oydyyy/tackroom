import Foundation

/// What deleting one or more skills will do, worked out before anything is
/// written. Each skill can take up to two plans: its Tackroom copy (and the
/// agent links to it) and copies Tackroom does not manage. Several plans run
/// as one batch, so Activity can restore them together.
public struct DeleteReview: Sendable {
    public struct Section: Sendable, Hashable {
        public let name: String
        public let lines: [PreviewLine]
    }

    /// Stands in for the review in the app's confirmation slot; never run itself.
    public let confirmation: Plan
    public let sections: [Section]
    /// Set when more than one plan runs; Activity restores the batch together.
    public let batch: String?
    let items: [Plan]

    public var names: [String] { sections.map(\.name) }
}

extension Operations {
    // MARK: Delete

    /// Deletes skills everywhere Tackroom may write: links to a managed copy are
    /// removed and the copy goes to the Trash; folders Tackroom does not manage
    /// are kept in the store first, then moved to the Trash. Links into the
    /// user's own folders are removed and the folders left alone.
    public func prepareDelete(_ groups: [SkillGroup]) -> DeleteReview {
        let lock = store.readLock()
        var items: [Plan] = []
        var sections: [DeleteReview.Section] = []
        var blocker: String?
        for group in groups {
            var lines: [PreviewLine] = []
            var plans: [Plan] = []
            let (losing, keeping) = loadingAfterDelete(group)
            if !losing.isEmpty {
                lines.append(PreviewLine(kind: .remove, text: L("\(losing.joined(separator: L("、"))) 將不再載入此 skill")))
            }
            if !keeping.isEmpty {
                lines.append(PreviewLine(kind: .keep, text: L("\(keeping.joined(separator: L("、"))) 仍會從 Tackroom 無法修改的資料夾載入此 skill")))
            }
            if lock.skills[group.name] != nil {
                plans.append(planRemove(group.name))
            }
            let copies = planRemoveCopies(group, entry: nil)
            // A managed skill with nothing else to remove keeps only the copies' notes on read-only
            // folders; a copy that can't safely go still stops the whole deletion.
            var nothingElse = true
            if case .repair(_, let entries, _) = copies.op { nothingElse = entries.isEmpty }
            let notesOnly = copies.blocker != nil && !plans.isEmpty && nothingElse
            if !notesOnly { plans.append(copies) }
            for plan in plans {
                lines += plan.preview
                if let reason = plan.blocker {
                    lines.append(PreviewLine(kind: .warning, text: reason))
                    blocker = blocker ?? L("「\(group.name)」：\(reason)")
                }
            }
            if notesOnly { lines += copies.preview }
            sections.append(.init(name: group.name, lines: lines))
            items += plans.map { $0.retitled(L("刪除 \(group.name)")) }
        }
        let title = groups.count == 1 ? L("刪除「\(groups[0].name)」") : L("刪除 \(groups.count) 個 skill")
        if groups.isEmpty { blocker = L("沒有選取 skill。") }
        let batch = items.count > 1 ? UUID().uuidString.lowercased() : nil
        if let batch { items = items.map { var p = $0; p.batch = batch; return p } }
        var confirmation = Plan(title: title, op: .setting(name: ""), actor: actor,
                                preview: sections.flatMap(\.lines), steps: [], blocker: blocker).made(with: self)
        confirmation.confirmTitle = L("移到垃圾桶")
        return DeleteReview(confirmation: confirmation, sections: sections, batch: batch, items: items)
    }

    /// Runs a confirmed review, one plan at a time.
    public func delete(_ review: DeleteReview) throws {
        if let blocker = review.confirmation.blocker { throw TackroomError.conflict(blocker) }
        try WorkProgress.forEachItem(review.items) { index, plan in
            do { try execute(plan) } catch {
                guard review.items.count > 1 else { throw error }
                throw TackroomError.conflict(L("第 \(index + 1) 項「\(plan.title)」未完成：\(error.localizedDescription)"))
            }
        }
    }

    /// Removes copies of a skill Tackroom does not manage: the one at `entry`
    /// or (with `entry` nil) every copy. A folder is kept in the store before it
    /// goes to the Trash, so Activity can put it back exactly.
    public func planRemoveCopies(_ group: SkillGroup, entry: String?) -> Plan {
        let global = group.placements.filter { $0.scope == .global && !$0.isHarnessOwned }
        let active = global.filter { $0.state.isActive }
        let readers = entry.map { path in names(of: active.filter { $0.copy.entryPath == path }.map(\.harnessID)) } ?? []
        let title = entry == nil ? L("刪除 \(group.name)") : L("從 \(readers.joined(separator: L("、"))) 移除 \(group.name)")
        var preview: [PreviewLine] = []
        var entries: [RepairEntry] = []
        var checks: [Step] = []
        var seen: Set<String> = []
        var after: [PreviewLine] = []
        let id = UUID().uuidString.prefix(8).lowercased()
        if let entry {
            // Say who stops loading it, and who still has another copy.
            let here = Set(active.filter { $0.copy.entryPath == entry }.map(\.harnessID))
            let elsewhere = Set(active.filter { $0.copy.entryPath != entry }.map(\.harnessID))
            let losing = names(of: Array(here.subtracting(elsewhere))), keeping = names(of: Array(here.intersection(elsewhere)))
            if !losing.isEmpty {
                preview.append(PreviewLine(kind: .remove, text: L("\(losing.joined(separator: L("、"))) 將不再載入此 skill")))
            }
            if !keeping.isEmpty {
                after.append(PreviewLine(kind: .keep, text: L("\(keeping.joined(separator: L("、"))) 仍會從其他資料夾載入此 skill")))
            }
            let untouched = names(of: Array(elsewhere.subtracting(here)))
            if !untouched.isEmpty {
                after.append(PreviewLine(kind: .keep, text: L("\(untouched.joined(separator: L("、"))) 不受影響")))
            }
        }
        // One entry reached through two folder links is removed once.
        // A writable path first, so an entry also reached through a read-only one is still removed.
        let candidates = global.filter { entry == nil || $0.copy.entryPath == entry }
        for p in candidates.filter({ isWritableEntry($0.copy.entryPath) }) + candidates.filter({ !isWritableEntry($0.copy.entryPath) })
        where seen.insert(physical(p.copy.entryPath)).inserted {
            let copy = p.copy
            if isManagedEntry(copy) { continue }
            let agent = adapters.first { $0.id == p.harnessID }?.name ?? p.harnessID
            guard isWritableEntry(copy.entryPath) else {
                preview.append(PreviewLine(kind: .keep, text: L("\(agent) 的資料夾 Tackroom 僅能檢視，保持原樣：\(short(copy.entryPath))")))
                continue
            }
            if copy.isSymlink, let target = copy.linkTarget {
                checks.append(.verifyEntry(path: copy.entryPath, link: target))
                entries.append(RepairEntry(path: copy.entryPath, priorLink: target))
                if copy.isBrokenLink {
                    preview.append(PreviewLine(kind: .remove, text: L("\(agent)：移除失效的捷徑 \(short(copy.entryPath))")))
                } else {
                    preview.append(PreviewLine(kind: .remove, text: L("\(agent)：移除捷徑 \(short(copy.entryPath))")))
                    preview.append(PreviewLine(kind: .keep, text: L("捷徑指向的資料夾保持不變：\(short(copy.resolvedPath ?? target))")))
                }
            } else {
                checks.append(.verifyNotLink(copy.entryPath))
                if let hash = copy.contentHash { checks.append(.verifyUnchanged(path: copy.entryPath, hash: hash)) }
                entries.append(RepairEntry(path: copy.entryPath, backup: "repairs/\(id)/\(entries.count)"))
                preview.append(PreviewLine(kind: .remove, text: L("\(agent)：移到垃圾桶 \(short(copy.entryPath))")))
            }
        }
        var plan = repairPlan(title: title, name: group.name, entries: entries, preview: preview + after, checks: checks,
                              empty: entry == nil ? L("此 skill 不在 Tackroom 可修改的資料夾。") : L("這份 skill 不在 Tackroom 可修改的資料夾。"))
        plan.confirmTitle = entry == nil ? L("移到垃圾桶") : L("移除")
        if plan.blocker == nil { plan.blocker = folderBlocker(group, entries: entries) }
        return plan
    }

    /// Why a folder bound for the Trash can't go: another entry this plan
    /// leaves still reaches into it (a link from another agent), or it holds
    /// another skill of its own.
    private func folderBlocker(_ group: SkillGroup, entries: [RepairEntry]) -> String? {
        let removed = Set(entries.map { physical($0.path) })
        let folders = entries.filter { $0.backup != nil }.map { physical($0.path) }
        guard !folders.isEmpty else { return nil }
        let inside = { (path: String) in folders.contains { path == $0 || path.hasPrefix($0 + "/") } }
        let reaching = group.placements.filter { p in
            !removed.contains(physical(p.copy.entryPath)) && p.copy.resolvedPath.map { inside(physical($0)) } == true
                && physical(p.copy.entryPath) != physical(p.copy.resolvedPath ?? "")
        }
        if !reaching.isEmpty {
            let agents = names(of: reaching.map(\.harnessID))
            return L("\(agents.joined(separator: L("、"))) 透過捷徑使用這個資料夾，移走會使其失效。請改為刪除整個 skill，或先處理那些捷徑。")
        }
        for folder in folders {
            if let nested = nestedSkill(in: folder) {
                return L("資料夾內還有另一個 skill（\(short(nested))），移走會一併帶走它。請先另行處理。")
            }
        }
        return nil
    }

    /// The first SKILL.md below a folder's own, if any (links are not followed).
    private func nestedSkill(in folder: String) -> String? {
        let root = URL(fileURLWithPath: folder)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in walker {
            if url.lastPathComponent == "SKILL.md", url.deletingLastPathComponent().standardizedFileURL.path != root.standardizedFileURL.path {
                return url.deletingLastPathComponent().path
            }
        }
        return nil
    }

    /// A path with its folder's links resolved, the entry itself left as is.
    private func physical(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let parent = Paths.realpath(url.deletingLastPathComponent().path) ?? url.deletingLastPathComponent().path
        return parent + "/" + url.lastPathComponent
    }

    /// Agent names in adapter order.
    private func names(of ids: [String]) -> [String] {
        let set = Set(ids)
        return adapters.filter { set.contains($0.id) }.map(\.name)
    }

    /// Agents that load the skill now, by name, in adapter order: those that
    /// lose it with every copy deleted, and those that still have one in a
    /// folder Tackroom can't change.
    /// Worked out from what each agent loads once the removable copies are gone,
    /// so a copy it set aside for now and would load next counts too.
    private func loadingAfterDelete(_ group: SkillGroup) -> (losing: [String], keeping: [String]) {
        let global = group.placements.filter { $0.scope == .global && !$0.isHarnessOwned }
        // Entries as the plan removes them: one reached through a linked folder goes too.
        let removed = Set(global.filter { isManagedEntry($0.copy) || isWritableEntry($0.copy.entryPath) }.map { physical($0.copy.entryPath) })
        var losing: [String] = [], keeping: [String] = []
        for adapter in adapters {
            let mine = global.filter { $0.harnessID == adapter.id }
            guard mine.contains(where: { $0.state.isActive }) else { continue }
            let after = Inventory.afterRemoving([], from: mine.filter { !removed.contains(physical($0.copy.entryPath)) }, adapter: adapter)
            if after.contains(where: { $0.state.isActive }) { keeping.append(adapter.id) } else { losing.append(adapter.id) }
        }
        return (names(of: losing), names(of: keeping))
    }
}

extension Plan {
    /// The same plan recorded under another Activity title.
    func retitled(_ new: String) -> Plan {
        var plan = self
        plan.title = new
        if case .commit = plan.steps.last { plan.steps[plan.steps.count - 1] = .commit(new) }
        return plan
    }
}
