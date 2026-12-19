import Foundation

public enum PackPolicy: String, Codable, Sendable, CaseIterable {
    case manual, automatic, pinned

    public var label: String {
        switch self {
        case .manual: L("手動更新")
        case .automatic: L("自動更新")
        case .pinned: L("固定版本")
        }
    }
}

public struct SkillPackSettings: Codable, Sendable, Hashable {
    public let id: String
    public var alias: String?
    public var policy: PackPolicy
    public let sourceFolder: String?
    /// 略過的上游名稱與相對路徑。不同訂閱或上游移動路徑時重新詢問。
    public internal(set) var skippedMembers: [String: String]?

    public init(id: String, alias: String? = nil, policy: PackPolicy = .manual, sourceFolder: String? = nil) {
        self.id = id
        self.alias = alias
        self.policy = policy
        self.sourceFolder = sourceFolder
    }

    static func subscription(id: String, ref: String?, sourceFolder: String?, alias: String? = nil) -> Self {
        guard let sourceFolder else { return Self(id: ref.map { id + "#" + $0 } ?? id, alias: alias) }
        return Self(id: "\(id)#\(ref ?? "HEAD")/\(sourceFolder)", alias: alias, sourceFolder: sourceFolder)
    }
}

/// Each member carries its subscription so a lock patch and its Git undo travel together.
/// Existing installations from one source are grouped on read, without a migration write.
public struct SkillPack: Identifiable, Sendable, Hashable {
    public var id: String { settings.id }
    public var settings: SkillPackSettings
    public var members: [String]
    public var remote: String?
    public var title: String {
        if let alias = settings.alias { return alias }
        if let folder = settings.sourceFolder?.split(separator: "/").last { return String(folder) }
        if let remote, let url = URL(string: remote), url.isFileURL { return url.lastPathComponent }
        return id.split(separator: ":").last.map(String.init) ?? id
    }

    public static func indexed(in lock: Lockfile) -> [String: SkillPack] {
        var families: [String: [String]] = [:]
        for (name, entry) in lock.skills {
            if let id = entry.pack?.id ?? SkillFamily.key(source: entry.source) {
                families[id, default: []].append(name)
            }
        }
        var result: [String: SkillPack] = [:]
        for (id, names) in families {
            let members = names.sorted()
            let entries = members.compactMap { lock.skills[$0] }
            guard members.count > 1 || entries.first?.pack != nil else { continue }
            let sources = entries.compactMap(\.remoteURL)
            let oneRemote = Set(sources).count == 1 || (id.hasPrefix("github:") && sources.allSatisfy {
                let url = $0.lowercased()
                let canonical = "https://github.com/" + id.dropFirst(7)
                return url == canonical || url == canonical + ".git"
            })
            let remote = oneRemote && sources.count == entries.count && Set(entries.map(\.ref)).count == 1
                && Set(entries.map { $0.pack?.sourceFolder }).count == 1 && !id.hasPrefix("local:") ? sources.first : nil
            var settings = entries.compactMap(\.pack).first ?? SkillPackSettings(id: id)
            if entries.allSatisfy(\.pinned) { settings.policy = .pinned }
            else if entries.contains(where: { $0.pack != settings || $0.pinned }) { settings.policy = .manual }
            let pack = SkillPack(settings: settings, members: members, remote: remote)
            for name in names { result[name] = pack }
        }
        return result
    }
}

extension Operations {
    public func planPackToggle(_ pack: SkillPack, harness: String, on: Bool, project: Project? = nil) -> Plan {
        let original = store.readLock()
        let title = (on ? L("整包開啟") : L("整包關閉")) + " · " + pack.title
        guard let first = pack.members.first, SkillPack.indexed(in: original)[first] == pack else {
            return Plan(title: title, op: .setting(name: pack.title), actor: actor,
                        preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
        }
        let changes = pack.members.compactMap { name -> ToggleChange? in
            guard let entry = original.skills[name], entry.removedUpstreamAt == nil else { return nil }
            let active = project.map { project in
                entry.projectDeployments?.contains { $0.projectID == project.id && $0.harness == harness } == true
            } ?? entry.harnesses.contains(harness)
            return active == on ? nil : ToggleChange(name: name, harness: harness, on: on)
        }
        var plan = project.map { planProjectToggle(changes, project: $0, base: original) }
            ?? planToggleMany(changes, title: title, strict: true, base: original)
        plan.packAuthorization = original.skills.filter { pack.members.contains($0.key) }
        return plan
    }

    public func planPackSettings(_ pack: SkillPack, alias: String? = nil, policy: PackPolicy? = nil,
                                 reconsider name: String? = nil) -> Plan {
        let original = store.readLock()
        let title = L("設定技能包 \(pack.title)")
        var plan = Plan(title: title, op: .setting(name: pack.title), actor: actor, preview: [], steps: [], blocker: nil)
        guard let first = pack.members.first, SkillPack.indexed(in: original)[first] == pack,
              policy != .automatic || pack.remote != nil else {
            plan.blocker = FoundSkill.changed.localizedDescription
            return plan
        }
        var next = original
        var settings = pack.settings
        if let name {
            guard settings.skippedMembers?.removeValue(forKey: name) != nil else {
                plan.blocker = FoundSkill.changed.localizedDescription
                return plan
            }
            if settings.skippedMembers?.isEmpty == true { settings.skippedMembers = nil }
            plan.preview.append(.init(kind: .change, text: L("下次同步時重新檢查 \(name)")))
        }
        if let alias {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.alias = trimmed.isEmpty ? nil : trimmed
            plan.preview.append(.init(kind: .change, text: L("顯示名稱：\(settings.alias ?? pack.id)")))
        }
        if let policy {
            settings.policy = policy
            plan.preview.append(.init(kind: .change, text: policy.label))
            if policy == .automatic {
                plan.preview.append(.init(kind: .warning, text: L("授權 Tackroom 自動安裝更新與新成員，停用上游移除的成員並於 14 天後清理。衝突將留待檢視。")))
            }
        }
        plan.packAuthorization = original.skills.filter { pack.members.contains($0.key) }
        for name in pack.members {
            var member = original.skills[name]?.pack ?? SkillPackSettings(id: pack.id)
            member.alias = settings.alias
            member.skippedMembers = settings.skippedMembers
            if let policy {
                member.policy = policy
                next.skills[name]?.pinned = policy == .pinned
            }
            next.skills[name]?.pack = member
            plan.preview.append(.init(kind: .keep, text: name))
        }
        plan.steps = [.patchLock(base: original, new: next), .commit(title)]
        return plan
    }

    public func planLocalPack(_ groups: [SkillGroup], alias: String) -> Plan {
        let title = L("合併為技能包 \(alias)")
        let settings = SkillPackSettings(id: "local:" + UUID().uuidString, alias: alias.trimmingCharacters(in: .whitespacesAndNewlines))
        var plan = Plan(title: title, op: .setting(name: alias), actor: actor, preview: [], steps: [], blocker: nil)
        var lock = store.readLock()
        guard groups.count >= 2, Set(groups.map(\.name)).count == groups.count,
              !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !groups.contains(where: \.isHarnessOwned) else {
            plan.blocker = L("請選擇至少兩個個人 skill 並輸入技能包名稱。")
            return plan
        }
        let existingPacks = SkillPack.indexed(in: lock)
        if groups.contains(where: { existingPacks[$0.name] != nil }) {
            plan.blocker = L("請選擇尚未加入其他技能包的 skill。")
            return plan
        }
        let unmanaged = groups.filter { lock.skills[$0.name] == nil }
        if !unmanaged.isEmpty {
            let adopt = planAdoptMany(unmanaged)
            // Review every original, including identical copies outside the
            // canonical source. Stage all input before moving the first one.
            do {
                var expected: [String: String] = [:]
                for group in unmanaged {
                    for placement in group.placements where !placement.copy.isSymlink {
                        if let hash = placement.copy.contentHash {
                            expected[placement.copy.entryPath] = hash
                            if let resolved = placement.copy.resolvedPath { expected[resolved] = hash }
                        }
                    }
                }
                var parents = Set<String>()
                var checks: [Step] = []
                func checkParents(_ path: String) throws {
                    let directory = (path as NSString).deletingLastPathComponent
                    let resolved = Paths.resolveAllowingMissing(URL(fileURLWithPath: directory)).path
                    guard Paths.gitRoot(above: directory) == nil, Paths.gitRoot(above: resolved) == nil else {
                        throw TackroomError.conflict(L("無法接管 Git 工作區、巢狀技能或外掛的檔案：\(short(path))"))
                    }
                    for location in [directory, resolved] {
                        var parent = location
                        while parent != "/" && !parent.isEmpty && parents.insert(parent).inserted {
                            checks.append(.verifyEntry(path: parent + "/.git", link: nil))
                            parent = (parent as NSString).deletingLastPathComponent
                        }
                    }
                }
                func reviewed(_ path: String) throws -> String {
                    try rejectGitMetadata(path)
                    try checkParents(path)
                    guard Scanner.hashFolder(path).0 == expected[path],
                          let fingerprint = try Scanner.removalFingerprint(at: path, forInstall: true) else { throw FoundSkill.changed }
                    return fingerprint
                }
                let originals = adopt.steps.compactMap { step -> String? in
                    switch step {
                    case .trash(let path), .trashPath(let path, _): return path
                    default: return nil
                    }
                }
                guard !originals.contains(where: { parent in originals.contains { $0.hasPrefix(parent + "/") } }) else {
                    throw FoundSkill.changed
                }
                var canonical: String?
                for step in adopt.steps {
                    switch step {
                    case .createCopy(let source, let target):
                        let fingerprint = try reviewed(source)
                        canonical = fingerprint
                        plan.steps.append(.publishUpdate(from: source, to: target, previous: nil, reviewed: fingerprint))
                    case .trash(let path):
                        let fingerprint = try reviewed(path)
                        guard fingerprint == canonical else {
                            throw TackroomError.conflict(L("副本內容或權限不同，請先比較：\(short(path))"))
                        }
                        plan.steps += [.verifyNotLink(path), .trashPath(path: path, fingerprint: fingerprint)]
                    case .link(let path, _), .unlinkMatching(let path, _):
                        try checkParents(path)
                        plan.steps.append(step)
                    case .commitAs:
                        canonical = nil
                        plan.steps.append(step)
                    default: plan.steps.append(step)
                    }
                }
                plan.steps.insert(contentsOf: checks, at: 0)
            } catch {
                plan.blocker = error.localizedDescription
                return plan
            }
            plan.preview = adopt.preview
            for case .patchLock(_, let next, nil) in adopt.steps { lock = next }
        }
        var next = lock
        for group in groups {
            guard let entry = lock.skills[group.name], entry.removedUpstreamAt == nil else {
                plan.blocker = L("無法納入 \(group.name)，請先檢查現有副本。")
                return plan
            }
            next.skills[group.name]?.pack = settings
            plan.preview.append(.init(kind: .change, text: L("加入技能包：\(group.name)")))
        }
        plan.steps += [.patchLock(base: lock, new: next), .commit(title)]
        return plan
    }

    public func planKeepLocal(_ name: String) -> Plan {
        let original = store.readLock()
        let title = L("保留為本機 skill：\(name)")
        var next = original
        guard var entry = original.skills[name], entry.removedUpstreamAt != nil else {
            return Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [], blocker: FoundSkill.changed.localizedDescription)
        }
        entry.removedUpstreamAt = nil
        entry.retirementFingerprints = nil
        entry.pack = nil
        entry.source = "adopted"
        entry.path = nil
        entry.upstreamHash = nil
        entry.commit = nil
        entry.ref = nil
        entry.pinned = false
        entry.skipped = []
        next.skills[name] = entry
        return Plan(title: title, op: .setting(name: name), actor: actor, preview: [.init(kind: .keep, text: name)],
                    steps: [.patchLock(base: original, new: next), .commit(title)], blocker: nil)
    }
}
