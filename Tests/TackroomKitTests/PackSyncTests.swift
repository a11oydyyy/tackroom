import Foundation
import Testing
@testable import TackroomKit

struct PackSyncTests {
    private func installed() throws -> (OpsBox, Upstream, UpdateChecker) {
        let t = try OpsBox()
        let upstream = try Upstream(in: t.box)
        try upstream.write("skills/b/SKILL.md", "---\nname: b\ndescription: Test\n---\nB\n")
        try upstream.commit("two skills")
        let checker = t.checker()
        let downloaded = try checker.downloadForInstall(upstream.url)
        defer { try? FileManager.default.removeItem(at: downloaded.folder) }
        let found = SkillFinder.find(in: downloaded.folder.path)
        try t.ops.execute(t.ops.planInstallSelection(found, harnesses: ["codex"], source: "git:" + upstream.url, commit: downloaded.commit))
        return (t, upstream, checker)
    }

    @Test func legacyAliasesAndMembersSurviveLockRoundTrip() throws {
        let a = LockEntry(source: "github:Org/Repo", contentHash: "1", harnesses: [])
        let b = LockEntry(source: "git:https://github.com/org/repo.git", contentHash: "2", harnesses: [])
        let legacy = Lockfile(skills: ["a": a, "b": b])
        let pack = try #require(SkillPack.indexed(in: legacy)["a"])
        #expect(pack.id == "github:org/repo")
        #expect(pack.remote != nil)
        #expect(pack.members == ["a", "b"])
        var current = legacy
        for name in pack.members { current.skills[name]?.pack = SkillPackSettings(id: pack.id, alias: "Tools", policy: .automatic) }
        current.skills["b"]?.removedUpstreamAt = Date(timeIntervalSince1970: 1000)
        #expect(Lockfile.parse(current.serialized()) == current)
    }

    @Test func syncAppliesNewVersionsAndMembershipThenExpiresOnlyRetiredCopies() throws {
        let (t, up, checker) = try installed()
        let original = t.ops.store.readLock()
        let pack = try #require(SkillPack.indexed(in: original)["b"])
        try t.ops.execute(t.ops.planPackSettings(pack, alias: "Tools", policy: .automatic))
        try up.write("skills/c/SKILL.md", "---\nname: c\ndescription: Test\n---\nC\n")
        try up.write("skills/tk-up/SKILL.md", "---\nname: tk-up\ndescription: v2\n---\nChanged\n")
        try FileManager.default.removeItem(at: up.dir.appendingPathComponent("skills/b"))
        try up.commit("changed membership")
        let now = Date(timeIntervalSince1970: 10000)
        let result = checker.run(inspectPacks: true)
        let check = try #require(result.packChecks.first, "\(result.failures)")
        #expect(check.removed == ["b"])
        #expect(check.added.map(\.name) == ["c"])
        #expect(check.updates.map(\.name) == ["tk-up"])
        let sync = t.ops.planSyncPack(check, automatic: true, now: now)
        try t.ops.execute(sync)
        #expect(t.isLink(".codex/skills/c"))
        #expect(!t.isLink(".codex/skills/b"))
        let changed = t.ops.store.readLock()
        #expect(changed.skills["b"]?.removedUpstreamAt == now)
        #expect(changed.skills["tk-up"]?.commit == check.commit)
        #expect(changed.skills["c"]?.pack?.alias == "Tools")
        #expect(changed.skills["c"]?.pack?.policy == .automatic)
        let later = try #require(checker.run(fetch: false, inspectPacks: true).packChecks.first)
        #expect(t.ops.planSyncPack(later, automatic: true, now: now.addingTimeInterval(13 * 86400)).steps.isEmpty)
        let ignored = t.ops.store.skillDir("b").appendingPathComponent(".cache")
        try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: false)
        try "New notes".write(to: ignored.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        #expect(t.ops.planSyncPack(later, automatic: true, now: now.addingTimeInterval(14 * 86400)).blocker != nil)
        try FileManager.default.removeItem(at: ignored)
        try t.ops.execute(t.ops.planSyncPack(later, automatic: true, now: now.addingTimeInterval(14 * 86400)))
        #expect(t.ops.store.readLock().skills["b"] == nil)
        #expect(!FileManager.default.fileExists(atPath: t.ops.store.skillDir("b").path))
    }

    @Test func disablingAutomaticUpdatesInvalidatesAnAlreadyBuiltPlan() throws {
        let (t, up, checker) = try installed()
        let pack = try #require(SkillPack.indexed(in: t.ops.store.readLock())["b"])
        try t.ops.execute(t.ops.planPackSettings(pack, policy: .automatic))
        try up.write("skills/c/SKILL.md", "---\nname: c\ndescription: Test\n---\nC\n")
        try up.commit("new member")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        let stale = t.ops.planSyncPack(check, automatic: true)
        #expect(stale.blocker == nil)
        try t.ops.execute(t.ops.planPackSettings(check.pack, policy: .manual))
        #expect(throws: (any Error).self) { try t.ops.execute(stale) }
        #expect(!t.isLink(".codex/skills/c"))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func aNewMemberInvalidatesTheEntireToggleAndAliasPreview() throws {
        let (t, _, _) = try installed()
        let pack = try #require(SkillPack.indexed(in: t.ops.store.readLock())["b"])
        let toggle = t.ops.planPackToggle(pack, harness: "codex", on: false)
        let alias = t.ops.planPackSettings(pack, alias: "My Tools")
        #expect(toggle.blocker == nil)
        try t.box.skill("extra", "another")
        let extra = SkillFinder.find(in: t.box.path("extra"))
        try t.ops.execute(t.ops.planAdd(extra, harnesses: [], source: try #require(t.ops.store.readLock().skills["b"]?.source)))
        #expect(throws: (any Error).self) { try t.ops.execute(toggle) }
        #expect(throws: (any Error).self) { try t.ops.execute(alias) }
        #expect(t.ops.planPackToggle(pack, harness: "codex", on: false).blocker != nil)
        #expect(t.isLink(".codex/skills/b"))
        #expect(t.isLink(".codex/skills/tk-up"))
        let current = try #require(SkillPack.indexed(in: t.ops.store.readLock())["b"])
        try t.ops.execute(t.ops.planPackToggle(current, harness: "codex", on: false))
        #expect(!t.isLink(".codex/skills/b"))
        #expect(!t.isLink(".codex/skills/tk-up"))
    }

    @Test func mixedPoliciesSurviveAliasEdits() throws {
        let (t, _, _) = try installed()
        let pack = try #require(SkillPack.indexed(in: t.ops.store.readLock())["b"])
        try t.ops.execute(t.ops.planPackSettings(pack, policy: .automatic))
        try t.ops.execute(t.ops.planPin("b", pinned: true))
        let mixed = try #require(SkillPack.indexed(in: t.ops.store.readLock())["b"])
        #expect(mixed.settings.policy == .manual)
        try t.ops.execute(t.ops.planPackSettings(mixed, alias: "Tools"))
        let lock = t.ops.store.readLock()
        #expect(lock.skills["b"]?.pinned == true)
        #expect(lock.skills["tk-up"]?.pack?.policy == .automatic)
        #expect(SkillPack.indexed(in: lock)["b"]?.settings.policy == .manual)
    }

    @Test func editedCopiesCannotBeAdoptedByAnOldPackPreview() throws {
        let t = try OpsBox()
        for name in ["one", "two"] {
            try t.box.skill(".codex/skills", name)
            try t.box.skill(".claude/skills", name)
        }
        let groups = try ["one", "two"].map { name in try #require(t.group(name)) }
        let plan = t.ops.planLocalPack(groups, alias: "Tools")
        #expect(plan.blocker == nil)
        try "Changed".write(toFile: t.box.path(".codex/skills/two/notes.txt"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(!t.isLink(".claude/skills/one"))
        #expect(t.ops.store.readLock().skills.isEmpty)
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/two/notes.txt"))
        try t.ops.execute(t.ops.planLocalPack(groups, alias: "Tools"))
        #expect(t.isLink(".codex/skills/two"))
        #expect(SkillPack.indexed(in: t.ops.store.readLock())["one"]?.members == ["one", "two"])
    }

    @Test func deepFolderMoveNeverTriggersRetirement() throws {
        let (t, up, checker) = try installed()
        try up.write("categories/new/skills/b/SKILL.md", "---\nname: b\ndescription: Test\n---\nMoved\n")
        try FileManager.default.removeItem(at: up.dir.appendingPathComponent("skills/b"))
        try up.commit("relocation only")
        let result = checker.run(inspectPacks: true)
        #expect(result.packChecks.isEmpty)
        #expect(!result.confirmedMissing.contains("b"))
        #expect(result.failures["b"]?.contains("categories/new/skills/b") == true)
        #expect(t.isLink(".codex/skills/b"))
    }

    @Test func localGroupingChecksIgnoredFilesGitAndEveryDestination() throws {
        let t = try OpsBox()
        let fm = FileManager.default
        for name in ["one", "two"] { try t.box.skill(".codex/skills", name) }
        try t.box.skill(".claude/skills", "two")
        let groups = try ["one", "two"].map { name in try #require(t.group(name)) }
        let original = t.ops.planLocalPack(groups, alias: "Tools")
        #expect(original.blocker == nil)
        for relative in [".codex/skills/two/.cache", ".codex/skills/two/data/.git", ".codex/skills/.git"] {
            let path = t.box.path(relative)
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
            #expect(t.ops.planLocalPack(groups, alias: "Tools").blocker != nil)
            #expect(throws: (any Error).self) { try t.ops.execute(original) }
            try fm.removeItem(atPath: path)
            #expect(!t.isLink(".codex/skills/one"))
            #expect(t.ops.pendingPlan() == nil)
        }
        try fm.removeItem(atPath: t.box.path(".codex/skills/two/data"))
        try fm.createDirectory(at: t.ops.store.skillDir("two"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try t.ops.execute(original) }
        #expect(!t.isLink(".codex/skills/one"))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func localPackProtectsTrackedLinksToOtherAgents() throws {
        let t = try OpsBox()
        let actual = try t.box.skill(".codex/skills", "one")
        try t.box.skill(".codex/skills", "two")
        try t.box.link(".claude/skills/one", to: actual)
        let groups = try ["one", "two"].map { name in try #require(t.group(name)) }
        let plan = t.ops.planLocalPack(groups, alias: "Pair")
        #expect(plan.blocker == nil)
        try FileManager.default.createDirectory(atPath: t.box.path(".claude/skills/.git"), withIntermediateDirectories: true)
        #expect(t.ops.planLocalPack(groups, alias: "Pair").blocker != nil)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.pendingPlan() == nil)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: t.box.path(".claude/skills/one")) == actual)
        #expect(!t.isLink(".codex/skills/one"))
    }

    @Test func expiryProtectsEditedInstructionsAndCanResumeAfterTrashingAVariant() throws {
        let (t, up, checker) = try installed()
        let ops = t.ops
        let pack = try #require(SkillPack.indexed(in: ops.store.readLock())["b"])
        try ops.execute(ops.planPackSettings(pack, policy: .automatic))
        try ops.execute(ops.planVariant("b", harness: "codex"))
        let file = ops.store.adaptationFile("b", harness: "codex")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "original".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: up.dir.appendingPathComponent("skills/b"))
        try up.commit("retire b")
        let now = Date(timeIntervalSince1970: 10000), due = now.addingTimeInterval(14 * 86400)
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        try ops.execute(ops.planSyncPack(check, automatic: true, now: now))
        let later = try #require(checker.run(inspectPacks: true).packChecks.first)
        try "edited".write(to: file, atomically: true, encoding: .utf8)
        #expect(ops.planSyncPack(later, automatic: true, now: due).blocker != nil)
        try "original".write(to: file, atomically: true, encoding: .utf8)
        let plan = ops.planSyncPack(later, automatic: true, now: due)
        try #require(plan.blocker == nil)
        var interrupted = ops
        let base = ops.store.skillDir("b").path, trash = ops.trash
        interrupted.trash = { url in
            if url.path == base { throw FoundSkill.changed }
            try trash(url)
        }
        #expect(throws: (any Error).self) { try interrupted.execute(plan) }
        try #require(ops.pendingPlan() != nil)
        #expect(!FileManager.default.fileExists(atPath: ops.store.variantDir("b", harness: "codex").path))
        try ops.resumePending()
        #expect(ops.store.readLock().skills["b"] == nil)
        #expect(ops.pendingPlan() == nil)
    }

    @Test func nameCollisionBlocksWholeSyncButAllowsSelectiveInstall() throws {
        let (t, up, checker) = try installed()
        try t.box.skill(".codex/skills", "existing")
        let local = t.box.root.appendingPathComponent(".codex/skills/existing/SKILL.md")
        let original = try Data(contentsOf: local)
        for name in ["another", "existing"] {
            try up.write("skills/\(name)/SKILL.md", "---\nname: \(name)\ndescription: Test\n---\nUpstream\n")
        }
        try up.commit("new members")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        let plan = t.ops.planSyncPack(check)
        #expect(plan.blocker?.contains("existing") == true)
        #expect(plan.steps.isEmpty)
        let download = try checker.downloadForInstall(up.url)
        defer { try? FileManager.default.removeItem(at: download.folder) }
        let review = InstallReview(SkillFinder.find(in: download.folder.path), source: "git:" + up.url,
                                   ref: nil, sourceFolder: nil, lock: t.ops.store.readLock(), localNames: ["existing"])
        let other = try #require(review.members.first { $0.skill.name == "another" })
        let selection = t.ops.planReviewedInstall(review, choosing: [other.id], harnesses: ["codex"], commit: download.commit)
        try t.ops.execute(selection)
        #expect(t.isLink(".codex/skills/another"))
        #expect(try Data(contentsOf: local) == original)
        #expect(t.ops.store.readLock().skills["existing"] == nil)
    }

    @Test func mixedConflictChoicesPersistAndRenamedMemberKeepsUpdating() throws {
        let (t, up, checker) = try installed()
        for name in ["keep-me", "another", "both"] {
            try up.write("skills/\(name)/SKILL.md", "---\nname: \(name)\ndescription: Test\n---\nNew\n")
            if name != "another" { try t.box.skill(".codex/skills", name) }
        }
        try up.commit("three members")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        let conflicts = t.ops.previewPackSync(check).conflicts
        let keep = try #require(conflicts.first { $0.id == "keep-me" })
        let both = try #require(conflicts.first { $0.id == "both" })
        let original = t.ops.store.readLock()
        #expect(t.ops.planSyncPack(check, choices: [keep: .keep]).steps.isEmpty)
        #expect(t.ops.planSyncPack(check, automatic: true, choices: [keep: .keep, both: .separate]).blocker != nil)
        let plan = t.ops.planSyncPack(check, choices: [keep: .keep, both: .separate])
        try #require(plan.blocker == nil, "\(String(describing: plan.blocker))")
        #expect(plan.preview.filter { $0.kind == .add && $0.text.contains(both.alternate) && $0.installDetail == nil }.count == 1)
        #expect(t.ops.store.readLock() == original)
        try t.ops.execute(plan)
        let lock = t.ops.store.readLock()
        #expect(lock.skills["keep-me"] == nil && lock.skills["both"] == nil)
        #expect(lock.skills[both.alternate]?.upstreamName == "both")
        #expect(lock.skills["another"]?.pack?.skippedMembers?["keep-me"] == "skills/keep-me")
        #expect(t.isLink(".codex/skills/" + both.alternate))
        #expect(!t.isLink(".codex/skills/both") && !t.isLink(".codex/skills/keep-me"))
        try up.write("skills/both/SKILL.md", "---\nname: both\ndescription: Test\n---\nNewer\n")
        try up.write("skills/keep-me/SKILL.md", "---\nname: keep-me\ndescription: Test\n---\nNewer\n")
        try up.commit("update both")
        let next = try #require(checker.run(inspectPacks: true).packChecks.first)
        #expect(next.added.isEmpty)
        #expect(next.updates.map(\.name) == [both.alternate])
        try t.ops.execute(t.ops.planSyncPack(next))
        #expect(try String(contentsOfFile: t.box.path(".codex/skills/" + both.alternate + "/SKILL.md"), encoding: .utf8).contains("Newer"))
        let pack = try #require(SkillPack.indexed(in: t.ops.store.readLock())["another"])
        try t.ops.execute(t.ops.planPackSettings(pack, reconsider: "keep-me"))
        let reset = try #require(checker.run(fetch: false, inspectPacks: true).packChecks.first)
        #expect(reset.added.map(\.name) == ["keep-me"])
    }

    @Test func keepOnlyRecordsNoFilesAndRejectsStaleNames() throws {
        let (t, up, checker) = try installed()
        try t.box.skill(".codex/skills", "mine")
        try up.write("skills/mine/SKILL.md", "---\nname: mine\ndescription: Test\n---\nNew\n")
        try up.commit("collision")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        let first = try #require(t.ops.previewPackSync(check).conflicts.first)
        try t.box.skill(".codex/skills", first.alternate)
        #expect(t.ops.planSyncPack(check, choices: [first: .separate]).steps.isEmpty)
        let current = try #require(t.ops.previewPackSync(check).conflicts.first)
        #expect(current.alternate != first.alternate)
        let plan = t.ops.planSyncPack(check, choices: [current: .keep])
        try #require(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(t.ops.store.readLock().skills["mine"] == nil)
        let next = try #require(checker.run(fetch: false, inspectPacks: true).packChecks.first)
        #expect(!next.needsReview)
        #expect(t.ops.planSyncPack(check, choices: [current: .keep]).blocker != nil)
    }

    @Test func conflictWithAnotherManagedSourceRequiresExplicitChoice() throws {
        let (t, up, checker) = try installed()
        try t.box.skill("other", "shared")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: t.box.path("other")), harnesses: [], source: "local:other"))
        let existing = try #require(t.ops.store.readLock().skills["shared"])
        let pack = try #require(SkillPack.indexed(in: t.ops.store.readLock())["b"])
        try t.ops.execute(t.ops.planPackSettings(pack, policy: .automatic))
        try up.write("skills/shared/SKILL.md", "---\nname: shared\ndescription: Test\n---\nChanged\n")
        try up.commit("managed conflict")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        let automatic = t.ops.previewPackSync(check, automatic: true)
        try #require(automatic.plan.blocker != nil && automatic.plan.steps.isEmpty)
        let conflict = try #require(automatic.conflicts.first)
        #expect(conflict.managed == existing)
        #expect(!Differ.compare(old: try #require(conflict.paths.first), new: conflict.skill.path).isEmpty)
        let stale = t.ops.planSyncPack(check, choices: [conflict: .separate])
        try #require(stale.blocker == nil)
        try t.box.skill(".codex/skills", conflict.alternate)
        #expect(throws: (any Error).self) { try t.ops.execute(stale) }
        #expect(t.ops.store.readLock().skills["shared"] == existing)
        #expect(t.ops.store.readLock().skills[conflict.alternate] == nil)
        #expect(!FileManager.default.fileExists(atPath: t.ops.store.skillDir(conflict.alternate).path))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func highRiskChangesStayInReview() throws {
        let (t, up, checker) = try installed()
        let pack = try #require(SkillPack.indexed(in: t.ops.store.readLock())["b"])
        try t.ops.execute(t.ops.planPackSettings(pack, policy: .automatic))
        try up.write("skills/c/SKILL.md", "---\nname: c\ndescription: Test\n---\nThis example mentions sudo.\n")
        try up.commit("requires review")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        let automatic = t.ops.planSyncPack(check, automatic: true)
        #expect(automatic.blocker != nil)
        #expect(automatic.steps.isEmpty)
        let manual = t.ops.planSyncPack(check)
        #expect(manual.blocker == nil)
        #expect(manual.preview.contains { $0.kind == .warning && $0.text.contains("SKILL.md") })
        #expect(!t.isLink(".codex/skills/c"))
    }

    @Test func linkAndDirectoryAddedOnOpposingSidesAreAConflict() throws {
        let box = try Sandbox()
        for root in ["base", "mine", "upstream"] { try box.skill(root, "demo") }
        try FileManager.default.createDirectory(atPath: box.path("other"), withIntermediateDirectories: true)
        try box.link("mine/demo/notes", to: box.path("other"))
        try box.skill("upstream/demo", "notes")
        let merged = try Merger.merge(base: box.path("base/demo"), local: box.path("mine/demo"),
                                      new: box.path("upstream/demo"), into: box.root.appendingPathComponent("merged"))
        #expect(!merged.conflicts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.path("other/SKILL.md")))
        #expect(!FileManager.default.fileExists(atPath: box.path("merged/notes")))
    }

    @Test func invalidGeneratedTextIsRejected() {
        let header = "---\nname: demo\ndescription: Example\n---\n"
        #expect(SkillAssistant.accepts(header + "Instructions", name: "demo"))
        #expect(SkillAssistant.accepts(header + "Heading\n=======\n", name: "demo"))
        #expect(!SkillAssistant.accepts(header, name: "other"))
        #expect(!SkillAssistant.accepts(header + "<<<<<<<", name: "demo"))
    }
}
