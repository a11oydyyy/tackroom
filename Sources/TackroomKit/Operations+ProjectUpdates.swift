import Foundation

struct ProjectUpdateReview: Sendable, Hashable {
    struct Copy: Sendable, Hashable {
        let path: String
        let fingerprint: String?
    }

    let location: ProjectInstallationLocation
    let entry: LockEntry
    let copyPaths: [String: String]
    let snapshot: String
    let snapshotHash: String
    let copies: [Copy]
    var binding: ProjectBinding { location.project }
    var gitBase: String { location.git.root.path }
    var rootCheck: Step { location.rootCheck }
    var targets: [String: String] { Dictionary(uniqueKeysWithValues: copies.map { ($0.path, gitBase) }) }

    static var multipleEdits: String { L("專案內有不同的本機副本，無法自動合併。") }
    static var rename: String { L("新版更改了 skill 名稱，無法在專案內套用。") }
    static var unverifiedLocation: String { L("無法確認安裝時的專案位置。請先核對目前登記的專案與要更新的 agent 入口。") }
    static var unverifiedGitRoot: String { L("無法確認安裝時的 Git 根目錄。請先核對 Git 根目錄與要更新的 agent 入口。") }

    var hasEditedCopies: Bool { copies.contains { $0.fingerprint != snapshotHash } }

    private var editedCopies: [Copy] { copies.filter { $0.fingerprint != nil && $0.fingerprint != snapshotHash } }
    var canMerge: Bool { Set(editedCopies.compactMap(\.fingerprint)).count <= 1 }
    var localPath: String { editedCopies.first?.path ?? snapshot }

    init(project: Project, name: String, entry: LockEntry, store: Store, adapters: [HarnessAdapter]) throws {
        guard SkillName.isSafe(name) else { throw TackroomError.invalid(SkillName.problem) }
        let location = try ProjectInstallationLocation(project, entry: entry, recordedPath: store.recordedProjectPath(project))
        self.location = location
        let legacy = entry.projectIdentity == nil && entry.projectCopyPaths == nil
        guard entry.installationUUID != nil, entry.projectIdentity != nil || (legacy && project.bookmark != nil) else {
            throw TackroomError.conflict(Self.unverifiedLocation)
        }
        self.entry = entry
        copyPaths = try location.entrances(entry, name: name, current: project, adapters: adapters, useConfiguredGitRoot: true)
        let paths = try Set(copyPaths.values.map { try location.target($0, name: name) })
        snapshot = store.projectSnapshot(project, name).path
        try SkillReader.validateDirectory(at: snapshot, storeRoot: store.root)
        guard let snapshotHash = try Scanner.removalFingerprint(at: snapshot) else {
            throw TackroomError.conflict(L("本機檔案已不存在"))
        }
        self.snapshotHash = snapshotHash
        copies = try paths.sorted().map { path in
            let fingerprint = try Scanner.removalFingerprint(at: path)
            if fingerprint != nil, (try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) != .typeDirectory {
                throw TackroomError.conflict(L("入口已變更：\(Paths.abbreviate(path))"))
            }
            // A different fingerprint is a local edit at the verified entrance.
            if legacy, fingerprint == nil { throw TackroomError.conflict(Self.unverifiedLocation) }
            return Copy(path: path, fingerprint: fingerprint)
        }
    }
}

extension Operations {
    func projectUpdatePlan(_ update: UpdateCandidate, project: Project, merging: Bool,
                           _ make: (Lockfile) -> Plan) -> Plan {
        do {
            return try update.withProjectAccess {
                if update.renamedTo != nil { throw TackroomError.conflict(ProjectUpdateReview.rename) }
                guard let review = update.projectReview,
                      !update.isRepairingProjectUpdate else { throw FoundSkill.changed }
                return try projectList.withRegisteredProject(project.id, identity: review.binding.identity) { current in
                    let original = store.readProjectLock(current)
                    guard let entry = original.skills[update.name], entry == review.entry,
                          try ProjectUpdateReview(project: current, name: update.name, entry: entry, store: store, adapters: adapters) == review else {
                        throw FoundSkill.changed
                    }
                    if merging && !review.canMerge { throw TackroomError.conflict(ProjectUpdateReview.multipleEdits) }
                    return make(original)
                }
            }
        } catch {
            return Plan(title: L("更新 \(update.name)"), op: .projectSetting(name: update.name, project: project),
                        actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
    }

    func publishProjectUpdate(_ name: String, project: Project, review: ProjectUpdateReview,
                              title: String, preview: [PreviewLine], original: Lockfile,
                              entry: LockEntry, files: String, fingerprint: String, checks: [Step]) -> Plan {
        let title = L("\(title)（專案 \(project.name)）")
        let backupID = UUID()
        let backup = store.projectUpdateBackup(project, name: name, id: backupID)
        var fingerprints = ["snapshot": review.snapshotHash, "applied": fingerprint]
        var backups: [Step] = [.publishUpdate(from: review.snapshot, to: backup.appendingPathComponent("snapshot").path,
                                             previous: nil, reviewed: review.snapshotHash)]
        var copies: [Step] = []
        for copy in review.copies {
            let key = projectCopyKey(copy.path, project: project, base: review.gitBase)
            fingerprints[key] = copy.fingerprint ?? ""
            if let old = copy.fingerprint {
                if old != review.snapshotHash {
                    backups.append(.publishUpdate(from: copy.path, to: backup.appendingPathComponent(key).path,
                                                  previous: nil, reviewed: old))
                }
            }
            copies.append(.publishUpdate(from: review.snapshot, to: copy.path, previous: copy.fingerprint, reviewed: fingerprint))
        }
        var lock = original
        var written = entry
        review.location.record(in: &written, project: project, paths: review.copyPaths)
        lock.skills[name] = written
        var plan = Plan(title: title, op: .projectUpdate(name: name, project: project, backup: backupID,
                                                        fingerprints: fingerprints, identity: review.binding.identity),
                    actor: actor, preview: preview, steps: [review.rootCheck] + checks + backups
                    + [.publishUpdate(from: files, to: review.snapshot, previous: review.snapshotHash, reviewed: fingerprint)]
                    + copies + [.patchLock(base: original, new: lock, project: project), .commit(title)], blocker: nil)
        plan.projectUpdateTargets = review.targets
        plan.requiresRegisteredProject = true
        return plan
    }

    func planRevertProjectUpdate(_ name: String, project: Project,
                                 updatedIn commit: String, backupID: UUID, fingerprints: [String: String]) -> Plan {
        let original = store.readProjectLock(project)
        let title = L("退回 \(name) 更新前的版本（專案 \(project.name)）")
        let op = JournalOp.projectSetting(name: name, project: project)
        func blocked(_ message: String) -> Plan {
            Plan(title: title, op: op, actor: actor, preview: [], steps: [], blocker: message)
        }
        guard let lockRel = storeRelativePath(store.projectLockURL(project).path),
              let receiptRel = storeRelativePath(store.projectUpdateReceipt(project, name: name, id: backupID).path),
              let before = (try? store.git.run(["show", "\(commit):\(receiptRel)"]))
                ?? (try? store.git.run(["show", "\(commit)^:\(lockRel)"])),
              let old = Lockfile.parse(before).skills[name],
              let after = try? store.git.run(["show", "\(commit):\(lockRel)"]),
              let applied = Lockfile.parse(after).skills[name],
              let snapshotBefore = fingerprints["snapshot"] else { return blocked(L("找不到更新時的紀錄。")) }
        guard var current = original.skills[name], current.source == applied.source, current.path == applied.path,
              current.ref == applied.ref, current.installedAt == applied.installedAt, current.installationID == applied.installationID,
              current.projectSnapshotFingerprint == applied.projectSnapshotFingerprint,
              current.commit == applied.commit, current.contentHash == applied.contentHash, current.upstreamHash == applied.upstreamHash,
              current.harnesses == applied.harnesses, current.projectGitRoot == applied.projectGitRoot,
              current.projectIdentity == applied.projectIdentity, current.projectGitIdentity == applied.projectGitIdentity,
              current.projectGitDirectory == applied.projectGitDirectory, current.projectCopyPaths == applied.projectCopyPaths else {
            return blocked(L("此 skill 已經移除、更換來源或另存了其他版本。請先查看最近的紀錄。"))
        }
        do {
            let review = try ProjectUpdateReview(project: project, name: name, entry: current, store: store, adapters: adapters)
            let backup = store.projectUpdateBackup(project, name: name, id: backupID)
            let snapshotSource = backup.appendingPathComponent("snapshot").path
            let backupBase = applied.projectGitIdentity == nil ? review.binding.path : review.gitBase
            let currentKeys = Set(review.copies.map { projectCopyKey($0.path, project: project, base: backupBase) })
            guard currentKeys == Set(fingerprints.keys.filter { $0 != "snapshot" && $0 != "applied" }) else {
                throw FoundSkill.changed
            }
            var steps = [review.rootCheck]
            steps.append(.publishUpdate(from: snapshotSource, to: review.snapshot, previous: review.snapshotHash, reviewed: snapshotBefore))
            for copy in review.copies {
                let key = projectCopyKey(copy.path, project: project, base: backupBase)
                if let old = fingerprints[key], !old.isEmpty {
                    let source = old == snapshotBefore ? review.snapshot : backup.appendingPathComponent(key).path
                    steps.append(.publishUpdate(from: source, to: copy.path, previous: copy.fingerprint, reviewed: old))
                } else {
                    steps.append(.trashPath(path: copy.path, fingerprint: copy.fingerprint))
                }
            }
            var preview = [PreviewLine(kind: .change, text: L("把 \(name) 換回 \(old.commit ?? L("更新前")) 的版本"))]
            if review.hasEditedCopies || review.snapshotHash != fingerprints["applied"] {
                preview.append(PreviewLine(kind: .warning, text: L("更新後的本機修改會被取代")))
            }
            current.commit = old.commit
            current.contentHash = old.contentHash
            current.upstreamHash = old.upstreamHash
            if current.skipped == applied.skipped { current.skipped = old.skipped }
            var lock = original
            lock.skills[name] = current
            var plan = Plan(title: title, op: op, actor: actor, preview: preview,
                            steps: steps + [.patchLock(base: original, new: lock, project: project), .commit(title)], blocker: nil)
            plan.projectUpdateTargets = review.targets
            plan.requiresRegisteredProject = true
            return plan
        } catch { return blocked(error.localizedDescription) }
    }

}

extension Store {
    func projectUpdateBackup(_ project: Project, name: String, id: UUID) -> URL {
        projectDir(project).appendingPathComponent("updates/\(SkillName.folder(name))/\(id.uuidString)")
    }

    func projectUpdateReceipt(_ project: Project, name: String, id: UUID) -> URL {
        projectUpdateBackup(project, name: name, id: id).appendingPathComponent("receipt.lock")
    }
}
