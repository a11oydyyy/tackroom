import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct VariantTests {
    private func installed() throws -> OpsBox {
        let t = try OpsBox()
        try t.box.skill("upstream", "review")
        let found = SkillFinder.find(in: t.box.path("upstream"))
        try t.ops.execute(t.ops.planAdd(found, harnesses: ["claude-code", "codex"], source: "local:review"))
        return t
    }

    @Test func onlyRegisteredForksCountAsTheSameVersion() throws {
        let t = try installed()
        let store = t.ops.store
        let base = store.skillDir("review").path
        let codex = t.box.path(".codex/skills/review")
        let fork = store.variantDir("review", harness: "codex").path
        let local = try t.box.skill("personal", "review", description: "Adapted for Codex")
        let plan = t.ops.planVariant("review", harness: "codex", from: local)
        #expect(!FileManager.default.fileExists(atPath: fork))
        try t.ops.execute(plan)
        #expect(Paths.pointsTo(t.box.path(".claude/skills/review"), base))
        #expect(Paths.pointsTo(codex, fork))
        let lock = store.readLock()
        #expect(lock.skills["review"]?.variants?["codex"] == Scanner.hashFolder(local).0)
        #expect(Lockfile.parse(lock.serialized()) == lock)
        func issues() -> [SkillIssue] {
            let results = Inventory.scan(adapters: t.adapters, codexDisabled: [])
            return Overview.groups(from: results, lock: lock, store: store).first { $0.name == "review" }?.issues ?? []
        }
        #expect(!issues().contains(.versionsDiffer))
        try t.ops.execute(t.ops.planToggle("review", harness: "codex", on: false))
        #expect(!t.isLink(".codex/skills/review"))
        try t.ops.execute(t.ops.planToggle("review", harness: "codex", on: true))
        #expect(Paths.pointsTo(codex, fork))
        try t.box.skill(".agents/skills", "review", description: "Old unmanaged copy")
        #expect(issues().contains(.versionsDiffer))
        #expect(issues().contains(.duplicate(harnessID: "codex")))
        let scan = Inventory.scan(adapters: t.adapters, codexDisabled: [])
        let group = try #require(Overview.groups(from: scan, lock: lock, store: store).first { $0.name == "review" })
        let pair = try #require(group.differingPair)
        #expect(pair.left.copy.resolvedPath == Paths.realpath(base))
        #expect(pair.left.harnessIDs == ["claude-code"])
        #expect(pair.right.copy.description == "Old unmanaged copy")
        #expect(pair.right.harnessIDs == ["codex"])
        try t.ops.execute(t.ops.planResetVariant("review", harness: "codex"))
        #expect(Paths.pointsTo(codex, base))
        #expect(!FileManager.default.fileExists(atPath: fork))
        #expect(store.readLock().skills["review"]?.variants == nil)
    }

    @Test func deletingAndRestoringIncludesUnrecordedAdaptations() throws {
        let t = try installed()
        let store = t.ops.store
        let fork = store.variantDir("review", harness: "codex")
        try t.ops.execute(t.ops.planVariant("review", harness: "codex"))
        let stale = t.ops.planResetVariant("review", harness: "codex")
        let file = fork.appendingPathComponent("agent.txt")
        try "local".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.execute(stale) }
        #expect(Paths.pointsTo(t.box.path(".codex/skills/review"), fork.path))
        try t.ops.execute(t.ops.planRemove("review"))
        let removed = try #require(Activity.load(store: store).first)
        #expect(!t.isLink(".codex/skills/review"))
        #expect(!FileManager.default.fileExists(atPath: fork.path))
        try t.ops.execute(t.ops.planUndo(removed))
        #expect(Paths.pointsTo(t.box.path(".codex/skills/review"), fork.path))
        #expect(try String(contentsOf: file, encoding: .utf8) == "local")
    }

    @Test func replacingAVariantParentAfterPreviewCannotWriteThroughTheLink() throws {
        let t = try installed()
        let plan = t.ops.planVariant("review", harness: "codex")
        try t.box.link(".tackroom/store/variants", to: t.box.path("personal"))
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.store.readLock().skills["review"]?.variants == nil)
        #expect(!FileManager.default.fileExists(atPath: t.box.path("personal")))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func variantsFollowTheProjectEntrance() throws {
        let t = try installed()
        let directory = t.box.root.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let project = Project(name: "site", path: directory.path)
        try t.ops.projectList.save([project])
        let change = ToggleChange(name: "review", harness: "codex", on: true)
        try t.ops.execute(t.ops.planProjectToggle([change], project: project))
        let link = t.box.path("site/.agents/skills/review")
        try t.ops.execute(t.ops.planVariant("review", harness: "codex"))
        #expect(Paths.pointsTo(link, t.ops.store.variantDir("review", harness: "codex").path))
        #expect(!t.isLink(".codex/skills/review"))
        try t.ops.execute(t.ops.planResetVariant("review", harness: "codex"))
        #expect(Paths.pointsTo(link, t.ops.store.skillDir("review").path))
        let reset = try #require(Activity.load(store: t.ops.store).first)
        try t.ops.execute(t.ops.planUndo(reset))
        #expect(Paths.pointsTo(link, t.ops.store.variantDir("review", harness: "codex").path))
        #expect(!t.isLink(".codex/skills/review"))
    }

    @Test func updateAndUndoPreserveManualVariantEdits() throws {
        let fixture = SyncTests()
        let (t, up, checker) = try fixture.installed()
        let store = t.ops.store
        try t.ops.execute(t.ops.planVariant("tk-up", harness: "codex"))
        let file = store.variantDir("tk-up", harness: "codex").appendingPathComponent("SKILL.md")
        let local = fixture.body.replacingOccurrences(of: "Step one.", with: "Codex step.")
        try local.write(to: file, atomically: true, encoding: .utf8)
        let remote = fixture.body.replacingOccurrences(of: "Step three.", with: "New step.")
        try up.write("skills/tk-up/SKILL.md", remote)
        try up.commit("v2")
        let update = try #require(checker.run().updates.first)
        try t.ops.execute(t.ops.planApplyUpdate(update))
        #expect(try fixture.installedText(t) == remote)
        #expect(try String(contentsOf: file, encoding: .utf8) == local.replacingOccurrences(of: "Step three.", with: "New step."))
        let applied = try #require(Activity.load(store: store).first)
        try t.ops.execute(t.ops.planUndo(applied))
        #expect(try fixture.installedText(t) == fixture.body)
        #expect(try String(contentsOf: file, encoding: .utf8) == local)
    }

    @Test func oneConflictStopsTheEntireUpdate() throws {
        let fixture = SyncTests()
        let (t, up, checker) = try fixture.installed()
        try t.ops.execute(t.ops.planVariant("tk-up", harness: "codex"))
        let file = t.ops.store.variantDir("tk-up", harness: "codex").appendingPathComponent("SKILL.md")
        let mine = fixture.body.replacingOccurrences(of: "Step one.", with: "Codex step.")
        try mine.write(to: file, atomically: true, encoding: .utf8)
        try up.write("skills/tk-up/SKILL.md", fixture.body.replacingOccurrences(of: "Step one.", with: "Upstream step."))
        try up.commit("conflicting update")
        let update = try #require(checker.run().updates.first)
        let plan = t.ops.planApplyUpdate(update)
        #expect(plan.blocker?.contains("codex") == true)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(try fixture.installedText(t) == fixture.body)
        #expect(try String(contentsOf: file, encoding: .utf8) == mine)
    }
}

extension VariantTests {
    /// The only executable used here lives under the fixture's scoped home.
    private func fakeAssistant(in box: Sandbox) throws -> URL {
        let file = box.root.appendingPathComponent(".local/bin/codex")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        printf '%s\\n' "$@" > "$0.args"
        /bin/cat > "$0.request"
        /bin/cat <<'DOCUMENT'
        ---
        name: tk-up
        description: v1
        ---
        Adapted first step.

        Step two.

        Step three.
        DOCUMENT
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        try #require(FileManager.default.isExecutableFile(atPath: file.path))
        return file.appendingPathExtension("request")
    }

    @Test func repeatedAdaptationRequiresConfirmationAndMatchingPrivateInstructions() throws {
        let (t, up, checker) = try SyncTests().installed()
        var ops = t.ops
        let store = ops.store
        let request = try fakeAssistant(in: t.box)
        try Paths.$scopedHome.withValue(t.box.root) {
            try #require(Paths.expand("~/.local/bin/codex") == request.deletingPathExtension().path)
            let prompt = "Preserve my CLI syntax. " + String(repeating: "Private instructions. ", count: 40)
            let choice = SkillAssistant(tool: .codex, model: "fixture:1", effort: "high")
            let args = request.deletingPathExtension().appendingPathExtension("args")
            let plan = try ops.planAdapt("tk-up", harness: "codex", instructions: prompt, assistant: choice, automatically: true)
            #expect(try String(contentsOf: args, encoding: .utf8).components(separatedBy: "\n") == choice.arguments + [""])
            #expect(plan.preview.contains { $0.text.contains(choice.label) })
            try FileManager.default.removeItem(at: args)
            #expect(store.readLock().skills["tk-up"]?.readaptations == nil)
            #expect(try store.adaptationInstructions("tk-up", harness: "codex") == nil)
            try ops.execute(plan)
            var entry = try #require(store.readLock().skills["tk-up"])
            #expect(entry.approvedAssistant("tk-up", harness: "codex", instructions: prompt) == choice)
            entry.readaptations?["codex"] = "claude:wrong"
            #expect(entry.approvedAssistant("tk-up", harness: "codex", instructions: prompt) == nil)
            ops.variantMergeAssistant = .claude
            #expect(!store.readLock().serialized().contains("Private instructions"))
            #expect(try store.git.run(["ls-files", "--", ".tackroom/adaptations"]).isEmpty)
            #expect(try store.adaptationInstructions("tk-up", harness: "codex") == prompt)
            try FileManager.default.removeItem(at: request)
            try up.write("skills/tk-up/new.txt", "changed upstream")
            try up.commit("new file")
            let update = try #require(checker.run().updates.first)
            #expect(ops.planApplyUpdate(update).blocker != nil)
            #expect(!FileManager.default.fileExists(atPath: request.path))
            ops.permitsReadaptation = true
            let file = store.adaptationFile("tk-up", harness: "codex")
            try "tampered".write(to: file, atomically: true, encoding: .utf8)
            #expect(ops.planApplyUpdate(update).blocker != nil)
            #expect(!FileManager.default.fileExists(atPath: request.path))
            try prompt.write(to: file, atomically: true, encoding: .utf8)
            try ops.execute(ops.planApplyUpdate(update))
            #expect(try String(contentsOf: request, encoding: .utf8).contains("Private instructions"))
            #expect(try String(contentsOf: args, encoding: .utf8).components(separatedBy: "\n") == choice.arguments + [""])
            let fork = store.variantDir("tk-up", harness: "codex")
            #expect(try String(contentsOf: fork.appendingPathComponent("new.txt"), encoding: .utf8) == "changed upstream")
            try up.write("skills/tk-up/new.txt", "next upstream")
            try up.commit("next change")
            let next = try #require(checker.run().updates.first)
            let preview = ops.planApplyUpdate(next)
            #expect(preview.blocker == nil)
            try FileManager.default.removeItem(at: request)
            try ops.execute(ops.planClearAdaptation("tk-up", harness: "codex", keepingInstructions: true))
            #expect(try store.adaptationInstructions("tk-up", harness: "codex") == prompt)
            #expect(store.readLock().skills["tk-up"]?.readaptations == nil)
            #expect(throws: (any Error).self) { try ops.execute(preview) }
            #expect(ops.pendingPlan() == nil)
            try ops.execute(ops.planClearAdaptation("tk-up", harness: "codex"))
            #expect(try store.adaptationInstructions("tk-up", harness: "codex") == nil)
            try ops.execute(ops.planApplyUpdate(next))
            #expect(!FileManager.default.fileExists(atPath: request.path))
        }
    }

    @Test func assistantResolvesOnlyTheRequestedMergeAndShowsTheChoiceInPreview() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let request = try fakeAssistant(in: box)
        let base = try box.skill("base", "tk-up", description: "Original")
        let mine = try box.skill("local", "tk-up", description: "Mine")
        let new = try box.skill("upstream", "tk-up", description: "Theirs")
        let out = box.root.appendingPathComponent("merged")
        try Paths.$scopedHome.withValue(box.root) {
            let plain = try Merger.merge(base: base, local: mine, new: new, into: out)
            #expect(plain.conflicts == ["SKILL.md"])
            #expect(!FileManager.default.fileExists(atPath: request.path))
            let choice = SkillAssistant(tool: .codex, model: "fixture", effort: "low")
            let result = try Merger.$assistant.withValue(choice) {
                try Merger.merge(base: base, local: mine, new: new, into: out)
            }
            #expect(result.conflicts.isEmpty)
            #expect(result.resolvedBy == choice)
            let preview = result.assistantPreview(comparedTo: mine)
            #expect(preview.contains { $0.text.contains(choice.label) })
            #expect(preview.contains { $0.text.contains("Adapted first step") })
            let args = request.deletingPathExtension().appendingPathExtension("args")
            #expect(try String(contentsOf: args, encoding: .utf8).components(separatedBy: "\n") == choice.arguments + [""])
            try FileManager.default.removeItem(at: request.deletingPathExtension())
            let absent = try Merger.$assistant.withValue(choice) {
                try Merger.merge(base: base, local: mine, new: new, into: out)
            }
            #expect(absent.conflicts == ["SKILL.md"])
            #expect(absent.resolvedBy == nil)
        }
    }

    @Test func refusesLinkedVariantParentBeforeContactingCLI() throws {
        let (t, _, _) = try SyncTests().installed()
        let request = try fakeAssistant(in: t.box)
        try t.ops.execute(t.ops.planVariant("tk-up", harness: "codex"))
        let parent = t.ops.store.variantDir("tk-up", harness: "codex").deletingLastPathComponent()
        let relocated = t.box.root.appendingPathComponent("relocated")
        try FileManager.default.moveItem(at: parent, to: relocated)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: relocated)
        try Paths.$scopedHome.withValue(t.box.root) {
            try #require(Paths.expand("~/.local/bin/codex") == request.deletingPathExtension().path)
            #expect(throws: (any Error).self) {
                _ = try t.ops.planAdapt("tk-up", harness: "codex", instructions: "Read me", assistant: .codex)
            }
            #expect(!FileManager.default.fileExists(atPath: request.path))
        }
    }

    @Test func aSharedReaderSeesTheOwnersVariant() throws {
        let t = try installed()
        let store = t.ops.store
        let local = try t.box.skill("personal", "review", description: "Adapted for Claude")
        try t.ops.execute(t.ops.planVariant("review", harness: "claude-code", from: local))
        var alias = t.adapters[0]
        alias.id = "another-reader"
        let results = Inventory.scan(adapters: t.adapters + [alias], codexDisabled: [])
        let groups = Overview.groups(from: results, lock: store.readLock(), store: store)
        let row = try #require(groups.first { $0.name == "review" })
        #expect(row.activeHarnessIDs.contains("another-reader"))
        #expect(!row.issues.contains(.versionsDiffer))
        let reader = try #require(row.placements.first { $0.harnessID == "another-reader" })
        let entry = try #require(store.readLock().skills["review"])
        #expect(store.managesGlobalCopy(reader, entry: entry))
        #expect(store.linkedVariantPath(for: reader, entry: entry) == store.variantDir("review", harness: "claude-code").path)
    }
}
