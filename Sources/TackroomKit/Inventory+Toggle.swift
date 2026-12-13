import Foundation

public struct GlobalSwitchRefresh: Sendable {
    private let replacements: [String: HarnessResult]

    private static func targetChanged(_ placement: Placement) -> Bool {
        let copy = placement.copy
        return copy.isSymlink && Paths.realpath(copy.entryPath) != copy.resolvedPath
    }

    public init(harnesses: Set<String>, adapters: [HarnessAdapter], previous: [HarnessResult]) {
        func physical(_ path: String) -> String {
            let expanded = Paths.expand(path)
            return Paths.realpath(expanded) ?? expanded
        }
        var folders = Set(adapters.filter { harnesses.contains($0.id) }.compactMap(\.writeDir).map(physical))
        if harnesses.contains(SharedSkills.id) { folders.insert(physical(SharedSkills.folder)) }
        let cached = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        let readers = adapters.filter { agent in
            harnesses.contains(agent.id) || agent.globalRoots.contains { root in
                let path = physical(root.path)
                return folders.contains { path == $0 || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }
            } || cached[agent.id]?.placements.contains(where: Self.targetChanged) == true
        }
        replacements = Dictionary(uniqueKeysWithValues: Inventory.scan(adapters: readers).map { ($0.id, $0) })
    }

    public func applying(to previous: [HarnessResult], in project: Project? = nil) -> [HarnessResult] {
        previous.map { result in
            if let project, result.placements.contains(where: { $0.scope == .project && Self.targetChanged($0) }) {
                return Inventory.scan(project: project, adapters: [result.adapter]).1[0]
            }
            guard var fresh = replacements[result.id] else { return result }
            guard let project else { return fresh }
            let local = result.roots.filter { $0.root.scope == .project }
            guard !local.isEmpty else { return fresh }
            if result.roots.contains(where: { $0.sameFolderAs != nil }) {
                return Inventory.scan(project: project, adapters: [result.adapter]).1[0]
            }
            fresh.roots = (fresh.roots + local).sorted { $0.root.rank < $1.root.rank }
            let placements = (fresh.placements + result.placements.filter { $0.scope == .project })
                .sorted { $0.root.rank < $1.root.rank }
            fresh.placements = Inventory.afterRemoving([], from: placements, adapter: result.adapter)
            return fresh
        }
    }
}
