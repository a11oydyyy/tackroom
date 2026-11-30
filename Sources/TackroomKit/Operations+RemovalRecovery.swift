import Foundation

extension Operations.Pending {
    /// A removal saves each original immediately before trashing it.
    func backup(beforeTrashAt index: Int) -> String? {
        guard index > 0 else { return nil }
        let path: String
        switch plan.steps[index] {
        case .trash(let original), .trashPath(let original, _): path = original
        default: return nil
        }
        switch plan.steps[index - 1] {
        case .copyDir(let from, let to), .createCopy(let from, let to):
            return from == path ? to : nil
        default: return nil
        }
    }
}

extension Operations {
    private static var unverifiedRemoval: TackroomError {
        .conflict(L("這筆未完成的專案移除無法核對原件與備份，請重新檢視。"))
    }

    /// Originals must match their completed backups. The store snapshot is already in Git.
    func upgradeProjectRemoval(_ pending: inout Pending) throws {
        guard case .projectRemove(let name, let project) = pending.plan.op,
              pending.plan.steps.contains(where: { if case .trash = $0 { return true }; return false }) else { return }
        let snapshot = store.projectSnapshot(project, name).path
        for index in pending.plan.steps.indices {
            guard case .trash(let path) = pending.plan.steps[index] else { continue }
            if index < pending.done {
                if path != snapshot, let backup = pending.backup(beforeTrashAt: index),
                   (try? Scanner.removalFingerprint(at: backup)) == nil { throw Self.unverifiedRemoval }
                continue
            }
            let fingerprint: String?
            do { fingerprint = try Scanner.removalFingerprint(at: path) }
            catch { throw Self.unverifiedRemoval }
            if path == snapshot, let fingerprint {
                guard let relative = storeRelativePath(snapshot) else { throw Self.unverifiedRemoval }
                let recorded = FileManager.default.temporaryDirectory.appendingPathComponent("tackroom-snapshot-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: recorded) }
                do {
                    try store.git.export(tree: "HEAD:\(relative)", to: recorded)
                    guard try Scanner.removalFingerprint(at: recorded.path) == fingerprint else { throw Self.unverifiedRemoval }
                } catch { throw Self.unverifiedRemoval }
            } else if path != snapshot {
                guard let backup = pending.backup(beforeTrashAt: index), index - 1 < pending.done,
                      let saved = try? Scanner.removalFingerprint(at: backup),
                      fingerprint == nil || saved == fingerprint else {
                    throw Self.unverifiedRemoval
                }
            }
            pending.plan.steps[index] = .trashPath(path: path, fingerprint: fingerprint)
        }
    }

    func removalArchive(for op: JournalOp) -> URL? {
        let key: String
        switch op {
        case .undo(let id) where (7...64).contains(id.count) && id.allSatisfy(\.isHexDigit):
            key = id
        case .projectRemove(_, let project):
            key = project.id.uuidString
        default: return nil
        }
        return store.stateDir.appendingPathComponent("abandoned-removals/\(key)", isDirectory: true)
    }

    func abandonedRemovals(for op: JournalOp) -> [Pending] {
        guard let archive = removalArchive(for: op),
              let files = try? FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { file in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(Pending.self, from: data)
        }
    }

    func verifyRemovalProgress(_ step: Step) throws {
        switch step {
        case .verifyRemovedInstallation(let name, let project):
            let lock = project.map(store.readProjectLock) ?? store.readLock()
            guard lock.skills[name] == nil else {
                throw TackroomError.conflict(L("「\(name)」在預覽後已有變更，請重新檢視恢復內容。"))
            }
        case .verifyRemovalFingerprint(let path, let fingerprint):
            try checkReviewedFolder(path, expected: fingerprint, mayAlreadyBeRemoved: false)
        default: break
        }
    }

    /// Preserve the backup of an already-removed copy when building a fresh review.
    func recoveredProjectCopy(_ path: String, name: String, project: Project, entry: LockEntry,
                              abandoned: [Pending]) throws -> [Step] {
        var backups: [String: String] = [:]
        let kept = store.projectRemovedCopies(project, name).path + "/"
        for pending in abandoned {
            guard case .projectRemove(let skill, let previous) = pending.plan.op, skill == name, previous.id == project.id,
                  pending.plan.steps.contains(where: { step in
                      guard case .patchLock(let base, let next, let scope?) = step else { return false }
                      return scope.id == project.id && base.skills[name] == entry && next.skills[name] == nil
                  }) else { continue }
            guard pending.done > 0, pending.done <= pending.plan.steps.count else { continue }
            // At the cursor the trash may have finished just before the journal was saved.
            for index in pending.plan.steps.indices where index <= pending.done {
                let fingerprint: String?
                switch pending.plan.steps[index] {
                case .trash(let original) where original == path: fingerprint = nil
                case .trashPath(let original, let expected) where original == path: fingerprint = expected
                default: continue
                }
                guard let backup = pending.backup(beforeTrashAt: index), backup.hasPrefix(kept) else { continue }
                guard (try? pending.plan.withProjectAccess { true }) == true,
                      let relative = storeRelativePath(backup),
                      let actual = try Scanner.removalFingerprint(at: backup),
                      fingerprint == nil || fingerprint == actual else { throw Self.unverifiedRemoval }
                backups[relative] = actual
            }
        }
        if backups.isEmpty { return [] }
        guard backups.count == 1, let (relative, fingerprint) = backups.first else { throw Self.unverifiedRemoval }
        return [.verifyRemovalFingerprint(path: path, fingerprint: nil),
                .verifyRemovalFingerprint(path: store.root.appendingPathComponent(relative).path, fingerprint: fingerprint),
                .include(relative)]
    }
}
