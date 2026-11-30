import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct ScopedManagementTests {
    @Test func oldInstallCannotRemoveReplacementEvenFromTheSameSource() throws {
        let t = try OpsBox()
        let found = SkillFinder.find(in: try t.box.skill("src", "one"))
        let project = Project(name: "app", path: t.box.path("repo"))
        try FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        for scope in [nil, project] {
            func add() -> Plan {
                if let scope { return t.ops.planProjectAdd(found, project: scope, harnesses: ["codex"], source: "same") }
                return t.ops.planAdd(found, harnesses: ["codex"], source: "same")
            }
            try t.ops.execute(add())
            let first = try #require(Activity.load(store: t.ops.store).first)
            let preview = t.ops.planUndo(first)
            #expect(preview.blocker == nil)
            try t.ops.execute(scope.map { t.ops.planProjectRemove("one", project: $0) } ?? t.ops.planRemove("one"))
            try t.ops.execute(add())
            #expect(t.ops.planUndo(first).blocker != nil)
            #expect(throws: (any Error).self) { try t.ops.execute(preview) }
            let current = try #require(Activity.load(store: t.ops.store).first)
            try t.ops.execute(t.ops.planUndo(current))
        }
    }

    @Test func legacyAdoptionWithoutScopeCannotBeApproved() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "one")
        let group = try #require(t.group("one"))
        let old = try JSONDecoder().decode(Proposal.Kind.self, from: Data(#"{"adopt":{"name":"one"}}"#.utf8))
        let unknown = Proposal(agent: "qa", kind: old, reason: "old")
        #expect(t.ops.plan(for: unknown, groups: [group]).blocker != nil)
        let scoped = Proposal(agent: "qa", kind: .adopt(name: "one"), reason: "new")
        #expect(t.ops.plan(for: scoped, groups: [group]).blocker == nil)
    }

    @Test func parentAndChildRemainIndependentAcrossBatchAndToggles() throws {
        let t = try OpsBox(extra: [DefaultAdapters.opencode])
        try t.box.skill(".config/opencode/skills", "parent")
        try t.box.skill(".config/opencode/skills/parent/examples", "child")
        try t.ops.execute(t.ops.planAdoptMany([try #require(t.group("parent")), try #require(t.group("child"))]))
        let parent = try #require(t.ops.store.readLock().skills["parent"])
        #expect(parent.contentHash == Scanner.hashFolder(t.ops.store.skillDir("parent").path).0)
        try t.ops.execute(t.ops.planToggle("parent", harness: "opencode", on: false))
        #expect(t.group("parent") == nil && t.group("child")?.activeHarnessIDs == ["opencode"])
        try t.ops.execute(t.ops.planToggle("child", harness: "opencode", on: false))
        try t.ops.execute(t.ops.planToggle("parent", harness: "opencode", on: true))
        #expect(t.group("child") == nil && t.group("parent")?.activeHarnessIDs == ["opencode"])
    }

    @Test func previouslyDisabledParentDoesNotHideAnEnabledChildAfterRepair() throws {
        let t = try OpsBox(extra: [DefaultAdapters.opencode])
        let root = ".config/opencode/skills"
        try t.box.skill(root, "parent")
        try t.box.skill(root, "child")
        for name in ["child", "parent"] { try t.ops.execute(t.ops.planAdopt(try #require(t.group(name)))) }
        try t.ops.execute(t.ops.planToggle("parent", harness: "opencode", on: false))
        let child = t.box.path(root + "/child")
        let parent = t.ops.store.skillDir("parent").path
        try FileManager.default.moveItem(atPath: child, toPath: parent + "/child")
        var lock = t.ops.store.readLock()
        lock.skills["parent"]?.contentHash = Scanner.hashFolder(parent).0
        lock.skills["child"]?.entryFolders = ["opencode": ["parent/child"]]
        try t.ops.store.writeLock(lock)
        try t.ops.repairNestedOpenCodeEntries()
        try t.ops.repairNestedOpenCodeEntries()
        #expect(t.group("parent") == nil && t.group("child")?.activeHarnessIDs == ["opencode"])
        #expect(!FileManager.default.fileExists(atPath: parent + "/child"))
        #expect(t.ops.store.readLock().skills["parent"]?.contentHash == Scanner.hashFolder(parent).0)
        try t.ops.execute(t.ops.planToggle("parent", harness: "opencode", on: true))
        #expect(t.group("child")?.placements.count == 1 && t.group("parent")?.placements.count == 1)
    }
}
