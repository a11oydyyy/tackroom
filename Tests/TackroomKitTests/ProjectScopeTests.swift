import Foundation
import Testing
@testable import TackroomKit

@Suite struct ProjectScopeTests {
    private struct Fixture {
        let t: OpsBox
        let a: Project
        let b: Project
        let git: Git

        init(names: [String] = ["sample"]) throws {
            t = try OpsBox(extra: [DefaultAdapters.antigravity])
            a = Project(name: "A", path: t.box.path("A"))
            b = Project(name: "B", path: t.box.path("B"))
            for p in [a, b] { try FileManager.default.createDirectory(atPath: p.path, withIntermediateDirectories: true) }
            git = Git(directory: URL(fileURLWithPath: a.path))
            try git.run(["init", "-q"])
            try t.ops.projectList.save([a, b])
            for name in names {
                try t.box.skill(".codex/skills", name)
                try t.ops.execute(t.ops.planAdopt(try #require(t.group(name))))
            }
        }

        func plan(_ on: Bool, in project: Project, exclude: Bool? = nil, agent: String = "codex", names: [String] = ["sample"]) -> Plan {
            let changes = names.map { ToggleChange(name: $0, harness: agent, on: on) }
            return t.ops.planProjectToggle(changes, project: project, excludeFromGit: exclude)
        }

        func exclude() throws -> String { try String(contentsOfFile: a.path + "/.git/info/exclude", encoding: .utf8) }
    }

    @Test func deleteRestoresBothProjectModesAndLeavesUnregisteredCopiesAlone() throws {
        let f = try Fixture()
        let ops = f.t.ops
        let original = try f.exclude()
        try ops.execute(f.plan(true, in: f.a))
        try ops.execute(f.plan(true, in: f.b, exclude: false))
        try ops.execute(ops.planToggle("sample", harness: "claude-code", on: true))
        try f.t.box.skill("B/.claude/skills", "sample", description: "unrelated")
        let before = ops.store.readLock()
        let excluded = try f.exclude()
        let review = ops.prepareDelete([try #require(f.t.group("sample"))])
        #expect(ops.planRemove("sample").blocker != nil)
        #expect(review.confirmation.blocker == nil && review.batch == nil)
        #expect(review.projects.map(\.id) == [f.a.id, f.b.id])
        #expect(review.projects.first?.readers.contains { $0.id == "antigravity" } == true)
        #expect(review.projects.first?.links == true && review.projects.last?.copies == true)
        try ops.delete(review)
        #expect(!f.t.isLink("A/.agents/skills/sample"))
        #expect(!FileManager.default.fileExists(atPath: f.b.path + "/.agents/skills/sample"))
        #expect(FileManager.default.fileExists(atPath: f.b.path + "/.claude/skills/sample/SKILL.md"))
        #expect(try f.exclude() == original)
        let undo = ops.planUndo(try #require(Activity.load(store: ops.store).first))
        try ops.execute(undo)
        #expect(ops.store.readLock() == before)
        #expect(try f.exclude() == excluded)
        #expect(f.t.isLink("A/.agents/skills/sample") && f.t.isLink(".claude/skills/sample"))
        #expect(FileManager.default.fileExists(atPath: f.b.path + "/.agents/skills/sample/SKILL.md"))
        #expect(!f.t.isLink("B/.agents/skills/sample"))
    }

    @Test func packDeleteChecksEveryMemberBeforeWritingAndRestoresTogether() throws {
        let f = try Fixture(names: ["one", "two"])
        let ops = f.t.ops
        func groups() throws -> [SkillGroup] { try ["one", "two"].map { name in try #require(f.t.group(name)) } }
        try ops.execute(ops.planLocalPack(try groups(), alias: "Tools"))
        try ops.execute(f.plan(true, in: f.a, agent: "claude-code", names: ["two"]))
        let before = ops.store.readLock()
        let pack = try #require(SkillPack.indexed(in: before)["one"])
        #expect(ops.prepareDelete(Array(try groups().prefix(1)), pack: pack).confirmation.blocker != nil)
        let review = ops.prepareDelete(try groups(), pack: pack)
        #expect(review.confirmation.title == "刪除技能包「Tools」")
        let path = f.a.path + "/.claude/skills/two"
        let fm = FileManager.default
        let old = try fm.destinationOfSymbolicLink(atPath: path)
        try fm.removeItem(atPath: path)
        try fm.createSymbolicLink(atPath: path, withDestinationPath: f.b.path)
        #expect(throws: (any Error).self) { try ops.delete(review) }
        #expect(ops.store.readLock() == before && ops.pendingPlan() == nil)
        #expect(f.t.isLink(".codex/skills/one"))
        try fm.removeItem(atPath: path)
        try fm.createSymbolicLink(atPath: path, withDestinationPath: old)
        try ops.delete(review)
        #expect(ops.store.readLock().skills.isEmpty)
        let undo = try ops.prepareUndoBatch(try #require(review.batch))
        try ops.undoBatch(undo)
        #expect(ops.store.readLock() == before && f.t.isLink("A/.claude/skills/two"))
    }

    @Test func projectOwnedInstallationIsOutsideGlobalDeleteAndUndo() throws {
        let f = try Fixture()
        let ops = f.t.ops
        let source = try f.t.box.skill("source", "sample", description: "independent")
        try ops.execute(ops.planProjectAdd(SkillFinder.find(in: source), project: f.a,
                                           harnesses: ["claude-code"], source: "local:" + source))
        let own = ops.store.readProjectLock(f.a)
        try #require(own.skills["sample"] != nil)
        try ops.execute(f.plan(true, in: f.b, agent: "claude-code"))
        let review = ops.prepareDelete([try #require(f.t.group("sample"))])
        #expect(review.projects.map(\.id) == [f.b.id])
        try ops.delete(review)
        #expect(ops.store.readProjectLock(f.a) == own)
        let document = f.a.path + "/.claude/skills/sample/SKILL.md"
        #expect(try String(contentsOfFile: document, encoding: .utf8).contains("independent"))
        try ops.execute(ops.planUndo(try #require(Activity.load(store: ops.store).first)))
        #expect(ops.store.readProjectLock(f.a) == own)
        #expect(try String(contentsOfFile: document, encoding: .utf8).contains("independent"))
    }

    @Test func staleProjectCopyAndOccupiedUndoNeverOverwriteLocalChanges() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a, exclude: false, agent: "claude-code"))
        let review = ops.prepareDelete([try #require(f.t.group("sample"))])
        let dir = f.a.path + "/.claude/skills/sample"
        try "changed".write(toFile: dir + "/extra", atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try ops.delete(review) }
        #expect(f.t.isLink(".codex/skills/sample") && ops.pendingPlan() == nil)
        try FileManager.default.removeItem(atPath: dir + "/extra")
        try ops.delete(review)
        let undo = ops.planUndo(try #require(Activity.load(store: ops.store).first))
        try f.t.box.skill("A/.claude/skills", "sample", description: "new occupant")
        #expect(throws: (any Error).self) { try ops.execute(undo) }
        #expect(!f.t.isLink(".codex/skills/sample") && ops.pendingPlan() == nil)
        #expect(try String(contentsOfFile: dir + "/SKILL.md", encoding: .utf8).contains("new occupant"))
    }

    @Test func interruptedDeletionRechecksDetachedEntrancesBeforeResuming() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a, agent: "claude-code"))
        let review = ops.prepareDelete([try #require(f.t.group("sample"))])
        var failing = ops
        failing.trash = { _ in throw FoundSkill.changed }
        #expect(throws: (any Error).self) { try failing.delete(review) }
        #expect(ops.pendingPlan() != nil && !f.t.isLink("A/.claude/skills/sample"))
        let path = try f.t.box.skill("A/.claude/skills", "sample", description: "replacement")
        #expect(throws: (any Error).self) { try ops.resumePending() }
        #expect(FileManager.default.fileExists(atPath: path + "/SKILL.md"))
        try FileManager.default.removeItem(atPath: path)
        try ops.resumePending()
        #expect(ops.pendingPlan() == nil && ops.store.readLock().skills.isEmpty)
        try ops.execute(ops.planUndo(try #require(Activity.load(store: ops.store).first)))
        #expect(f.t.isLink("A/.claude/skills/sample"))
    }

    @Test func competingDeletionsCannotBothRemoveTheSameProjectEntrance() async throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a, agent: "claude-code"))
        let review = ops.prepareDelete([try #require(f.t.group("sample"))])
        let successes = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<2 { group.addTask { (try? ops.delete(review)) != nil } }
            var count = 0
            for await success in group where success { count += 1 }
            return count
        }
        #expect(successes == 1 && ops.pendingPlan() == nil)
    }

    @Test func readerUsesTheReviewedProjectTargetForVariantsAndRealCopies() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a))
        try ops.execute(ops.planVariant("sample", harness: "codex"))
        for vendored in [false, true] {
            if vendored { try ops.execute(f.plan(true, in: f.a, exclude: false)) }
            let entry = try #require(ops.store.readLock().skills["sample"])
            let results = Inventory.scan(adapters: f.t.adapters, project: f.a, codexDisabled: [], forReading: true)
            let placement = try #require(results.flatMap(\.placements).first { $0.scope == .project && $0.copy.name == "sample" })
            let source = try #require(ops.store.deploymentSource(placement, entry: entry))
            #expect(source.inStore != vendored)
            #expect(source.path == (vendored ? placement.copy.entryPath : ops.store.variantDir("sample", harness: "codex").path))
            let read = try SkillReader.read(name: "sample", at: source.path, scope: source.scope, managed: source.managed,
                                            storeRoot: source.inStore ? ops.store.root : nil)
            #expect(read.text.contains("name: sample"))
        }
    }

    @Test func perAgentExclusivityAndUndoAcrossTwoProjects() throws {
        let f = try Fixture()
        let ops = f.t.ops
        let original = try f.exclude()
        try ops.execute(ops.planToggle("sample", harness: "claude-code", on: true))
        let first = f.plan(true, in: f.a)
        #expect(first.preview.contains { $0.text.contains("Antigravity") })
        #expect(f.t.isLink(".codex/skills/sample"))
        try ops.execute(first)
        #expect(!f.t.isLink(".codex/skills/sample"))
        #expect(f.t.isLink(".claude/skills/sample"))
        #expect(f.t.isLink("A/.agents/skills/sample"))
        #expect(try f.git.runStatus(["check-ignore", ".agents/skills/sample"], allowFailure: true).status == 0)
        #expect(f.plan(true, in: f.a, agent: "antigravity").blocker != nil)
        try ops.execute(f.plan(true, in: f.b))
        #expect(!FileManager.default.fileExists(atPath: f.b.path + "/.git"))
        let switched = ops.store.readLock()
        #expect(switched.skills["sample"]?.projectDeployments?.count == 2)
        #expect(Lockfile.parse(switched.serialized()) == switched)
        try ops.execute(ops.planToggle("sample", harness: "codex", on: true))
        #expect(!f.t.isLink("A/.agents/skills/sample"))
        #expect(!f.t.isLink("B/.agents/skills/sample"))
        #expect(f.t.isLink(".codex/skills/sample"))
        #expect(try f.exclude() == original)
        let activity = try #require(Activity.load(store: ops.store).first)
        try ops.execute(ops.planUndo(activity))
        #expect(ops.store.readLock() == switched)
        #expect(f.t.isLink("A/.agents/skills/sample"))
        #expect(f.t.isLink("B/.agents/skills/sample"))
    }

    @Test func vendoringProtectsUserEditsAndKeepsOtherGitRules() throws {
        let f = try Fixture(names: ["sample", "more"])
        let ops = f.t.ops
        let names = ["sample", "more"]
        try ops.execute(f.plan(true, in: f.a, names: names))
        try ops.execute(f.plan(true, in: f.a, exclude: false))
        #expect(!f.t.isLink("A/.agents/skills/sample"))
        #expect(try !f.exclude().contains("/.agents/skills/sample"))
        #expect(try f.exclude().contains("/.agents/skills/more"))
        let path = f.a.path + "/.agents/skills/sample/SKILL.md"
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let back = f.plan(true, in: f.a, exclude: true)
        try (text + "local edit").write(toFile: path, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try ops.execute(back) }
        #expect(ops.pendingPlan() == nil)
        #expect(f.plan(false, in: f.a).blocker != nil)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try ops.execute(f.plan(true, in: f.a, exclude: true))
        #expect(f.t.isLink("A/.agents/skills/sample"))
        try ops.execute(ops.planToggleMany(names.map { ToggleChange(name: $0, harness: "codex", on: true) }, strict: true))
        #expect(try !f.exclude().contains("# Tackroom"))
        #expect(f.t.isLink(".codex/skills/more"))
    }

    @Test func concurrentPreviewsCannotPublishTwoScopes() async throws {
        let f = try Fixture()
        let ops = f.t.ops
        let first = f.plan(true, in: f.a), second = f.plan(true, in: f.b)
        let results = await withTaskGroup(of: Bool.self) { group in
            for plan in [first, second] {
                group.addTask {
                    do { try ops.execute(plan); return true }
                    catch { return false }
                }
            }
            var successes = 0
            for await ok in group where ok { successes += 1 }
            return successes
        }
        #expect(results == 1)
        #expect(f.t.isLink("A/.agents/skills/sample") != f.t.isLink("B/.agents/skills/sample"))
        #expect(ops.pendingPlan() == nil)
    }

    @Test func registrationRemovalAndActivationShareTheWriter() async throws {
        let f = try Fixture()
        let ops = f.t.ops
        let plan = f.plan(true, in: f.a)
        let projects = [f.a, f.b]
        let outcomes = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do { try ops.saveProjects([f.b], replacing: projects); return true }
                catch { return false }
            }
            group.addTask {
                do { try ops.execute(plan); return true }
                catch { return false }
            }
            var successes = 0
            for await success in group where success { successes += 1 }
            return successes
        }
        #expect(outcomes == 1)
        #expect(ops.projectList.load().contains(f.a) == f.t.isLink("A/.agents/skills/sample"))
        #expect(ops.pendingPlan() == nil)
    }

    @Test func activeProjectCanOnlyRelocateToTheOriginalFolder() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a))
        var next = f.a
        next.path = f.b.path
        #expect(throws: (any Error).self) { try ops.saveProjects([next, f.b], replacing: [f.a, f.b]) }
        next.path = f.t.box.path("moved")
        try FileManager.default.moveItem(atPath: f.a.path, toPath: next.path)
        try ops.saveProjects([next, f.b], replacing: [f.a, f.b])
        try ops.execute(f.plan(false, in: next))
        #expect(!f.t.isLink("moved/.agents/skills/sample"))
    }

    @Test func staleCopySourceStopsBeforeRemovingTheGlobalLink() throws {
        let f = try Fixture()
        let ops = f.t.ops
        let plan = f.plan(true, in: f.a, exclude: false)
        try "changed".write(to: ops.store.skillDir("sample").appendingPathComponent("new"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try ops.execute(plan) }
        #expect(f.t.isLink(".codex/skills/sample"))
        #expect(ops.pendingPlan() == nil)
    }

    @Test func staleGlobalTargetStopsBeforeClearingProjectEntrances() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a))
        let plan = ops.planToggle("sample", harness: "codex", on: true)
        try f.t.box.skill(".codex/skills", "sample")
        #expect(throws: (any Error).self) { try ops.execute(plan) }
        #expect(f.t.isLink("A/.agents/skills/sample"))
        #expect(ops.pendingPlan() == nil)
    }

    @Test func sharedReaderCanTakeOwnershipOnlyWithAPreviewAndUndo() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a))
        try ops.execute(ops.planVariant("sample", harness: "antigravity"))
        let change = ToggleChange(name: "sample", harness: "antigravity", on: true)
        let plan = ops.planProjectToggle([change], project: f.a, replacingSharedOwner: true)
        #expect(plan.preview.contains { $0.kind == .warning && $0.text.contains("Codex") && $0.text.contains("Antigravity") })
        try ops.execute(plan)
        let record = try #require(ops.store.readLock().skills["sample"]?.projectDeployments?.first)
        #expect(record.harness == "antigravity")
        let placements = Inventory.scan(adapters: f.t.adapters, project: f.a, codexDisabled: []).flatMap(\.placements)
        #expect(Set(placements.filter(record.matches).map(\.harnessID)) == ["antigravity", "codex"])
        let link = f.a.path + "/.agents/skills/sample"
        #expect(Paths.pointsTo(link, ops.store.variantDir("sample", harness: "antigravity").path))
        let history = try #require(Activity.load(store: ops.store).first)
        try ops.execute(ops.planUndo(history))
        #expect(Paths.pointsTo(link, ops.store.skillDir("sample").path))
    }

    @Test func undoRetirementRestoresGlobalAndProjectEntrances() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a))
        try ops.execute(ops.planToggle("sample", harness: "claude-code", on: true))
        let before = ops.store.readLock()
        var retired = before
        retired.skills["sample"]?.harnesses = []
        retired.skills["sample"]?.projectDeployments = nil
        retired.skills["sample"]?.removedUpstreamAt = Date(timeIntervalSince1970: 1700000000)
        var steps = Array(f.plan(false, in: f.a).steps.dropLast(2))
        steps += ops.planToggle("sample", harness: "claude-code", on: false).steps.dropLast(2)
        steps += [.patchLock(base: before, new: retired), .commit("Retire")]
        let plan = Plan(title: "Retire", op: .scope(names: ["sample"]), actor: "test", preview: [], steps: steps, blocker: nil)
        try ops.execute(plan)
        #expect(f.plan(true, in: f.a).blocker != nil)
        let history = try #require(Activity.load(store: ops.store).first)
        try ops.execute(ops.planUndo(history))
        #expect(ops.store.readLock() == before)
        #expect(f.t.isLink("A/.agents/skills/sample"))
        #expect(f.t.isLink(".claude/skills/sample"))
    }

    @Test func worktreesKeepTheirOwnExcludeBlock() throws {
        let f = try Fixture()
        let ops = f.t.ops
        let original = try f.exclude()
        try f.git.run(["commit", "--allow-empty", "-qm", "initial"])
        try f.git.run(["worktree", "add", "-q", "--detach", f.b.path])
        try ops.execute(f.plan(true, in: f.a))
        try ops.execute(f.plan(true, in: f.b))
        try ops.execute(f.plan(false, in: f.a))
        #expect(try f.exclude().contains("/.agents/skills/sample"))
        try ops.execute(f.plan(false, in: f.b))
        #expect(try f.exclude() == original)
    }

    @Test func newPackInstallInProjectUndoesTheWholeBatch() throws {
        let f = try Fixture(names: [])
        let ops = f.t.ops
        for name in ["first", "second"] { try f.t.box.skill("incoming", name) }
        let folder = f.t.box.path("incoming")
        let plan = ops.planInstallSelection(SkillFinder.find(in: folder), harnesses: ["codex"],
                                            source: "local:" + folder, project: f.a)
        try ops.execute(plan)
        #expect(f.t.isLink("A/.agents/skills/first"))
        #expect(f.t.isLink("A/.agents/skills/second"))
        let batch = try #require(plan.batch)
        let review = try ops.prepareUndoBatch(batch)
        #expect(review.confirmation.blocker == nil)
        try ops.undoBatch(review)
        #expect(ops.store.readLock().skills.isEmpty)
        #expect(!f.t.isLink("A/.agents/skills/first"))
        #expect(!f.t.isLink("A/.agents/skills/second"))
    }

    private func installAndChangePack(_ f: Fixture, project: Project?) throws -> PackCheck {
        let ops = f.t.ops
        let up = try Upstream(in: f.t.box)
        try up.write("skills/past/SKILL.md", "---\nname: past\ndescription: Test\n---\nOld\n")
        try up.commit("two members")
        let checker = f.t.checker()
        let downloaded = try checker.downloadForInstall(up.url)
        defer { try? FileManager.default.removeItem(at: downloaded.folder) }
        let found = SkillFinder.find(in: downloaded.folder.path)
        try ops.execute(ops.planInstallSelection(found, harnesses: ["codex"], source: "git:" + up.url,
                                                 commit: downloaded.commit, project: project))
        if project != nil {
            try ops.execute(f.plan(true, in: f.b, exclude: false, names: ["past", "tk-up"]))
        }
        try up.write("skills/next/SKILL.md", "---\nname: next\ndescription: Test\n---\nNew\n")
        try up.write("skills/tk-up/SKILL.md", "---\nname: tk-up\ndescription: v2\n---\nUpdated\n")
        try FileManager.default.removeItem(at: up.dir.appendingPathComponent("skills/past"))
        try up.commit("changed pack")
        let result = checker.run(inspectPacks: true)
        return try #require(result.packChecks.first, "\(result.failures)")
    }

    @Test func replacingARegisteredFolderBlocksPackExpansion() throws {
        let f = try Fixture(names: [])
        let ops = f.t.ops
        let check = try installAndChangePack(f, project: f.a)
        try FileManager.default.moveItem(atPath: f.b.path, toPath: f.t.box.path("prior-B"))
        try FileManager.default.createDirectory(atPath: f.b.path, withIntermediateDirectories: false)
        let plan = ops.planSyncPack(check)
        #expect(plan.blocker != nil)
        #expect(plan.steps.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.b.path + "/.agents"))
    }

    @Test func restoreProjectCopyPreservesTheExactEarlierVersionAfterABaseUpdate() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(f.plan(true, in: f.a, exclude: false))
        let path = f.a.path + "/.agents/skills/sample/SKILL.md"
        let body = try String(contentsOfFile: path, encoding: .utf8)
        try (body + "new version").write(to: ops.store.skillDir("sample").appendingPathComponent("SKILL.md"),
                                       atomically: true, encoding: .utf8)
        try ops.execute(f.plan(false, in: f.a))
        #expect(!FileManager.default.fileExists(atPath: path))
        let activity = try #require(Activity.load(store: ops.store).first)
        try ops.execute(ops.planUndo(activity))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == body)
    }

    @Test func staleGlobalPackTargetStopsBeforeUpdatingAnyMember() throws {
        let f = try Fixture(names: [])
        let ops = f.t.ops
        let check = try installAndChangePack(f, project: nil)
        let plan = ops.planSyncPack(check)
        #expect(plan.blocker == nil)
        let before = ops.store.readLock()
        try f.t.box.skill(".codex/skills", "next")
        #expect(throws: (any Error).self) { try ops.execute(plan) }
        #expect(ops.pendingPlan() == nil)
        #expect(ops.store.readLock() == before)
        #expect(!FileManager.default.fileExists(atPath: ops.store.skillDir("next").path))
        #expect(Scanner.hashFolder(ops.store.skillDir("tk-up").path).0 == before.skills["tk-up"]?.contentHash)
    }

    @Test func syncAndUndoProjectPackRetainsBothModes() throws {
        let f = try Fixture(names: [])
        let ops = f.t.ops
        let check = try installAndChangePack(f, project: f.a)
        let before = ops.store.readLock()
        let plan = ops.planSyncPack(check)
        try ops.execute(plan)
        #expect(f.t.isLink("A/.agents/skills/next"))
        #expect(!f.t.isLink("B/.agents/skills/next"))
        #expect(FileManager.default.fileExists(atPath: f.b.path + "/.agents/skills/next/SKILL.md"))
        #expect(!f.t.isLink("A/.agents/skills/past"))
        #expect(!FileManager.default.fileExists(atPath: f.b.path + "/.agents/skills/past"))
        let review = try ops.prepareUndoBatch(try #require(plan.batch))
        #expect(review.confirmation.blocker == nil)
        try ops.undoBatch(review)
        #expect(ops.store.readLock() == before)
        #expect(f.t.isLink("A/.agents/skills/past"))
        #expect(FileManager.default.fileExists(atPath: f.b.path + "/.agents/skills/past/SKILL.md"))
        #expect(!f.t.isLink("A/.agents/skills/next"))
        #expect(!FileManager.default.fileExists(atPath: f.b.path + "/.agents/skills/next"))
    }

    @Test func resumeAfterLinkBeforeExcludeAndRefuseRetargetedDirectories() throws {
        let f = try Fixture()
        let ops = f.t.ops
        try ops.execute(ops.planToggle("sample", harness: "codex", on: false))
        let plan = f.plan(true, in: f.a)
        try f.t.box.link("A/.agents", to: f.b.path)
        #expect(throws: (any Error).self) { try ops.execute(plan) }
        #expect(!f.t.isLink("B/skills/sample"))
        try FileManager.default.removeItem(atPath: f.a.path + "/.agents")
        try f.t.box.link("A/.agents/skills/sample", to: ops.store.skillDir("sample").path)
        try JSONEncoder().encode(Operations.Pending(plan: plan, done: 0)).write(to: ops.pendingURL)
        try ops.resumePending()
        #expect(try f.exclude().contains("/.agents/skills/sample"))
        #expect(ops.store.readLock().skills["sample"]?.projectDeployments?.first?.projectID == f.a.id)
        let off = f.plan(false, in: f.a)
        try ops.projectList.save([f.b])
        #expect(throws: (any Error).self) { try ops.execute(off) }
        #expect(f.t.isLink("A/.agents/skills/sample"))
    }
}
