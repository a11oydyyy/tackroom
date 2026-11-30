import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct InstallRoutingTests {
    @Test func gitSubprojectSharesOnlyTheDSHCopyAndUndoUsesTheReceipt() throws {
        let t = try OpsBox(withDSH: true)
        let fm = FileManager.default
        try fm.createDirectory(atPath: t.box.path("repo/.git"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: t.box.path("repo/team/sub"), withIntermediateDirectories: true)
        let project = Project(name: "Sub", path: t.box.path("repo/team/sub"))
        let found = SkillFinder.find(in: try t.box.skill("src", "test"))
        let add = t.ops.planProjectAdd(found, project: project, harnesses: ["codex", "deepseek"], source: "fixture")
        try t.ops.execute(add)
        let dsh = t.box.path("repo/.dsh/skills/test")
        let codex = t.box.path("repo/team/sub/.agents/skills/test")
        #expect(fm.fileExists(atPath: dsh) && fm.fileExists(atPath: codex))
        #expect(t.ops.store.readProjectLock(project).skills["test"]?.projectGitRoot == "../..")
        #expect(!add.preview.contains { $0.text.contains("DeepSeek Harness 也會讀到") })
        try t.ops.execute(t.ops.planProjectRemove("test", project: project))
        #expect(!fm.fileExists(atPath: dsh) && !fm.fileExists(atPath: codex))
        let removal = try #require(Activity.load(store: t.ops.store).first)
        let restore = t.ops.planUndo(removal)
        try fm.createDirectory(atPath: dsh, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try t.ops.execute(restore) }
        #expect(!fm.fileExists(atPath: codex))
        try fm.removeItem(atPath: dsh)
        try t.ops.execute(t.ops.planUndo(removal))
        #expect(fm.fileExists(atPath: dsh) && fm.fileExists(atPath: codex))

        // 舊版收據沒有 Git 根目錄，移除時只可碰到原本裝在子目錄的副本。
        var legacy = t.ops.store.readProjectLock(project)
        legacy.skills["test"]?.projectGitRoot = nil
        legacy.skills["test"]?.projectIdentity = nil
        legacy.skills["test"]?.projectGitIdentity = nil
        legacy.skills["test"]?.projectGitDirectory = nil
        legacy.skills["test"]?.projectCopyPaths = nil
        try t.ops.projectLockText(legacy, project).write(to: t.ops.store.projectLockURL(project), atomically: true, encoding: .utf8)
        let old = try t.box.skill("repo/team/sub/.dsh/skills", "test")
        try t.ops.execute(t.ops.planProjectRemove("test", project: project))
        #expect(fm.fileExists(atPath: dsh) && !fm.fileExists(atPath: old))
    }

    @Test func readOnlyTargetsBlockTheWholeProposalAndAnOutdatedPreview() throws {
        var readOnly = DefaultAdapters.copilot
        readOnly.markers = []
        let t = try OpsBox(extra: [readOnly])
        let found = SkillFinder.find(in: try t.box.skill("src", "one"))
        let project = Project(name: "p", path: t.box.path("project"))
        for dest in [nil, project] {
            for ids in [[], ["copilot"], ["claude-code", "copilot"]] as [[String]] {
                let proposal = Proposal(agent: "qa", kind: .install(source: "s", skills: [], agents: ids, projectPath: dest?.path), reason: "test")
                let plan = t.ops.plan(for: proposal, groups: [], found: found, project: dest)
                #expect(plan.blocker != nil && plan.steps.isEmpty)
                #expect(throws: (any Error).self) { try t.ops.execute(plan) }
            }
        }
        let stale = t.ops.planAdd(found, harnesses: ["codex"], source: "s")
        var changed = t.ops
        changed.adapters.removeAll { $0.id == "codex" }
        #expect(throws: (any Error).self) { try changed.execute(stale) }
        #expect(!changed.store.exists)
    }

    @Test func nestedOpenCodeSkillKeepsItsRelativeEntry() throws {
        let t = try OpsBox(extra: [DefaultAdapters.opencode])
        let nested = try t.box.skill(".config/opencode/skills/vendor/bundle", "nested")
        try t.box.link(".config/opencode/skills/vendor/loop", to: t.box.path(".config/opencode/skills"))
        try t.box.skill(".claude/skills/vendor", "shared-nested")
        #expect(t.group("shared-nested")?.activeHarnessIDs == ["opencode"])
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("nested"))))
        #expect(t.ops.store.readLock().skills["nested"]?.entryFolders == ["opencode": ["vendor/bundle/nested"]])
        let take = try #require(Activity.load(store: t.ops.store).first)
        try t.ops.execute(t.ops.planToggle("nested", harness: "opencode", on: false))
        #expect(t.group("nested") == nil)
        try t.ops.execute(t.ops.planToggle("nested", harness: "opencode", on: true))
        #expect(t.group("nested")?.placements.map(\.copy.entryPath) == [nested])
        try t.ops.execute(t.ops.planUndo(take))
        #expect(!t.isLink(".config/opencode/skills/vendor/bundle/nested"))
        #expect(t.group("nested")?.placements.map(\.copy.entryPath) == [nested])
    }
}
