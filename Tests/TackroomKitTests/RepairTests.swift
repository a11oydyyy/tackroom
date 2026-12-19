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

    @Test func repairingBrokenLinksPreviewsOtherReadersAndRestoresRelativeTargets() throws {
        var cursor = DefaultAdapters.cursor
        cursor.markers = []
        let t = try OpsBox(extra: [cursor])
        let path = t.box.path(".claude/skills/review")
        let prior = "../../old/review"
        try link(t, ".claude/skills/review", to: prior)
        let target = try t.box.skill("moved", "review")
        let group = try #require(t.group("review"))
        #expect(t.ops.canRepairBrokenLinks(group))
        let plan = t.ops.planRepairBrokenLinks(group, targetPath: target)
        #expect(plan.blocker == nil)
        #expect(plan.preview.filter { $0.kind == .change }.count == 1)
        #expect(plan.preview.contains { $0.text.contains(prior) && $0.text.contains("moved/review") })
        #expect(plan.preview.contains { $0.kind == .warning && $0.text.contains("Cursor") })
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == prior)
        try t.ops.execute(plan)
        #expect(Paths.realpath(path) == Paths.realpath(target))
        #expect(t.group("review")?.activeHarnessIDs.contains("claude-code") == true)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == prior)
        #expect(FileManager.default.fileExists(atPath: target + "/SKILL.md"))
    }

    @Test func brokenLinksRequireMatchingSkillFoldersAndPersonalUnmanagedEntries() throws {
        let t = try OpsBox()
        try link(t, ".claude/skills/review", to: t.box.path("old/review"))
        let group = try #require(t.group("review"))
        let other = try t.box.skill("moved", "other")
        let target = try t.box.skill("moved", "review")
        let managed = try t.box.skill(".tackroom/store/skills", "review")
        let malformed = try t.box.skill("invalid", "review", description: "")
        for invalid in [other, managed, malformed, t.box.path("moved"), target + "/SKILL.md"] {
            #expect(t.ops.planRepairBrokenLinks(group, targetPath: invalid).blocker != nil)
        }
        try link(t, ".agents/skills/shared", to: t.box.path("old/shared"))
        try link(t, ".claude/skills/alias", to: t.ops.store.skillDir("missing").path)
        for name in ["shared", "alias"] {
            let broken = try #require(t.group(name))
            let folder = try t.box.skill("moved", name)
            #expect(t.ops.planRepairBrokenLinks(broken, targetPath: folder).blocker != nil)
        }
        var readOnly = t.ops
        readOnly.adapters[0].writeDir = nil
        #expect(!readOnly.canRepairBrokenLinks(group))
        #expect(readOnly.planRepairBrokenLinks(group, targetPath: target).blocker != nil)
        for root in [DefaultAdapters.claudeCode.projectRoots.first, DefaultAdapters.claudeCode.globalRoots.last] {
            var excluded = group
            excluded.placements[0].root = try #require(root)
            #expect(!t.ops.canRepairBrokenLinks(excluded))
            #expect(t.ops.planRepairBrokenLinks(excluded, targetPath: target).blocker != nil)
        }
    }

    @Test func staleBrokenLinkRepairsLeaveAllEntriesUntouched() throws {
        let t = try OpsBox()
        let target = try t.box.skill("moved", "review")
        let original = t.box.path("old/review")
        try link(t, ".claude/skills/review", to: original)
        try link(t, ".codex/skills/review", to: original)
        let group = try #require(t.group("review"))
        let plan = t.ops.planRepairBrokenLinks(group, targetPath: target)
        #expect(plan.blocker == nil)
        func expectConflict() throws {
            #expect(throws: TackroomError.self) { try t.ops.execute(plan) }
            #expect(t.ops.pendingPlan() == nil)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: t.box.path(".claude/skills/review")) == original)
        }
        let fm = FileManager.default
        try "changed".write(toFile: target + "/extra", atomically: true, encoding: .utf8)
        try expectConflict()
        try fm.removeItem(atPath: target + "/extra")
        try t.box.skill("old", "review")
        try expectConflict()
        try fm.removeItem(atPath: original)
        try fm.removeItem(atPath: t.box.path(".codex/skills/review"))
        try link(t, ".codex/skills/review", to: "another")
        try expectConflict()
        try fm.removeItem(atPath: t.box.path(".codex/skills/review"))
        try link(t, ".codex/skills/review", to: original)
        try t.ops.store.ensureExists()
        var lock = Lockfile()
        lock.skills["review"] = LockEntry(source: "linked:" + original, contentHash: "x", harnesses: ["codex"])
        try t.ops.store.writeLock(lock)
        try expectConflict()
        #expect(t.ops.planRepairBrokenLinks(group, targetPath: target).blocker != nil)
    }

    @Test func extraLinkToTheSameCopyIsRemovedOnlyWhenNobodyLosesIt() throws {
        let t = try OpsBox()
        let real = try t.box.skill("dev", "tk-dup")
        try link(t, ".codex/skills/tk-dup", to: real)
        try link(t, ".agents/skills/tk-dup", to: real)
        let group = try #require(t.group("tk-dup"))
        #expect(group.issues.contains(.duplicate(harnessID: "codex")))
        #expect(group.hasDuplicateShortcut(for: "codex"))
        let pair = try #require(group.duplicateLoads.first).pair()
        #expect(pair.left.copy.entryPath != pair.right.copy.entryPath)
        #expect(pair.left.copy.resolvedPath == pair.right.copy.resolvedPath)
        #expect(!group.issues.contains(.versionsDiffer))
        let plan = t.ops.planRemoveDuplicateLinks(group, harness: "codex")
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(t.isLink(".codex/skills/tk-dup") != t.isLink(".agents/skills/tk-dup"))
        #expect(t.group("tk-dup")?.issues.contains(.duplicate(harnessID: "codex")) == false)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.isLink(".codex/skills/tk-dup") && t.isLink(".agents/skills/tk-dup"))
    }

    @Test func twoRealFoldersCanBeComparedWithoutOfferingAShortcutRepair() throws {
        let t = try OpsBox()
        let shared = try t.box.skill(".agents/skills", "review")
        let personal = try t.box.skill(".codex/skills", "review")
        try t.box.skill(".claude/skills", "review", description: "Other agent")
        let group = try #require(t.group("review"))
        let load = try #require(group.duplicateLoads.first)
        #expect(load.id == "codex")
        #expect(load.entries.count == 2)
        let pair = load.pair()
        #expect(pair.left.copy.entryPath == shared)
        #expect(pair.right.copy.entryPath == personal)
        #expect(Differ.compare(old: shared, new: personal).isEmpty)
        #expect(group.differingPair != nil)
        #expect(!group.hasDuplicateShortcut(for: "codex"))
        let plan = t.ops.planRemoveDuplicateLinks(group, harness: "codex")
        let reason = try #require(plan.blocker)
        #expect(!reason.contains("內容不同"))
        #expect(!reason.contains("並排比較"))
        #expect(plan.preview.allSatisfy { $0.kind == .keep })
    }

    @Test func managedShortcutsAreKeptAndTheBlockerDoesNotClaimDifferentContent() throws {
        let t = try OpsBox()
        let target = try t.box.skill(".tackroom/store/skills", "managed")
        try link(t, ".codex/skills/managed", to: target)
        try link(t, ".agents/skills/managed", to: target)
        let group = try #require(t.group("managed"))
        let plan = t.ops.planRemoveDuplicateLinks(group, harness: "codex")
        let reason = try #require(plan.blocker)
        #expect(!reason.contains("內容不同"))
        #expect(plan.preview.contains { $0.kind == .keep && $0.text.contains("納管") })
        #expect(!plan.preview.contains { $0.kind == .remove })
    }

    /// A friend's report: the managed shortcut in ~/.codex/skills and a folder with the same
    /// content in ~/.agents/skills. The cleanup had nothing it could remove.
    @Test func aManagedShortcutBesideTheSameSharedFolderIsTurnedOffInstead() throws {
        let t = try OpsBox()
        let personal = try t.box.skill(".codex/skills", "review")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("review"))))
        #expect(t.isLink(".codex/skills/review"))
        let shared = t.box.path(".agents/skills/review")
        try FileManager.default.createDirectory(atPath: t.box.path(".agents/skills"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: try #require(Paths.realpath(personal)), toPath: shared)
        let group = try #require(t.group("review"))
        #expect(group.issues.contains(.duplicate(harnessID: "codex")))
        #expect(t.ops.planRemoveDuplicateLinks(group, harness: "codex").blocker != nil)
        #expect(t.ops.duplicateRemedy(group, harness: "codex") == .turnOff)

        let plan = t.ops.planToggle("review", harness: "codex", on: false)
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        let after = try #require(t.group("review"))
        #expect(!after.issues.contains(.duplicate(harnessID: "codex")))
        #expect(after.activeHarnessIDs.contains("codex"))
        #expect(FileManager.default.fileExists(atPath: shared + "/SKILL.md"))
        #expect(t.ops.duplicateRemedy(after, harness: "codex") == nil)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.isLink(".codex/skills/review"))
    }

    @Test func aRemedyIsOfferedExactlyWhenItsPlanWouldChangeSomething() throws {
        let t = try OpsBox(withDSH: true)
        // The user's own link beside the folder it points at: the link can go.
        let real = try t.box.skill(".agents/skills", "linked")
        try link(t, ".codex/skills/linked", to: real)
        // Two folders: nothing is safe to remove.
        try t.box.skill(".agents/skills", "folders")
        try t.box.skill(".codex/skills", "folders")
        // DeepSeek reads only the shared link, so it stays.
        let own = try t.box.skill(".codex/skills", "needed")
        try link(t, ".agents/skills/needed", to: own)
        // Managed files, but this agent isn't switched on in the record.
        let kept = try t.box.skill(".tackroom/store/skills", "managed")
        try link(t, ".codex/skills/managed", to: kept)
        try link(t, ".agents/skills/managed", to: kept)
        for (name, remedy) in [("linked", Operations.DuplicateRemedy.removeLinks), ("folders", nil), ("needed", nil), ("managed", nil)] {
            let group = try #require(t.group(name))
            #expect(group.issues.contains(.duplicate(harnessID: "codex")))
            #expect(t.ops.duplicateRemedy(group, harness: "codex") == remedy)
            if name == "needed" {
                let review = t.ops.duplicateReview(group, harness: "codex")
                #expect(review.reasons[t.box.path(".agents/skills/needed")]?.contains("DeepSeek") == true)
            }
            #expect((t.ops.planRemoveDuplicateLinks(group, harness: "codex").blocker == nil) == (remedy == .removeLinks))
        }
    }

    @Test func keepingARealSharedFolderRemovesOnlyTheShortcutAndCanBeUndone() throws {
        let t = try OpsBox()
        let real = try t.box.skill(".agents/skills", "review")
        try link(t, ".codex/skills/review", to: real)
        let plan = t.ops.planRemoveDuplicateLinks(try #require(t.group("review")), harness: "codex")
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(!t.isLink(".codex/skills/review"))
        #expect(FileManager.default.fileExists(atPath: real + "/SKILL.md"))
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(Paths.realpath(t.box.path(".codex/skills/review")) == Paths.realpath(real))
    }

    @Test func shortcutRemovalVerifiesPermissionsAndBothTargetsAfterPreview() throws {
        let t = try OpsBox()
        let kept = try t.box.skill(".agents/skills", "review")
        let other = try t.box.skill("dev", "review")
        try link(t, ".codex/skills/review", to: other)
        let group = try #require(t.group("review"))
        let file = other + "/SKILL.md"
        let fm = FileManager.default
        let original = try #require(try fm.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)
        try fm.setAttributes([.posixPermissions: original.intValue ^ 0o100], ofItemAtPath: file)
        #expect(t.ops.planRemoveDuplicateLinks(group, harness: "codex").blocker != nil)
        try fm.setAttributes([.posixPermissions: original], ofItemAtPath: file)
        for root in [kept, other] {
            let plan = t.ops.planRemoveDuplicateLinks(group, harness: "codex")
            #expect(plan.blocker == nil)
            try "changed".write(toFile: root + "/new.md", atomically: true, encoding: .utf8)
            #expect(throws: (any Error).self) { try t.ops.execute(plan) }
            #expect(t.isLink(".codex/skills/review"))
            try fm.removeItem(atPath: root + "/new.md")
        }
    }

    @Test func projectCopyCannotReplaceAnotherAgentsOnlyGlobalEntry() throws {
        let t = try OpsBox(withDSH: true)
        let real = try t.box.skill(".codex/skills", "review")
        try link(t, ".agents/skills/review", to: real)
        var group = try #require(t.group("review"))
        var project = try #require(group.placements.first { $0.harnessID == "deepseek" })
        project.root = try #require(DefaultAdapters.deepseek.projectRoots.first)
        project.projectID = UUID()
        project.copy.entryPath = try t.box.skill("project/.dsh/skills", "review")
        group.placements.append(project)
        let plan = t.ops.planRemoveDuplicateLinks(group, harness: "codex")
        #expect(plan.blocker != nil)
        #expect(plan.preview.contains { $0.kind == .keep && $0.text.contains("DeepSeek") })
    }

    @Test func duplicatePickerOnlyOffersActiveEntriesLoadedTogether() throws {
        let t = try OpsBox()
        let root = try #require(DefaultAdapters.codex.globalRoots.first)
        let projectRoot = try #require(DefaultAdapters.codex.projectRoots.first)
        func placement(_ folder: String, _ state: LoadState, project: UUID? = nil) throws -> Placement {
            let dir = try t.box.skill(folder, "sample", description: folder)
            let copy = try #require(Scanner.readEntry(dir, name: "sample", acceptFlatMarkdown: false))
            return Placement(harnessID: "codex", copy: copy, root: project == nil ? root : projectRoot,
                             rootPath: t.box.path(folder), state: state, projectID: project)
        }
        let global = try placement("global", .loaded)
        let a = try placement("first", .loadedDuplicate, project: UUID())
        let b = try placement("second", .loadedDuplicate, project: UUID())
        let shadow = try placement("shadow", .shadowed(byEntry: global.copy.entryPath))
        let disabled = try placement("disabled", .disabledInConfig)
        let other = try placement("unrelated", .loaded, project: UUID())
        let groups = Overview.groups(placements: [shadow, a, global, b, disabled, other], harnessOrder: ["codex"])
        let group = try #require(groups.first)
        let load = try #require(group.duplicateLoads.first)
        #expect(Set(load.entries.map(\.id)) == [global.id, a.id, b.id])
        #expect(load.alternatives(to: a) == [global])
        #expect(load.pair(left: a.id, right: b.id).right == global)
        #expect(load.pair(left: global.id, right: b.id).right == b)
        #expect(!group.hasDuplicateShortcut(for: "codex"))
        #expect(t.ops.planRemoveDuplicateLinks(group, harness: "codex").blocker != nil)

        let parent = try placement("parent", .loadedDuplicate, project: a.projectID)
        var shared = parent
        shared.projectID = b.projectID
        let nested = try #require(DuplicateLoad(anchor: a, candidates: [a, b, parent, shared]))
        #expect(nested.entries.count == 3)
        #expect(nested.alternatives(to: a).map(\.id) == [parent.id])
        #expect(nested.alternatives(to: b).map(\.id) == [parent.id])
        #expect(Set(nested.alternatives(to: parent).map(\.id)) == [a.id, b.id])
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

    @Test func versionPreviewNamesOnlyReadersOfTheReplacedVersion() throws {
        let t = try OpsBox(withDSH: true, extra: [DefaultAdapters.cursor, DefaultAdapters.opencode])
        let claude = try t.box.skill(".claude/skills", "sample", description: "first")
        let codex = try t.box.skill(".codex/skills", "sample", description: "second")
        try t.box.skill(".dsh/skills", "sample", description: "third")
        let group = try #require(t.group("sample"))
        let left = t.ops.planUseOneCopy(group, keepPath: claude)
        let right = t.ops.planUseOneCopy(group, keepPath: codex)
        #expect(left.preview.first?.text == L("\(DefaultAdapters.codex.name) 將改用此版本"))
        let readers = ["Claude Code", "Cursor", "OpenCode"].joined(separator: L("、"))
        #expect(right.preview.first?.text == L("\(readers) 將改用此版本"))
        #expect(!t.isLink(".claude/skills/sample") && !t.isLink(".codex/skills/sample"))
    }

    @Test func choosingBetweenTwoVersionsPreservesTheThird() throws {
        let t = try OpsBox(withDSH: true)
        let folders = [".claude/skills", ".codex/skills", ".dsh/skills"]
        let paths = try folders.map { try t.box.skill($0, "sample", description: $0) }
        let group = try #require(t.group("sample"))
        try #require(Set(group.placements.filter { $0.state.isActive }.compactMap { $0.copy.contentHash }).count == 3)
        let pair = try #require(group.differingPair)
        let keep = try #require(pair.left.copy.resolvedPath)
        let compared = [pair.left.copy.entryPath, pair.right.copy.entryPath]
        let third = try #require(paths.first { !compared.contains($0) })
        let plan = t.ops.planUseOneCopy(group, keepPath: keep)
        try t.ops.execute(plan)
        #expect(Paths.pointsTo(pair.right.copy.entryPath, keep))
        #expect(!t.ops.isSymlink(third))
        #expect(t.group("sample")?.issues.contains(.versionsDiffer) == true)
        #expect(t.ops.planUseOneCopy(group, keepPath: third).blocker != nil)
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
