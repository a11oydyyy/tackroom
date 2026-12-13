import Foundation
import TackroomKit

enum RefreshScope {
    case full(forceUsage: Bool)
    case switches(Set<ToggleChange>)

    func merging(_ other: Self) -> Self {
        switch (self, other) {
        case (.switches(let a), .switches(let b)): .switches(a.union(b))
        case (.full(let a), .full(let b)): .full(forceUsage: a || b)
        case (.full, _): self
        case (_, .full): other
        }
    }
}

extension AppModel {
    func refreshSwitches(_ changes: Set<ToggleChange>) async {
        let ops = operations, global = globalResults, scans = projectScans
        let projects = self.projects + [installSpotlightProject].compactMap { $0 }
        let (updated, perProject, lock, entries, batches) = await detachedInHome(priority: .userInitiated) {
            let refresh = GlobalSwitchRefresh(harnesses: Set(changes.map(\.harness)), adapters: ops.adapters, previous: global)
            var perProject = scans
            for project in projects {
                guard let scan = scans[project.id] else { continue }
                perProject[project.id]?.results = refresh.applying(to: scan.results, in: project)
            }
            let entries = Activity.load(store: ops.store)
            return (refresh.applying(to: global), perProject, ops.store.readLock(), entries,
                    Activity.undoableBatches(in: entries, store: ops.store))
        }.value
        dateCache = [:]
        realpathCache = [:]
        scriptCache = [:]
        self.lock = lock
        globalResults = updated
        projectScans = perProject.filter { projectScans[$0.key] != nil }
        activity = entries
        undoableActivityBatches = batches
        recomputeUnused()
    }
}
