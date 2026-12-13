import Foundation

extension Operations {
    /// A new installation enters the store once. Project entrances are part of
    /// the same reviewed plan, including on the first installation.
    public func planInstallSelection(_ skills: [FoundSkill], harnesses: [String], source: String,
                                     commit: String? = nil, ref: String? = nil, sourceFolder: String? = nil,
                                     project: Project? = nil,
                                     excludeFromGit: Bool = true, origins: [String: SkillOrigin] = [:]) -> Plan {
        let review = InstallReview(skills, source: source, ref: ref, sourceFolder: sourceFolder, origins: origins, lock: store.readLock())
        return planReviewedInstall(review, choosing: Set(skills.map(\.id)), harnesses: harnesses,
                                   commit: commit, project: project, excludeFromGit: excludeFromGit)
    }

    public func planReviewedInstall(_ review: InstallReview, choosing selection: Set<String>, harnesses: [String],
                                    commit: String? = nil, project: Project? = nil,
                                    excludeFromGit: Bool = true, keepEdits: Bool = true) -> Plan {
        let picked = review.members.filter { selection.contains($0.id) && !$0.reuse }
        let source = review.source, ref = review.ref, sourceFolder = review.folder
        var origins: [String: SkillOrigin] = [:]
        var skills: [FoundSkill] = []
        var summary: [PreviewLine] = []
        var checks: [Step] = []
        do {
            guard store.readLock() == review.lock else { throw FoundSkill.changed }
            if let binding = review.binding {
                let required = picked.filter(\.required).map(\.name)
                guard Set(required) == Set(binding.members), required.count == binding.members.count else {
                    throw TackroomError.conflict(L("請確認來源包含本機技能包的全部成員。"))
                }
            }
            for member in review.members where member.reuse {
                summary.append(.init(kind: .keep, text: L("沿用已納管的同一個技能：\(member.name)")))
            }
            for member in picked {
                let prepared = try member.prepared(in: memberParent)
                if member.separate {
                    guard let original = member.skill.fingerprint else { throw FoundSkill.changed }
                    checks.append(.verifyUpdateSource(path: member.skill.path, fingerprint: original))
                    summary.append(.init(kind: .add, text: L("保留原件，另裝為 \(member.name)（原名 \(member.skill.name)）")))
                }
                origins[prepared.path] = review.origins[member.id]
                skills.append(prepared)
            }
            if skills.isEmpty && !summary.isEmpty { throw TackroomError.conflict(L("這些技能已納管。可檢查更新或調整啟用範圍。")) }
        } catch {
            return Plan(title: L("安裝"), op: .add(name: picked.first?.name ?? ""), actor: actor,
                        preview: summary, steps: [], blocker: error.localizedDescription)
        }
        if (review.binding != nil || review.takeover && picked.contains(where: \.canTakeOver)) && project == nil && origins.isEmpty {
            var plan = planPackImport(skills, harnesses: harnesses, source: source, commit: commit, ref: ref,
                                      sourceFolder: sourceFolder, binding: review.binding, keepEdits: keepEdits)
            plan.preview = summary + plan.preview
            plan.steps = checks + plan.steps
            return plan
        }
        if project != nil, let problem = installTargetProblem(harnesses, inProject: true) {
            return Plan(title: L("安裝"), op: .add(name: skills.first?.name ?? ""), actor: actor,
                        preview: [], steps: [], blocker: problem)
        }
        var settings = review.settings
        if settings == nil && review.members.count > 1 && origins.isEmpty {
            if let id = SkillFamily.key(source: source) {
                settings = .subscription(id: id, ref: ref, sourceFolder: sourceFolder)
            } else if source.hasPrefix("local:") {
                let folder = URL(fileURLWithPath: String(source.dropFirst(6)))
                settings = SkillPackSettings(id: "local:" + UUID().uuidString, alias: folder.deletingPathExtension().lastPathComponent)
            }
        }
        var plan = planAdd(skills, harnesses: project == nil ? harnesses : [], source: source,
                           ref: ref, commit: commit, origins: origins, pack: settings)
        plan.preview = summary + plan.preview
        plan.steps = checks + plan.steps
        if skills.count > 1 { plan.batch = UUID().uuidString }
        if skills.count > 4 { plan.title = L("安裝 \(skills.count) 個") }
        guard plan.blocker == nil, let project else { return plan }
        guard let lock = plan.resultingLock else { plan.blocker = FoundSkill.changed.localizedDescription; return plan }
        let sources = Dictionary(uniqueKeysWithValues: skills.map { ($0.name, $0.path) })
        let changes = skills.flatMap { skill in
            harnesses.map { ToggleChange(name: skill.name, harness: $0, on: true) }
        }
        let deployment = planProjectToggle(changes, project: project, excludeFromGit: excludeFromGit,
                                           base: lock, plannedSources: sources)
        if let reason = deployment.blocker { plan.blocker = reason; return plan }
        plan.steps = plan.recordedSteps
        plan.preview += deployment.preview
        plan.steps += deployment.recordedSteps
        if plan.batch == nil { plan.batch = UUID().uuidString }
        return plan
    }
}

extension Plan {
    var resultingLock: Lockfile? {
        for case .patchLock(_, let lock, nil) in steps.reversed() { return lock }
        return nil
    }

    var recordedSteps: [Step] {
        steps.map { step in
            if case .commit(let title) = step { return .commitAs(title: title, op: op) }
            return step
        }
    }
}
