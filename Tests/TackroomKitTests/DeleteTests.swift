import Foundation
import Testing
@testable import TackroomKit

/// 「刪除」 and 「從 agent 移除」: previewed, moved to the Trash, restored from Activity.
@Suite(.serialized) struct DeleteTests {
    private func exists(_ t: OpsBox, _ rel: String) -> Bool {
        FileManager.default.fileExists(atPath: t.box.path(rel)) || t.isLink(rel)
    }

    @Test func replacedManagedFilesInvalidateEveryMemberBeforeTrash() throws {
        let t = try OpsBox()
        for name in ["first", "second"] {
            try t.box.skill(".codex/skills", name)
            try t.ops.execute(t.ops.planAdopt(try #require(t.group(name))))
        }
        let review = t.ops.prepareDelete([try #require(t.group("first")), try #require(t.group("second"))])
        let replacement = t.ops.store.skillDir("second").appendingPathComponent("SKILL.md")
        try "updated".write(to: replacement, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.delete(review) }
        #expect(t.isLink(".codex/skills/first") && t.isLink(".codex/skills/second"))
        #expect(t.ops.pendingPlan() == nil)
        #expect(try String(contentsOf: replacement, encoding: .utf8) == "updated")
    }

    @Test func readOnlyReaderKeepsItsOwnCopyAndPath() throws {
        var hermes = DefaultAdapters.hermes
        hermes.writeDir = nil
        let t = try OpsBox(extra: [hermes])
        try t.box.skill(".codex/skills", "tool")
        let kept = try t.box.skill(".hermes/skills", "tool")
        let review = t.ops.prepareDelete([try #require(t.group("tool"))])
        #expect(review.confirmation.title == "刪除「tool」（部分）")
        #expect(review.sections.first?.keeping.first?.paths == [kept])
        #expect(review.sections.first?.losing.first?.id == "codex")
        try t.ops.delete(review)
        #expect(t.group("tool")?.activeHarnessIDs == ["hermes"])
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.group("tool")?.activeHarnessIDs.count == 2)
    }

    @Test func failureNamesCompletedAndUnfinishedItems() throws {
        let t = try OpsBox()
        for name in ["first", "second"] { try t.box.skill(".codex/skills", name) }
        let review = t.ops.prepareDelete([try #require(t.group("first")), try #require(t.group("second"))])
        var ops = t.ops
        let trash = ops.trash
        ops.trash = { url in
            if url.lastPathComponent == "second" { throw FoundSkill.changed }
            try trash(url)
        }
        do { try ops.delete(review); Issue.record("Expected failure") }
        catch { #expect(error.localizedDescription.contains("已完成：刪除 first。第 2 項「刪除 second」")) }
        #expect(t.group("first") == nil && t.group("second") != nil)
        try t.ops.resumePending()
        try t.ops.undoBatch(try t.ops.prepareUndoBatch(try #require(review.batch)))
        #expect(t.group("first") != nil && t.group("second") != nil)
    }

    @Test func anUnmanagedSkillIsDeletedEverywhereAndComesBackExactly() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "tk-del")
        try t.box.skill(".codex/skills", "tk-del")
        try "mine".write(toFile: t.box.path(".codex/skills/tk-del/notes.md"), atomically: true, encoding: .utf8)
        let review = t.ops.prepareDelete([try #require(t.group("tk-del"))])
        #expect(review.confirmation.blocker == nil)
        #expect(review.batch == nil)
        #expect(review.sections.first?.lines.contains { $0.text.contains("Claude Code、Codex") } == true)
        try t.ops.delete(review)
        #expect(!exists(t, ".claude/skills/tk-del") && !exists(t, ".codex/skills/tk-del"))
        #expect(t.group("tk-del") == nil)

        let entry = try #require(Activity.load(store: t.ops.store).first)
        #expect(entry.title == "刪除 tk-del")
        try t.ops.execute(t.ops.planUndo(entry))
        #expect(!t.isLink(".codex/skills/tk-del"))
        #expect((try? String(contentsOfFile: t.box.path(".codex/skills/tk-del/notes.md"), encoding: .utf8)) == "mine")
        #expect(exists(t, ".claude/skills/tk-del/SKILL.md"))
    }

    @Test func aLinkIntoTheUsersOwnFolderGoesButTheFolderStays() throws {
        let t = try OpsBox()
        let real = try t.box.skill("dev", "tk-own")
        try FileManager.default.createDirectory(atPath: t.box.path(".codex/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: t.box.path(".codex/skills/tk-own"), withDestinationPath: real)
        let review = t.ops.prepareDelete([try #require(t.group("tk-own"))])
        #expect(review.sections[0].lines.contains { $0.kind == .keep })
        try t.ops.delete(review)
        #expect(!t.isLink(".codex/skills/tk-own"))
        #expect(FileManager.default.fileExists(atPath: real + "/SKILL.md"))
    }

    @Test func aManagedSkillWithAnExtraCopyRunsAsOneBatch() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-both")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-both"))))
        try t.box.skill(".claude/skills", "tk-both", description: "a different copy")
        let review = t.ops.prepareDelete([try #require(t.group("tk-both"))])
        #expect(review.confirmation.blocker == nil)
        let batch = try #require(review.batch)
        try t.ops.delete(review)
        #expect(t.ops.store.readLock().skills["tk-both"] == nil)
        #expect(!exists(t, ".claude/skills/tk-both") && !exists(t, ".codex/skills/tk-both"))

        try t.ops.undoBatch(try t.ops.prepareUndoBatch(batch))
        #expect(t.ops.store.readLock().skills["tk-both"] != nil)
        #expect(t.isLink(".codex/skills/tk-both"))
        #expect(exists(t, ".claude/skills/tk-both/SKILL.md") && !t.isLink(".claude/skills/tk-both"))
    }

    @Test func removingFromOneAgentLeavesTheOther() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "tk-one")
        try t.box.skill(".codex/skills", "tk-one")
        let group = try #require(t.group("tk-one"))
        let codex = try #require(group.placements.first { $0.harnessID == "codex" }).copy.entryPath
        let plan = t.ops.planRemoveCopies(group, entry: codex)
        #expect(plan.blocker == nil)
        #expect(plan.confirmTitle == "移除")
        try t.ops.execute(plan)
        #expect(!exists(t, ".codex/skills/tk-one"))
        #expect(exists(t, ".claude/skills/tk-one/SKILL.md"))
    }

    @Test func changesAfterThePreviewStopTheDeletion() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-late-del")
        let review = t.ops.prepareDelete([try #require(t.group("tk-late-del"))])
        try "changed".write(toFile: t.box.path(".codex/skills/tk-late-del/extra.md"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.delete(review) }
        #expect(exists(t, ".codex/skills/tk-late-del/extra.md"))
    }

    @Test func severalSkillsAreRestoredTogether() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-a")
        try t.box.skill(".codex/skills", "tk-b")
        let review = t.ops.prepareDelete([try #require(t.group("tk-a")), try #require(t.group("tk-b"))])
        #expect(review.confirmation.title == "刪除 2 個 skill")
        try t.ops.delete(review)
        #expect(t.group("tk-a") == nil && t.group("tk-b") == nil)
        try t.ops.undoBatch(try t.ops.prepareUndoBatch(try #require(review.batch)))
        #expect(t.group("tk-a") != nil && t.group("tk-b") != nil)
    }

    @Test func aFolderAnotherAgentLinksToIsNotRemovedFromOneAgent() throws {
        let t = try OpsBox()
        let real = try t.box.skill(".claude/skills", "tk-linked")
        try FileManager.default.createDirectory(atPath: t.box.path(".codex/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: t.box.path(".codex/skills/tk-linked"), withDestinationPath: real)
        let group = try #require(t.group("tk-linked"))
        let claude = try #require(group.placements.first { $0.harnessID == "claude-code" }).copy.entryPath
        let plan = t.ops.planRemoveCopies(group, entry: claude)
        #expect(plan.blocker?.contains("Codex") == true)
        // Deleting everywhere takes the link too, so it may go.
        #expect(t.ops.prepareDelete([group]).confirmation.blocker == nil)
    }

    @Test func aFolderHoldingAnotherSkillStays() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "tk-parent")
        try t.box.skill(".claude/skills/tk-parent/inner", "tk-child")
        let review = t.ops.prepareDelete([try #require(t.group("tk-parent"))])
        #expect(review.confirmation.blocker?.contains("tk-child") == true)
    }

    @Test func aFolderTurnedIntoALinkAfterThePreviewStopsTheDeletion() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-swap")
        let review = t.ops.prepareDelete([try #require(t.group("tk-swap"))])
        let moved = t.box.path("elsewhere/tk-swap")
        try FileManager.default.createDirectory(atPath: t.box.path("elsewhere"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: t.box.path(".codex/skills/tk-swap"), toPath: moved)
        try FileManager.default.createSymbolicLink(atPath: t.box.path(".codex/skills/tk-swap"), withDestinationPath: moved)
        #expect(throws: (any Error).self) { try t.ops.delete(review) }
        #expect(FileManager.default.fileExists(atPath: moved + "/SKILL.md"))
        // Stopped before anything was written: no unfinished operation is left behind.
        #expect(!FileManager.default.fileExists(atPath: t.ops.pendingURL.path))
    }

    @Test func aLinkChangedAfterThePreviewLeavesNoUnfinishedOperation() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "tk-mix")
        let real = try t.box.skill("dev", "tk-mix")
        try FileManager.default.createDirectory(atPath: t.box.path(".codex/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: t.box.path(".codex/skills/tk-mix"), withDestinationPath: real)
        let review = t.ops.prepareDelete([try #require(t.group("tk-mix"))])
        #expect(review.confirmation.blocker == nil)
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/tk-mix"))
        try FileManager.default.createSymbolicLink(atPath: t.box.path(".codex/skills/tk-mix"), withDestinationPath: t.box.path("dev"))
        #expect(throws: (any Error).self) { try t.ops.delete(review) }
        #expect(!FileManager.default.fileExists(atPath: t.ops.pendingURL.path))
        #expect(FileManager.default.fileExists(atPath: t.box.path(".claude/skills/tk-mix/SKILL.md")))
    }

    @Test func aCopyThatCannotGoStopsTheWholeDeletionOfAManagedSkill() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-mixed")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-mixed"))))
        try t.box.skill(".claude/skills", "tk-mixed", description: "another copy")
        try t.box.skill(".claude/skills/tk-mixed/inner", "tk-inner")
        let review = t.ops.prepareDelete([try #require(t.group("tk-mixed"))])
        #expect(review.confirmation.blocker?.contains("tk-inner") == true)
    }
}
