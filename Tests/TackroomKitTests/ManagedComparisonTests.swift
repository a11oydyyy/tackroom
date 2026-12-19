import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct ManagedComparisonTests {
    private func legacy(_ t: OpsBox) throws -> (shared: String, repository: String, lock: Lockfile) {
        let shared = try t.box.skill(".agents/skills", "ask-matt", description: "two")
        let repo = ".dsh/skill-repos/mattpocock-skills"
        let repository = try t.box.skill(repo + "/skills/engineering", "ask-matt", description: "three")
        try FileManager.default.createDirectory(atPath: t.box.path(repo + "/.git"), withIntermediateDirectories: true)
        try t.box.link(".dsh/skills/ask-matt", to: repository + "/")
        var entry = LockEntry(source: "linked:" + shared, contentHash: Scanner.hashFolder(shared).0,
                              harnesses: [], pinned: true, tags: ["writing"])
        entry.installationID = "original"
        entry.pack = SkillPackSettings(id: "local:pack", alias: "mattpocock/skills")
        let lock = Lockfile(skills: ["ask-matt": entry])
        try t.ops.store.ensureExists()
        try t.ops.store.writeLock(lock)
        return (shared, repository, lock)
    }

    @Test(arguments: [true, false])
    func eitherSideOfLegacySharedAndRepositoryComparisonIsReversible(chooseRepo: Bool) throws {
        let t = try OpsBox(withDSH: true)
        let (shared, repo, original) = try legacy(t)
        let before = try Scanner.removalFingerprint(at: shared)
        let untouched = try Scanner.removalFingerprint(at: repo)
        let group = try #require(t.group("ask-matt"))
        let pair = try #require(group.differingPair)
        let selected = try #require((chooseRepo ? pair.right : pair.left).copy.resolvedPath)
        #expect(selected == Paths.realpath(chooseRepo ? repo : shared))
        let plan = t.ops.planUseOneCopy(group, keepPath: selected)
        try #require(plan.blocker == nil)
        #expect(!t.isLink(".agents/skills/ask-matt"))
        #expect(t.ops.store.readLock() == original)
        try t.ops.execute(plan)
        let updated = try #require(t.ops.store.readLock().skills["ask-matt"])
        #expect(updated.installationID == "original")
        #expect(updated.pack == original.skills["ask-matt"]?.pack)
        #expect(updated.pinned && updated.tags == ["writing"])
        #expect(Set(updated.harnesses) == [SharedSkills.id, "deepseek"])
        let current = t.ops.store.location(of: "ask-matt", entry: updated)
        #expect(Paths.pointsTo(shared, current))
        #expect(Paths.pointsTo(t.box.path(".dsh/skills/ask-matt"), current))
        #expect(try Scanner.removalFingerprint(at: current) == (chooseRepo ? untouched : before))
        #expect(updated.contentHash == Scanner.hashFolder(current).0)
        #expect(try Scanner.removalFingerprint(at: repo) == untouched)
        #expect(try #require(t.group("ask-matt")).differingPair == nil)
        let undo = t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first))
        try #require(undo.blocker == nil)
        try t.ops.execute(undo)
        #expect(t.ops.store.readLock() == original)
        #expect(!t.isLink(".agents/skills/ask-matt"))
        #expect(try Scanner.removalFingerprint(at: shared) == before)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: t.box.path(".dsh/skills/ask-matt")) == repo + "/")
        #expect(try Scanner.removalFingerprint(at: repo) == untouched)
    }

    @Test(arguments: [true, false])
    func chooseEitherSideForSubscribedSkillAndRestoreOriginal(chooseExternal: Bool) throws {
        let t = try OpsBox()
        try t.box.skill("upstream", "example", description: "upstream")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: t.box.path("upstream")), harnesses: ["codex"],
            source: "github:acme/pack", ref: "main", commit: "abc",
            pack: SkillPackSettings(id: "github:acme/pack", alias: "example pack")))
        let original = t.ops.store.readLock()
        let base = t.ops.store.skillDir("example").path
        let other = try t.box.skill(".claude/skills", "example", description: "other")
        let repository = try Scanner.removalFingerprint(at: other)
        let initial = try Scanner.removalFingerprint(at: base)
        let keep = try #require(Paths.realpath(chooseExternal ? other : base))
        let plan = t.ops.planUseOneCopy(try #require(t.group("example")), keepPath: keep)
        let reader = chooseExternal ? "Codex" : "Claude Code"
        #expect(plan.preview.first?.text == L("\(reader) 將改用此版本"))
        try t.ops.execute(plan)
        let now = try #require(t.ops.store.readLock().skills["example"])
        #expect(now.pack == original.skills["example"]?.pack)
        #expect(now.source == "github:acme/pack" && now.commit == "abc" && now.ref == "main")
        #expect(now.upstreamHash == original.skills["example"]?.upstreamHash)
        #expect(now.contentHash == Scanner.hashFolder(base).0)
        #expect(try Scanner.removalFingerprint(at: base) == (chooseExternal ? repository : initial))
        #expect(Paths.pointsTo(other, base) && Paths.pointsTo(t.box.path(".codex/skills/example"), base))
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.ops.store.readLock() == original)
        #expect(try Scanner.removalFingerprint(at: base) == initial)
        #expect(try Scanner.removalFingerprint(at: other) == repository)
        #expect(!t.isLink(".claude/skills/example"))
    }

    @Test(arguments: ["shared", "repository", "shortcut", "intermediate"])
    func changingEitherSideAfterPreviewAbortsWithoutWrites(_ changed: String) throws {
        let t = try OpsBox(withDSH: true)
        let (shared, repo, original) = try legacy(t)
        let fm = FileManager.default
        let shortcut = ".dsh/skills/ask-matt"
        if changed == "intermediate" {
            try fm.removeItem(atPath: t.box.path(shortcut))
            try t.box.link(shortcut, to: "../current")
            try t.box.link(".dsh/current", to: repo)
        }
        let plan = t.ops.planUseOneCopy(try #require(t.group("ask-matt")), keepPath: repo)
        try #require(plan.blocker == nil)
        if changed == "shortcut" || changed == "intermediate" {
            let path = changed == "shortcut" ? shortcut : ".dsh/current"
            try fm.removeItem(atPath: t.box.path(path))
            try t.box.link(path, to: shared)
        } else {
            let path = changed == "shared" ? shared : repo
            try "edit".write(toFile: path + "/notes.txt", atomically: true, encoding: .utf8)
        }
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.pendingPlan() == nil)
        #expect(t.ops.store.readLock() == original)
        #expect(!fm.fileExists(atPath: t.ops.store.skillDir("ask-matt").path))
        #expect(!t.isLink(".agents/skills/ask-matt"))
    }

    @Test(arguments: [true, false])
    func undoRefusesMissingCheckoutOrEditedManagedFiles(moveCheckout: Bool) throws {
        let t = try OpsBox(withDSH: true)
        let (shared, repo, _) = try legacy(t)
        try t.ops.execute(t.ops.planUseOneCopy(try #require(t.group("ask-matt")), keepPath: repo))
        let installed = t.ops.store.readLock()
        let action = try #require(Activity.load(store: t.ops.store).first)
        let undo = t.ops.planUndo(action)
        try #require(undo.blocker == nil)
        if moveCheckout {
            try FileManager.default.moveItem(atPath: repo, toPath: repo + "-old")
        } else {
            try "edit".write(toFile: shared + "/notes.txt", atomically: true, encoding: .utf8)
        }
        #expect(t.ops.planUndo(action).blocker != nil)
        #expect(throws: (any Error).self) { try t.ops.execute(undo) }
        #expect(t.ops.pendingPlan() == nil)
        #expect(t.ops.store.readLock() == installed)
        #expect(Paths.pointsTo(shared, t.ops.store.skillDir("ask-matt").path))
        #expect(Paths.pointsTo(t.box.path(".dsh/skills/ask-matt"), shared))
    }

    @Test func losingManagedCopyCannotRemoveANestedSkill() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "example")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("example"))))
        try t.box.skill(".tackroom/store/skills/example", "child")
        let other = try t.box.skill(".claude/skills", "example", description: "other")
        let group = try #require(t.group("example"))
        try #require(group.differingPair != nil)
        #expect(t.ops.planUseOneCopy(group, keepPath: other).blocker != nil)
        #expect(FileManager.default.fileExists(atPath: t.box.path(".codex/skills/example/child/SKILL.md")))
    }

    @Test func twoComparedVersionsDoNotReplaceAThirdVersion() throws {
        let t = try OpsBox(withDSH: true)
        try t.box.skill(".codex/skills", "example")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("example"))))
        let other = try t.box.skill(".claude/skills", "example", description: "other")
        let third = try t.box.skill(".dsh/skills", "example", description: "third")
        let untouched = try Scanner.removalFingerprint(at: third)
        try t.ops.execute(t.ops.planUseOneCopy(try #require(t.group("example")), keepPath: other))
        #expect(Paths.pointsTo(other, t.ops.store.skillDir("example").path))
        #expect(!t.isLink(".dsh/skills/example"))
        #expect(try Scanner.removalFingerprint(at: third) == untouched)
        #expect(t.ops.store.readLock().skills["example"]?.harnesses.contains("deepseek") == false)
    }

    @Test func staleManagedComparisonNeverFallsThroughToOrdinaryRepair() throws {
        let t = try OpsBox(withDSH: true)
        let (_, repo, lock) = try legacy(t)
        var displayed = try #require(t.group("ask-matt"))
        displayed.managementEntry = lock.skills[displayed.name]
        try t.ops.store.writeLock(Lockfile())
        #expect(t.ops.planUseOneCopy(displayed, keepPath: repo).blocker != nil)
    }

    @Test func unchangedLockPatchStillRequiresTheReviewedInstallation() throws {
        let t = try OpsBox()
        try t.box.skill("upstream", "example")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: t.box.path("upstream")),
                                        harnesses: ["codex", "claude-code"], source: "github:acme/pack"))
        let agent = t.box.path(".claude/skills/example")
        try FileManager.default.removeItem(atPath: agent)
        try t.box.skill(".claude/skills", "example", description: "other")
        let plan = t.ops.planUseOneCopy(try #require(t.group("example")), keepPath: t.ops.store.skillDir("example").path)
        try #require(plan.blocker == nil)
        var replaced = t.ops.store.readLock()
        replaced.skills["example"]?.installationID = "someone-else"
        try t.ops.store.writeLock(replaced)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.pendingPlan() == nil)
        #expect(!t.isLink(".claude/skills/example"))
        #expect(t.ops.store.readLock() == replaced)
    }

    @Test func twoUnmanagedCopiesCanBeRepairedBesideAnInactiveInstallation() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "example")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("example"))))
        try t.ops.execute(t.ops.planToggle("example", harness: "codex", on: false))
        let original = t.ops.store.readLock()
        let base = t.ops.store.skillDir("example").path
        let before = try Scanner.removalFingerprint(at: base)
        let winner = try t.box.skill(".codex/skills", "example", description: "one")
        let other = try t.box.skill(".claude/skills", "example", description: "two")
        try t.ops.execute(t.ops.planUseOneCopy(try #require(t.group("example")), keepPath: Paths.realpath(winner) ?? winner))
        #expect(Paths.pointsTo(other, winner))
        #expect(try Scanner.removalFingerprint(at: base) == before)
        #expect(t.ops.store.readLock() == original)
    }

    @Test func undoRestoresRelativeShortcutToAnotherRestoredFolder() throws {
        let t = try OpsBox(withDSH: true)
        let (shared, repo, _) = try legacy(t)
        let relative = "../../.agents/skills/ask-matt"
        try t.box.link(".claude/skills/ask-matt", to: relative)
        try t.ops.execute(t.ops.planUseOneCopy(try #require(t.group("ask-matt")), keepPath: repo))
        let activity = try #require(Activity.load(store: t.ops.store).first)
        try t.ops.execute(t.ops.planUndo(activity))
        let path = t.box.path(".claude/skills/ask-matt")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == relative)
        #expect(!t.isLink(".agents/skills/ask-matt") && Paths.pointsTo(path, shared))
    }

    @Test(arguments: [false, true])
    func droppingAParentShortcutAfterPreviewCannotRestoreABrokenPath(undoing: Bool) throws {
        let t = try OpsBox(withDSH: true)
        let (shared, repo, _) = try legacy(t)
        let fm = FileManager.default
        let shortcut = ".dsh/skills/ask-matt"
        let alias = t.box.path(".dsh/current")
        try fm.removeItem(atPath: t.box.path(shortcut))
        try t.box.link(".dsh/current", to: t.box.path(".dsh/skill-repos/mattpocock-skills"))
        try t.box.link(shortcut, to: alias + "/skills/engineering/ask-matt")
        var plan = t.ops.planUseOneCopy(try #require(t.group("ask-matt")), keepPath: repo)
        if undoing {
            try t.ops.execute(plan)
            plan = t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first))
        }
        try #require(plan.blocker == nil)
        let before = t.ops.store.readLock()
        try fm.removeItem(atPath: alias)
        #expect(fm.fileExists(atPath: repo))
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.store.readLock() == before)
        #expect(t.ops.pendingPlan() == nil)
        #expect(t.isLink(".agents/skills/ask-matt") == undoing)
        #expect(fm.fileExists(atPath: shared))
    }
}
