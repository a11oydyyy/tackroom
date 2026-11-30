import Foundation
import Testing
@testable import TackroomKit
@testable import TackroomApp

struct ProposalBatchSelectionTests {
    @Test func retryingAnUpdateKeepsAnExcludedRemovalRejectedOnApproval() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tackroom-card-" + UUID().uuidString)
        let upstream = home.appendingPathComponent("upstream")
        let local = home.appendingPathComponent("local")
        defer { try? fm.removeItem(at: home) }

        func writeSkill(_ name: String, version: String, in root: URL) throws {
            let folder = root.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: \(version)\n---\n".write(
                to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        try writeSkill("keep", version: "v1", in: local)
        try writeSkill("update", version: "v1", in: upstream)
        let git = Git(directory: upstream)
        try git.run(["init", "-q", "-b", "main"])
        func commit(_ version: String) throws {
            try git.run(["add", "-A"])
            try git.run(["commit", "-q", "-m", version])
        }
        try commit("v1")
        let store = Store(root: home.appendingPathComponent(".tackroom/store"))
        let ops = Operations(store: store, adapters: [], home: home, trash: { try FileManager.default.removeItem(at: $0) })
        let source = "file://" + upstream.path
        let checker = UpdateChecker(store: store, home: home)
        try ops.execute(ops.planAdd(SkillFinder.find(in: local.path), harnesses: [], source: "local"))
        try ops.execute(ops.planAdd(SkillFinder.find(in: upstream.path), harnesses: [], source: "git:" + source,
                                   commit: checker.head(upstream)))
        try writeSkill("update", version: "v2", in: upstream)
        try commit("v2")
        let update = try #require(checker.run().updates.first)
        let queue = ProposalQueue(dir: home.appendingPathComponent(".tackroom/proposals"))
        let items = try queue.submitBatch([
            Proposal(agent: "qa", kind: .remove(name: "keep"), reason: "review"),
            Proposal(agent: "qa", kind: .update(name: "update", version: update.newHash), reason: "review"),
        ], operations: ops)
        let cache = checker.cacheDir(for: source, ref: nil)
        let hidden = home.appendingPathComponent("temporarily-hidden-cache")
        try fm.moveItem(at: cache, to: hidden)

        var selection = ProposalBatchSelection()
        selection.keepItems(items)
        var plans = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ops.plan(for: $0, groups: [])) })
        #expect(plans[items[1].id]?.retryableBlocker == true)
        #expect(selection.isChecked(items[0].id, plan: plans[items[0].id]))
        selection.setChecked(false, for: items[0].id)

        try fm.moveItem(at: hidden, to: cache)
        selection.keepItems(items)
        plans = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ops.plan(for: $0, groups: [])) })
        let selected = selection.selectedPlans(plans)
        #expect(Set(selected.keys) == [items[1].id])
        try await queue.approveBatch(items, selected: selected, operations: ops) { ops.plan(for: $0, groups: []) }
        #expect(queue.get(items[0].id)?.status == .rejected)
        #expect(queue.get(items[1].id)?.status == .approved)
        #expect(fm.fileExists(atPath: store.skillDir("keep").path))
    }
}
