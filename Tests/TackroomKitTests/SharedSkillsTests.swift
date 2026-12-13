import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct SharedSkillsTests {
    let shared = SharedSkills.id

    @Test func sharedOriginalHasOneSwitchForAllReadersAndUndoRestoresIt() throws {
        let t = try OpsBox(withDSH: true)
        let original = try t.box.skill(".agents/skills", "review")
        let group = try #require(t.group("review"))
        #expect(Set(group.activeHarnessIDs) == ["codex", "deepseek"])
        let adoption = t.ops.planAdopt(group)
        #expect(adoption.blocker == nil)
        #expect(adoption.preview.contains { $0.text.contains("Codex") && $0.text.contains("DSH") })
        try t.ops.execute(adoption)
        #expect(t.isLink(".agents/skills/review"))
        #expect(t.ops.store.readLock().skills["review"]?.harnesses == [shared])
        #expect(!t.isLink(".codex/skills/review"))
        let undo = t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first))
        try t.ops.execute(undo)
        #expect(!t.isLink(".agents/skills/review"))
        #expect(FileManager.default.fileExists(atPath: original + "/SKILL.md"))
        #expect(t.ops.store.readLock().skills.isEmpty)
    }

    @Test func agentAndSharedPackSwitchesDoNotRemoveEachOther() throws {
        let t = try OpsBox(withDSH: true)
        for name in ["one", "two"] {
            try t.box.skill("upstream", name)
            try t.box.skill(".agents/skills", name)
        }
        let install = t.ops.planPackImport(SkillFinder.find(in: t.box.path("upstream")), harnesses: ["codex"],
                                           source: "github:acme/tools", commit: "abc", binding: nil, keepEdits: true)
        try t.ops.execute(install)
        let original = t.ops.store.readLock()
        let pack = try #require(SkillPack.indexed(in: original)["one"])
        #expect(original.skills["one"]?.harnesses == [shared])
        try t.ops.execute(t.ops.planPackToggle(pack, harness: "codex", on: true))
        let off = t.ops.planPackToggle(pack, harness: "codex", on: false)
        #expect(off.preview.contains { $0.kind == .warning && $0.text.contains(".agents/skills/one") })
        try t.ops.execute(off)
        #expect(t.isLink(".agents/skills/one"))
        #expect(!t.isLink(".codex/skills/one"))
        #expect(Set(t.group("one")?.activeHarnessIDs ?? []) == ["codex", "deepseek"])
        let sharedOff = t.ops.planPackToggle(pack, harness: shared, on: false)
        #expect(sharedOff.preview.filter { $0.kind == .warning && $0.text.contains("Codex") && $0.text.contains("DSH") }.count == 1)
        try t.ops.execute(sharedOff)
        #expect(!t.isLink(".agents/skills/one"))
        #expect(!t.isLink(".agents/skills/two"))
        #expect(t.group("one") == nil)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.ops.store.readLock() == original)
        #expect(t.isLink(".agents/skills/one"))
        #expect(t.isLink(".agents/skills/two"))
    }

    @Test func attachPriorSharedOriginalsPreservesThePackAndRestoresFilesOnUndo() throws {
        let t = try OpsBox(withDSH: true)
        for name in ["first", "other"] { try t.box.skill("upstream", name) }
        let found = SkillFinder.find(in: t.box.path("upstream"))
        try t.ops.execute(t.ops.planInstallSelection(found, harnesses: ["codex"], source: "github:acme/tools"))
        let original = t.ops.store.readLock()
        let pack = try #require(SkillPack.indexed(in: original)["first"])
        let local = try t.box.skill(".agents/skills", "first")
        let before = try Scanner.removalFingerprint(at: local)
        let copy = try #require(Scanner.readEntry(local, name: "first", acceptFlatMarkdown: false))
        let proposal = t.ops.planAdoptSharedCopies([copy], pack: pack)
        #expect(proposal.blocker == nil)
        try t.ops.execute(proposal)
        let lock = t.ops.store.readLock()
        #expect(lock.skills["other"] == original.skills["other"])
        #expect(lock.skills["first"]?.harnesses == ["codex", shared])
        #expect(lock.skills["first"]?.installationID == original.skills["first"]?.installationID)
        #expect(t.isLink(".codex/skills/first") && t.isLink(".agents/skills/first"))
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.ops.store.readLock() == original)
        #expect(try Scanner.removalFingerprint(at: local) == before)
        #expect(!t.isLink(".agents/skills/first"))
    }

    @Test func existingSharedContentAndParentsAreCheckedAgainBeforeAnyWrite() throws {
        let t = try OpsBox()
        try t.box.skill("upstream", "local")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: t.box.path("upstream")), harnesses: ["codex"], source: "local:test"))
        let local = try t.box.skill(".agents/skills", "local")
        let copy = try #require(Scanner.readEntry(local, name: "local", acceptFlatMarkdown: false))
        let proposal = t.ops.planAdoptSharedCopies([copy])
        #expect(proposal.blocker == nil)
        try "changed".write(toFile: local + "/extra", atomically: true, encoding: .utf8)
        #expect(t.ops.planAdoptSharedCopies([copy]).blocker != nil)
        #expect(throws: (any Error).self) { try t.ops.execute(proposal) }
        #expect(!t.isLink(".agents/skills/local"))
        #expect(t.ops.store.readLock().skills["local"]?.harnesses == ["codex"])
        try FileManager.default.moveItem(atPath: t.box.path(".agents"), toPath: t.box.path("moved"))
        let enable = t.ops.planToggle("local", harness: shared, on: true)
        try t.box.link(".agents", to: t.box.path("outside"))
        #expect(throws: (any Error).self) { try t.ops.execute(enable) }
        #expect(!t.isLink("outside/skills/local"))
        #expect(t.ops.installTargetProblem([shared], inProject: true) != nil)
    }

    @Test func adoptingFromAnEmbeddedRepositoryOrSplittingANestedPairCannotMoveTheParent() throws {
        let t = try OpsBox()
        let tool = try t.box.skill(".agents/skills/repo", "tool")
        let candidate = try #require(t.group("tool"))
        let before = t.ops.planAdopt(candidate)
        #expect(before.blocker == nil)
        try FileManager.default.createDirectory(atPath: t.box.path(".agents/skills/repo/.git"), withIntermediateDirectories: true)
        #expect(t.ops.planAdopt(candidate).blocker != nil)
        #expect(throws: (any Error).self) { try t.ops.execute(before) }
        #expect(FileManager.default.fileExists(atPath: tool + "/SKILL.md"))
        #expect(t.ops.pendingPlan() == nil)

        let parent = try t.box.skill(".agents/skills", "parent")
        try t.box.skill(".agents/skills/parent", "child")
        let groups = try ["parent", "child"].map { name in try #require(t.group(name)) }
        let batch = t.ops.planAdoptMany(groups)
        #expect(batch.preview.contains { $0.kind == .keep && $0.text.contains("parent") })
        try t.ops.execute(batch)
        #expect(FileManager.default.fileExists(atPath: parent + "/SKILL.md"))
        #expect(!t.isLink(".agents/skills/parent"))
        #expect(t.isLink(".agents/skills/child"))
    }

    @Test func resumingAdoptionNeverTrashesAnEditedSharedOriginal() throws {
        let t = try OpsBox(failTrash: true)
        let path = try t.box.skill(".agents/skills", "changed")
        let plan = t.ops.planAdopt(try #require(t.group("changed")))
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.pendingPlan() != nil)
        try "new work".write(toFile: path + "/notes", atomically: true, encoding: .utf8)
        var fixed = t.ops
        let saved = t.box.root.appendingPathComponent(".Trash/old")
        fixed.trash = { try FileManager.default.moveItem(at: $0, to: saved) }
        #expect(throws: (any Error).self) { try fixed.resumePending() }
        #expect(try String(contentsOfFile: path + "/notes", encoding: .utf8) == "new work")
        #expect(!FileManager.default.fileExists(atPath: saved.path))
    }

    @Test func sharedVariantCanBeResetAndAnIndirectPrivateLinkPreventsRemoval() throws {
        let t = try OpsBox()
        let local = try t.box.skill(".agents/skills", "review", description: "changed")
        let upstream = try t.box.skill("upstream", "review")
        try t.ops.execute(t.ops.planPackImport(SkillFinder.find(in: t.box.path("upstream")), harnesses: ["codex"],
                                               source: "github:acme/tools", commit: "123", binding: nil, keepEdits: true))
        #expect(Paths.pointsTo(local, t.ops.store.variantDir("review", harness: shared).path))
        try t.ops.execute(t.ops.planResetVariant("review", harness: shared))
        #expect(Scanner.hashFolder(local).0 == Scanner.hashFolder(upstream).0)
        try t.ops.execute(t.ops.planToggle("review", harness: "codex", on: true))
        let off = t.ops.planToggle("review", harness: shared, on: false)
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/review"))
        try t.box.link(".codex/skills/review", to: local)
        #expect(throws: (any Error).self) { try t.ops.execute(off) }
        #expect(t.ops.planToggle("review", harness: shared, on: false).blocker != nil)
        #expect(t.isLink(".agents/skills/review"))
        #expect(Paths.realpath(t.box.path(".codex/skills/review")) != nil)
    }

    @Test func unregisteredPrivateShortcutAndChangedIntermediateLinkAreProtected() throws {
        let t = try OpsBox()
        let sharedPath = try t.box.skill(".agents/skills", "review")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("review"))))
        let off = t.ops.planToggle("review", harness: shared, on: false)
        #expect(off.blocker == nil)
        try t.box.link(".codex/skills/manual", to: sharedPath)
        #expect(t.ops.planToggle("review", harness: shared, on: false).blocker?.contains("manual") == true)
        #expect(throws: (any Error).self) { try t.ops.execute(off) }
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/manual"))
        try t.box.link("hop", to: t.ops.store.skillDir("review").path)
        try t.box.link(".codex/skills/review", to: t.box.path("hop"))
        try t.ops.execute(t.ops.planToggle("review", harness: "codex", on: true))
        let reviewed = t.ops.planToggle("review", harness: shared, on: false)
        #expect(reviewed.blocker == nil)
        try FileManager.default.removeItem(atPath: t.box.path("hop"))
        try t.box.link("hop", to: sharedPath)
        #expect(throws: (any Error).self) { try t.ops.execute(reviewed) }
        #expect(Paths.realpath(t.box.path(".codex/skills/review")) == Paths.realpath(t.ops.store.skillDir("review").path))
        #expect(t.ops.pendingPlan() == nil)
    }
}
