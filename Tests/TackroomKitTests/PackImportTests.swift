import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct PackImportTests {
    private func plan(_ t: OpsBox, keep: Bool = true, binding: SkillPack? = nil) -> Plan {
        t.ops.planPackImport(SkillFinder.find(in: t.box.path("upstream")), harnesses: ["claude-code"],
                             source: "github:acme/pack", commit: "abc123", binding: binding, keepEdits: keep)
    }

    @Test func divergentCopiesBecomeVariantsAndUndoRestoresEveryOriginal() throws {
        let t = try OpsBox()
        let a = try t.box.skill(".codex/skills", "code-review", description: "codex")
        let b = try t.box.skill(".claude/skills", "code-review", description: "claude")
        let c = t.box.path(".codex/skills/duplicate")
        try FileManager.default.copyItem(atPath: a, toPath: c)
        let before = try [a, b, c].map { try Scanner.removalFingerprint(at: $0) }
        try t.box.skill("upstream", "code-review", description: "upstream")
        try t.box.skill("upstream", "new")
        let proposal = plan(t)
        try #require(proposal.blocker == nil)
        try t.ops.execute(proposal)
        let lock = t.ops.store.readLock()
        let skill = try #require(lock.skills["code-review"])
        #expect(Set(skill.harnesses) == ["codex", "claude-code"])
        #expect(skill.variants?.count == 2)
        #expect(lock.skills["new"]?.harnesses == ["claude-code"])
        #expect(lock.skills["new"]?.pack == skill.pack)
        #expect(t.isLink(".codex/skills/code-review"))
        #expect(t.isLink(".claude/skills/code-review"))
        #expect(!FileManager.default.fileExists(atPath: c))
        #expect(Paths.pointsTo(a, t.ops.store.variantDir("code-review", harness: "codex").path))
        #expect(Paths.pointsTo(b, t.ops.store.variantDir("code-review", harness: "claude-code").path))
        let item = try #require(Activity.load(store: t.ops.store).first)
        let undo = t.ops.planUndo(item)
        try #require(undo.blocker == nil)
        try t.ops.execute(undo)
        let after = try [a, b, c].map { try Scanner.removalFingerprint(at: $0) }
        #expect(before == after)
        #expect(t.ops.store.readLock().skills.isEmpty)
        #expect(!t.isLink(".claude/skills/new"))
        #expect(!FileManager.default.fileExists(atPath: t.ops.store.variantDir("code-review", harness: "codex").path))
    }

    @Test func overwritePreservesTargetsAndUndoRestoresEdits() throws {
        let t = try OpsBox()
        let a = try t.box.skill(".codex/skills", "old", description: "custom")
        let before = try Scanner.removalFingerprint(at: a)
        let source = try t.box.skill("upstream", "old", description: "stock")
        try t.ops.execute(plan(t, keep: false))
        let member = try #require(t.ops.store.readLock().skills["old"])
        #expect(member.variants == nil)
        #expect(member.harnesses == ["codex"])
        #expect(Paths.pointsTo(a, t.ops.store.skillDir("old").path))
        #expect(Scanner.hashFolder(a).0 == Scanner.hashFolder(source).0)
        let activity = try #require(Activity.load(store: t.ops.store).first)
        try t.ops.execute(t.ops.planUndo(activity))
        #expect(try Scanner.removalFingerprint(at: a) == before)
    }

    @Test func adoptThenBindKeepsTheCurrentScopeAndDirtyBase() throws {
        let t = try OpsBox()
        let path = try t.box.skill(".codex/skills", "existing", description: "old")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("existing"))))
        let before = t.ops.store.readLock()
        let upstream = try t.box.skill("upstream", "existing", description: "official")
        try t.box.skill(".codex/skills", "existing", description: "edits after adoption")
        let local = Scanner.hashFolder(path).0
        try t.ops.execute(plan(t))
        let member = try #require(t.ops.store.readLock().skills["existing"])
        #expect(member.harnesses == ["codex"])
        #expect(member.upstreamHash == Scanner.hashFolder(upstream).0)
        #expect(member.contentHash == local)
        #expect(member.hasLocalEdits == true)
        #expect(member.installationID == before.skills["existing"]?.installationID)
        let activity = try #require(Activity.load(store: t.ops.store).first)
        try t.ops.execute(t.ops.planUndo(activity))
        #expect(t.ops.store.readLock() == before)
        #expect(Scanner.hashFolder(path).0 == local)
        try t.ops.execute(plan(t, keep: false))
        #expect(Scanner.hashFolder(path).0 == Scanner.hashFolder(upstream).0)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(Scanner.hashFolder(path).0 == local)
    }

    @Test func localPackBindingRequiresAllOriginalMembers() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "first")
        try t.box.skill(".claude/skills", "second")
        let groups = try ["first", "second"].map { name in try #require(t.group(name)) }
        try t.ops.execute(t.ops.planLocalPack(groups, alias: "My Pack"))
        let original = t.ops.store.readLock()
        let pack = try #require(SkillPack.indexed(in: original)["first"])
        try t.box.skill("upstream", "first")
        #expect(plan(t, binding: pack).blocker != nil)
        try t.box.skill("upstream", "second")
        try t.box.skill("upstream", "third")
        try t.ops.execute(plan(t, binding: pack))
        let lock = t.ops.store.readLock()
        let linked = try #require(SkillPack.indexed(in: lock)["first"])
        #expect(linked.title == "My Pack")
        #expect(linked.remote == "https://github.com/acme/pack.git")
        #expect(linked.members == ["first", "second", "third"])
        #expect(lock.skills["first"]?.harnesses == ["codex"])
        #expect(lock.skills["second"]?.harnesses == ["claude-code"])
        #expect(lock.skills["third"]?.harnesses == ["claude-code"])
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.ops.store.readLock() == original)
    }

    @Test func externalLinksGitWorktreesAndAmbiguousCopiesAreNeverOverwrittenSilently() throws {
        let t = try OpsBox()
        try t.box.skill("upstream", "tool")
        let external = try t.box.skill("my-source", "tool")
        let path = t.box.path(".codex/skills/tool")
        try t.box.link(".codex/skills/tool", to: external)
        #expect(plan(t, keep: false).blocker != nil)
        try FileManager.default.removeItem(atPath: path)
        try t.box.skill(".codex/skills", "tool")
        try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: false)
        #expect(plan(t, keep: false).blocker != nil)
        try FileManager.default.removeItem(atPath: path + "/.git")
        try t.box.skill(".codex/skills/category", "tool", description: "other")
        #expect(plan(t).blocker != nil)
        #expect(!t.isLink(".codex/skills/tool"))
    }

    @Test func previewAndHistoryRejectChangesBeforeTouchingAnything() throws {
        let t = try OpsBox()
        try t.box.skill("upstream", "tool")
        try t.box.skill(".codex/skills", "tool")
        let stale = plan(t)
        try t.box.skill(".codex/skills", "tool", description: "changed")
        #expect(throws: (any Error).self) { try t.ops.execute(stale) }
        #expect(!t.isLink(".codex/skills/tool"))
        #expect(t.ops.store.readLock().skills.isEmpty)
        try t.ops.execute(plan(t))
        let activity = try #require(Activity.load(store: t.ops.store).first)
        let undo = t.ops.planUndo(activity)
        try #require(undo.blocker == nil)
        try t.box.skill(".codex/skills", "tool", description: "changed again")
        #expect(throws: (any Error).self) { try t.ops.execute(undo) }
        #expect(t.ops.planUndo(activity).blocker != nil)
        #expect(t.isLink(".codex/skills/tool"))
    }

    @Test func replacingABoundVariantClearsOldAuthorizationAndRestoresBothOnUndo() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "review")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("review"))))
        let fork = try t.box.skill("fork", "review", description: "custom")
        try t.ops.execute(t.ops.planVariant("review", harness: "codex", from: fork))
        var original = t.ops.store.readLock()
        original.skills["review"]?.readaptations = ["codex": "old-approval"]
        try t.ops.store.writeLock(original)
        let source = try t.box.skill("upstream", "review", description: "new")
        try t.ops.execute(plan(t, keep: false))
        let variant = t.ops.store.variantDir("review", harness: "codex").path
        #expect(Scanner.hashFolder(variant).0 == Scanner.hashFolder(source).0)
        #expect(t.ops.store.readLock().skills["review"]?.readaptations == nil)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.ops.store.readLock() == original)
        #expect(Scanner.hashFolder(variant).0 == Scanner.hashFolder(fork).0)
    }

    @Test func interruptionUsesApprovedCopiesAndPreservesTheUserOriginal() throws {
        let t = try OpsBox(failTrash: true)
        let local = try t.box.skill(".codex/skills", "index", description: "user version")
        let before = try Scanner.removalFingerprint(at: local)
        try t.box.skill("upstream", "index")
        #expect(throws: (any Error).self) { try t.ops.execute(plan(t)) }
        try #require(t.ops.pendingPlan() != nil)
        try FileManager.default.removeItem(atPath: t.box.path("upstream"))
        var resumed = t.ops
        let trash = t.box.path(".Trash")
        resumed.trash = { item in try FileManager.default.moveItem(atPath: item.path, toPath: trash + "/" + UUID().uuidString) }
        try resumed.resumePending()
        #expect(t.isLink(".codex/skills/index"))
        try resumed.execute(resumed.planUndo(try #require(Activity.load(store: resumed.store).first)))
        #expect(try Scanner.removalFingerprint(at: local) == before)
    }

    @Test func newGitWorktreeAndHijackedBackupBlockWriting() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "index")
        try t.box.skill("upstream", "index")
        let preview = plan(t)
        try FileManager.default.createDirectory(atPath: t.box.path(".codex/.git"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try t.ops.execute(preview) }
        #expect(t.ops.pendingPlan() == nil)
        #expect(!t.isLink(".codex/skills/index"))
        try FileManager.default.removeItem(atPath: t.box.path(".codex/.git"))
        try t.ops.execute(plan(t))
        let item = try #require(Activity.load(store: t.ops.store).first)
        guard case .packImport(_, let id) = item.op else { Issue.record("Missing import receipt"); return }
        let folder = t.ops.store.root.appendingPathComponent("imports/\(id.uuidString)/1")
        try "modified".write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        #expect(t.ops.planUndo(item).blocker != nil)
        #expect(t.isLink(".codex/skills/index"))
    }
}
