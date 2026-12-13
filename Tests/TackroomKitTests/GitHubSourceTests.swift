import Foundation
import os
import Testing
@testable import TackroomKit

struct GitHubSourceTests {
    @Test func repositoryFormsPreserveNamesAndStripOnlySuffixes() throws {
        for link in [" acme/tool.git.helper.git \n", "github:acme/tool.git.helper",
                     "https://github.com/acme/tool.git.helper?tab=readme-ov-file#usage",
                     "git@github.com:acme/tool.git.helper.git", "github.com/acme/tool.git.helper/"] {
            let source = try GitHubSource(link)
            #expect(source.repository == "acme/tool.git.helper")
            #expect(source.ref == nil)
            #expect(source.directory.isEmpty)
        }
    }

    @Test func rejectsInvalidOrUnrelatedLinks() {
        for text in ["", "https://github.com/org/", "https://example.com/foo/bar", "acme/tool/issues/1",
                     "acme/tool/tree/-flag", "acme/tool/tree/main/%2e%2e", "acme/tool/tree/main/foo%2fbar",
                     "acme/tool/blob/main/README.md", "acme/.git", "acme/tool/tree/main/.git"] {
            #expect(throws: TackroomError.self) { try GitHubSource(text) }
        }
    }

    @Test func deepLinksLimitDiscoveryAndKeepUpdateReceipts() throws {
        let t = try OpsBox()
        try t.box.skill("repo/path to/nested/skills", "paper")
        try t.box.skill("repo/path to/nested/skills", "another")
        let root = t.box.root.appendingPathComponent("repo")
        for suffix in ["tree/stable/path%20to/nested/skills/paper/",
                       "blob/stable/path%20to/nested/skills/paper/SKILL.md?plain=1#L2"] {
            let location = try GitHubSource("https://github.com/acme/tool/" + suffix)
            #expect(location.ref == "stable")
            let found = try location.skills(in: root)
            #expect(found.map(\.name) == ["paper"])
            #expect(found.first?.pathInSource == "path to/nested/skills/paper")
            let plan = t.ops.planInstallSelection(found, harnesses: [], source: "github:acme/tool",
                                                  commit: "abc", ref: location.ref)
            #expect(plan.blocker == nil)
            #expect(plan.resultingLock?.skills["paper"]?.ref == "stable")
            #expect(plan.resultingLock?.skills["paper"]?.path == "path to/nested/skills/paper")
            #expect(t.ops.store.readLock().skills.isEmpty)
        }
        try t.box.link("repo/link", to: t.box.path("repo/path to/nested/skills"))
        for path in ["link", "link/paper", "missing"] {
            let unsafe = try GitHubSource("acme/tool/tree/main/" + path)
            #expect(throws: TackroomError.self) { try unsafe.skills(in: root) }
        }
    }

    @Test func confirmedPlanReportsActualStepsInOrder() throws {
        let t = try OpsBox()
        try t.box.skill("repo", "paper")
        try t.box.skill("repo", "other")
        let plan = t.ops.planInstallSelection(SkillFinder.find(in: t.box.path("repo")), harnesses: ["codex"],
                                              source: "github:acme/tool", commit: "abc", ref: "stable")
        try #require(plan.blocker == nil)
        let reports = OSAllocatedUnfairLock(initialState: [(Int, Int)]())
        try WorkProgress.$observer.withValue({ done, total in reports.withLock { $0.append((done, total)) } }) {
            try t.ops.execute(plan)
        }
        let updates = reports.withLock { $0 }
        #expect(updates.map(\.0) == Array(0...plan.steps.count))
        #expect(updates.allSatisfy { $0.1 == plan.steps.count })
        #expect(t.ops.store.readLock().skills["paper"]?.ref == "stable")
        #expect(WorkProgress.observer == nil)
    }

    @Test func fileLinkCannotFallThroughToADifferentChildSkill() throws {
        let t = try OpsBox()
        try t.box.skill("bundle", "nested")
        let link = try GitHubSource("acme/tools/blob/main/bundle/SKILL.md")
        #expect(throws: TackroomError.self) { try link.skills(in: t.box.root) }
    }

    @Test func folderSubscriptionKeepsItsBoundaryAcrossChecksAndNewMembers() throws {
        let t = try OpsBox()
        let up = try Upstream(in: t.box)
        let folder = "nested/path/to/tools"
        let source = try GitHubSource("acme/tools/tree/main/" + folder)
        for name in ["red", "blue"] {
            try up.write("\(folder)/\(name)/SKILL.md", "---\nname: \(name)\ndescription: Test\n---\n\(name)")
        }
        try up.commit("nested pack")
        let checker = t.checker()
        let tree = try checker.downloadForInstall(up.url, ref: "main")
        defer { try? FileManager.default.removeItem(at: tree.folder) }
        let skills = try source.skills(in: tree.folder)
        let plan = t.ops.planInstallSelection(skills, harnesses: ["codex"], source: "git:" + up.url, commit: tree.commit,
                                              ref: source.ref, sourceFolder: source.sourceFolder)
        try t.ops.execute(plan)
        let pack = try #require(SkillPack.indexed(in: t.ops.store.readLock())["blue"])
        #expect(pack.settings.sourceFolder == folder)
        try t.ops.execute(t.ops.planPackSettings(pack, alias: "test", policy: .automatic))
        try up.write("\(folder)/green/SKILL.md", "---\nname: green\ndescription: Test\n---\nGreen")
        try up.write("skills/outside/SKILL.md", "---\nname: outside\ndescription: Test\n---\nOther")
        try up.commit("one addition inside and one outside")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        #expect(check.added.map(\.name) == ["green"])
        try t.ops.execute(t.ops.planSyncPack(check, automatic: true))
        let after = t.ops.store.readLock()
        #expect(after.skills["green"]?.pack?.sourceFolder == folder)
        #expect(after.skills["green"]?.path == folder + "/green")
        #expect(after.skills["green"]?.ref == "main")
        #expect(after.skills["outside"] == nil)
        #expect(after.skills["tk-up"] == nil)
    }

    @Test func batchProgressCountsOnlyCompletedItemsAndHidesNestedSteps() throws {
        let reports = OSAllocatedUnfairLock(initialState: [Int]())
        let observer: @Sendable (Int, Int) -> Void = { done, _ in reports.withLock { $0.append(done) } }
        #expect(throws: TackroomError.self) {
            try WorkProgress.$observer.withValue(observer) {
                try WorkProgress.forEachItem([1, 2, 3]) { _, item in
                    WorkProgress.report(5, of: 5)
                    if item == 3 { throw TackroomError.invalid("stop") }
                }
            }
        }
        #expect(reports.withLock { $0 } == [0, 1, 2])
    }
}
