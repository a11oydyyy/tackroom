import Foundation

extension LockEntry {
    /// Namespaced manifests have a distinct installed hash, even without local edits.
    public func pluginChanged(_ placement: Placement) -> Bool {
        source == placement.plugin?.id && (pluginSourceHash ?? upstreamHash ?? contentHash) != placement.copy.contentHash
    }
}

public extension Operations {
    /// Reuse the normal install preview, staging, verification, history and undo.
    /// The stored copy and each new agent link are independent of the plugin cache.
    func planPluginCopy(_ placement: Placement, harnesses: [String]) -> Plan {
        guard let plugin = placement.plugin, let skill = pluginSource(placement, plugin: plugin) else {
            return changedPlugin(placement)
        }
        let occupied = Inventory.scan(adapters: adapters, forReading: true).flatMap(\.placements).filter { !$0.isHarnessOwned }
        let review = InstallReview([skill], source: plugin.id, lock: store.readLock(), localNames: Set(occupied.map(\.declaredName)))
        var plan = planReviewedInstall(review, choosing: [skill.id], harnesses: harnesses, commit: plugin.version)
        plan.preview.insert(.init(kind: .keep, text: L("保留外掛 \(plugin.name) 的原始檔案")), at: 0)
        if harnesses.contains(placement.harnessID), placement.harnessID != DefaultAdapters.claudeCode.id,
           review.members.first?.separate == false {
            plan.preview.append(.init(kind: .warning, text: L("此 agent 已有外掛提供的同名 skill，可能重複載入。")))
        }
        return plan
    }

    /// A derived skill can follow a new plugin release by explicit review. Reuse
    /// normal update checks and the three-way merge for any agent variants.
    func planRefreshPluginCopy(_ placement: Placement) -> Plan {
        let lock = store.readLock()
        guard let plugin = placement.plugin, let original = pluginSource(placement, plugin: plugin),
              let row = InstallReview([original], source: plugin.id, lock: lock).members.first, row.reuse,
              let entry = lock.skills[row.name], entry.source == plugin.id,
              let skill = try? row.prepared(in: memberParent), let fingerprint = skill.fingerprint else { return changedPlugin(placement) }
        let old = store.skillDir(skill.name).path
        guard let before = try? Scanner.removalFingerprint(at: old) else { return changedPlugin(placement) }
        let hash = Scanner.hashFolder(old).0
        let update = UpdateCandidate(name: skill.name, fromCommit: entry.commit,
                                     toCommit: plugin.version ?? String(skill.contentHash.suffix(12)),
                                     newPath: skill.path, oldPath: old, newHash: fingerprint,
                                     upstreamReceiptHash: skill.contentHash, localHash: hash, reviewedLocal: before,
                                     local: hash == entry.contentHash ? .none : .edited(whitespaceOnly: false))
        var plan = planApplyUpdate(update, listFiles: true, pluginHash: original.contentHash)
        if skill.path != original.path, let expected = original.fingerprint {
            plan.steps.insert(.verifyUpdateSource(path: original.path, fingerprint: expected), at: 0)
        }
        for case .patchLock(let base, _, nil) in plan.steps where base.skills[skill.name] != entry {
            return changedPlugin(placement)
        }
        return plan
    }

    private func pluginSource(_ placement: Placement, plugin: SkillPlugin) -> FoundSkill? {
        guard let path = placement.copy.resolvedPath,
              let directory = Paths.realpath(plugin.directory), path.hasPrefix(directory + "/"),
              Paths.realpath(placement.copy.entryPath) == path,
              let skill = SkillFinder.find(in: path).first, skill.path == path, skill.name == placement.declaredName,
              skill.contentHash == placement.copy.contentHash,
              (try? skill.validateReview()) != nil else { return nil }
        return skill
    }

    private func changedPlugin(_ placement: Placement) -> Plan {
        Plan(title: L("建立獨立副本"), op: .add(name: placement.declaredName), actor: actor,
             preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
    }
}
