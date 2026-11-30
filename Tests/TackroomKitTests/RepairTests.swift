import Foundation
import Testing
@testable import TackroomKit

/// 「修好它」: each fix goes through a plan, is recorded and can be undone.
@Suite(.serialized) struct RepairTests {
    func link(_ t: OpsBox, _ rel: String, to target: String) throws {
        try FileManager.default.createDirectory(atPath: (t.box.path(rel) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: t.box.path(rel), withDestinationPath: target)
    }

    @Test func brokenLinkIsRemovedAndCanBeRestored() throws {
        let t = try OpsBox()
        let gone = t.box.path("nowhere/tk-broken")
        try link(t, ".claude/skills/tk-broken", to: gone)
        let group = try #require(t.group("tk-broken"))
        #expect(group.issues.contains(.brokenLink(entry: t.box.path(".claude/skills/tk-broken"))))
        let plan = t.ops.planRemoveBrokenLinks(group)
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(!t.isLink(".claude/skills/tk-broken"))
        let entry = try #require(Activity.load(store: t.ops.store).first)
        #expect(entry.title == "移除 tk-broken 失效的捷徑")
        // After Claude moved to another folder, nothing is put back in the old one.
        var moved = t.ops
        moved.adapters = moved.adapters.map { a in
            var a = a
            if a.id == "claude-code" { a.roots = a.roots.map { r in var r = r; if r.scope == .global { r.path = t.box.path("elsewhere") }; return r }; a.writeDir = t.box.path("elsewhere") }
            return a
        }
        #expect(moved.planUndo(entry).blocker != nil)
        try t.ops.execute(t.ops.planUndo(entry))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: t.box.path(".claude/skills/tk-broken"))) == gone)
    }

    @Test func extraLinkToTheSameCopyIsRemovedOnlyWhenNobodyLosesIt() throws {
        let t = try OpsBox()
        let real = try t.box.skill("dev", "tk-dup")
        try link(t, ".codex/skills/tk-dup", to: real)
        try link(t, ".agents/skills/tk-dup", to: real)
        let group = try #require(t.group("tk-dup"))
        #expect(group.issues.contains(.duplicate(harnessID: "codex")))
        let plan = t.ops.planRemoveDuplicateLinks(group, harness: "codex")
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(t.isLink(".codex/skills/tk-dup") != t.isLink(".agents/skills/tk-dup"))
        #expect(t.group("tk-dup")?.issues.contains(.duplicate(harnessID: "codex")) == false)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.isLink(".codex/skills/tk-dup") && t.isLink(".agents/skills/tk-dup"))
    }

    @Test func aLinkOthersPassThroughStays() throws {
        let t = try OpsBox()
        let real = try t.box.skill("dev", "tk-chain")
        try link(t, ".codex/skills/tk-chain", to: real)
        try link(t, ".agents/skills/tk-chain", to: t.box.path(".codex/skills/tk-chain"))
        let group = try #require(t.group("tk-chain"))
        let plan = t.ops.planRemoveDuplicateLinks(group, harness: "codex")
        #expect(!plan.preview.contains { $0.kind == .remove && $0.text.contains(".codex/skills/tk-chain") })
    }

    @Test func changesAfterThePreviewStopTheRepair() throws {
        let t = try OpsBox()
        let keep = try t.box.skill(".claude/skills", "tk-late", description: "new")
        try t.box.skill(".codex/skills", "tk-late", description: "old")
        let plan = t.ops.planUseOneCopy(try #require(t.group("tk-late")), keepPath: Paths.realpath(keep) ?? keep)
        try "changed".write(toFile: keep + "/extra.md", atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(!t.isLink(".codex/skills/tk-late"))
    }

    @Test func aSingleFileCannotStandInForFolders() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-flat")
        let file = t.box.path("dev/tk-flat.md")
        try FileManager.default.createDirectory(atPath: t.box.path("dev"), withIntermediateDirectories: true)
        try "---\nname: tk-flat\ndescription: x\n---\n".write(toFile: file, atomically: true, encoding: .utf8)
        #expect(t.ops.planUseOneCopy(try #require(t.group("tk-flat")), keepPath: file).blocker != nil)
    }

    @Test func oneCopyForEveryoneKeepsTheReplacedFolderForUndo() throws {
        let t = try OpsBox()
        let keep = try t.box.skill(".claude/skills", "tk-same", description: "new")
        try t.box.skill(".codex/skills", "tk-same", description: "old")
        try "mine".write(toFile: t.box.path(".codex/skills/tk-same/notes.md"), atomically: true, encoding: .utf8)
        let group = try #require(t.group("tk-same"))
        #expect(group.issues.contains(.versionsDiffer))
        let plan = t.ops.planUseOneCopy(group, keepPath: Paths.realpath(keep) ?? keep)
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(t.isLink(".codex/skills/tk-same"))
        #expect(t.group("tk-same")?.issues.contains(.versionsDiffer) == false)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(!t.isLink(".codex/skills/tk-same"))
        #expect((try? String(contentsOfFile: t.box.path(".codex/skills/tk-same/notes.md"), encoding: .utf8)) == "mine")
        #expect(t.group("tk-same")?.issues.contains(.versionsDiffer) == true)
    }
}
