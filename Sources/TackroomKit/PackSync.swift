import Foundation

/// All membership decisions belong to one fetched tree and one observed lock.
public struct PackCheck: Sendable, Identifiable {
    public var id: String { pack.id }
    public let pack: SkillPack
    public let added: [FoundSkill]
    public let removed: [String]
    public let retired: [String]
    public let returned: [String]
    public let updates: [UpdateCandidate]
    let entries: [String: LockEntry]
    let commit: String

    init(pack: SkillPack, lock: Lockfile, commit: String, found: [FoundSkill], result: UpdateCheckResult) throws {
        guard let first = pack.members.first, let template = lock.skills[first] else { throw FoundSkill.changed }
        let review = InstallReview(found, source: template.source, ref: template.ref,
                                   sourceFolder: pack.settings.sourceFolder, lock: lock)
        // A source can contain alternatives for one member. A saved path
        // resolves that choice. Never auto-install a sibling the user declined.
        let groups = Dictionary(grouping: review.members, by: { $0.skill.name.lowercased() })
        let resolved = try groups.values.map { group -> InstallReview.Member in
            if group.count == 1 { return group[0] }
            let chosen = group.filter { $0.reuse && pack.members.contains($0.name) }
            guard chosen.count == 1 else {
                throw TackroomError.conflict(L("同一來源有多份同名技能，請依路徑選擇其中一份。"))
            }
            return chosen[0]
        }.sorted { $0.name < $1.name }
        let names = Set(resolved.map(\.name))
        guard names.count == resolved.count, found.allSatisfy({ SkillName.isSafe($0.name) }) else {
            throw TackroomError.conflict(L("技能包中有重複或無效的名稱，請檢查來源。"))
        }
        self.pack = pack
        self.commit = commit
        let members = Set(pack.members)
        entries = lock.skills.filter { members.contains($0.key) }
        // 比較原始內容。另名副本只在使用者選定名稱後才產生。
        added = resolved.filter { row in
            !row.reuse && pack.settings.skippedMembers?[row.skill.name] != (row.skill.pathInSource ?? "")
        }.map(\.skill)
        var missing: [String] = [], inactive: [String] = [], restored: [String] = []
        for name in pack.members {
            guard let entry = lock.skills[name], !entry.pinned else { throw FoundSkill.changed }
            if names.contains(name) {
                if let failure = result.failures[name] { throw TackroomError.conflict(failure) }
                if entry.removedUpstreamAt != nil { restored.append(name) }
            } else {
                guard result.confirmedMissing.contains(name) else { throw FoundSkill.changed }
                if entry.removedUpstreamAt == nil { missing.append(name) }
                else { inactive.append(name) }
            }
        }
        removed = missing
        retired = inactive
        returned = restored
        updates = result.updates.filter { $0.project == nil && members.contains($0.name) }
        guard updates.allSatisfy({ $0.toCommit == commit && $0.renamedTo == nil }) else {
            throw TackroomError.conflict(L("請先檢視成員的名稱變更。"))
        }
    }

    func expired(at now: Date) -> [String] {
        retired.filter { name in
            guard let start = entries[name]?.removedUpstreamAt else { return false }
            return now.timeIntervalSince(start) >= 14 * 86400
        }
    }

    public var expiredCount: Int { expired(at: Date()).count }
    public var hasExpired: Bool { expiredCount > 0 }
    public var hasMembershipChanges: Bool {
        !added.isEmpty || !removed.isEmpty || !returned.isEmpty || hasExpired
    }

    public var needsReview: Bool {
        hasMembershipChanges || !updates.isEmpty
    }

    /// 成員名單相同時，略過設定或任一成員的版本仍可能已改變。
    public func matches(_ lock: Lockfile, packs: [String: SkillPack]) -> Bool {
        guard let first = pack.members.first, packs[first] == pack else { return false }
        return entries.allSatisfy { lock.skills[$0.key] == $0.value }
    }

    public func wasReviewed(in plan: Plan) -> Bool {
        plan.packAuthorization == entries
    }
}

extension Operations {
    public func planSyncPack(_ check: PackCheck, automatic: Bool = false, now: Date = Date(),
                             choices: [PackNameConflict: PackMemberChoice] = [:]) -> Plan {
        previewPackSync(check, automatic: automatic, now: now, choices: choices).plan
    }

    /// 同一次掃描決定要請使用者選擇，或交付完整的確認預覽。
    public func previewPackSync(_ check: PackCheck, automatic: Bool = false, now: Date = Date(),
                                choices: [PackNameConflict: PackMemberChoice] = [:])
        -> (plan: Plan, conflicts: [PackNameConflict]) {
        let title = L("同步技能包 \(check.pack.title)")
        var plan = Plan(title: title, op: .setting(name: check.pack.title), actor: actor, preview: [], steps: [], blocker: nil)
        plan.batch = UUID().uuidString
        let original = store.readLock()
        let checker = UpdateChecker(store: store, home: home, adapters: adapters)
        do {
            guard check.matches(original, packs: SkillPack.indexed(in: original)) else { throw FoundSkill.changed }
            plan.packAuthorization = check.entries
            guard !automatic || choices.isEmpty else { throw FoundSkill.changed }
            var skipped: [String: String] = [:]
            let expiryOnly = automatic && check.pack.settings.policy != .automatic
            if !expiryOnly {
                let additions = try resolveAdditions(check, lock: original, choices: choices, skipped: &skipped, plan: &plan)
                if automatic && check.updates.contains(where: { $0.authorRisks.contains { $0.severity == .high } }) {
                    throw TackroomError.conflict(L("更新含高風險變更，請手動檢視。"))
                }
                for update in check.updates {
                    let updatePlan: Plan
                    if update.local == .none {
                        updatePlan = planApplyUpdate(update)
                    } else {
                        guard update.basePath != nil else { throw UpdateVerificationUnavailable() }
                        let output = home.appendingPathComponent("Library/Caches/Tackroom/merges/\(UUID().uuidString)")
                        let merged = try checker.buildMerge(update, into: output)
                        updatePlan = planMergeUpdate(update, merge: merged, checker: checker)
                    }
                    if let issue = updatePlan.blocker { throw TackroomError.conflict(issue) }
                    plan.preview += updatePlan.preview
                    plan.steps += updatePlan.recordedSteps
                }
                try appendNewMembers(additions, check: check, to: &plan)
                for name in check.removed {
                    try retireMember(name, check: check, original: original, now: now, plan: &plan)
                }
                for name in check.returned {
                    let base = plan.steps.reversed().compactMap { step -> Lockfile? in
                        guard case .patchLock(let before, let next, nil) = step, before.skills[name] != next.skills[name] else { return nil }
                        return next
                    }.first ?? original
                    var next = base
                    next.skills[name]?.removedUpstreamAt = nil
                    next.skills[name]?.retirementFingerprints = nil
                    plan.steps += [.patchLock(base: base, new: next), .commitAs(title: title, op: .scope(names: [name]))]
                    plan.preview.append(.init(kind: .keep, text: L("上游已恢復 \(name)，取消清理。")))
                }
            }
            for name in check.expired(at: now) {
                try expireMember(name, lock: original, plan: &plan)
            }
            if !skipped.isEmpty {
                try rememberSkipped(skipped, pack: check.pack, original: original, plan: &plan)
            }
            // Recheck the exact bytes to publish, including generated variants.
            for case .publishUpdate(let source, let target, let before, _) in plan.steps {
                let files = before == nil ? try Differ.installChanges(at: source) : Differ.compare(old: target, new: source)
                for file in files where file.severity >= .medium {
                    if automatic && file.severity == .high {
                        throw TackroomError.conflict(L("更新含高風險變更，請手動檢視。"))
                    }
                    let findings = Set(file.risks.filter { $0.severity >= .medium }.map(\.text))
                    for finding in findings.sorted() {
                        let location = short(target) + "/" + file.path
                        plan.preview.append(.init(kind: .warning, text: location + L("：") + finding))
                    }
                }
            }
            if plan.steps.isEmpty { plan.blocker = L("技能包已是最新版本。") }
        } catch let pending as PendingPackChoices {
            plan.blocker = L("已有同名副本，請先檢視 \(pending.name)。")
            plan.steps = []
            return (plan, pending.conflicts)
        } catch {
            plan.blocker = error.localizedDescription
            plan.steps = []
        }
        return (plan, [])
    }

    private func appendNewMembers(_ additions: [FoundSkill], check: PackCheck, to plan: inout Plan) throws {
        guard !additions.isEmpty, let template = check.entries.values.first else { return }
        let harnesses = Set(check.entries.values.flatMap(\.harnesses)).sorted()
        let deployments = check.entries.sorted { $0.key < $1.key }.flatMap { name, entry in
            (entry.projectDeployments ?? []).map { (name, $0) }
        }
        let projects = projectList.load()
        let addition = planAdd(additions, harnesses: harnesses, source: template.source, ref: template.ref,
                               commit: check.commit, pack: check.pack.settings)
        guard let next = addition.resultingLock, addition.blocker == nil else {
            throw TackroomError.conflict(addition.blocker ?? FoundSkill.changed.localizedDescription)
        }
        var projected = next
        let inputs = Dictionary(uniqueKeysWithValues: additions.map { ($0.name, $0.path) })
        var members = additions.makeIterator()
        for line in addition.preview {
            if line.installDetail == .skill, let member = members.next(), let original = member.upstreamName {
                plan.preview.append(.init(kind: .add, text: L("保留 \(original)，另裝為 \(member.name)")))
            } else {
                plan.preview.append(line)
            }
        }
        // 預覽後其他程式可能已佔用新名稱。先核對全部目的地，再開始寫入任何成員。
        var vacancies: [Step] = []
        for step in addition.recordedSteps {
            if case .copyDir(let from, let to) = step {
                guard let fingerprint = addition.installFingerprints?[to] else { throw FoundSkill.changed }
                vacancies.append(.verifyEntry(path: to, link: nil))
                plan.steps.append(.publishUpdate(from: from, to: to, previous: nil, reviewed: fingerprint))
            } else {
                if case .link(let at, _) = step { vacancies.append(.verifyEntry(path: at, link: nil)) }
                plan.steps.append(step)
            }
        }
        plan.steps.insert(contentsOf: vacancies, at: 0)
        var visited = Set<String>()
        for (name, deployment) in deployments {
            guard let project = projects.first(where: { $0.id == deployment.projectID }),
                  !harnesses.contains(deployment.harness),
                  deployments.allSatisfy({ $0.1.harness != deployment.harness || $0.1.projectID != deployment.projectID ||
                                          $0.1.excludeFromGit == deployment.excludeFromGit }) else {
                throw TackroomError.conflict(L("成員的專案範圍不同，請先統一技能包的使用範圍。"))
            }
            // A registered UUID alone does not authorize writing to a replacement
            // project directory or to a newly configured project root.
            try project.withResolvedAccess { current in
                let location = try deployment.location(current)
                let targets = current.targets(adapters: adapters, harnesses: [deployment.harness], name: name,
                                              gitBase: location.git.root.path)
                guard let target = targets.first?.dir,
                      current.copyPathRecord(target, agent: deployment.harness, adapters: adapters,
                                             gitBase: location.git.root.path) == deployment.relativePath else { throw FoundSkill.changed }
            }
            let key = deployment.projectID.uuidString + "/" + deployment.harness
            guard visited.insert(key).inserted else { continue }
            let changes = additions.map { ToggleChange(name: $0.name, harness: deployment.harness, on: true) }
            let scope = planProjectToggle(changes, project: project, excludeFromGit: deployment.excludeFromGit,
                                          base: projected, plannedSources: inputs)
            guard let next = scope.resultingLock, scope.blocker == nil else {
                throw TackroomError.conflict(scope.blocker ?? FoundSkill.changed.localizedDescription)
            }
            projected = next
            plan.steps += scope.recordedSteps
            plan.preview += scope.preview
        }
    }

    private func retireMember(_ name: String, check: PackCheck, original: Lockfile, now: Date, plan: inout Plan) throws {
        guard let previous = original.skills[name] else { throw FoundSkill.changed }
        var next = original
        for id in previous.harnesses {
            let off = planToggle(name, harness: id, on: false, base: next)
            guard let lock = off.resultingLock, off.blocker == nil else {
                throw TackroomError.conflict(off.blocker ?? FoundSkill.changed.localizedDescription)
            }
            plan.steps += off.steps.dropLast(2)
            plan.preview += off.preview
            next = lock
        }
        guard var entry = next.skills[name] else { throw FoundSkill.changed }
        entry.projectDeployments = nil
        entry.removedUpstreamAt = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        entry.pack = check.pack.settings
        var fingerprints: [String: String] = [:]
        func capture(_ key: String, path: String) throws {
            try ProjectInstallationLocation.checkTarget(path, under: store.root.path)
            guard !isSymlink(path), let fingerprint = try Scanner.removalFingerprint(at: path) else { throw FoundSkill.changed }
            fingerprints[key] = fingerprint
            plan.steps.append(.verifyRemovalFingerprint(path: path, fingerprint: fingerprint))
        }
        try capture("base", path: store.skillDir(name).path)
        for agent in (entry.variants ?? [:]).keys.sorted() {
            try capture("agent:" + agent, path: store.variantDir(name, harness: agent).path)
            if try store.adaptationInstructions(name, harness: agent) != nil {
                try capture("instructions:" + agent, path: store.adaptationFile(name, harness: agent).path)
            }
        }
        entry.retirementFingerprints = fingerprints
        try retargetProjectDeployments(name: name, from: previous, to: &entry, steps: &plan.steps, preview: &plan.preview)
        next.skills[name] = entry
        let title = L("停用 \(name)，上游已移除，14 天後清理")
        plan.steps += [.patchLock(base: original, new: next), .commitAs(title: title, op: .scope(names: [name]))]
        plan.preview.append(.init(kind: .warning, text: title))
    }

    private func expireMember(_ name: String, lock: Lockfile, plan: inout Plan) throws {
        guard let entry = lock.skills[name], entry.harnesses.isEmpty, entry.projectDeployments?.isEmpty != false,
              entry.removedUpstreamAt != nil, entry.linkedPath == nil, SkillName.isSafe(name) else { throw FoundSkill.changed }
        let path = store.skillDir(name).path
        guard !isSymlink(path), let fingerprints = entry.retirementFingerprints,
              let fingerprint = fingerprints["base"], try Scanner.removalFingerprint(at: path) == fingerprint,
              Scanner.hashFolder(path).0 == entry.contentHash else {
            throw TackroomError.conflict(L("「\(name)」的檔案已變更，已暫停清理。"))
        }
        var reviewedRemovals: [String: String] = [:]
        for (agent, hash) in entry.variants ?? [:] {
            let variant = store.variantDir(name, harness: agent).path
            guard !isSymlink(variant), let reviewed = fingerprints["agent:" + agent],
                  try Scanner.removalFingerprint(at: variant) == reviewed, Scanner.hashFolder(variant).0 == hash else {
                throw TackroomError.conflict(L("「\(name)」的檔案已變更，已暫停清理。"))
            }
            reviewedRemovals[variant] = reviewed
            if let instructions = fingerprints["instructions:" + agent] {
                reviewedRemovals[store.adaptationFile(name, harness: agent).path] = instructions
            }
        }
        let removal = planRemove(name, base: lock)
        guard removal.blocker == nil, removal.steps.contains(.trash(path)),
              fingerprints.count == 1 + reviewedRemovals.count else { throw FoundSkill.changed }
        for step in removal.recordedSteps {
            // The trash step checks the approved fingerprint before writing.
            // A separate verifier would expect the file to still exist on replay.
            if case .trashPath(let file, let expected) = step {
                guard let reviewed = reviewedRemovals.removeValue(forKey: file), reviewed == expected else {
                    throw FoundSkill.changed
                }
            }
            if step == .trash(path) { plan.steps.append(.trashReviewed(name: name, entry: entry, fingerprint: fingerprint)) }
            else { plan.steps.append(step) }
        }
        guard reviewedRemovals.isEmpty else { throw FoundSkill.changed }
        plan.preview += removal.preview
    }
}
