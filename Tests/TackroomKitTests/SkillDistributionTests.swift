import Foundation
import Testing
@testable import TackroomKit

struct SkillDistributionTests {
    @Test func aProjectLinkToAManagedMarkdownFileIsShared() throws {
        let t = try OpsBox(withDSH: true)
        let project = Project(name: "P", path: t.box.path("P"))
        for path in [project.path, t.box.path(".dsh/skills")] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        try t.ops.projectList.save([project])
        try "---\nname: shared\ndescription: demo\n---\n".write(toFile: t.box.path(".dsh/skills/shared.md"),
                                                               atomically: true, encoding: .utf8)
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("shared"))))
        let change = ToggleChange(name: "shared", harness: "codex", on: true)
        try t.ops.execute(t.ops.planProjectToggle([change], project: project))
        let results = Inventory.scan(adapters: t.adapters, project: project, codexDisabled: [])
        let group = try #require(Overview.groups(from: results).first { $0.name == "shared" })
        let entry = try #require(t.ops.store.readLock().skills["shared"])
        let dist = SkillDistribution(group: group, global: entry, store: t.ops.store, adapters: t.adapters)
        let entrance = try #require(dist.entrances.first { $0.projectID == project.id })
        #expect(entrance.version == .shared)
    }

    private func installed(_ ids: [String] = ["claude-code", "codex"], extra: [HarnessAdapter] = []) throws -> OpsBox {
        let t = try OpsBox(extra: extra)
        let folder = try t.box.skill("src", "demo")
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: folder), harnesses: ids, source: "local:demo"))
        return t
    }

    private func apply(_ plan: Plan, _ t: OpsBox) throws {
        try #require(plan.blocker == nil, "\(plan.blocker ?? "")")
        try t.ops.execute(plan)
    }

    @Test(arguments: [false, true])
    func receiptChangesOnlyTheSelectedPhysicalCopy(promote: Bool) throws {
        let t = try installed(["claude-code"], extra: [DefaultAdapters.cursor, DefaultAdapters.antigravity])
        let first = try t.box.skill(".gemini/config/skills", "demo", description: "other")
        let second = try t.box.skill(".cursor/skills", "demo", description: "other")
        let original = t.ops.store.skillDir("demo").path
        let previous = Scanner.hashFolder(original).0
        let alternate = Scanner.hashFolder(first).0
        var group = try #require(t.group("demo"))
        group.managementEntry = t.ops.store.readLock().skills["demo"]
        let entry = try #require(group.managementEntry)
        let base = try #require(t.ops.store.storedCopy(of: "demo", entry: entry))
        let selected = try #require(group.placements.first { $0.copy.resolvedPath == Paths.realpath(second) }?.copy)
        let plan = t.ops.planResolveCopy(group, shared: base, selected: selected, promote: promote)
        #expect(!t.isLink(".cursor/skills/demo"))
        try apply(plan, t)
        #expect(Paths.pointsTo(second, original))
        #expect(!t.isLink(".gemini/config/skills/demo"))
        #expect(Scanner.hashFolder(first).0 == alternate)
        #expect(Scanner.hashFolder(original).0 == (promote ? alternate : previous))
        let action = try #require(Activity.load(store: t.ops.store).first)
        try apply(t.ops.planUndo(action), t)
        #expect(!t.isLink(".cursor/skills/demo"))
        #expect(Scanner.hashFolder(second).0 == alternate)
        #expect(Scanner.hashFolder(original).0 == previous)
    }

    @Test(arguments: [false, true])
    func resetRestoresEditedVersionAndRejectsAnOccupiedDestination(independent: Bool) throws {
        let t = try installed()
        let store = t.ops.store
        try apply(independent ? t.ops.planIndependentVersion("demo", harness: "codex")
                              : t.ops.planVariant("demo", harness: "codex"), t)
        let fork = store.variantDir("demo", harness: "codex")
        let file = fork.appendingPathComponent("private.md")
        try "edited".write(to: file, atomically: true, encoding: .utf8)
        let rules = store.adaptationFile("demo", harness: "codex")
        if !independent {
            try FileManager.default.createDirectory(at: rules.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "local rules".write(to: rules, atomically: true, encoding: .utf8)
        }
        let prior = store.readLock()
        try apply(t.ops.planResetVariant("demo", harness: "codex"), t)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let action = try #require(Activity.load(store: store).first)
        try #require(action.canUndo)
        #expect(try store.git.run(["ls-files", "--", ".tackroom/variant-resets"]).isEmpty)
        let undo = t.ops.planUndo(action)
        try #require(undo.blocker == nil)
        try FileManager.default.createDirectory(at: fork, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try t.ops.execute(undo) }
        #expect(Paths.pointsTo(t.box.path(".codex/skills/demo"), store.skillDir("demo").path))
        try FileManager.default.removeItem(at: fork)
        try apply(t.ops.planUndo(action), t)
        #expect(store.readLock() == prior)
        #expect(Paths.pointsTo(t.box.path(".codex/skills/demo"), fork.path))
        #expect(try String(contentsOf: file, encoding: .utf8) == "edited")
        if !independent { #expect(try String(contentsOf: rules, encoding: .utf8) == "local rules") }
    }

    @Test func readersFollowRealEntrances() throws {
        let t = try installed(["codex"], extra: [DefaultAdapters.cursor])
        let store = t.ops.store
        let dist = SkillDistribution(group: try #require(t.group("demo")), global: store.readLock().skills["demo"],
                                     store: store, adapters: t.adapters)
        #expect(dist.configured == ["codex"])
        #expect(dist.readers == ["codex", "cursor"])
        #expect(dist.physicalCopies == 1)
        #expect(dist.entrances.first?.indirectReaders == ["cursor"])
        #expect(dist.entrances.first?.version == .shared)
        let blocked = t.ops.planOnly("demo", harness: "codex")
        #expect(blocked.blocker?.contains("Cursor") == true)
    }

    @Test func onlyOneChangesLinksAndIsUndoable() throws {
        let t = try installed()
        try apply(t.ops.planOnly("demo", harness: "codex"), t)
        #expect(t.group("demo")?.activeHarnessIDs == ["codex"])
        let action = try #require(Activity.load(store: t.ops.store).first)
        try apply(t.ops.planUndo(action),t)
        #expect(t.isLink(".claude/skills/demo") && t.isLink(".codex/skills/demo"))
    }

    @Test func newProjectCopyBlocksAnOldExclusivePreview() throws {
        let t = try installed()
        let plan = t.ops.planOnly("demo", harness: "claude-code")
        try #require(plan.blocker == nil)
        try t.box.skill("repo/.agents/skills", "demo")
        try t.ops.projectList.save([Project(name: "Repo", path: t.box.path("repo"))])
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.isLink(".codex/skills/demo"))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func consolidateAndUndoPreserveOriginals() throws {
        let t = try installed(["codex"])
        let folder = try t.box.skill(".claude/skills", "demo")
        let group = try #require(t.group("demo"))
        let plan = t.ops.planConsolidateCopies(group)
        try apply(plan, t)
        #expect(Paths.pointsTo(folder, t.ops.store.skillDir("demo").path))
        #expect(t.ops.store.readLock().skills["demo"]?.harnesses.contains("claude-code") == true)
        let action = try #require(Activity.load(store: t.ops.store).first)
        try apply(t.ops.planUndo(action),t)
        #expect(!t.isLink(".claude/skills/demo"))
        #expect(FileManager.default.fileExists(atPath: folder + "/SKILL.md"))
        #expect(t.ops.store.readLock().skills["demo"]?.harnesses == ["codex"])
    }

    @Test func consolidationRefusesDifferencesAndRaces() throws {
        let t = try installed(["codex"])
        let path = try t.box.skill(".claude/skills", "demo")
        let group = try #require(t.group("demo"))
        let plan = t.ops.planConsolidateCopies(group)
        try #require(plan.blocker == nil)
        try "local".write(toFile: path + "/new", atomically: true, encoding: .utf8)
        #expect(t.ops.planConsolidateCopies(group).blocker != nil)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(!t.isLink(".claude/skills/demo"))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func independentChangesMergeOnceAndUndo() throws {
        let t = try installed()
        let store = t.ops.store
        let shared = store.skillDir("demo")
        let fork = store.variantDir("demo", harness: "codex")
        try apply(t.ops.planIndependentVersion("demo", harness: "codex"), t)
        let first = try #require(store.readLock().skills["demo"])
        #expect(first.independentBases?["codex"] != nil)
        let file = fork.appendingPathComponent("private.md")
        try "branch".write(to: file, atomically: true, encoding: .utf8)
        try "common".write(to: shared.appendingPathComponent("common.md"), atomically: true, encoding: .utf8)
        var preview: [PreviewLine] = []
        var entry = first
        #expect(try t.ops.variantUpdates("demo", oldBase: shared.path, newBase: t.box.path("src/demo"), entry: &entry, preview: &preview).isEmpty)
        try apply(t.ops.planMergeIndependentVersion("demo", harness: "codex"),t)
        #expect(try String(contentsOf: shared.appendingPathComponent("private.md"), encoding: .utf8) == "branch")
        #expect(try String(contentsOf: shared.appendingPathComponent("common.md"), encoding: .utf8) == "common")
        #expect(!FileManager.default.fileExists(atPath: fork.appendingPathComponent("common.md").path))
        #expect(t.ops.planMergeIndependentVersion("demo", harness: "codex").blocker != nil)
        let action = try #require(Activity.load(store: store).first)
        try apply(t.ops.planUndo(action), t)
        #expect(store.readLock().skills["demo"] == first)
        #expect(!FileManager.default.fileExists(atPath: shared.appendingPathComponent("private.md").path))
        #expect(try String(contentsOf: file, encoding: .utf8) == "branch")
        try apply(t.ops.planResetVariant("demo", harness: "codex"), t)
        #expect(store.readLock().skills["demo"]?.independentBases == nil)
        #expect(Paths.pointsTo(t.box.path(".codex/skills/demo"), shared.path))
    }

    @Test func mergeBlocksOverlappingEditsAndStalePreview() throws {
        let t = try installed()
        try apply(t.ops.planIndependentVersion("demo", harness: "codex"),t)
        let file = t.ops.store.variantDir("demo", harness: "codex").appendingPathComponent("notes")
        let other = t.ops.store.skillDir("demo").appendingPathComponent("notes")
        try "branch".write(to: file, atomically: true, encoding: .utf8)
        let plan = t.ops.planMergeIndependentVersion("demo", harness: "codex")
        try #require(plan.blocker == nil, "\(plan.blocker ?? "")")
        try "original".write(to: other, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.pendingPlan() == nil)
        let conflict = t.ops.planMergeIndependentVersion("demo", harness: "codex")
        #expect(conflict.blocker != nil && conflict.preview.contains { $0.text == "notes" })
        #expect(try String(contentsOf: other, encoding: .utf8) == "original")
    }

    @Test func exclusiveCanSwitchToAnAgentThatWasOff() throws {
        let t = try installed(["claude-code"])
        try apply(t.ops.planOnly("demo", harness: "codex"), t)
        #expect(t.group("demo")?.activeHarnessIDs == ["codex"])
        #expect(t.ops.planOnly("demo", harness: "codex").blocker != nil)
    }

    @Test func changedForkDoesNotPublishAStaleMerge() throws {
        let t = try installed()
        try apply(t.ops.planIndependentVersion("demo", harness: "codex"), t)
        let file = t.ops.store.variantDir("demo", harness: "codex").appendingPathComponent("notes")
        try "one".write(to: file, atomically: true, encoding: .utf8)
        let plan = t.ops.planMergeIndependentVersion("demo", harness: "codex")
        try #require(plan.blocker == nil)
        try "two".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(!FileManager.default.fileExists(atPath: t.ops.store.skillDir("demo").path + "/notes"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "two")
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func recursiveReaderBlocksEvenBeforeEntranceExists() throws {
        var reader = DefaultAdapters.cursor
        reader.roots = [SkillRoot("~/.codex", .global, rank: 1, searchDepth: .recursive)]
        let t = try installed(["claude-code"], extra: [reader])
        #expect(t.ops.planOnly("demo", harness: "codex").blocker?.contains("Cursor") == true)
        #expect(!t.isLink(".codex/skills/demo"))
        #expect(t.isLink(".claude/skills/demo"))
    }

    @Test func movingIndirectReaderToOwnEntranceHasOneFinalImpact() throws {
        let t = try installed(extra: [DefaultAdapters.cursor])
        let plan = t.ops.planOnly("demo", harness: "cursor")
        let warnings = plan.preview.filter { $0.kind == .warning }
        #expect(warnings.count == 1)
        #expect(!warnings.contains { $0.text.contains("Cursor") })
        try apply(plan, t)
        #expect(t.group("demo")?.activeHarnessIDs == ["cursor"])
    }

    @Test(arguments: [false, true])
    func exclusiveRechecksOldEntranceBeforeAddingAnother(retarget: Bool) throws {
        let t = try installed(["claude-code"])
        let plan = t.ops.planOnly("demo", harness: "codex")
        try #require(plan.blocker == nil)
        let old = t.box.path(".claude/skills/demo")
        try FileManager.default.removeItem(atPath: old)
        if retarget { try t.box.link(".claude/skills/demo", to: t.box.path("other")) }
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(!t.isLink(".codex/skills/demo"))
        #expect(t.ops.pendingPlan() == nil)
        #expect(t.ops.store.readLock().skills["demo"]?.harnesses == ["claude-code"])
    }
}
