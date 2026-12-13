import Foundation

/// Something about a skill the user may want to look at.
public enum SkillIssue: Sendable, Hashable {
    case brokenLink(entry: String)
    /// The same agent loads two or more copies with this name (Codex).
    case duplicate(harnessID: String)
    /// Agents load copies with different contents.
    case versionsDiffer
    /// The instruction file has a problem; some agents may skip it.
    case problem(String)
    /// A managed skill's files changed outside Tackroom.
    case drifted
    /// On, but not used in the last 30 days (agents with conversation logs only).
    case unused

    public var needsAttention: Bool { true }
}

/// One row of the Skill overview: every copy of one skill name, across agents.
public struct SkillGroup: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var description: String
    public var placements: [Placement]
    public var issues: [SkillIssue]
    /// Read-only peers can include a plugin displayed in a different row.
    /// Keep them separate from placements used to plan changes.
    public internal(set) var duplicateLoads: [DuplicateLoad] = []
    /// The copy kept in Tackroom's store, for a managed skill no agent has
    /// turned on right now (so it stays listed and can be turned back on).
    public var projectOwner: ProjectReceipts.Owner?
    public var managementEntry: LockEntry?
    public var stored: SkillCopy?

    public init(name: String, description: String, placements: [Placement], issues: [SkillIssue], stored: SkillCopy? = nil) {
        self.name = name
        self.description = description
        self.placements = placements
        self.issues = issues
        self.stored = stored
    }

    /// Managed, kept in the store, and on for no agent.
    public var isOffEverywhere: Bool { placements.isEmpty && stored != nil }

    /// Agents that actually load some copy of this skill.
    public var activeHarnessIDs: [String] {
        var seen: [String] = []
        for p in placements where (p.state.isActive || p.state == .runtimeCandidate) && !seen.contains(p.harnessID) { seen.append(p.harnessID) }
        return seen
    }
    public var isHarnessOwned: Bool { !placements.isEmpty && placements.allSatisfy(\.isHarnessOwned) }
    public var needsAttention: Bool { !issues.isEmpty }
    public var hasProjectCopy: Bool { placements.contains { $0.scope == .project } }

    public struct ComparedCopy: Sendable {
        public let copy: SkillCopy
        public let harnessIDs: Set<String>
    }

    fileprivate var variantBaseHashes: [String: String] = [:]

    /// The same active copies that caused the warning, in display order.
    public var differingPair: (left: ComparedCopy, right: ComparedCopy)? {
        guard issues.contains(.versionsDiffer) else { return nil }
        return versionPair(in: placements, variants: variantBaseHashes)
    }

    /// Distinct copies on disk (one folder may be seen by several agents).
    public var distinctCopies: [SkillCopy] {
        var seen: Set<String> = []
        var result: [SkillCopy] = []
        let flat = flatDocuments(in: placements)
        for p in placements {
            let copy = underlyingCopy(p.copy, flat: flat)
            let key = copy.resolvedPath ?? copy.entryPath
            if seen.insert(key).inserted { result.append(copy) }
        }
        if result.isEmpty, let stored { result.append(stored) }
        return result
    }
}

// 單檔與只含一個 SKILL.md 捷徑的資料夾入口可指向同一份文件。
private func flatDocuments(in placements: [Placement]) -> [String: SkillCopy] {
    var files: [String: SkillCopy] = [:]
    for p in placements where p.copy.isFlatFile {
        if let file = p.copy.resolvedPath { files[file] = p.copy }
    }
    return files
}

private func underlyingCopy(_ copy: SkillCopy, flat: [String: SkillCopy]) -> SkillCopy {
    guard !flat.isEmpty, !copy.isFlatFile, copy.fileCount == 1,
          let file = copy.skillFile, let resolved = Paths.realpath(file) else { return copy }
    return flat[resolved] ?? copy
}

// Compare global copies first, then each project with the global copies.
// A shadowed entry must never become a proposed replacement or a column label.
private func versionPair(in placements: [Placement], variants: [String: String]) -> (SkillGroup.ComparedCopy, SkillGroup.ComparedCopy)? {
    let active = placements.filter { $0.state.isActive && !$0.isHarnessOwned }
    guard active.count > 1 else { return nil }
    let flat = flatDocuments(in: placements)
    func pair(_ candidates: [Placement]) -> (SkillGroup.ComparedCopy, SkillGroup.ComparedCopy)? {
        guard candidates.count > 1 else { return nil }
        let copies = candidates.compactMap { p -> (copy: SkillCopy, id: String, base: String?)? in
            let copy = underlyingCopy(p.copy, flat: flat)
            guard copy.contentHash != nil, copy.resolvedPath != nil, !copy.isBrokenLink else { return nil }
            return (copy, p.harnessID, variants[p.id])
        }
        // Prefer comparing the generic copy itself when it is loaded.
        let ordered = variants.isEmpty ? copies : copies.filter { $0.base == nil } + copies.filter { $0.base != nil }
        guard let a = ordered.first, let b = ordered.first(where: {
            ($0.base ?? $0.copy.contentHash) != (a.base ?? a.copy.contentHash) && $0.copy.contentHash != a.copy.contentHash
        }) else { return nil }
        func side(_ copy: SkillCopy) -> SkillGroup.ComparedCopy {
            let ids = copies.compactMap { $0.copy.contentHash == copy.contentHash ? $0.id : nil }
            return .init(copy: copy, harnessIDs: Set(ids))
        }
        return (side(a.copy), side(b.copy))
    }
    let globals = active.filter { $0.projectID == nil }
    if let conflict = pair(globals) { return conflict }
    guard globals.count != active.count else { return nil }
    var projects: [UUID: [Placement]] = [:]
    for p in active {
        if let id = p.projectID { projects[id, default: []].append(p) }
    }
    // Prefer the first project in scan order, independent of dictionary iteration.
    for p in active {
        guard let id = p.projectID, let local = projects.removeValue(forKey: id) else { continue }
        if let conflict = pair(globals + local) { return conflict }
    }
    return nil
}

public enum Overview {
    public static func groups(from results: [HarnessResult], lock: Lockfile? = nil, store: Store? = nil) -> [SkillGroup] {
        groups(placements: results.flatMap(\.placements), harnessOrder: results.map(\.adapter.id), lock: lock, store: store)
    }

    /// Groups placements by skill name. Placements may come from several scans
    /// (the global scan plus one per project).
    public static func groups(placements all: [Placement], harnessOrder: [String],
                              lock: Lockfile? = nil, store: Store? = nil) -> [SkillGroup] {
        let byName = Dictionary(grouping: all, by: { $0.copy.name })
        let duplicateNames = Set(all.lazy.filter { $0.state == .loadedDuplicate }.map(\.loadName))
        let peers = Dictionary(grouping: all.filter { $0.state.isActive && duplicateNames.contains($0.loadName) },
                               by: \.loadName)
        return byName.map { name, placements in
            let sorted = placements.sorted { a, b in
                let ai = harnessOrder.firstIndex(of: a.harnessID) ?? 0
                let bi = harnessOrder.firstIndex(of: b.harnessID) ?? 0
                return ai != bi ? ai < bi : a.root.rank < b.root.rank
            }
            var issues: [SkillIssue] = []
            var brokenSeen: Set<String> = []
            for p in sorted where p.copy.isBrokenLink && brokenSeen.insert(p.copy.entryPath).inserted {
                issues.append(.brokenLink(entry: p.copy.entryPath))
            }
            var duplicates: [DuplicateLoad] = []
            for h in Set(sorted.filter { $0.state == .loadedDuplicate }.map(\.harnessID)).sorted() {
                issues.append(.duplicate(harnessID: h))
                if let anchor = sorted.first(where: { $0.harnessID == h && $0.state == .loadedDuplicate }),
                   let load = DuplicateLoad(anchor: anchor, candidates: peers[anchor.loadName] ?? []) {
                    duplicates.append(load)
                }
            }
            // Compare intentional adaptations as their base, while keeping
            // the actual loaded files and agents for the comparison columns.
            var variants: [String: String] = [:]
            if let entry = lock?.skills[name], entry.variants?.isEmpty == false, let store {
                for p in sorted where p.state.isActive && !p.isHarnessOwned && store.isVariant(p, entry: entry) {
                    variants[p.id] = entry.contentHash
                }
            }
            if versionPair(in: sorted, variants: variants) != nil { issues.append(.versionsDiffer) }
            if let problem = sorted.first(where: { $0.copy.problem != nil && !$0.copy.isBrokenLink })?.copy.problem {
                issues.append(.problem(problem))
            }
            let preferred = sorted.filter { $0.state.isActive && $0.scope == .project } + sorted.filter { $0.state.isActive } + sorted
            let description = preferred.first(where: { !$0.copy.description.isEmpty })?.copy.description ?? ""
            var group = SkillGroup(name: name, description: description, placements: sorted, issues: issues)
            group.duplicateLoads = duplicates
            group.variantBaseHashes = variants
            return group
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
