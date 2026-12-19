import Foundation
import Darwin

extension Operations {
    // MARK: Add

    public func installTargetProblem(_ ids: [String], inProject: Bool) -> String? {
        guard !ids.isEmpty else { return L("至少選一個 agent。") }
        for id in ids {
            guard let agent = globalTargets.first(where: { $0.id == id }) else { return L("找不到可用的 agent：\(id)") }
            if (inProject ? agent.projectWriteDir : agent.writeDir) == nil {
                return L("無法安裝到 \(agent.name)：這個範圍沒有可寫入的技能資料夾。")
            }
        }
        return nil
    }

    /// Installs skills from a folder (already unpacked) into the store and
    /// turns them on for the chosen agents.
    /// `origins`: where each skill (by its folder here) came from, when they
    /// come from several places at once (a skill list from a friend).
    public func planAdd(_ found: [FoundSkill], harnesses: [String], source: String,
                        ref: String? = nil, commit: String? = nil, origins: [String: SkillOrigin] = [:],
                        pack: SkillPackSettings? = nil) -> Plan {
        // 空陣列可明確表示只存入全域保管區；提案另要求至少一個有效目標。
        if !harnesses.isEmpty, let problem = installTargetProblem(harnesses, inProject: false) {
            return Plan(title: L("安裝"), op: .add(name: found.first?.name ?? ""), actor: actor,
                        preview: [], steps: [], blocker: problem)
        }
        let original = store.readLock()
        var lock = original
        var preview: [PreviewLine] = []
        var steps: [Step] = []
        var blocker: String?
        let several = found.count > 1
        var fingerprints: [String: String] = [:]
        var targets = Set<String>()
        for skill in found {
            do { try skill.validateReview() } catch { blocker = error.localizedDescription; break }
            if !SkillName.isSafe(skill.name) { blocker = L("「\(skill.name)」") + SkillName.problem; break }
            let target = store.skillDir(skill.name).path
            guard targets.insert(Self.clashKey(target)).inserted else {
                blocker = L("技能包中有重複或無效的名稱，請檢查來源。")
                break
            }
            if lock.skills[skill.name] != nil {
                blocker = L("「\(skill.name)」已經由 Tackroom 管理。")
                break
            }
            fingerprints[target] = skill.fingerprint
            steps.append(.copyDir(from: skill.path, to: target))
            preview.append(PreviewLine(kind: .add, text: L("加入 Tackroom：\(skill.name)"), installDetail: .skill))
            for id in harnesses {
                guard let adapter = globalTargets.first(where: { $0.id == id }), let link = linkPath(adapter, skill.name) else { continue }
                if FileManager.default.fileExists(atPath: link) || isSymlink(link) {
                    blocker = L("\(adapter.name) 已經有一個叫「\(skill.name)」的 skill：\(short(link))")
                    break
                }
                steps.append(.link(at: link, to: target))
                preview.append(PreviewLine(kind: .add, text: L("\(adapter.name)：新增捷徑 \(short(link))"), installDetail: .shortcut(adapter.name)))
            }
            let hash = skill.contentHash
            let origin = origins[skill.path]
            var entry = LockEntry(source: origin?.source ?? source, path: skill.pathInSource, ref: ref, commit: origin?.commit ?? commit,
                                  contentHash: hash, harnesses: harnesses)
            entry.installationID = UUID().uuidString
            entry.upstreamName = skill.upstreamName
            entry.pack = pack
            if pack?.policy == .pinned { entry.pinned = true }
            // Installed straight from its upstream: that version is the base for updates.
            if entry.remoteURL != nil { entry.upstreamHash = hash }
            if entry.source.hasPrefix("plugin:") {
                entry.pluginSourceHash = skill.originalHash ?? hash
                entry.upstreamHash = hash
            }
            let previous = lock
            lock.skills[skill.name] = entry
            if skill.hasScripts {
                preview.append(PreviewLine(kind: .warning, text: L("\(skill.name) 含有可以執行的程式")))
            }
            // Several at once: each skill gets its own entry in 紀錄, so each can be put back.
            if several {
                steps.append(.patchLock(base: previous, new: lock))
                steps.append(.commitAs(title: L("安裝 \(skill.name)"), op: .add(name: skill.name)))
            }
        }
        let readers = Set(writable.filter { harnesses.contains($0.id) }.flatMap { sharedReaders(of: $0, besides: harnesses) })
        if !found.isEmpty && !readers.isEmpty {
            preview.append(PreviewLine(kind: .warning, text: L("\(readers.sorted().joined(separator: L("、"))) 也會讀取此份")))
        }
        let names = found.map(\.name).joined(separator: L("、"))
        let title = L("安裝 \(names)")
        if !several {
            steps.append(.patchLock(base: original, new: lock))
            steps.append(.commit(title))
        }
        var plan = Plan(title: title, op: .add(name: found.first?.name ?? ""), actor: actor,
                    preview: preview, steps: steps, blocker: found.isEmpty ? L("沒有找到 skill（需要含有 SKILL.md 的資料夾）。") : blocker)
        plan.installFingerprints = fingerprints
        return plan
    }
}
