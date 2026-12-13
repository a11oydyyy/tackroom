import Foundation

/// Distinct entries read together by one agent. Two shortcuts to the same
/// folder are still two entries, even when the file comparison is empty.
public struct DuplicateLoad: Sendable, Hashable, Identifiable {
    public let id: String
    public let entries: [Placement]
    private let projects: [String: Set<UUID>]

    init?(anchor: Placement, candidates: [Placement]) {
        let eligible = candidates.filter {
            $0.harnessID == anchor.harnessID && $0.loadName == anchor.loadName &&
            ($0.state == .loadedDuplicate || ($0.projectID == nil && $0.state.isActive)) &&
            !$0.copy.isBrokenLink && $0.copy.resolvedPath != nil
        }.sorted { a, b in
            let left = a.copy.name == anchor.copy.name, right = b.copy.name == anchor.copy.name
            if left != right { return left }
            return (a.root.rank, a.copy.entryPath) < (b.root.rank, b.copy.entryPath)
        }
        // An ancestor folder can be scanned from multiple registered subprojects.
        // Keep all memberships even though the picker shows each path just once.
        var membership: [String: Set<UUID>] = [:]
        var paths: [UUID: Set<String>] = [:]
        for item in eligible {
            guard let project = item.projectID else { continue }
            membership[item.id, default: []].insert(project)
            paths[project, default: []].insert(item.copy.entryPath)
        }
        var seen = Set<String>()
        let distinct = eligible.filter { seen.insert($0.copy.entryPath).inserted }
        let hasGlobal = distinct.contains { $0.projectID == nil }
        let entries = distinct.filter { item in
            hasGlobal || membership[item.id]?.contains { (paths[$0]?.count ?? 0) > 1 } == true
        }
        guard entries.count > 1, entries.contains(where: { $0.copy.name == anchor.copy.name }) else { return nil }
        self.id = anchor.harnessID
        self.entries = entries
        self.projects = membership
    }

    /// The overview combines scans. Never compare two unrelated projects.
    public func alternatives(to left: Placement) -> [Placement] {
        entries.filter {
            $0.copy.entryPath != left.copy.entryPath &&
            ($0.projectID == nil || left.projectID == nil ||
                projects[left.id]?.isDisjoint(with: projects[$0.id] ?? []) == false)
        }
    }

    public func pair(left: String? = nil, right: String? = nil) -> (left: Placement, right: Placement) {
        let a = entries.first { $0.id == left } ?? entries[0]
        let others = alternatives(to: a)
        let b = others.first { $0.id == right }
            ?? others.first { $0.copy.contentHash != a.copy.contentHash } ?? others[0]
        return (a, b)
    }
}

extension SkillGroup {
    /// A preview still has to check ownership, dependent links and other agents.
    public func hasDuplicateShortcut(for harness: String) -> Bool {
        duplicateGlobalCopies(for: harness).contains { same in
            same.count > 1 && same.contains { $0.copy.isSymlink }
        }
    }

    func duplicateGlobalCopies(for harness: String) -> [[Placement]] {
        var seen = Set<String>()
        let active = placements.filter {
            $0.harnessID == harness && $0.state.isActive && !$0.isHarnessOwned && $0.scope == .global &&
            seen.insert($0.copy.entryPath).inserted
        }
        return Dictionary(grouping: active) { $0.copy.contentHash ?? $0.copy.entryPath }
            .values.sorted { $0[0].copy.entryPath < $1[0].copy.entryPath }
    }
}
