import Foundation

public enum UpdateBatch {
    public enum Group: CaseIterable, Sendable {
        case direct, caution, individual

        public static func classify(local: LocalChange, severity: RiskSeverity, plan: Plan) -> Self {
            guard local == .none, severity < .high, plan.blocker == nil else { return .individual }
            return severity == .medium ? .caution : .direct
        }
    }

    public struct Item: Identifiable, Sendable {
        public let update: UpdateCandidate
        public let findings: [RiskFinding]
        public let plan: Plan

        public var id: String { update.id }
        public var group: Group {
            Group.classify(local: update.local, severity: findings.map(\.severity).max() ?? .none, plan: plan)
        }

        fileprivate var receipt: LockEntry? {
            plan.steps.compactMap { step -> LockEntry? in
                guard case .patchLock(let base, _, _) = step else { return nil }
                return base.skills[update.name]
            }.first
        }

        fileprivate var globalEffects: [Step] {
            // patchLock applies only this skill's delta. Earlier batch items may
            // have changed other receipts in the same lockfile.
            plan.steps.filter {
                if case .patchLock = $0 { return false }
                return true
            }
        }
    }

    public struct Result: Sendable {
        public struct Failure: Sendable {
            public let key: UpdateScopeKey
            public let reason: String
        }

        public let batch: String
        public fileprivate(set) var completed = 0
        public fileprivate(set) var failures: [Failure] = []
    }

    static var changed: TackroomError { .conflict(L("審閱後內容有變，請逐一審閱")) }
}

public extension Operations {
    func prepareUpdateBatch(_ candidates: [UpdateCandidate]) -> [UpdateBatch.Item] {
        Paths.$scopedHome.withValue(home) {
            candidates.map { update in
                do {
                    return try inspectBatchUpdate(update)
                } catch {
                    let plan = Plan(title: update.key.label, op: .update(name: update.name), actor: actor,
                                    preview: [], steps: [], blocker: error.localizedDescription)
                    return UpdateBatch.Item(update: update, findings: [], plan: plan.made(with: self))
                }
            }
        }
    }

    /// Every confirmed entry has its own journal. A conflict in one entry
    /// cannot roll back earlier commits. If a failure leaves an interrupted
    /// journal, execute refuses further writes until recovery.
    func executeUpdateBatch(_ items: [UpdateBatch.Item], checker: UpdateChecker? = nil) -> UpdateBatch.Result {
        Paths.$scopedHome.withValue(home) {
            runUpdateBatch(items, checker: checker ?? UpdateChecker(store: store, home: home, adapters: adapters))
        }
    }
}

private extension Operations {
    func runUpdateBatch(_ items: [UpdateBatch.Item], checker: UpdateChecker) -> UpdateBatch.Result {
        var result = UpdateBatch.Result(batch: UUID().uuidString.lowercased())
        WorkProgress.forEachItem(items.filter { $0.group != .individual }) { _, item in
            do {
                var plan = item.plan
                plan.batch = result.batch
                try execute(plan, validating: {
                    // execute holds the store writer lock here. recheck takes the
                    // source lock while reading the current head and exports.
                    guard !planUsesOldFolders(plan) else {
                        throw TackroomError.conflict(Self.agentFoldersChangedMessage)
                    }
                    // The checker can repair a damaged cache export. Detect
                    // drift in the reviewed files before it can restore them.
                    guard try Scanner.removalFingerprint(at: item.update.newPath) == item.update.newHash,
                          item.update.hasCurrentExplanationBaseline() else { throw UpdateBatch.changed }
                    let scan = checker.recheck(item.update)
                    guard let update = scan.updates.first else {
                        let problem = scan.scopedFailures[item.update.key]
                            ?? scan.scopedFailures[UpdateScopeKey(name: nil, project: item.update.project)]
                        throw problem.map(TackroomError.conflict) ?? UpdateBatch.changed
                    }
                    let current = try inspectBatchUpdate(update)
                    // The project review in the candidate captures its installed
                    // copies, fingerprints and Git root. A rebuilt project plan
                    // will reserve a different UUID for the same backup.
                    guard update == item.update, current.group != .individual, Set(current.findings) == Set(item.findings),
                          current.plan.preview == plan.preview, current.receipt == item.receipt,
                          current.plan.projectBinding == plan.projectBinding,
                          current.plan.projectUpdateTargets == plan.projectUpdateTargets,
                          update.project != nil || current.globalEffects == item.globalEffects else {
                        throw UpdateBatch.changed
                    }
                })
                result.completed += 1
            } catch {
                result.failures.append(.init(key: item.update.key, reason: error.localizedDescription))
            }
        }
        return result
    }

    func inspectBatchUpdate(_ update: UpdateCandidate) throws -> UpdateBatch.Item {
        try update.withProjectAccess {
            var plan = planApplyUpdate(update).made(with: self)
            if update.isRepairingProjectUpdate {
                plan.blocker = plan.blocker ?? L("需完成中斷的更新")
            } else if let renamed = update.renamedTo, renamed != update.name {
                // A rename moves the folder every agent entry points at. Entries the
                // plan can't see (aliases, folders outside the write dirs) would break,
                // and a case-only rename can't be undone as part of a batch.
                plan.blocker = plan.blocker ?? (renamed.caseInsensitiveCompare(update.name) == .orderedSame
                    ? L("名稱僅大小寫不同，請逐一審閱") : L("新版改了名稱，請逐一審閱"))
            } else if case .setting = plan.op {
                // An already-applied rename only repairs records and has no update to undo.
                plan.blocker = plan.blocker ?? L("需同步已安裝版本的名稱")
            }
            let findings = Differ.compare(old: update.authorChangesFrom, new: update.newPath).flatMap(\.risks)
            if plan.blocker == nil {
                guard try Scanner.removalFingerprint(at: update.newPath) == update.newHash,
                      update.hasCurrentExplanationBaseline() else { throw UpdateBatch.changed }
            }
            return UpdateBatch.Item(update: update, findings: findings, plan: plan)
        }
    }
}
