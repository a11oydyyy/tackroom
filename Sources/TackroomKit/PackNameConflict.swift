import Foundation

public enum PackMemberChoice: Sendable { case keep, separate }

/// 決定綁定原始檔案、現有副本和建議名稱。重新掃描後有出入就必須重選。
public struct PackNameConflict: Identifiable, Hashable, Sendable {
    public let skill: FoundSkill
    public let alternate: String
    public let paths: [String]
    public let managed: LockEntry?
    public var id: String { skill.name }
}

struct PendingPackChoices: Error {
    let name: String
    let conflicts: [PackNameConflict]
}

extension Operations {
    private func additionsForReview(_ check: PackCheck, lock: Lockfile)
        -> [(row: InstallReview.Member, conflict: PackNameConflict?)] {
        guard !check.added.isEmpty, let entry = check.entries.values.first else { return [] }
        let placements = Inventory.scan(adapters: adapters).flatMap(\.placements)
        var paths: [String: Set<String>] = [:]
        for placement in placements {
            let copy = placement.copy
            for name in [copy.name, placement.loadName] {
                paths[name.lowercased(), default: []].insert(copy.resolvedPath ?? copy.entryPath)
            }
        }
        let review = InstallReview(check.added, source: entry.source, ref: entry.ref,
                                   sourceFolder: check.pack.settings.sourceFolder, lock: lock,
                                   localNames: Set(paths.keys))
        return review.members.map { row in
            guard row.separate, let existing = row.existing else { return (row, nil) }
            var copies = paths[existing.lowercased()] ?? []
            let managed = lock.skills[existing]
            if let managed {
                let location = store.location(of: existing, entry: managed)
                copies.insert(Paths.realpath(location) ?? location)
            }
            return (row, PackNameConflict(skill: row.skill, alternate: row.name, paths: copies.sorted(),
                                          managed: managed))
        }
    }

    func resolveAdditions(_ check: PackCheck, lock: Lockfile, choices: [PackNameConflict: PackMemberChoice],
                          skipped: inout [String: String], plan: inout Plan) throws -> [FoundSkill] {
        let rows = additionsForReview(check, lock: lock)
        let conflicts = rows.compactMap(\.conflict)
        if let pending = conflicts.first(where: { choices[$0] == nil }) {
            throw PendingPackChoices(name: pending.skill.name, conflicts: conflicts)
        }
        guard choices.count == conflicts.count, rows.count == check.added.count,
              !rows.contains(where: { $0.row.reuse }) else { throw FoundSkill.changed }
        var result: [FoundSkill] = []
        for (row, conflict) in rows {
            try row.skill.validateReview()
            if let conflict {
                if choices[conflict] == .keep {
                    skipped[row.skill.name] = row.skill.pathInSource ?? ""
                    plan.preview.append(.init(kind: .keep, text: L("保留 \(row.skill.name)，往後略過此成員")))
                    continue
                }
                guard let fingerprint = row.skill.fingerprint else { throw FoundSkill.changed }
                plan.steps.append(.verifyUpdateSource(path: row.skill.path, fingerprint: fingerprint))
            }
            result.append(try row.prepared(in: memberParent))
        }
        return result
    }

    /// 先重播本次各成員的變更，避免最後寫入的設定覆蓋新版本或專案範圍。
    func rememberSkipped(_ skipped: [String: String], pack: SkillPack, original: Lockfile, plan: inout Plan) throws {
        var base = original
        for case .patchLock(let before, let after, nil) in plan.steps {
            try applyPatch(base: before, new: after, to: &base, replay: false)
        }
        guard let current = SkillPack.indexed(in: base).values.first(where: { $0.id == pack.id }) else {
            throw FoundSkill.changed
        }
        var next = base
        let saved = (pack.settings.skippedMembers ?? [:]).merging(skipped) { _, new in new }
        for name in current.members {
            var settings = base.skills[name]?.pack ?? pack.settings
            settings.skippedMembers = saved
            next.skills[name]?.pack = settings
        }
        plan.steps += [.patchLock(base: base, new: next), .commitAs(title: plan.title, op: plan.op)]
    }
}
