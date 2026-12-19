import Foundation

public extension Operations {
    /// Replaces the installed files with exactly the reviewed version. When
    /// the installed files had edits of their own, those are replaced too;
    /// the previous files stay in the store's history, so 紀錄 can put them back.
    func planApplyUpdate(_ update: UpdateCandidate) -> Plan {
        planApplyUpdate(update, listFiles: false)
    }

    /// Re-export from the local source cache and only prepare a preview for the exact reviewed copy.
    func planRetryUpdate(_ update: UpdateCandidate) -> Plan {
        let scan = UpdateChecker(store: store, home: home, adapters: adapters).recheck(update)
        guard update.local == .none, !update.isRepairingProjectUpdate, scan.updates.first == update else {
            let reason = scan.scopedFailures[update.key]
                ?? scan.scopedFailures[UpdateScopeKey(name: nil, project: update.project)]
                ?? L("審閱後新版本的檔案又有變更，請重新檢查更新後再審閱。")
            return Plan(title: update.key.label, op: .update(name: update.name), actor: actor,
                        preview: [], steps: [], blocker: reason)
        }
        return planApplyUpdate(update)
    }

    internal func planApplyUpdate(_ update: UpdateCandidate, listFiles: Bool, pluginHash: String? = nil) -> Plan {
        guard let project = update.project else {
            return applyUpdate(update, listFiles: listFiles, original: store.readLock(), pluginHash: pluginHash)
        }
        if update.isRepairingProjectUpdate { return planResumeProjectUpdate(update, project: project) }
        return projectUpdatePlan(update, project: project, merging: false) {
            applyUpdate(update, listFiles: listFiles, original: $0)
        }
    }

    private func applyUpdate(_ update: UpdateCandidate, listFiles: Bool, original: Lockfile, pluginHash: String? = nil) -> Plan {
        let dropsEdits = update.local != .none
        let title = dropsEdits ? L("改用 \(update.name) 的新版（\(update.toCommit)），取代本機版本")
            : L("更新 \(update.name) \(update.fromCommit ?? L("本機版")) → \(update.toCommit)")
        guard var entry = original.skills[update.name] else {
            return Plan(title: title, op: .update(name: update.name), actor: actor, preview: [], steps: [],
                        blocker: L("「\(update.name)」已經不由 Tackroom 管理。"))
        }
        let entryBefore = entry
        entry.commit = update.toCommit
        entry.contentHash = update.upstreamReceiptHash
        entry.upstreamHash = update.upstreamReceiptHash
        entry.pluginSourceHash = pluginHash
        entry.skipped.removeAll()
        let changes: [(path: String, kind: FileChange.Kind)]
        do { changes = try Differ.changedFiles(old: update.oldPath, new: update.newPath) }
        catch {
            return Plan(title: title, op: .update(name: update.name), actor: actor, preview: [], steps: [],
                        blocker: L("無法核對檔案：\(error.localizedDescription)"))
        }
        var preview = [PreviewLine(kind: .change, text: L("替換 \(update.name) 的 \(changes.count) 個檔案"))]
        if dropsEdits {
            preview.append(PreviewLine(kind: .warning, text: L("本機版本與上游不同的地方會被新版取代；可在「紀錄」中復原")))
        }
        preview += agentsLine(entry)
        if listFiles {
            preview += changes.map { change in
                let kind: PreviewLine.Kind = switch change.kind {
                case .added: .add
                case .removed: .remove
                case .modified: .change
                }
                return PreviewLine(kind: kind, text: change.path)
            }
        }
        return updatedPlan(update, title: title, preview: preview, original: original, entry: entry,
                           files: update.newPath, fingerprint: update.newHash, checks: [.verifyUpdateSource(path: update.newPath, fingerprint: update.newHash),
                                                           .verifyLocal(path: update.oldPath, hash: update.localHash)],
                           saveEdits: keepUnrecorded(update, recorded: entryBefore))
    }

    /// Takes the author's changes and keeps the user's edits. Only offered
    /// when the two touch different parts (`merge.conflicts` is empty).
    func planMergeUpdate(_ update: UpdateCandidate, merge: MergeResult, checker: UpdateChecker? = nil) -> Plan {
        guard let project = update.project else {
            return mergeUpdate(update, merge: merge, checker: checker, original: store.readLock())
        }
        return projectUpdatePlan(update, project: project, merging: true) {
            mergeUpdate(update, merge: merge, checker: checker, original: $0)
        }
    }

    private func mergeUpdate(_ update: UpdateCandidate, merge: MergeResult, checker: UpdateChecker?, original: Lockfile) -> Plan {
        let title = L("更新 \(update.name) 到 \(update.toCommit)，保留本機修改")
        func blocked(_ reason: String) -> Plan {
            Plan(title: title, op: .update(name: update.name), actor: actor, preview: [], steps: [], blocker: reason)
        }
        guard merge.matchesLocal(of: update) else { return blocked(FoundSkill.changed.localizedDescription) }
        guard var entry = original.skills[update.name] else {
            return blocked(L("「\(update.name)」已經不由 Tackroom 管理。"))
        }
        let checker = checker ?? UpdateChecker(store: store, home: home)
        var merge = merge
        do {
            let inputs = try checker.verifiedMergeInputs(update)
            if inputs.repaired || !merge.matchesUpstream(of: update) {
                let folder = URL(fileURLWithPath: merge.path).deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
                merge = try checker.merge(update, from: inputs.base, into: folder)
            }
        } catch { return blocked(error.localizedDescription) }
        guard merge.conflicts.isEmpty else {
            return blocked(L("兩邊改到同一段：\(merge.conflicts.joined(separator: L("、")))，無法自動合併。"))
        }
        let entryBefore = entry
        entry.commit = update.toCommit
        entry.upstreamHash = update.upstreamReceiptHash
        entry.contentHash = merge.hash
        entry.skipped.removeAll()
        let preview = [PreviewLine(kind: .change, text: L("套用上游的 \(merge.fromUpstream.count) 個檔案變更")),
                       PreviewLine(kind: .keep, text: L("保留你修改過的 \(merge.kept.count) 個檔案中的修改"))]
            + agentsLine(entry) + merge.assistantPreview(comparedTo: update.oldPath)
        return updatedPlan(update, title: title, preview: preview, original: original, entry: entry,
                           files: merge.path, fingerprint: merge.reviewed, checks: [.verifyUpdateSource(path: update.newPath, fingerprint: update.newHash),
                                                      .verifyLocal(path: update.oldPath, hash: update.localHash),
                                                      .verifyHash(path: merge.path, hash: merge.hash)],
                           saveEdits: keepUnrecorded(update, recorded: entryBefore))
    }

    private func updatedPlan(_ update: UpdateCandidate, title: String, preview: [PreviewLine], original: Lockfile,
                             entry: LockEntry, files: String, fingerprint: String?, checks: [Step], saveEdits: [Step]) -> Plan {
        let name = update.name
        let before = update.reviewedLocal
        guard let after = fingerprint,
              (try? Scanner.removalFingerprint(at: update.oldPath)) == before,
              (try? Scanner.removalFingerprint(at: update.newPath)) == update.newHash else {
            return Plan(title: title, op: .update(name: name), actor: actor, preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
        }
        // 合併可能保留本機對 name 的編輯，以實際要安裝的 SKILL.md 為準。
        let file = URL(fileURLWithPath: files).appendingPathComponent("SKILL.md")
        let declared = (try? String(contentsOf: file, encoding: .utf8)).flatMap(Frontmatter.parse)?.name
        let newName = declared.flatMap { $0.isEmpty ? nil : $0 } ?? name
        if let project = update.project, let review = update.projectReview {
            guard newName == name else {
                return Plan(title: title, op: .projectSetting(name: name, project: project), actor: actor,
                            preview: [], steps: [], blocker: ProjectUpdateReview.rename)
            }
            return publishProjectUpdate(name, project: project, review: review, title: title, preview: preview,
                                        original: original, entry: entry, files: files, fingerprint: after, checks: checks)
        }
        if newName != name {
            let recorded = original.skills[name]
            let repairing = update.localHash == update.upstreamReceiptHash
                && recorded?.contentHash == update.upstreamReceiptHash
                && (before == update.newHash || recorded?.commit == update.toCommit)
            var renamed = repairing ? (original.skills[name] ?? entry) : entry
            renamed.entryFolders = nil
            return renamePlan(from: name, to: newName, original: original, entry: renamed,
                              install: .publishUpdate(from: repairing ? update.oldPath : files, to: store.skillDir(newName).path, previous: nil, reviewed: repairing ? before : after),
                              checks: checks, saveEdits: saveEdits, preview: preview,
                              title: repairing ? L("同步 \(name) 的新名稱 \(newName)") : title,
                              op: repairing ? .setting(name: newName) : .update(name: name, renamedTo: newName))
        }
        var lock = original
        var updated = entry
        var lines = preview
        let variants: [Step]
        do {
            variants = try variantUpdates(name, oldBase: update.oldPath, newBase: files, entry: &updated, preview: &lines)
            if !variants.isEmpty {
                guard try Scanner.removalFingerprint(at: update.oldPath) == before,
                      try Scanner.removalFingerprint(at: files) == after else { throw FoundSkill.changed }
            }
        } catch {
            return Plan(title: title, op: .update(name: name), actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
        lock.skills[name] = updated
        let steps = checks + saveEdits + variants
        return Plan(title: title, op: .update(name: name), actor: actor, preview: lines,
                    steps: steps + [.publishUpdate(from: files, to: store.skillDir(name).path, previous: before, reviewed: after),
                                    .patchLock(base: original, new: lock), .commit(title)], blocker: nil)
    }

    /// 分別檢查保管區與 agent 的磁碟；兩個真的存在的入口即使連到同一份檔案也不能混用。
    private func isCaseAlias(_ alternate: String, of path: String) -> Bool {
        let source = URL(fileURLWithPath: path), other = URL(fileURLWithPath: alternate)
        let parent = source.deletingLastPathComponent()
        guard parent.path == other.deletingLastPathComponent().path,
              source.lastPathComponent != other.lastPathComponent,
              source.lastPathComponent.caseInsensitiveCompare(other.lastPathComponent) == .orderedSame,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: parent.path),
              entries.contains(source.lastPathComponent), !entries.contains(other.lastPathComponent) else { return false }
        var first = stat(), second = stat()
        return lstat(path, &first) == 0 && lstat(alternate, &second) == 0
            && first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    private func renamePlan(from name: String, to newName: String, original: Lockfile, entry: LockEntry,
                            install: Step, checks: [Step], saveEdits: [Step], preview: [PreviewLine],
                            title: String, op: JournalOp) -> Plan {
        func blocked(_ why: String) -> Plan {
            Plan(title: title, op: op, actor: actor, preview: [], steps: [], blocker: why)
        }
        guard SkillName.isSafe(newName) else { return blocked(SkillName.problem) }
        if original.skills[name]?.projectDeployments?.isEmpty == false { return blocked(L("請先關閉此 skill 的專案入口。")) }
        guard let before = original.skills[name], before.linkedPath == nil, original.skills[newName] == nil else {
            return blocked(L("無法將「\(name)」改名為「\(newName)」，請確認管理紀錄。"))
        }
        guard before.variants?.isEmpty != false else { return blocked(L("請先重設適配版，再變更技能名稱或取消管理。")) }
        let fm = FileManager.default
        let oldDir = store.skillDir(name).path, newDir = store.skillDir(newName).path
        var expected = checks
        var replaceLinks: [Step] = []
        func occupied(_ path: String) -> Bool { fm.fileExists(atPath: path) || isSymlink(path) }
        let sameFolder = !isSymlink(oldDir) && isCaseAlias(newDir, of: oldDir)
        guard sameFolder || !occupied(newDir) else { return blocked(L("新版名稱的保管位置已存在：\(short(newDir))")) }
        let conflict = Inventory.scan(adapters: adapters, codexDisabled: []).flatMap(\.placements).first {
            $0.copy.name == newName && $0.copy.resolvedPath != Paths.realpath(oldDir)
        }
        if let conflict { return blocked(L("「\(newName)」已有另一份 skill：\(short(conflict.copy.entryPath))")) }
        if !sameFolder { expected.append(.verifyEntry(path: newDir, link: nil)) }
        for adapter in writable {
            let paths = entryPaths(adapter, name: name, entry: before)
            let destinations = entry.harnesses.contains(adapter.id)
                ? entryPaths(adapter, name: newName, entry: entry, discoverExisting: false) : []
            var retiring: [String] = []
            for path in paths where occupied(path) {
                guard let raw = try? fm.destinationOfSymbolicLink(atPath: path), Paths.pointsTo(path, oldDir) else {
                    if before.harnesses.contains(adapter.id) { return blocked(L("入口已改指別處：\(short(path))")) }
                    continue
                }
                retiring.append(path)
                expected.append(.verifyEntry(path: path, link: raw))
                replaceLinks.append(.unlinkMatching(path: path, link: raw))
            }
            for path in destinations {
                if !retiring.contains(where: { $0 == path || isCaseAlias(path, of: $0) }) {
                    guard !occupied(path) else { return blocked(L("新名稱的入口已存在：\(short(path))")) }
                    expected.append(.verifyEntry(path: path, link: nil))
                }
                replaceLinks.append(.link(at: path, to: newDir))
            }
        }
        let fingerprint: String?
        do { fingerprint = try Scanner.removalFingerprint(at: oldDir) }
        catch { return blocked(L("無法核對目前的檔案：\(error.localizedDescription)")) }
        var updated = original
        updated.skills[name] = nil
        updated.skills[newName] = entry
        let fileSteps: [Step]
        if sameFolder {
            let staging = store.stateDir.appendingPathComponent(name + "-" + UUID().uuidString).path
            // 先騰出同一個目錄項；舊版已套用內容的修復仍須從暫存原件複製本機檔案。
            var publish = install
            if case .createCopy(let from, let to) = install, from == oldDir {
                publish = .createCopy(from: staging, to: to)
            }
            fileSteps = [.stageForCaseRename(name: name, entry: before, fingerprint: fingerprint, to: staging), publish]
                + replaceLinks + [.trashPath(path: staging, fingerprint: fingerprint)]
        } else {
            fileSteps = [install] + replaceLinks + [.trashReviewed(name: name, entry: before, fingerprint: fingerprint)]
        }
        return Plan(title: title, op: op, actor: actor,
                    preview: preview + [PreviewLine(kind: .change, text: L("名稱與 agent 入口：\(name) → \(newName)"))],
                    steps: expected + saveEdits + fileSteps
                        + [.patchLock(base: original, new: updated), .renamePreferences(from: name, to: newName), .commit(title)], blocker: nil)
    }

    /// Edits made outside Tackroom and never recorded live only on disk.
    /// Commit them first, so undoing the update brings them back too.
    private func keepUnrecorded(_ update: UpdateCandidate, recorded entry: LockEntry) -> [Step] {
        guard update.project == nil, entry.linkedPath == nil else { return [] }
        // Older stores can have ignored files that Git status never reports. Stage the whole skill;
        // the commit step skips an empty snapshot.
        return variantSnapshots(update.name, entry: entry) + [.include("skills/\(SkillName.folder(update.name))"),
                .commitAs(title: L("保存 \(update.name) 更新前的本機檔案"), op: .setting(name: update.name))]
    }

    /// Keeps the installed files; this upstream version (by content) is not
    /// offered again. A later, different upstream version still is.
    func planSkipUpdate(_ update: UpdateCandidate) -> Plan {
        if update.isRepairingProjectUpdate, let project = update.project {
            return Plan(title: L("完成專案「\(project.name)」的中斷更新"),
                        op: .projectSetting(name: update.name, project: project), actor: actor,
                        preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
        }
        let project = update.project
        let original = project.map(store.readProjectLock) ?? store.readLock()
        var lock = original
        let title = update.local == .none ? L("略過 \(update.name) 的 \(update.toCommit) 版")
            : L("保留 \(update.name) 的本機版本，略過上游 \(update.toCommit) 版")
        if var entry = lock.skills[update.name] {
            if !entry.skipped.contains(update.newHash) { entry.skipped.append(update.newHash) }
            // Remember the base found during the check, so the next check needn't search again.
            if entry.upstreamHash == nil, let hash = update.baseHash {
                entry.upstreamHash = hash
                entry.commit = update.fromCommit ?? entry.commit
            }
            lock.skills[update.name] = entry
        }
        let blocker = update.projectReview.flatMap { review in
            original.skills[update.name] == review.entry ? nil : FoundSkill.changed.localizedDescription
        }
        var plan = updateSetting(name: update.name, title: title, preference: .skip, original: original, lock: lock, project: project, blocker: blocker)
        if let review = update.projectReview { plan.projectBinding = review.binding }
        return plan
    }

    func planPin(_ name: String, pinned: Bool, project: Project? = nil) -> Plan {
        guard let project else { return planPin(name, pinned: pinned, original: store.readLock()) }
        do {
            return try project.withResolvedAccess { current in
                planPin(name, pinned: pinned, original: store.readProjectLock(current), project: current)
            }
        } catch {
            return Plan(title: L("固定目前版本"), op: .projectSetting(name: name, project: project),
                        actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
    }

    internal func planPin(_ name: String, pinned: Bool, original: Lockfile, project: Project? = nil) -> Plan {
        var lock = original
        let title = pinned ? L("固定 \(name) 目前的版本") : L("取消固定 \(name) 目前的版本")
        lock.skills[name]?.pinned = pinned
        return updateSetting(name: name, title: title, preference: pinned ? .pin : .unpin, original: original, lock: lock, project: project)
    }

    private func updateSetting(name: String, title: String, preference: Plan.UpdatePreference, original: Lockfile, lock: Lockfile,
                               project: Project?, blocker: String? = nil) -> Plan {
        let title = project.map { L("\(title)（專案 \($0.name)）") } ?? title
        let op = project.map { JournalOp.projectSetting(name: name, project: $0) } ?? .setting(name: name)
        var plan = Plan(title: title, op: op, actor: actor, preview: [],
                        steps: [.patchLock(base: original, new: lock, project: project), .commit(title)], blocker: blocker)
        plan.updatePreference = preference
        return plan
    }

    /// Puts back the version from before an update.
    internal func planRevertUpdate(_ name: String, updatedIn commit: String, renamedTo: String? = nil, base: Lockfile? = nil) -> Plan {
        let original = base ?? store.readLock()
        var lock = original
        let title = L("退回 \(name) 更新前的版本")
        func blocked(_ reason: String) -> Plan {
            Plan(title: title, op: .update(name: name), actor: actor, preview: [], steps: [], blocker: reason)
        }
        let dir = "skills/\(SkillName.folder(name))"
        guard let before = try? store.git.run(["show", "\(commit)^:tackroom.lock"]),
              let old = Lockfile.parse(before).skills[name],
              let after = try? store.git.run(["show", "\(commit):tackroom.lock"]),
              let applied = Lockfile.parse(after).skills[renamedTo ?? name] else { return blocked(L("找不到更新時的紀錄。")) }
        var activeName = renamedTo ?? name
        if renamedTo == nil, original.skills[name] == nil,
           let historical = try? store.git.run(["show", "\(commit):\(dir)/SKILL.md"]),
           let declared = Frontmatter.parse(historical)?.name, SkillName.isSafe(declared) {
            activeName = declared
        }
        guard old.linkedPath == nil else {
            return blocked(L("此 skill 的檔案位於自訂資料夾，Tackroom 未保存舊版本。"))
        }
        guard var current = original.skills[activeName], current.source == applied.source, current.path == applied.path,
              current.ref == applied.ref, current.installedAt == applied.installedAt,
              current.commit == applied.commit, current.contentHash == applied.contentHash,
              current.upstreamHash == applied.upstreamHash else {
            return blocked(L("此 skill 已經移除、更換來源或另存了其他版本。請先查看最近的紀錄。"))
        }
        guard (try? store.git.run(["cat-file", "-e", "\(commit)^:\(dir)"])) != nil else {
            return blocked(L("找不到更新前的檔案。"))
        }
        let path = store.skillDir(activeName).path
        let fingerprint: String?
        do { fingerprint = try Scanner.removalFingerprint(at: path) }
        catch { return blocked(L("無法核對目前的檔案：\(error.localizedDescription)")) }
        var preview = [PreviewLine(kind: .change, text: L("把 \(name) 換回 \(old.commit ?? L("更新前")) 的版本"))]
        // 編輯器暫存檔等內容不參與日常的版本雜湊，但恢復時會隨目錄移走。
        let status = try? store.git.run(["status", "--porcelain", "--ignored", "--untracked-files=normal", "--", "skills/\(SkillName.folder(activeName))"])
        if status?.isEmpty != true || Scanner.hashFolder(path).0 != current.contentHash {
            preview.append(PreviewLine(kind: .warning, text: L("更新後再次修改的檔案將一併移至垃圾桶")))
        }
        let reviewed = current
        current.commit = old.commit
        current.contentHash = old.contentHash
        current.upstreamHash = old.upstreamHash
        if current.skipped == applied.skipped { current.skipped = old.skipped }
        if activeName != name {
            current.entryFolders = old.entryFolders
            return renamePlan(from: activeName, to: name, original: original, entry: current,
                              install: .createFromGit(commit: commit + "^", path: dir), checks: [], saveEdits: [],
                              preview: preview, title: title, op: .update(name: activeName, renamedTo: name))
        }
        var variants: [Step] = []
        if applied.variants != old.variants {
            guard current.variants == applied.variants, current.independentBases == applied.independentBases else { return blocked(FoundSkill.changed.localizedDescription) }
            do {
                // 上游更新沒有寫獨立版，復原時也不能動它。
                var retiring = current, restoring = old
                retiring.variants = current.variants?.filter { current.independentBases?[$0.key] == nil }
                restoring.variants = old.variants?.filter { old.independentBases?[$0.key] == nil }
                variants = try retireVariants(name, entry: retiring, preview: &preview)
                variants += try restoreVariants(name, entry: restoring, before: commit, replacing: true, preview: &preview)
                current.variants = old.variants
            } catch { return blocked(error.localizedDescription) }
        }
        lock.skills[name] = current
        return Plan(title: title, op: .update(name: name), actor: actor, preview: preview,
                    steps: variants + [.trashReviewed(name: name, entry: reviewed, fingerprint: fingerprint),
                            .restoreFromGit(commit: commit + "^", path: dir),
                            .patchLock(base: original, new: lock), .commit(title)], blocker: nil)
    }

    private func agentsLine(_ entry: LockEntry) -> [PreviewLine] {
        let names = entry.harnesses.compactMap { id in globalTargets.first { $0.id == id }?.name }
        return names.isEmpty ? [] : [PreviewLine(kind: .keep, text: L("會影響：\(names.joined(separator: L("、")))"))]
    }
}
