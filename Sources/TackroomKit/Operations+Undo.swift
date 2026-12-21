import Foundation
import Darwin

public struct BatchUndoReview: Sendable {
    public let confirmation: Plan
    fileprivate let batch: String
    fileprivate let items: [Item]

    fileprivate struct Item: Sendable {
        let entry: ActivityEntry
        let plan: Plan
        let removalID: UUID
    }
}

extension Operations {
    // MARK: Undo

    public func planUndo(_ entry: ActivityEntry) -> Plan {
        planUndo(entry, lock: store.readLock())
    }

    func planUndo(_ entry: ActivityEntry, lock: Lockfile, tags: TagBook? = nil, removalID: UUID = UUID()) -> Plan {
        guard let project = entry.op?.project else {
            return planUndo(entry, project: nil, lock: lock, tags: tags, removalID: removalID)
        }
        do {
            if case .projectUpdate(_, _, _, _, let identity) = entry.op {
                return try projectList.withRegisteredProject(project.id, identity: identity) {
                    planUndo(entry, project: $0, lock: lock, tags: tags, removalID: removalID)
                }
            }
            return try project.withResolvedAccess { planUndo(entry, project: $0, lock: lock, tags: tags, removalID: removalID) }
        } catch {
            return blockedUndo(entry, error.localizedDescription)
        }
    }

    private func blockedUndo(_ entry: ActivityEntry, _ why: String) -> Plan {
        Plan(title: L("復原：\(entry.title)"), op: .undo(of: entry.id), actor: actor, preview: [], steps: [], blocker: why)
    }

    private func planUndo(_ entry: ActivityEntry, project: Project?, lock: Lockfile, tags: TagBook?, removalID: UUID) -> Plan {
        let title = L("復原：\(entry.title)")
        func blocked(_ why: String) -> Plan {
            blockedUndo(entry, why)
        }
        guard entry.canUndo, let op = entry.op else { return blocked(L("此紀錄無法復原。")) }
        func canReverseSwitch(_ name: String, _ harness: String, _ on: Bool) -> Bool {
            guard let current = lock.skills[name],
                  matchesInstallation(name, current: current, commit: entry.id, project: nil),
                  let prior = try? store.git.run(["show", "\(entry.id)^:tackroom.lock"]),
                  let previous = Lockfile.parse(prior).skills[name] else { return false }
            // A legacy shortcut repair could be recorded as a toggle without changing the switch.
            return current.harnesses.contains(harness) == on && previous.harnesses.contains(harness) != on
        }
        var plan: Plan
        switch op {
        case .versionChange(let name, let receipt):
            do { plan = try planUndoPackImport([name], receipt: receipt, entry: entry, lock: lock) }
            catch { return blocked(error.localizedDescription) }
        case .packImport(let names, let receipt):
            do { plan = try planUndoPackImport(names, receipt: receipt, entry: entry, lock: lock) }
            catch { return blocked(error.localizedDescription) }
        case .scope(let names):
            do { plan = try planUndoScope(names, entry: entry, lock: lock) }
            catch { return blocked(error.localizedDescription) }
        case .toggle(let name, let harness, let on):
            guard canReverseSwitch(name, harness, on) else { return blocked(L("此紀錄無法復原。")) }
            plan = planToggle(name, harness: harness, on: !on, base: lock)
        case .add(let name):
            plan = planRemove(name, base: lock)
        case .installMany(let names, _):
            var preview: [PreviewLine] = []
            var steps: [Step] = []
            var targets: [String: String] = [:]
            let current = project.map(store.readProjectLock) ?? lock
            let abandoned = abandonedRemovals(for: .undo(of: entry.id))
            var recovered = false
            for name in names.reversed() {
                if current.skills[name] == nil {
                    do {
                        if let progress = try completedInstallUndo(name, entry: entry, project: project, abandoned: abandoned) {
                            steps += progress
                            recovered = true
                            continue
                        }
                    } catch { return blocked(error.localizedDescription) }
                }
                let removal = project.map { planProjectRemove(name, project: $0, keepingAs: removalID) } ?? planRemove(name, base: lock)
                if let reason = removal.blocker { return blocked(reason) }
                guard matchesInstallation(name, commit: entry.id, removal: removal) else {
                    return blocked(L("這個名稱現在屬於另一次安裝，無法用這筆紀錄移除。"))
                }
                preview += removal.preview
                steps += removal.steps.dropLast()
                targets.merge(removal.projectUpdateTargets ?? [:]) { first, _ in first }
            }
            plan = Plan(title: title, op: .undo(of: entry.id), actor: actor,
                        preview: preview, steps: steps + [.commit(title)], blocker: nil)
            if project != nil { plan.projectUpdateTargets = targets }
            if recovered { plan.recordEmptyCommit = true }
        case .pin(let name, let wasPinned):
            guard let applied = (try? store.git.run(["show", "\(entry.id):tackroom.lock"])).flatMap({ Lockfile.parse($0).skills[name] }),
                  let current = lock.skills[name], current == applied else {
                return blocked(L("「\(name)」在預覽後已有變更，請重新檢視復原內容。"))
            }
            plan = planPin(name, pinned: wasPinned, original: lock)
            plan.preview = [PreviewLine(kind: .change, text: plan.title)]
        case .proposalTag(let edit):
            let change = edit.reversed
            do { try (tags ?? readTagBook()).verify(change) }
            catch { return blocked(error.localizedDescription) }
            let on = change.after.contains(change.tag)
            let text = Proposal(agent: actor, kind: .tag(name: change.name, tag: change.tag, on: on), reason: "").summary
            var preview = [PreviewLine(kind: on ? .add : .remove, text: text)]
            if change.removesTag {
                preview.append(PreviewLine(kind: .remove, text: L("刪除標籤「\(change.tag)」")))
            }
            plan = Plan(title: title, op: .undo(of: entry.id), actor: actor,
                        preview: preview, steps: [.editProposalTag(change), .commit(title)], blocker: nil)
        case .remove(let name):
            plan = planRestoreRemoved(name, removedIn: entry.id, base: lock)
        case .adopt(let name, let originals, let links):
            plan = planUnadopt(name, originals: originals, links: links, commit: entry.id)
        case .projectAdd(let name, _):
            guard let project else { return blocked(L("此紀錄無法復原。")) }
            plan = planProjectRemove(name, project: project, keepingAs: removalID)
        case .projectRemove(let name, let recordedProject):
            guard let project else { return blocked(L("此紀錄無法復原。")) }
            plan = planProjectRestore(name, project: project, recordedProject: recordedProject, removedIn: entry.id)
        case .update(let name, let renamed):
            plan = planRevertUpdate(name, updatedIn: entry.id, renamedTo: renamed, base: lock)
        case .projectUpdate(let name, _, let backup, let fingerprints, _):
            guard let project else { return blocked(L("此紀錄無法復原。")) }
            plan = planRevertProjectUpdate(name, project: project,
                                           updatedIn: entry.id, backupID: backup, fingerprints: fingerprints)
        case .setting, .projectSetting:
            return blocked(L("此紀錄無法復原。"))
        case .editDoc(let path, let recordedProject):
            guard recordedProject.map({ Paths.realpath($0.path) == project?.path }) ?? true else {
                return blocked(L("專案位置在預覽後已有變更，請重新檢視復原內容。"))
            }
            plan = planRevertDoc(path: path, project: project, editedIn: entry.id)
        case .toggleMany(let changes, _):
            guard changes.allSatisfy({ canReverseSwitch($0.name, $0.harness, $0.on) }) else {
                return blocked(L("此紀錄無法復原。"))
            }
            plan = planToggleMany(changes.reversed().map { ToggleChange(name: $0.name, harness: $0.harness, on: !$0.on) },
                                  strict: true, base: lock)
        case .repair(let name, let entries, let shortcut):
            // A batched repair of a skill still in the record tidied its links; one whose
            // skill is gone deleted unmanaged copies alongside it and is put back on its own.
            if shortcut != nil || (entry.batch != nil && lock.skills[name] != nil) {
                guard let current = lock.skills[name],
                      matchesInstallation(name, current: current, commit: entry.id, project: nil) else {
                    return blocked(L("這個名稱現在屬於另一次安裝，無法用這筆紀錄移除。"))
                }
                plan = planUndoShortcutRepair(name, entries: entries, shortcut: shortcut, base: lock, current: current, commit: entry.id)
            } else {
                plan = planUndoRepair(name: name, entries: entries, commit: entry.id)
            }
        case .mcp(let changes):
            return planMCPUndo(entry, changes: changes)
        case .undo, .mcpUndo:
            return blocked(L("此紀錄本身即為復原操作。"))
        }
        // 比對的收據就是移除計畫用作寫入前提的那一份。
        switch op {
        case .add(let name), .projectAdd(let name, _):
            if plan.blocker == nil, !matchesInstallation(name, commit: entry.id, removal: plan) {
                return blocked(L("這個名稱現在屬於另一次安裝，無法用這筆紀錄移除。"))
            }
        default: break
        }
        plan.title = title
        if case .projectUpdate(let name, _, _, _, _) = op { plan.undoProjectUpdateName = name }
        plan.op = .undo(of: entry.id)
        plan.undoProject = project
        plan.projectBinding = project.flatMap { ProjectBinding($0.path) }
        if case .commit = plan.steps.last { plan.steps[plan.steps.count - 1] = .commit(title) }
        if plan.blocker == nil {
            do {
                plan.steps = try plan.steps.map { step in
                    guard case .trash(let path) = step else { return step }
                    return .trashPath(path: path, fingerprint: try Scanner.removalFingerprint(at: path))
                }
            } catch {
                return blocked(error.localizedDescription)
            }
        }
        return plan
    }

    /// Build the actual undo plans in the order they will run.
    public func prepareUndoBatch(_ entries: [ActivityEntry]) throws -> BatchUndoReview {
        guard let batch = entries.first?.batch, entries.allSatisfy({ $0.batch == batch }) else {
            throw TackroomError.conflict(L("此紀錄無法復原。"))
        }
        return try prepareUndoBatch(batch)
    }

    public func prepareUndoBatch(_ batch: String) throws -> BatchUndoReview {
        let targets = try Activity.batchEntries(batch, store: store).filter(\.canUndo)
        guard !targets.isEmpty else { throw TackroomError.conflict(L("此紀錄無法復原。")) }
        var lock = store.readLock()
        var tags = readTagBook()
        var items: [BatchUndoReview.Item] = []
        for entry in targets {
            let removalID = UUID()
            let plan = planUndo(entry, lock: lock, tags: tags, removalID: removalID)
            items.append(.init(entry: entry, plan: plan, removalID: removalID))
            guard plan.blocker == nil else { continue }
            for step in plan.steps {
                switch step {
                case .patchLock(let base, let next, nil):
                    try applyPatch(base: base, new: next, to: &lock, replay: false)
                case .editProposalTag(let edit):
                    try tags.project(edit)
                default: break
                }
            }
        }
        let preview = items.flatMap { item in
            [PreviewLine(kind: .change, text: item.plan.title)] + item.plan.preview
                + (item.plan.blocker.map { [PreviewLine(kind: .warning, text: $0)] } ?? [])
        }
        let confirmation = Plan(title: L("全部恢復"), op: .setting(name: ""), actor: actor, preview: preview, steps: [],
                                blocker: items.compactMap { $0.plan.blocker }.first).made(with: self)
        return BatchUndoReview(confirmation: confirmation, batch: batch, items: items)
    }

    /// Restore only the entries and effects the user confirmed, newest first.
    public func undoBatch(_ review: BatchUndoReview) throws {
        if let blocker = review.confirmation.blocker { throw TackroomError.conflict(blocker) }
        let ids = Set(review.items.map { $0.entry.id })
        try WorkProgress.forEachItem(review.items) { index, item in
            let entry = item.entry
            do {
                try execute(item.plan) {
                    let targets = try Activity.batchEntries(review.batch, ids: ids, store: store)
                    guard let current = targets.first(where: { $0.id == entry.id && $0.canUndo }) else {
                        throw TackroomError.conflict(L("此紀錄無法復原。"))
                    }
                    let plan = planUndo(current, lock: store.readLock(), removalID: item.removalID)
                    if let blocker = plan.blocker { throw TackroomError.conflict(blocker) }
                    guard plan.preview == item.plan.preview, plan.undoProject == item.plan.undoProject,
                          plan.projectBinding == item.plan.projectBinding,
                          undoEffects(plan) == undoEffects(item.plan) else {
                        throw TackroomError.conflict(L("復原內容在預覽後已有變更，請重新檢視。"))
                    }
                }
            } catch {
                throw TackroomError.conflict(L("無法恢復第 \(index + 1) 項「\(entry.title)」：\(error.localizedDescription)"))
            }
        }
    }

    private func undoEffects(_ plan: Plan) -> [Step] {
        plan.steps.map { step in
            guard case .patchLock(let base, let next, let project) = step else { return step }
            // Receipts unrelated to this edit may change as earlier items run.
            let changes = Set(base.skills.keys).union(next.skills.keys).filter { base.skills[$0] != next.skills[$0] }
            return .patchLock(base: Lockfile(skills: base.skills.filter { changes.contains($0.key) }),
                              new: Lockfile(skills: next.skills.filter { changes.contains($0.key) }), project: project)
        }
    }

    private func planUndoShortcutRepair(_ name: String, entries: [RepairEntry], shortcut: ShortcutRepair?,
                                        base: Lockfile, current: LockEntry, commit: String) -> Plan {
        let title = L("恢復 \(name)")
        let op = JournalOp.repair(name: name, entries: entries, shortcut: shortcut)
        var checks: [Step] = [.verifyInstallation(name: name, id: current.installationID, recordedIn: commit)]
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        var lock = base
        if let shortcut {
            guard current.harnesses.contains(shortcut.harness) == shortcut.on,
                  current.entryFolders?[shortcut.harness] == shortcut.after else {
                return Plan(title: title, op: op, actor: actor, preview: [], steps: [],
                            blocker: L("預覽之後 \(name) 的開關有變動，請重新檢視。"))
            }
            checks.append(.verifySwitch(name: name, harness: shortcut.harness, on: shortcut.on))
            if shortcut.before != shortcut.after {
                var folders = current.entryFolders ?? [:]
                folders[shortcut.harness] = shortcut.before
                lock.skills[name]?.entryFolders = folders.isEmpty ? nil : folders
            }
        }
        for entry in entries.reversed() {
            let path = entry.path
            guard isWritableEntry(path), entry.backup == nil,
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == entry.newLink,
                  entry.newLink != nil || !FileManager.default.fileExists(atPath: path) else {
                return Plan(title: title, op: op, actor: actor, preview: [], steps: [],
                            blocker: L("入口已變更：\(short(path))"))
            }
            checks.append(.verifyEntry(path: path, link: entry.newLink))
            if let target = entry.newLink { steps.append(.unlinkMatching(path: path, link: target)) }
            if let prior = entry.priorLink {
                steps.append(.link(at: path, to: prior))
                preview.append(PreviewLine(kind: .add, text: L("放回捷徑 \(short(path))")))
            } else {
                preview.append(PreviewLine(kind: .remove, text: L("移除捷徑 \(short(path))")))
            }
        }
        if lock != base { steps.append(.patchLock(base: base, new: lock)) }
        var plan = Plan(title: title, op: op, actor: actor, preview: preview, steps: checks + steps + [.commit(title)], blocker: nil)
        plan.recordEmptyCommit = true
        return plan
    }

    private func matchesInstallation(_ name: String, commit: String, removal: Plan) -> Bool {
        guard let patch = removal.steps.first(where: { if case .patchLock = $0 { return true }; return false }),
              case .patchLock(let base, _, let project) = patch, let current = base.skills[name] else { return false }
        return matchesInstallation(name, current: current, commit: commit, project: project)
    }

    private func completedInstallUndo(_ name: String, entry: ActivityEntry, project: Project?,
                                      abandoned: [Pending]) throws -> [Step]? {
        let conflict = TackroomError.conflict(L("「\(name)」在預覽後已有變更，請重新檢視復原內容。"))
        var recovered: [Step]?
        for pending in abandoned where pending.plan.op == .undo(of: entry.id) && pending.plan.undoProject?.id == project?.id {
            guard pending.done > 0, pending.done <= pending.plan.steps.count else { continue }
            var start = 0
            for index in pending.plan.steps.indices where index <= pending.done {
                guard case .patchLock(let base, let next, let scope) = pending.plan.steps[index] else { continue }
                let removal = pending.plan.steps[start...index]
                start = index + 1
                guard scope?.id == project?.id, let receipt = base.skills[name], next.skills[name] == nil,
                      matchesInstallation(name, current: receipt, commit: entry.id, project: project) else { continue }
                // A lock write can finish just before the cursor advances. Require a
                // completed removal as evidence in addition to the missing receipt.
                if index == pending.done {
                    guard removal.dropLast().contains(where: {
                        switch $0 {
                        case .unlinkMatching, .trashPath(_, .some): return true
                        default: return false
                        }
                    }) else { continue }
                }
                guard (try? pending.plan.withProjectAccess { true }) == true else { throw conflict }
                var checks: [Step] = [.verifyRemovedInstallation(name: name, project: project)]
                for i in removal.indices {
                    switch removal[i] {
                    case .unlinkMatching(let path, _), .verifyEntry(let path, nil):
                        checks.append(.verifyRemovalFingerprint(path: path, fingerprint: nil))
                    case .trashPath(let path, let fingerprint):
                        checks.append(.verifyRemovalFingerprint(path: path, fingerprint: nil))
                        if let backup = pending.backup(beforeTrashAt: i) {
                            guard let fingerprint else { throw conflict }
                            checks.append(.verifyRemovalFingerprint(path: backup, fingerprint: fingerprint))
                        }
                    case .trash:
                        throw conflict
                    default: break
                    }
                }
                for check in checks { try verifyRemovalProgress(check) }
                let progress = checks + touched(removal).map(Step.include)
                guard recovered == nil || recovered == progress else { throw conflict }
                recovered = progress
            }
        }
        return recovered
    }

    func verifyInstallation(_ name: String, id: String?, recordedIn commit: String, lock: Lockfile) throws {
        guard let current = lock.skills[name], current.installationID == id,
              id != nil || matchesInstallation(name, current: current, commit: commit, project: nil) else {
            throw TackroomError.conflict(L("「\(name)」在預覽後已有變更，請重新檢視復原內容。"))
        }
    }

    private func matchesInstallation(_ name: String, current: LockEntry, commit: String, project: Project?) -> Bool {
        let path = project.map { String(store.projectLockURL($0).path.dropFirst(store.root.path.count + 1)) } ?? "tackroom.lock"
        func receipt(at revision: String) -> LockEntry? {
            (try? store.git.run(["show", "\(revision):\(path)"])).flatMap { Lockfile.parse($0).skills[name] }
        }
        guard let original = receipt(at: commit) else { return false }
        if let id = original.installationID { return current.installationID == id }
        // 舊收據的時間只精確到秒，即使同秒同來源重裝也要辨認中間的移除紀錄。
        func sameLegacyInstall(_ entry: LockEntry?) -> Bool {
            guard let entry else { return false }
            return entry.installationID == nil && entry.installedAt == original.installedAt
                && entry.source == original.source && entry.path == original.path
        }
        guard sameLegacyInstall(current),
              let history = try? store.git.run(["--literal-pathspecs", "rev-list", "--first-parent", commit + "..HEAD", "--", path])
        else { return false }
        return history.split(whereSeparator: \.isNewline).allSatisfy { sameLegacyInstall(receipt(at: String($0))) }
    }

    func planRestoreRemoved(_ name: String, removedIn commit: String, base original: Lockfile) -> Plan {
        var lock = original
        let title = L("恢復 \(name)")
        let old = (try? store.git.run(["show", "\(commit)^:tackroom.lock"])).map(Lockfile.parse)
        guard let entry = old?.skills[name] else {
            return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [], blocker: L("找不到移除前的紀錄。"))
        }
        if lock.skills[name] != nil {
            return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [], blocker: L("「\(name)」已存在。"))
        }
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        do {
            steps += try restoreVariants(name, entry: entry, before: commit, replacing: false, preview: &preview)
        } catch {
            return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
        if entry.linkedPath == nil {
            steps.append(.verifyEntry(path: store.skillDir(name).path, link: nil))
            steps.append(.restoreFromGit(commit: commit + "^", path: "skills/\(name)"))
            preview.append(PreviewLine(kind: .add, text: L("從紀錄取回 \(name) 的檔案")))
        }
        let target = store.location(of: name, entry: entry)
        let flat = entry.linkedPath != nil ? isRegularFile(target)
            : (try? store.git.run(["cat-file", "-t", "\(commit)^:skills/\(name)"]).trimmingCharacters(in: .whitespacesAndNewlines)) == "blob"
        for id in entry.harnesses {
            guard let adapter = globalTargets.first(where: { $0.id == id }) else { continue }
            let deployed = store.location(of: name, entry: entry, harness: id)
            for link in entryPaths(adapter, name: name, entry: entry) {
                if FileManager.default.fileExists(atPath: link) || isSymlink(link) { continue }
                let wrapped = needsFolder(adapter, link: link, flat: flat)
                if wrapped { steps.append(flatFolderStep(name: name, entry: entry)) }
                steps.append(.link(at: link, to: wrapped ? store.flatFolder(name) : deployed))
                preview.append(PreviewLine(kind: .add, text: L("\(adapter.name)：新增捷徑 \(short(link))")))
            }
        }
        if entry.projectDeployments?.isEmpty == false {
            var detached = entry
            detached.projectDeployments = nil
            do {
                steps += try projectChanges(name: name, from: detached, to: entry, preview: &preview,
                                            restoring: true, restoredFlat: flat)
            } catch {
                return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
            }
        }
        lock.skills[name] = entry
        // The user's private instructions were cleared when the skill was
        // removed. Restoring its files cannot restore CLI authorization.
        lock.skills[name]?.readaptations = nil
        steps += [.patchLock(base: original, new: lock), .commit(title)]
        return Plan(title: title, op: .remove(name: name), actor: actor, preview: preview, steps: steps, blocker: nil)
    }

    func planUnadopt(_ name: String, originals: [String], links: [String: String]?, commit: String) -> Plan {
        let original = store.readLock()
        var lock = original
        let title = L("取消管理 \(name)")
        if lock.skills[name]?.projectDeployments?.isEmpty == false {
            return Plan(title: title, op: .undo(of: commit), actor: actor, preview: [], steps: [],
                        blocker: L("請先關閉此 skill 的專案入口。"))
        }
        guard let entry = lock.skills[name] else {
            return Plan(title: title, op: .adopt(name: name, originals: originals), actor: actor, preview: [], steps: [],
                        blocker: L("「\(name)」已經不在 Tackroom 裡。"))
        }
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        let source = store.location(of: name, entry: entry)
        guard entry.variants?.isEmpty != false else {
            return Plan(title: title, op: .undo(of: commit), actor: actor, preview: [], steps: [],
                        blocker: L("請先重設適配版，再變更技能名稱或取消管理。"))
        }
        guard let text = try? store.git.run(["show", "\(commit):tackroom.lock"]),
              let adopted = Lockfile.parse(text).skills[name], entry.installedAt == adopted.installedAt,
              entry.source == adopted.source, entry.path == adopted.path else {
            return Plan(title: title, op: .undo(of: commit), actor: actor, preview: [], steps: [],
                        blocker: L("找不到相符的收編紀錄。"))
        }
        var restoreLinks = links ?? [:]
        // 舊版只重指向第一個實體原件的捷徑，且每個被接管的入口在 harnesses 各有一筆。
        if links == nil, let firstOriginal = originals.first {
            for adapter in writable {
                let originalsHere = originals.filter { ($0 as NSString).deletingLastPathComponent == writeDir(adapter) }
                let count = adopted.harnesses.filter { $0 == adapter.id }.count - originalsHere.count
                guard count > 0 else { continue }
                let candidates = entryPaths(adapter, name: name, entry: entry).filter {
                    !originals.contains($0) && (Paths.pointsTo($0, source) || entry.entryFolders?[adapter.id] != nil)
                }
                guard candidates.count == count else {
                    return Plan(title: title, op: .undo(of: commit), actor: actor, preview: [], steps: [],
                                blocker: L("舊版收編紀錄沒有保存捷徑位置，無法確認 \(adapter.name) 的原入口。"))
                }
                for path in candidates { restoreLinks[path] = firstOriginal }
            }
        }
        if entry.linkedPath == nil {
            var paths = Set(originals + Array(restoreLinks.keys))
            for adapter in writable {
                for path in entryPaths(adapter, name: name, entry: entry) where store.isManagedLink(path, name: name, source: source) {
                    paths.insert(path)
                }
            }
            var checks: [Step] = []
            for path in paths.sorted() {
                let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
                if let raw, raw == restoreLinks[path] { continue }
                if FileManager.default.fileExists(atPath: path) || raw != nil {
                    guard let raw, store.isManagedLink(path, name: name, source: source) else {
                        return Plan(title: title, op: .undo(of: commit), actor: actor, preview: [], steps: [],
                                    blocker: L("原入口已被其他檔案占用：\(short(path))"))
                    }
                    steps.append(.unlinkMatching(path: path, link: raw))
                }
                checks.append(.verifyEntry(path: path, link: raw))
                if originals.contains(path) {
                    steps.append(.createCopy(from: source, to: path))
                    preview.append(PreviewLine(kind: .change, text: L("把檔案放回原處：\(short(path))")))
                } else if let destination = restoreLinks[path] {
                    steps.append(.link(at: path, to: destination))
                    preview.append(PreviewLine(kind: .change, text: L("恢復原捷徑：\(short(path)) → \(destination)")))
                } else {
                    preview.append(PreviewLine(kind: .remove, text: L("移除之後新增的捷徑：\(short(path))")))
                }
            }
            steps = checks + steps + [.trash(source)]
        }
        if entry.linkedPath != nil, isRegularFile(source) {
            for adapter in writable {
                for path in entryPaths(adapter, name: name, entry: entry) where Paths.pointsTo(path, store.flatFolder(name)) {
                    if let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
                        steps.append(.unlinkMatching(path: path, link: raw))
                    }
                }
            }
        }
        steps += removeFlatDocument(name: name, entry: entry)
        lock.skills[name] = nil
        steps += [.patchLock(base: original, new: lock), .commit(title)]
        return Plan(title: title, op: .adopt(name: name, originals: originals), actor: actor,
                    preview: preview, steps: steps, blocker: nil)
    }
}
