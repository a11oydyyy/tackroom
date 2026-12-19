import Foundation

extension Store {
    func abandonedProjectUpdate(_ project: Project, installation: UUID) -> URL {
        stateDir.appendingPathComponent("abandoned-project-updates/\(project.id.uuidString)/\(installation.uuidString).json")
    }

    func readAbandonedProjectUpdate(_ project: Project, installation: UUID?) throws -> Operations.Pending? {
        guard let installation else { return nil }
        let url = abandonedProjectUpdate(project, installation: installation)
        do {
            return try JSONDecoder().decode(Operations.Pending.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }
}

extension LockEntry {
    var installationUUID: UUID? { installationID.flatMap(UUID.init(uuidString:)) }
}

extension Plan {
    var projectUpdateInstallation: UUID? {
        guard case .projectUpdate(let name, let project, _, _, _) = op else { return nil }
        for case .patchLock(let before, _, let scope?) in steps where scope.id == project.id {
            if let installation = before.skills[name]?.installationUUID { return installation }
        }
        return nil
    }
}

extension Operations.Pending {
    func hasPublishedProjectSnapshot(store: Store, project: Project, name: String) -> Bool {
        let snapshot = store.projectSnapshot(project, name).path
        guard let index = plan.steps.firstIndex(where: {
            if case .publishUpdate(_, snapshot, _, _) = $0 { return true }
            return false
        }) else { return false }
        // A write may have finished just before the journal cursor was saved.
        if done > index { return true }
        guard done == index, case .publishUpdate(_, _, _, let applied) = plan.steps[index] else { return false }
        return (try? Scanner.removalFingerprint(at: snapshot)) == applied
    }

    func projectRecoveryCandidate(store: Store, project: Project, name: String, entry: LockEntry, adapters: [HarnessAdapter]) throws -> UpdateCandidate {
        let conflict = TackroomError.conflict(L("無法核對中斷更新的檔案與備份。請先查看專案的 skill 副本。"))
        let review = try ProjectUpdateReview(project: project, name: name, entry: entry, store: store, adapters: adapters)
        let gitCheck = plan.steps.first {
            if case .verifyProjectRoot(_, _, _, .some) = $0 { return true }
            return false
        }
        if let gitCheck, gitCheck != review.rootCheck {
            throw TackroomError.conflict(ProjectUpdateReview.unverifiedGitRoot)
        }
        let expectedTargets = gitCheck == nil && entry.projectGitIdentity == nil
            ? review.targets.mapValues { _ in review.binding.path } : review.targets
        guard case .projectUpdate(let recordedName, let recorded, let backup, let fingerprints, let identity) = plan.op,
              recordedName == name, recorded.id == project.id, identity == review.binding.identity,
              plan.projectBinding == review.binding, plan.requiresRegisteredProject == true,
              plan.projectUpdateTargets == expectedTargets,
              (0...plan.steps.count).contains(done), hasPublishedProjectSnapshot(store: store, project: project, name: name),
              let applied = fingerprints["applied"], applied == review.snapshotHash,
              let prior = fingerprints["snapshot"],
              let patchIndex = plan.steps.firstIndex(where: { if case .patchLock = $0 { return true }; return false }),
              case .patchLock(let before, let after, let scope?) = plan.steps[patchIndex], scope.id == project.id,
              let old = before.skills[name], let next = after.skills[name],
              (done < patchIndex ? entry == old : done == patchIndex ? entry == old || entry == next : entry == next)
        else { throw conflict }
        let commit: String, hash: String
        if next.managedInPlace {
            // 原地還原沒有上游提交。只可續做同一份快照與收據的操作。
            guard old == next, prior == applied, next.projectSnapshotFingerprint == applied,
                  review.copies.count == 1 else { throw conflict }
            commit = applied
            hash = next.contentHash
        } else {
            guard let revision = next.commit, let upstream = next.upstreamHash else { throw conflict }
            commit = revision
            hash = upstream
        }
        let backupPath = store.projectUpdateBackup(project, name: name, id: backup).appendingPathComponent("snapshot").path
        guard try Scanner.removalFingerprint(at: backupPath) == prior else { throw conflict }
        return UpdateCandidate(name: name, fromCommit: old.commit, toCommit: commit, newPath: review.snapshot,
                               oldPath: backupPath, newHash: applied, upstreamReceiptHash: hash,
                               localHash: old.contentHash, reviewedLocal: prior, local: .none,
                               project: project, projectReview: review, projectRecoveryID: backup)
    }
}

extension Operations {
    /// The archived plan carries the original patch even if another commit has
    /// already recorded the updated lockfile. Keep that original with the files.
    func saveProjectUpdateReceipt(_ plan: Plan) throws -> String? {
        guard case .projectUpdate(let name, let project, let backup, _, _) = plan.op else { return nil }
        let url = store.projectUpdateReceipt(project, name: name, id: backup)
        guard let relative = storeRelativePath(url.path),
              let original = plan.steps.compactMap({ step -> LockEntry? in
                  guard case .patchLock(let before, _, let scope?) = step, scope.id == project.id else { return nil }
                  return before.skills[name]
              }).first else { throw FoundSkill.changed }
        let text = Lockfile(skills: [name: original]).serialized()
        try text.write(to: url, atomically: true, encoding: .utf8)
        return relative
    }

    func planResumeProjectUpdate(_ update: UpdateCandidate, project: Project) -> Plan {
        let title = L("完成專案「\(project.name)」的中斷更新")
        do {
            return try projectList.withRegisteredProject(project.id, identity: update.projectReview?.binding.identity) { current in
                guard let entry = store.readProjectLock(current).skills[update.name],
                      let pending = try store.readAbandonedProjectUpdate(current, installation: entry.installationUUID),
                      try pending.projectRecoveryCandidate(store: store, project: current, name: update.name, entry: entry, adapters: adapters) == update else {
                    throw FoundSkill.changed
                }
                var plan = pending.plan
                plan.projectUpdateResumeAt = pending.done
                plan.preview.insert(PreviewLine(kind: .change, text: title), at: 0)
                return plan
            }
        } catch {
            return Plan(title: title, op: .projectSetting(name: update.name, project: project),
                        actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
    }
}
