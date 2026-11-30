import Foundation
import Testing
@testable import TackroomKit

/// DeepSeek Harness: Tackroom writes links into ~/.dsh/skills.
@Suite(.serialized) struct DSHWriteTests {
    @Test func adoptsFromTheDSHFolderAndTogglesIt() throws {
        let t = try OpsBox(withDSH: true)
        try t.box.skill(".dsh/skills", "tk-dsh")
        let plan = t.ops.planAdopt(try #require(t.group("tk-dsh")))
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(t.isLink(".dsh/skills/tk-dsh"))
        #expect(t.ops.store.readLock().skills["tk-dsh"]?.harnesses == ["deepseek"])
        #expect(t.group("tk-dsh")?.activeHarnessIDs == ["deepseek"])

        try t.ops.execute(t.ops.planToggle("tk-dsh", harness: "codex", on: true))
        #expect(t.isLink(".codex/skills/tk-dsh"))
        try t.ops.execute(t.ops.planToggle("tk-dsh", harness: "deepseek", on: false))
        #expect(!FileManager.default.fileExists(atPath: t.box.path(".dsh/skills/tk-dsh")))
        #expect(t.ops.store.readLock().skills["tk-dsh"]?.harnesses == ["codex"])
    }

    @Test func turningOffSaysWhichCopyDSHFallsBackTo() throws {
        let t = try OpsBox(withDSH: true)
        try t.box.skill(".dsh/skills", "tk-dsh-fall")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-dsh-fall"))))
        try t.box.skill(".agents/skills", "tk-dsh-fall")
        let off = t.ops.planToggle("tk-dsh-fall", harness: "deepseek", on: false)
        #expect(off.preview.contains { $0.kind == .warning && $0.text.hasPrefix("關閉後 DSH 會改用") && $0.text.contains(".agents/skills/tk-dsh-fall") })
        // Its own folder beats ~/.agents/skills, so turning it on needs no note.
        try t.ops.execute(off)
        #expect(!t.ops.planToggle("tk-dsh-fall", harness: "deepseek", on: true).preview.contains { $0.kind == .warning })
        #expect(t.ops.planRemove("tk-dsh-fall").preview.isEmpty == false)
    }

    @Test func aSingleFileSkillOfTheSameNameBlocksTurningOn() throws {
        let t = try OpsBox(withDSH: true)
        try t.box.skill(".codex/skills", "tk-dsh-flat")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-dsh-flat"))))
        try FileManager.default.createDirectory(atPath: t.box.path(".dsh/skills"), withIntermediateDirectories: true)
        try "---\nname: tk-dsh-flat\ndescription: x\n---\n".write(toFile: t.box.path(".dsh/skills/tk-dsh-flat.md"), atomically: true, encoding: .utf8)
        #expect(t.ops.planToggle("tk-dsh-flat", harness: "deepseek", on: true).blocker?.contains("tk-dsh-flat.md") == true)
    }

    @Test func flatDocumentSharesItsBytesAndRestoresOriginalShape() throws {
        let t = try OpsBox(withDSH: true)
        let fm = FileManager.default
        let file = t.box.path(".dsh/skills/alias.md")
        try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let bytes = Data("---\nname: shared\ndescription: d\n---\nbody\n".utf8)
        try bytes.write(to: URL(fileURLWithPath: file))
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("shared"))))
        let adopted = try #require(Activity.load(store: t.ops.store).first)
        try t.ops.execute(t.ops.planToggle("shared", harness: "claude-code", on: true))
        let claude = t.box.path(".claude/skills/shared")
        #expect(Paths.realpath(claude + "/SKILL.md") == Paths.realpath(file))
        #expect(t.group("shared")?.distinctCopies.count == 1)
        #expect(t.group("shared")?.issues.isEmpty == true)
        #expect(t.ops.store.driftedNames(t.ops.store.readLock()).isEmpty)
        try t.ops.execute(t.ops.planToggle("shared", harness: "deepseek", on: false))
        try t.ops.execute(t.ops.planToggle("shared", harness: "deepseek", on: true))
        try t.ops.execute(t.ops.planRemove("shared"))
        #expect(!fm.fileExists(atPath: claude))
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(Set(try #require(t.group("shared")).activeHarnessIDs) == ["deepseek", "claude-code"])
        try t.ops.execute(t.ops.planUndo(adopted))
        // An undo knows what it reversed even when that entry is past the loaded ones.
        let recent = Activity.load(store: t.ops.store, limit: 1)
        #expect(recent.first?.undid?.skillNames.contains("shared") == true)
        #expect(!t.isLink(".dsh/skills/alias.md") && !t.isLink(".claude/skills/shared"))
        #expect(try Data(contentsOf: URL(fileURLWithPath: file)) == bytes)
    }

    @Test func legacyFlatFileLinkIsRepairedOnlyWhenStillOwned() throws {
        let t = try OpsBox(withDSH: true)
        let fm = FileManager.default
        let file = t.box.path(".dsh/skills/shared.md")
        try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "---\nname: shared\ndescription: d\n---\n".write(toFile: file, atomically: true, encoding: .utf8)
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("shared"))))
        try t.ops.execute(t.ops.planToggle("shared", harness: "claude-code", on: true))
        let claude = t.box.path(".claude/skills/shared")
        try fm.removeItem(atPath: claude)
        try fm.createSymbolicLink(atPath: claude, withDestinationPath: t.box.path("another-file"))
        try t.ops.repairLegacyFlatLinks()
        #expect(try fm.destinationOfSymbolicLink(atPath: claude) == t.box.path("another-file"))
        try fm.removeItem(atPath: claude)
        try fm.createSymbolicLink(atPath: claude, withDestinationPath: t.ops.store.skillDir("shared").path)
        try t.ops.repairLegacyFlatLinks()
        #expect(Paths.realpath(claude + "/SKILL.md") == Paths.realpath(file))
        #expect(Set(try #require(t.group("shared")).activeHarnessIDs) == ["deepseek", "claude-code"])
    }

    @Test func projectCopiesGoToTheDSHFolder() throws {
        let t = try OpsBox(withDSH: true)
        let dirs = Project(name: "p", path: "/p").targets(adapters: t.adapters, harnesses: ["deepseek"], name: "x").map(\.dir)
        #expect(dirs == ["/p/.dsh/skills/x"])
    }
}
