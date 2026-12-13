import Foundation
import Darwin

extension Operations {
    // MARK: Adopt

    /// Takes over a skill that is already installed: its files move into the
    /// store and the agent folders get links to it. Folders that are already
    /// links to your own folder, or that hold a git repo, stay where they are.
    public func planAdopt(_ group: SkillGroup, base: Lockfile? = nil) -> Plan {
        let name = group.name
        let lock = base ?? store.readLock()
        var preview: [PreviewLine] = []
        var steps: [Step] = []
        var blocker: String?
        if lock.skills[name] != nil { blocker = L("「\(name)」已經由 Tackroom 管理。") }
        if !SkillName.isSafe(name) { blocker = SkillName.problem }

        // Copies in folders Tackroom may write to.
        let writableIDs = Set(writable.map(\.id))
        let mine = adoptionPlacements(group.placements)
        guard !mine.isEmpty else {
            return Plan(title: L("納入 Tackroom 管理 \(name)"), op: .adopt(name: name, originals: []), actor: actor,
                        preview: [], steps: [], blocker: L("這個 skill 不在 Tackroom 可以寫入的資料夾（\(writable.map(\.name).joined(separator: L("、")))）。"))
        }

        let realCopies = mine.filter { !$0.copy.isSymlink }
        let shares = mine.contains { $0.harnessID == SharedSkills.id }
        if shares { preview.append(sharedImpact(on: true)) }
        let ownFolder: String? = {
            if let real = realCopies.first, let path = real.copy.resolvedPath,
               FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) { return path }
            if realCopies.isEmpty, let target = mine.first?.copy.resolvedPath { return target }
            return nil
        }()

        var entry: LockEntry
        var originals: [String] = []
        var priorLinks: [String: String] = [:]
        var paths: [String: [String]] = [:]
        var harnesses: [String] = []

        func denied(_ path: String, writing: Bool = false) -> Plan {
            let message = writing ? L("沒有寫入權限：\(short(path))") : L("沒有讀取權限：\(short(path))")
            var plan = Plan(title: L("納入 Tackroom 管理 \(name)"), op: .adopt(name: name, originals: []), actor: actor,
                            preview: [], steps: [], blocker: message)
            plan.adoptionAccessPath = path
            return plan
        }

        let canonical = realCopies.first ?? mine[0]
        let matching = realCopies.filter { $0.copy.contentHash == canonical.copy.contentHash }
        let moving = Set(matching.compactMap(\.copy.resolvedPath))
        for p in mine {
            guard let folder = p.copy.resolvedPath, ownFolder.map({ $0 == folder }) ?? moving.contains(folder) else { continue }
            if !p.copy.isFlatFile, access(folder, R_OK | X_OK) != 0, errno == EACCES || errno == EPERM { return denied(folder) }
            if let file = p.copy.skillFile, access(file, R_OK) != 0, errno == EACCES || errno == EPERM { return denied(file) }
            if ownFolder == nil {
                let parent = (p.copy.entryPath as NSString).deletingLastPathComponent
                if access(parent, W_OK | X_OK) != 0, errno != ENOENT { return denied(parent, writing: true) }
            }
        }
        var destination = ownFolder == nil ? store.skillDir(name).deletingLastPathComponent() : store.root
        while destination.path != "/", access(destination.path, W_OK | X_OK) != 0 {
            guard errno == ENOENT else { return denied(destination.path, writing: true) }
            destination.deleteLastPathComponent()
        }

        if let own = ownFolder {
            // Stays in your folder; Tackroom only records it.
            preview.append(PreviewLine(kind: .keep, text: L("檔案留在 \(short(own))，不搬動")))
            preview.append(PreviewLine(kind: .warning, text: L("沒有上游來源，不會收到更新")))
            for p in mine where p.copy.resolvedPath == own {
                if let link = p.copy.linkTarget { steps.append(.verifyEntry(path: p.copy.entryPath, link: link)) }
                paths[p.harnessID, default: []].append(p.copy.entryPath)
                harnesses.append(p.harnessID)
            }
            entry = LockEntry(source: "linked:" + own, contentHash: Scanner.hashFolder(own).0, harnesses: harnesses)
        } else {
            guard let source = canonical.copy.resolvedPath else { return denied(canonical.copy.entryPath) }
            let target = store.skillDir(name).path
            let hash = canonical.copy.contentHash ?? Scanner.hashFolder(source).0
            var reviewed: String?
            if shares || matching.count > 1 {
                do {
                    var parents = Set<String>()
                    for p in matching {
                        let path = p.copy.entryPath
                        try rejectGitMetadata(path)
                        var parent = (path as NSString).deletingLastPathComponent
                        guard Paths.gitRoot(above: parent) == nil, nestedSkill(in: path) == nil else {
                            throw TackroomError.conflict(L("無法接管 Git 工作區、巢狀技能或外掛的檔案：\(short(path))"))
                        }
                        while parent != "/" && !parent.isEmpty && parents.insert(parent).inserted {
                            steps.append(.verifyEntry(path: parent + "/.git", link: nil))
                            parent = (parent as NSString).deletingLastPathComponent
                        }
                    }
                    let review = try AdoptionReview(name: name, paths: matching.map(\.copy.entryPath))
                    guard let expected = review.fingerprints[canonical.copy.entryPath] else { throw FoundSkill.changed }
                    if let other = review.paths.first(where: { review.fingerprints[$0] != expected }) {
                        var plan = Plan(title: L("納入 Tackroom 管理 \(name)"), op: .adopt(name: name, originals: []), actor: actor,
                                        preview: [], steps: [], blocker: blocker ?? L("副本內容或權限不同，請先比較：\(short(other))"))
                        if blocker == nil { plan.adoptionReview = review }
                        return plan
                    }
                    for path in review.paths { steps.append(.verifyUpdateSource(path: path, fingerprint: expected)) }
                    reviewed = expected
                } catch let error as CocoaError where error.code == .fileReadNoPermission {
                    return denied(error.filePath ?? source)
                } catch { blocker = error.localizedDescription }
            }
            steps.append(.verifyEntry(path: target, link: nil))
            if let reviewed {
                steps.append(.publishUpdate(from: source, to: target, previous: nil, reviewed: reviewed))
            } else { steps.append(.createCopy(from: source, to: target)) }
            preview.append(PreviewLine(kind: .add, text: L("複製到 Tackroom：\(short(source))")))
            for p in mine {
                let entryPath = p.copy.entryPath
                let nested = [DefaultAdapters.opencode.id, DefaultAdapters.codex.id, SharedSkills.id].contains(p.harnessID) && hasSkillAncestor(entryPath, root: p.rootPath)
                let destination = nested ? p.rootPath + "/" + independentFolder(for: name, adapter: p.harnessID,
                                                                              root: p.rootPath, lock: lock) : entryPath
                if destination != entryPath {
                    steps.insert(.verifyEntry(path: destination, link: nil), at: 0)
                    preview.append(PreviewLine(kind: .add, text: L("子 skill 使用獨立入口：\(short(destination))")))
                }
                if !p.copy.isSymlink {
                    guard p.copy.contentHash == hash else {
                        preview.append(PreviewLine(kind: .warning, text: L("內容不同，保持原樣：\(short(entryPath))")))
                        continue
                    }
                    steps.append(reviewed.map { .trashPath(path: entryPath, fingerprint: $0) } ?? .trash(entryPath))
                    steps.append(.link(at: destination, to: target))
                    preview.append(PreviewLine(kind: .change, text: nested ? L("原資料夾移到垃圾桶：\(short(entryPath))") : L("原資料夾移到垃圾桶，改成捷徑：\(short(entryPath))")))
                    originals.append(entryPath)
                } else if let resolved = p.copy.resolvedPath, moving.contains(resolved), let prior = p.copy.linkTarget {
                    // A link to the copy that is about to move: point it at the store instead.
                    priorLinks[entryPath] = prior
                    steps.append(.unlinkMatching(path: entryPath, link: prior))
                    steps.append(.link(at: destination, to: target))
                    preview.append(PreviewLine(kind: .change, text: L("捷徑改指向 Tackroom：\(short(entryPath))")))
                } else {
                    preview.append(PreviewLine(kind: .keep, text: L("捷徑指向別處，保持原樣：\(short(entryPath))")))
                    continue
                }
                paths[p.harnessID, default: []].append(destination)
                harnesses.append(p.harnessID)
            }
            entry = adoptedEntry(name: name, hash: hash, flat: canonical.copy.isFlatFile, harnesses: harnesses)
        }
        for p in group.placements where !writableIDs.contains(p.harnessID) && !p.isHarnessOwned && p.rootPath != sharedTarget?.writeDir {
            let agent = adapters.first { $0.id == p.harnessID }?.name ?? p.harnessID
            preview.append(PreviewLine(kind: .keep, text: L("\(agent) 的那一份不動（目前唯讀）：\(short(p.copy.entryPath))")))
        }

        entry.installationID = UUID().uuidString
        for (id, entries) in paths { rememberPaths(entries, agent: id, name: name, entry: &entry) }
        entry.harnesses = harnesses.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        var newLock = lock
        newLock.skills[name] = entry
        steps.append(.patchLock(base: lock, new: newLock))
        let agents = entry.harnesses.compactMap { id in globalTargets.first { $0.id == id }?.shortName }.joined(separator: L("、"))
        let title = L("納入 Tackroom 管理 \(name)") + (agents.isEmpty ? "" : L("（\(agents)）"))
        steps.append(.commit(title))
        return Plan(title: title, op: .adopt(name: name, originals: originals, links: priorLinks), actor: actor,
                    preview: preview, steps: steps, blocker: blocker)
    }

    func adoptedEntry(name: String, hash: String, flat: Bool, harnesses: [String]) -> LockEntry {
        var entry = LockEntry(source: "adopted", contentHash: hash, harnesses: harnesses)
        if !flat, let known = SkillsShLock.load().source(for: name) {
            entry.source = known.source
            entry.path = known.path
        }
        return entry
    }

    /// Several skills at once: one confirmation, but each skill gets its own
    /// Activity entry so it can be put back on its own. Skills that can't be
    /// adopted are listed and left alone.
    public func planAdoptMany(_ groups: [SkillGroup]) -> Plan {
        var lock = store.readLock()
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        var skipped: [PreviewLine] = []
        var done: [String] = []
        var firstOp: JournalOp?
        // 子層獨立後，父層真正收編的內容不再包含已搬出的子目錄。
        func depth(_ group: SkillGroup) -> Int {
            group.placements.filter { [DefaultAdapters.opencode.id, DefaultAdapters.codex.id, SharedSkills.id].contains($0.harnessID) && $0.scope == .global }
                .map { $0.copy.entryPath.dropFirst($0.rootPath.count).split(separator: "/").count }.max() ?? 0
        }
        var moved: Set<String> = []
        for var group in groups.sorted(by: { depth($0) > depth($1) }) {
            for i in group.placements.indices {
                let copy = group.placements[i].copy
                let prefix = copy.entryPath + "/"
                let excluded = Set(moved.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
                if !excluded.isEmpty, let path = copy.resolvedPath {
                    group.placements[i].copy.contentHash = Scanner.hashFolder(path, excluding: excluded).0
                }
            }
            let plan = planAdopt(group, base: lock)
            if let blocker = plan.blocker {
                skipped.append(PreviewLine(kind: .keep, text: L("\(group.name) 不動：\(blocker)")))
                continue
            }
            let linked = Set(plan.steps.compactMap { if case .link(let at, _) = $0 { return at }; return nil })
            for step in plan.steps {
                switch step {
                case .trash(let path), .trashPath(let path, _), .unlinkMatching(let path, _):
                    if !linked.contains(path) { moved.insert(path) }
                    steps.append(step)
                case .commit(let title): steps.append(.commitAs(title: title, op: plan.op))
                case .patchLock(_, let l, _), .writeLock(let l): lock = l; steps.append(step)
                default: steps.append(step)
                }
            }
            firstOp = firstOp ?? plan.op
            done.append(group.name)
            preview.append(PreviewLine(kind: .add, text: group.name))
            preview += plan.preview.map { PreviewLine(kind: $0.kind, text: L("　") + $0.text) }
        }
        let title = L("納入 Tackroom 管理 \(done.count) 個 skill")
        return Plan(title: title, op: firstOp ?? .setting(name: ""), actor: actor, preview: preview + skipped, steps: steps,
                    blocker: done.isEmpty ? L("選取的 skill 都無法納入管理（已在管理中，或不在 \(writable.map(\.name).joined(separator: L("、"))) 的資料夾）。") : nil)
    }
}
