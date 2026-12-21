import Foundation
import Testing
@testable import TackroomKit

struct PluginSkillTests {
    private func fixture() throws -> OpsBox {
        let fixture = try OpsBox(extra: [DefaultAdapters.antigravity])
        let box = fixture.box
        try box.skill(".codex/plugins/cache/market/tools/1.9/skills", "old")
        try box.skill(".codex/plugins/cache/market/tools/1.10/skills", "review")
        try box.skill(".codex/plugins/cache/market/disabled/2.0/skills", "disabled")
        try box.skill(".codex/plugins/cache/market/stale/2.0/skills", "uninstalled")
        try """
        [plugins."tools@market"]
        enabled = true
        [plugins."disabled@market"]
        enabled = false
        """.write(toFile: box.path(".codex/config.toml"), atomically: true, encoding: .utf8)
        return fixture
    }

    @Test func codexSelectsAnEnabledVersionAndKeepsPersonalNamesDistinct() throws {
        let t = try fixture()
        try t.box.skill(".codex/skills", "review")
        try Paths.$scopedHome.withValue(t.box.root) {
            let groups = Overview.groups(from: Inventory.scan(adapters: [DefaultAdapters.codex], codexDisabled: []))
            #expect(groups.map(\.name) == ["review", "tools@market:review"])
            let personal = try #require(groups.first)
            #expect(!personal.isHarnessOwned)
            let plugin = try #require(groups.last)
            #expect(plugin.isHarnessOwned)
            #expect(plugin.plugin?.enabled == true)
            #expect(plugin.plugin?.version == "1.10")
            #expect(plugin.plugin?.marketplace == "market")
            #expect(plugin.placements.first?.declaredName == "review")
            for (group, peer) in [(personal, plugin), (plugin, personal)] {
                let duplicate = try #require(group.duplicateLoads.first)
                #expect(duplicate.pair().left.copy.name == group.name)
                #expect(duplicate.pair().right.copy.name == peer.name)
                #expect(group.placements.count == 1)
                #expect(group.differingPair == nil)
                #expect(!group.hasDuplicateShortcut(for: "codex"))
                #expect(t.ops.planRemoveDuplicateLinks(group, harness: "codex").blocker != nil)
            }
            #expect(t.ops.planAdopt(plugin).blocker != nil)
            let review = t.ops.prepareDelete([personal, plugin])
            #expect(review.confirmation.blocker != nil)
            #expect(throws: (any Error).self) { try t.ops.delete(review) }
            #expect(FileManager.default.fileExists(atPath: t.box.path(".codex/skills/review/SKILL.md")))
            let source = try #require(plugin.placements.first?.copy.entryPath)
            let read = try SkillReader.read(name: plugin.name, at: source, scope: .global, managed: false)
            #expect(read.text.contains("name: review"))
        }
    }

    @Test func pluginLinksRemainReadOnlyEvenWhenThePluginIsDisabled() throws {
        let t = try fixture()
        let source = t.box.path(".codex/plugins/cache/market/disabled/2.0/skills/disabled")
        try t.box.link(".claude/skills/disabled", to: source)
        try Paths.$scopedHome.withValue(t.box.root) {
            let group = try #require(t.group("disabled@market:disabled"))
            #expect(group.isHarnessOwned)
            #expect(group.plugin?.harnessID == "codex")
            #expect(t.ops.planAdopt(group).blocker != nil)
            #expect(t.isLink(".claude/skills/disabled"))
        }
    }

    @Test func antigravityPluginKeepsUserOverrideAndManifestDefaultsSeparate() throws {
        let t = try fixture()
        try t.box.skill(".gemini/config/plugins/photos/skills", "enhance")
        try #"{"version":"2.3","disabled":true}"#.write(toFile: t.box.path(".gemini/config/plugins/photos/plugin.json"),
                                                           atomically: true, encoding: .utf8)
        let group = try #require(t.group("photos@antigravity:enhance"))
        #expect(group.plugin?.version == "2.3")
        #expect(group.plugin?.enabled == nil)
        #expect(group.isHarnessOwned)
    }

    @Test func externalPluginLinkedFromAnotherAgentReadsWithItsQualifiedName() throws {
        let t = try fixture()
        let path = try t.box.skill("dev/photos/skills", "enhance")
        try t.box.link(".gemini/config/plugins/photos", to: t.box.path("dev/photos"))
        try t.box.link(".claude/skills/enhance", to: path)
        try Paths.$scopedHome.withValue(t.box.root) {
            let name = "photos@antigravity:enhance"
            let read = try SkillReader.read(name: name, at: t.box.path(".claude/skills/enhance"), scope: .global, managed: false)
            #expect(read.text.contains("name: enhance"))
        }
    }

    @Test func aLinkedPluginHeaderIsNotAPersonalCopy() throws {
        let t = try fixture()
        let source = t.box.path(".codex/plugins/cache/market/disabled/2.0/skills/disabled/SKILL.md")
        try t.box.link(".claude/skills/disabled/SKILL.md", to: source)
        try Paths.$scopedHome.withValue(t.box.root) {
            let group = try #require(t.group("disabled@market:disabled"))
            #expect(group.isHarnessOwned)
            #expect(t.ops.planAdopt(group).blocker != nil)
            #expect(t.isLink(".claude/skills/disabled/SKILL.md"))
        }
    }

    @Test func independentPluginCopyCanCoexistWithAnUnrelatedManagedSkill() throws {
        let t = try fixture()
        try Paths.$scopedHome.withValue(t.box.root) {
            try t.box.skill(".claude/skills", "review", description: "personal")
            try t.ops.execute(t.ops.planAdopt(try #require(t.group("review"))))
            let plugin = try #require(t.group("tools@market:review")?.placements.first)
            let original = t.ops.store.readLock().skills["review"]
            try t.ops.execute(t.ops.planPluginCopy(plugin, harnesses: ["claude-code"]))
            #expect(t.ops.store.readLock().skills["tools-review"]?.upstreamName == "review")
            #expect(t.ops.store.readLock().skills["tools-review"]?.pluginChanged(plugin) == false)
            #expect(t.ops.store.readLock().skills["tools-review"]?.hasLocalEdits == false)
            #expect(t.group("review")?.description == "personal")
            try t.box.skill(".codex/plugins/cache/market/tools/2.0/skills", "review", description: "updated")
            let changed = try #require(t.group("tools@market:review")?.placements.first)
            #expect(t.ops.store.readLock().skills["tools-review"]?.pluginChanged(changed) == true)
            try t.ops.execute(t.ops.planRefreshPluginCopy(changed))
            #expect(t.ops.store.readLock().skills["tools-review"]?.pluginChanged(changed) == false)
            #expect(t.ops.store.readLock().skills["tools-review"]?.hasLocalEdits == false)
            #expect(t.ops.store.readLock().skills["review"] == original)
            #expect(t.group("tools-review")?.description == "updated")
            #expect(t.group("tools@market:review")?.description == "updated")
        }
    }

    @Test func copyingAndRefreshingPreservesThePluginAndGuardsTheReview() throws {
        let t = try fixture()
        try Paths.$scopedHome.withValue(t.box.root) {
            let plugin = try #require(t.group("tools@market:review")?.placements.first)
            let source = try #require(plugin.copy.resolvedPath)
            let original = try Scanner.removalFingerprint(at: source)
            let copy = t.ops.planPluginCopy(plugin, harnesses: ["claude-code"])
            #expect(copy.blocker == nil)
            try t.ops.execute(copy)
            #expect(t.isLink(".claude/skills/review"))
            #expect(try Scanner.removalFingerprint(at: source) == original)
            #expect(t.ops.store.readLock().skills["review"]?.source == plugin.plugin?.id)
            #expect(t.ops.store.readLock().skills["review"]?.commit == "1.10")
            try t.box.skill(".codex/plugins/cache/market/tools/2.0/skills", "review", description: "updated")
            let next = try #require(t.group("tools@market:review")?.placements.first)
            let refresh = t.ops.planRefreshPluginCopy(next)
            #expect(refresh.blocker == nil)
            try t.ops.execute(refresh)
            #expect(t.ops.store.readLock().skills["review"]?.commit == "2.0")
            #expect(t.group("review")?.description == "updated")
            let stale = t.ops.planRefreshPluginCopy(next)
            try t.box.skill(".codex/plugins/cache/market/tools/2.0/skills", "review", description: "changed")
            #expect(throws: (any Error).self) { try t.ops.execute(stale) }
            #expect(t.group("review")?.description == "updated")
        }
    }

    @Test func externallyLinkedPluginDirectoryIsProtectedFromCustomWriteRoots() throws {
        let t = try fixture()
        let plugin = t.box.path("external-plugin")
        try t.box.skill("external-plugin/skills", "existing")
        try t.box.link(".gemini/config/plugins/linked", to: plugin)
        try t.box.link(".claude/skills", to: plugin + "/skills")
        let local = try t.box.skill("incoming", "fresh")
        let plan = t.ops.planAdd(SkillFinder.find(in: local), harnesses: ["claude-code"], source: "local:")
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(!FileManager.default.fileExists(atPath: plugin + "/skills/fresh"))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func reviewedRemovalProtectsTheRealParentOfTheStore() throws {
        let t = try fixture()
        let source = try t.box.skill("incoming", "review")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: source), harnesses: [], source: "local:"))
        let store = t.ops.store
        let target = store.skillDir("review").path
        let entry = try #require(store.readLock().skills["review"])
        let fingerprint = try Scanner.removalFingerprint(at: target)
        var plan = t.ops.planRemove("review")
        plan.steps = plan.steps.map { $0 == .trash(target) ? .trashReviewed(name: "review", entry: entry, fingerprint: fingerprint) : $0 }
        let pluginDir = t.box.path(".codex/plugins/cache/market/tools/1.10/skills")
        try FileManager.default.moveItem(atPath: t.box.path(".tackroom/store/skills"), toPath: t.box.path("saved"))
        try t.box.link(".tackroom/store/skills", to: pluginDir)
        #expect(try Scanner.removalFingerprint(at: target) == fingerprint)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(FileManager.default.fileExists(atPath: pluginDir + "/review/SKILL.md"))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func changingAWriteRootToAPluginDirectoryInvalidatesThePlan() throws {
        let t = try fixture()
        let pluginDir = t.box.path(".codex/plugins/cache/market/tools/1.10/skills")
        let local = try t.box.skill("fixture", "new")
        let plan = t.ops.planAdd(SkillFinder.find(in: local), harnesses: ["claude-code"], source: "local:")
        try t.box.link(".claude/skills", to: pluginDir)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(!FileManager.default.fileExists(atPath: pluginDir + "/new"))
        #expect(t.ops.store.readLock().skills.isEmpty)
    }
}
