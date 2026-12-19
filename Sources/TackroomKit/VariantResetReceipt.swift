import Foundation

/// 只把指紋寫入紀錄。原始檔和私人適配說明留在本機，按此次操作的 UUID 分開保存。
struct VariantResetReceipt: Codable {
    let harness: String
    let version: String
    let instructions: String?
}

extension PackImportBuilder {
    mutating func stageReset(_ reset: VariantResetReceipt, name: String, restoring: Bool) throws {
        let store = ops.store
        let archive = store.stateDir.appendingPathComponent("variant-resets/\(id.uuidString)")
        let version = store.variantDir(name, harness: reset.harness).path
        let instructions = store.adaptationFile(name, harness: reset.harness).path
        for (key, path, fingerprint) in [("version", version, Optional(reset.version)), ("instructions", instructions, reset.instructions)] {
            try protect(path)
            guard let fingerprint else {
                checks.append(.verifyEntry(path: path, link: nil))
                continue
            }
            let saved = archive.appendingPathComponent(key).path
            try protect(saved)
            let (from, to) = restoring ? (saved, path) : (path, saved)
            guard !ops.isSymlink(from), try Scanner.removalFingerprint(at: from) == fingerprint else { throw FoundSkill.changed }
            try ops.verifyEntry(to, expected: nil)
            checks += [.verifyUpdateSource(path: from, fingerprint: fingerprint), .verifyEntry(path: to, link: nil)]
            let copy = Step.publishUpdate(from: from, to: to, previous: nil, reviewed: fingerprint)
            if restoring {
                writes.append(copy)
                preview.append(.init(kind: .add, text: L("把檔案放回原處：\(ops.short(path))")))
            } else {
                backups.append(copy)
            }
        }
    }
}

extension Operations {
    func restoreVariantReset(_ reset: VariantResetReceipt, name: String, current: LockEntry,
                             prior: LockEntry, lock: Lockfile, builder: inout PackImportBuilder) throws {
        guard SkillName.isSafe(name), let agent = globalTargets.first(where: { $0.id == reset.harness }),
              current.variants?[agent.id] == nil, prior.variants?[agent.id] != nil,
              current.harnesses == prior.harnesses, current.projectDeployments == prior.projectDeployments,
              current.linkedPath == prior.linkedPath else { throw FoundSkill.changed }
        try builder.stageReset(reset, name: name, restoring: true)
        if prior.readaptations?[agent.id] != nil, reset.instructions != nil {
            let file = store.stateDir.appendingPathComponent("variant-resets/\(builder.id.uuidString)/instructions")
            let instructions = try String(contentsOf: file, encoding: .utf8)
            if let assistant = prior.approvedAssistant(name, harness: agent.id, instructions: instructions) {
                builder.preview.append(.init(kind: .warning, text: L("授權每次更新時將合併後的 SKILL.md 和適配說明交給 \(assistant.label) 重新適配。")))
            }
        }
        try retargetVariant(name, agent: agent, old: current, new: prior, lock: lock,
                            checks: &builder.checks, links: &builder.writes, preview: &builder.preview)
        var restored = prior
        try retargetProjectDeployments(name: name, from: current, to: &restored,
                                       steps: &builder.writes, preview: &builder.preview)
    }
}
