import Foundation
import SwiftUI
import TackroomKit

extension AppModel {
    // MARK: 文件（CLAUDE.md、AGENTS.md…）

    /// Instruction files shown on an agent page (the ones it reads by itself)
    /// or a project page (the ones in that project).
    func docs(for item: SidebarItem) -> [AgentDoc] {
        switch item {
        case .agent(let id):
            let all = globalDocs + projects.flatMap { projectDocs[$0.id] ?? [] }
            return all.filter { AgentDocs.readers($0.path).contains(id) }
        case .project(let pid):
            return projectDocs[pid] ?? []
        default:
            return []
        }
    }

    func refreshDocs() {
        let list = projects
        Task {
            let (global, perProject) = await detachedInHome(priority: .utility) { () -> ([AgentDoc], [UUID: [AgentDoc]]) in
                var out: [UUID: [AgentDoc]] = [:]
                for p in list {
                    out[p.id] = p.withAccess { path, access in access == .ok ? AgentDocs.inProject(path, id: p.id) : [] }
                }
                return (AgentDocs.global(), out)
            }.value
            self.globalDocs = global
            self.projectDocs = perProject
        }
    }

    /// Reads a document (inside the project's folder access when needed).
    func readDoc(_ doc: AgentDoc) -> String? {
        if let id = doc.projectID, let p = project(id) {
            return p.withAccess { _, _ in try? String(contentsOfFile: doc.path, encoding: .utf8) }
        }
        return try? String(contentsOfFile: doc.path, encoding: .utf8)
    }

    func saveDoc(_ doc: AgentDoc, text: String, done: @escaping @MainActor (Error?) -> Void) {
        let ops = operations
        let p = doc.projectID.flatMap(project)
        Task {
            let plan = await Task.detached { ops.planEditDoc(path: doc.path, newContents: text, project: p).made(with: ops) }.value
            run(plan) { error in
                if error == nil { self.docDrafts[doc.path] = nil }
                done(error)
            }
        }
    }

    // MARK: 常用與釘選

    var usageCounting: Bool {
        get { access(keyPath: \.usageCounting); return usageCountingEnabled }
        set {
            guard newValue != usageCounting else { return }
            withMutation(keyPath: \.usageCounting) {
                usageCountingEnabled = newValue
                defaults?.set(newValue, forKey: "usageCounting")
            }
            if newValue {
                refreshUsage(force: true)
            } else {
                usageTimer?.cancel()
                usageTimer = nil
                usageWorker?.task.cancel()
                usagePending = nil
                usage = [:]
                usageCounted = []
                usageReadable = []
                usageCompletedAt = nil
                recomputeUnused()
            }
        }
    }

    /// The usage report only establishes a count for names it looked for,
    /// with readable logs for all agents that can load this row.
    func knownUsage(of group: SkillGroup) -> Int? {
        let agents = group.activeHarnessIDs
        guard usageCounting, usageCounted.contains(group.name), !agents.isEmpty,
              agents.allSatisfy(usageReadable.contains) else { return nil }
        return usage[group.name] ?? 0
    }

    func refreshUsage(force: Bool = false) {
        guard usageCounting else { return }
        if usageTimer == nil {
            usageTimer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.refreshUsage()
                }
            }
        }
        // Project skills too, so the overview and tags can be judged.
        var names = Set(globalResults.flatMap(\.placements).map(\.copy.name))
        for scan in projectScans.values { names.formUnion(scan.results.flatMap(\.placements).map(\.copy.name)) }

        requestUsageCount(names, force: force)
    }

    private func requestUsageCount(_ names: Set<String>, force: Bool) {
        if let worker = usageWorker {
            let pendingForce = force || usagePending?.force == true
            usagePending = pendingForce || worker.task.isCancelled || names != worker.names ? (names, pendingForce) : nil
            return
        }
        if !force, names.isSubset(of: usageCounted), let completed = usageCompletedAt,
           completed.duration(to: .now) < .seconds(15 * 60) { return }
        startUsageCount(names)
    }

    private func startUsageCount(_ names: Set<String>) {
        let task = detachedInHome(priority: .background) {
            UsageCounter.report(names: names, cache: UsageCounter.defaultCacheURL, isCancelled: { Task.isCancelled })
        }
        usageWorker = (names, task)
        Task { [weak self] in
            let report = await task.value
            guard let self else { return }
            // Keep the handle until the worker exits, even if it was cancelled.
            usageWorker = nil
            let pending = usagePending
            usagePending = nil
            guard usageCounting else { return }
            if let report, !task.isCancelled {
                usage = report.counts
                usageCounted = names
                usageReadable = report.readable
                usageCompletedAt = .now
                recomputeUnused()
            }
            if let pending { requestUsageCount(pending.names, force: pending.force) }
        }
    }

    func isPinned(_ name: String) -> Bool { pins.contains(name) }

    func setPinned(_ name: String, _ on: Bool) {
        do { try pins.set(name, pinned: on) } catch { errorMessage = error.localizedDescription }
    }
}
