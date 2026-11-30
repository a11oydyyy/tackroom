import Darwin
import Foundation
import Testing
@testable import TackroomKit

struct ProjectUpdateFixture {
    static let name = "tk-up"
    let t: OpsBox
    let upstream: Upstream
    let checker: UpdateChecker
    let first: Project
    let second: Project

    init(firstRepository: String = "none") throws {
        let t = try OpsBox()
        let upstream = try Upstream(in: t.box)
        let checker = UpdateChecker(store: t.ops.store, home: t.box.root, adapters: t.adapters)
        let first = Project(name: "First", path: t.box.path("first"))
        let second = Project(name: "Second", path: t.box.path("second"))
        if firstRepository == "worktree" {
            let main = t.box.root.appendingPathComponent("main")
            try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
            let git = Git(directory: main)
            try git.run(["init", "-q", "-b", "main"])
            try git.run(["commit", "-qm", "base", "--allow-empty"])
            try git.run(["worktree", "add", "--detach", first.path])
            let worktreeGit = Git(directory: URL(fileURLWithPath: first.path))
            let admin = try worktreeGit.run(["rev-parse", "--absolute-git-dir"]).trimmingCharacters(in: .newlines)
            let relative = "../main/.git/worktrees/" + URL(fileURLWithPath: admin).lastPathComponent
            try "gitdir: \(relative)\n".write(toFile: first.path + "/.git", atomically: true, encoding: .utf8)
        } else if firstRepository == "regular" {
            try FileManager.default.createDirectory(atPath: first.path, withIntermediateDirectories: true)
            try Git(directory: URL(fileURLWithPath: first.path)).run(["init", "-q", "-b", "main"])
        }
        let found = SkillFinder.find(in: upstream.dir.path)
        let commit = try Git(directory: upstream.dir).run(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try t.ops.execute(t.ops.planAdd(found, harnesses: ["codex"], source: "git:" + upstream.url, commit: commit))
        for project in [first, second] {
            try FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
            try t.ops.execute(t.ops.planProjectAdd(found, project: project, harnesses: ["claude-code", "codex"],
                                                   source: "git:" + upstream.url, commit: commit))
        }
        try checker.projectList.save([first, second])
        try upstream.write("skills/tk-up/upstream.txt", "upstream v2")
        try upstream.commit("v2")
        self.t = t
        self.upstream = upstream
        self.checker = checker
        self.first = first
        self.second = second
    }

    var ops: Operations { t.ops }
    var store: Store { ops.store }

    func copies(in project: Project) -> [URL] {
        project.targets(adapters: t.adapters, harnesses: ["claude-code", "codex"], name: Self.name)
            .map { URL(fileURLWithPath: $0.dir) }
    }

    func check(fetch: Bool = true) -> UpdateCheckResult { checker.run(fetch: fetch, includeProjects: true) }

    func candidate(in project: Project) throws -> UpdateCandidate {
        try #require(check().updates.first { $0.project?.id == project.id })
    }
}

@Suite struct ProjectUpdatesTests {
    @Test func sameNameHasThreeIndependentCandidates() throws {
        let f = try ProjectUpdateFixture()
        let result = f.check()
        #expect(result.updates.count == 3)
        #expect(Set(result.updates.map(\.id)).count == 3)
        #expect(Set(result.updates.map(\.newPath)).count == 1)
        #expect(result.scopedStatus.count == 3)
        #expect(result.status == ["tk-up": .update])
        #expect(result.scopedFailures.isEmpty)
        let candidate = try #require(result.updates.last)
        #expect(result.candidate(named: candidate.name, version: candidate.newHash)?.project == nil)
    }

    @Test func applyRefreshesCopiesAndActivityReverts() throws {
        let f = try ProjectUpdateFixture()
        let update = try f.candidate(in: f.first)
        let targets = f.copies(in: f.first)
        #expect(targets.count == 2)
        #expect(update.local == .none)
        try f.ops.execute(f.ops.planApplyUpdate(update))
        for target in targets + [f.store.projectSnapshot(f.first, update.name)] {
            #expect(try String(contentsOf: target.appendingPathComponent("upstream.txt"), encoding: .utf8) == "upstream v2")
        }
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.toCommit)
        #expect(f.check(fetch: false).updates.count == 2)
        let entry = try #require(Activity.load(store: f.store).first)
        #expect(entry.canUndo)
        try f.ops.execute(f.ops.planUndo(entry))
        for target in targets + [f.store.projectSnapshot(f.first, update.name)] {
            #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("upstream.txt").path))
        }
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.fromCommit)
        #expect(f.check(fetch: false).updates.count == 3)
    }

    @Test func localCopyEditWarnsAndLateEditBlocksThePlan() throws {
        let f = try ProjectUpdateFixture()
        let copies = f.copies(in: f.first)
        let local = copies[0].appendingPathComponent("mine.txt")
        try "my edits".write(to: local, atomically: true, encoding: .utf8)
        let update = try f.candidate(in: f.first)
        #expect(update.hasLocalEdits)
        let plan = f.ops.planApplyUpdate(update)
        #expect(plan.preview.contains { $0.kind == .warning })
        // Change the other agent's copy after review, not the local input shown in the diff.
        let extra = copies[1].appendingPathComponent(".DS_Store")
        try Data([1, 2, 3]).write(to: extra)
        #expect(throws: (any Error).self) { try f.ops.execute(plan) }
        #expect(f.ops.pendingPlan() == nil)
        #expect(FileManager.default.fileExists(atPath: extra.path))
        #expect(!FileManager.default.fileExists(atPath: copies[0].appendingPathComponent("upstream.txt").path))

        let refreshed = try f.candidate(in: f.first)
        try f.ops.execute(f.ops.planApplyUpdate(refreshed))
        let entry = try #require(Activity.load(store: f.store).first)
        try f.ops.execute(f.ops.planUndo(entry))
        #expect(try String(contentsOf: local, encoding: .utf8) == "my edits")
        #expect(try Data(contentsOf: extra) == Data([1, 2, 3]))
        #expect(!FileManager.default.fileExists(atPath: copies[1].appendingPathComponent("mine.txt").path))
    }

    @Test func mergeKeepsProjectEditsAndRestoresSeparateCopiesOnUndo() throws {
        let f = try ProjectUpdateFixture()
        let copies = f.copies(in: f.first)
        try "my edits".write(to: copies[0].appendingPathComponent("mine.txt"), atomically: true, encoding: .utf8)
        let update = try f.candidate(in: f.first)
        let merge = try f.checker.buildMerge(update, into: f.t.box.root.appendingPathComponent("merged"))
        #expect(merge.conflicts.isEmpty)
        try f.ops.execute(f.ops.planMergeUpdate(update, merge: merge, checker: f.checker))
        for copy in copies {
            #expect(try String(contentsOf: copy.appendingPathComponent("mine.txt"), encoding: .utf8) == "my edits")
            #expect(try String(contentsOf: copy.appendingPathComponent("upstream.txt"), encoding: .utf8) == "upstream v2")
        }
        let entry = try #require(Activity.load(store: f.store).first)
        try f.ops.execute(f.ops.planUndo(entry))
        #expect(FileManager.default.fileExists(atPath: copies[0].appendingPathComponent("mine.txt").path))
        #expect(!FileManager.default.fileExists(atPath: copies[1].appendingPathComponent("mine.txt").path))
    }

    @Test(arguments: [false, true])
    func parentReceiptCanUpgradeInPlaceOrStopsForAMissingCopy(missingCopy: Bool) throws {
        let f = try ProjectUpdateFixture()
        var project = f.first
        project.bookmark = try URL(fileURLWithPath: project.path).bookmarkData()
        try f.checker.projectList.save([project, f.second])
        let name = ProjectUpdateFixture.name
        let installed = try #require(f.store.readProjectLock(project).skills[name])
        // The exact TOML schema/order the parent install wrote for these two agents.
        let parentReceipt = """
        # Project: \(project.path)
        # Project-ID: \(project.id.uuidString)
        # Tackroom lockfile: the skills Tackroom manages.
        # Edited by Tackroom; safe to read.
        version = 1

        [skills."tk-up"]
        source = "\(installed.source)"
        path = "skills/tk-up"
        commit = "\(try #require(installed.commit))"
        content_hash = "\(installed.contentHash)"
        upstream_hash = "\(try #require(installed.upstreamHash))"
        harnesses = ["claude-code", "codex"]
        pinned = false
        installation_id = "\(try #require(installed.installationID))"
        installed_at = "\(installed.installedAt)"

        """
        let receiptURL = f.store.projectLockURL(project)
        try parentReceipt.write(to: receiptURL, atomically: true, encoding: .utf8)
        let lockPath = try #require(f.store.relativePath(of: receiptURL.path))
        try f.store.git.run(["add", "--", lockPath])
        try f.store.git.run(["commit", "-qm", "Receipt from parent version"])

        let copies = f.copies(in: project)
        let local = copies[0].appendingPathComponent("mine.txt")
        let edit = Data("local before upgrade".utf8)
        try edit.write(to: local)
        if missingCopy { try FileManager.default.removeItem(at: copies[1]) }
        let result = f.check()
        #expect(try String(contentsOf: receiptURL, encoding: .utf8) == parentReceipt)
        if missingCopy {
            #expect(result.updates.allSatisfy { $0.project?.id != project.id })
            #expect(result.scopedFailures.first { $0.key.project?.id == project.id }?.value == ProjectUpdateReview.unverifiedLocation)
            return
        }
        let update = try #require(result.updates.first { $0.project?.id == project.id })
        #expect(update.hasLocalEdits)
        let merge = try f.checker.buildMerge(update, into: f.t.box.root.appendingPathComponent("legacy-merge"))
        #expect(merge.conflicts.isEmpty)
        let plan = f.ops.planMergeUpdate(update, merge: merge, checker: f.checker)
        try #require(plan.blocker == nil)
        #expect(try String(contentsOf: receiptURL, encoding: .utf8) == parentReceipt)
        try f.ops.execute(plan)
        let upgraded = try #require(f.store.readProjectLock(project).skills[name])
        #expect(upgraded.projectIdentity == ProjectBinding(project.path)?.identity)
        #expect(upgraded.projectCopyPaths == ["claude-code": "project:.claude/skills/tk-up", "codex": "project:.agents/skills/tk-up"])
        #expect(upgraded.commit == update.toCommit)
        for copy in copies {
            #expect(try Data(contentsOf: copy.appendingPathComponent("mine.txt")) == edit)
            #expect(try String(contentsOf: copy.appendingPathComponent("upstream.txt"), encoding: .utf8) == "upstream v2")
        }
        try f.ops.execute(f.ops.planUndo(try #require(Activity.load(store: f.store).first)))
        let undone = try #require(f.store.readProjectLock(project).skills[name])
        #expect(undone.commit == installed.commit)
        #expect(undone.contentHash == installed.contentHash)
        #expect(undone.upstreamHash == installed.upstreamHash)
        #expect(undone.projectCopyPaths == upgraded.projectCopyPaths)
        #expect(try Data(contentsOf: local) == edit)
        #expect(!FileManager.default.fileExists(atPath: copies[1].appendingPathComponent("mine.txt").path))
        for copy in copies {
            #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("upstream.txt").path))
        }
        #expect(try f.candidate(in: project).toCommit == update.toCommit)
    }

    @Test func skipAndPinOnlyChangeTheSelectedProject() throws {
        let f = try ProjectUpdateFixture()
        try f.ops.execute(f.ops.planSkipUpdate(f.candidate(in: f.first)))
        try f.ops.execute(f.ops.planPin("tk-up", pinned: true, project: f.second))
        var result = f.check(fetch: false)
        #expect(result.updates.map(\.project) == [nil])
        #expect(result.scopedStatus[UpdateScopeKey(name: "tk-up", project: f.first)] == .skipped)
        #expect(result.scopedStatus[UpdateScopeKey(name: "tk-up", project: f.second)] == nil)
        try f.ops.execute(f.ops.planPin("tk-up", pinned: false, project: f.second))
        result = f.check(fetch: false)
        #expect(result.updates.compactMap { $0.project?.id } == [f.second.id])
    }

    @Test func unopenedAndUnregisteredProjectsAreExcluded() throws {
        let f = try ProjectUpdateFixture()
        var broken = f.first
        broken.bookmark = Data([0, 1, 2])
        try f.checker.projectList.save([broken])
        let result = f.check()
        #expect(result.updates.map(\.project) == [nil])
        #expect(result.failures.isEmpty)
        #expect(result.scopedFailures.keys.map(\.project?.id) == [broken.id])
    }

    @Test func interruptedUpdateChecksProjectOutputsBeforeResuming() throws {
        let f = try ProjectUpdateFixture()
        let update = try f.candidate(in: f.first)
        let plan = f.ops.planApplyUpdate(update)
        let gitLock = f.store.root.appendingPathComponent(".git/index.lock")
        try Data().write(to: gitLock)
        #expect(throws: (any Error).self) { try f.ops.execute(plan) }
        #expect(f.ops.pendingPlan() != nil)
        try FileManager.default.removeItem(at: gitLock)

        let changed = f.copies(in: f.first)[0].appendingPathComponent("late.txt")
        try Data([1]).write(to: changed)
        try FileManager.default.removeItem(atPath: update.newPath)
        #expect(throws: (any Error).self) { try f.ops.resumePending() }
        #expect(try Data(contentsOf: changed) == Data([1]))
        try FileManager.default.removeItem(at: changed)
        try f.ops.resumePending()
        #expect(f.ops.pendingPlan() == nil)
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.toCommit)
        #expect(Activity.load(store: f.store).first?.canUndo == true)
    }

    @Test func projectRenameIsRefused() throws {
        let f = try ProjectUpdateFixture()
        try f.upstream.write("skills/tk-up/SKILL.md", "---\nname: renamed\ndescription: v2\n---\n")
        try f.upstream.commit("rename")
        let update = try f.candidate(in: f.first)
        #expect(update.renamedTo == "renamed")
        #expect(f.ops.planApplyUpdate(update).blocker == ProjectUpdateReview.rename)
    }

    @Test func missingCopyIsWarnedAboutAndUndoRestoresItsAbsence() throws {
        let f = try ProjectUpdateFixture()
        let absent = f.copies(in: f.first)[0]
        try FileManager.default.removeItem(at: absent)
        let update = try f.candidate(in: f.first)
        #expect(update.hasLocalEdits)
        try f.ops.execute(f.ops.planApplyUpdate(update))
        #expect(FileManager.default.fileExists(atPath: absent.path))
        let entry = try #require(Activity.load(store: f.store).first)
        try f.ops.execute(f.ops.planUndo(entry))
        #expect(!FileManager.default.fileExists(atPath: absent.path))
    }

    @Test(arguments: [false, true])
    func movedSubprojectCannotTakeOverAnotherGitRootsCopy(legacy: Bool) throws {
        let t = try OpsBox(withDSH: true)
        let upstream = try Upstream(in: t.box)
        let checker = UpdateChecker(store: t.ops.store, home: t.box.root, adapters: t.adapters)
        let fm = FileManager.default
        for repo in ["a", "b"] {
            try fm.createDirectory(atPath: t.box.path(repo + "/.git"), withIntermediateDirectories: true)
        }
        var project = Project(name: "app", path: t.box.path("a/app"))
        try fm.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        project.bookmark = try URL(fileURLWithPath: project.path).bookmarkData()
        try t.ops.execute(t.ops.planProjectAdd(SkillFinder.find(in: upstream.dir.path), project: project, harnesses: ["deepseek", "codex"],
                                               source: "git:" + upstream.url, commit: checker.head(upstream.dir)))
        var lock = t.ops.store.readProjectLock(project)
        let name = ProjectUpdateFixture.name
        #expect(lock.skills[name]?.projectGitRoot == "..")
        #expect(lock.skills[name]?.projectGitIdentity == ProjectBinding(t.box.path("a"))?.identity)
        if legacy {
            lock.skills[name]?.projectGitIdentity = nil
            lock.skills[name]?.projectGitDirectory = nil
            lock.skills[name]?.projectIdentity = nil
            lock.skills[name]?.projectCopyPaths = nil
            try t.ops.projectLockText(lock, project).write(to: t.ops.store.projectLockURL(project), atomically: true, encoding: .utf8)
        }
        let copyA = t.box.path("a/.dsh/skills/" + name)
        let copyB = t.box.path("b/.dsh/skills/" + name)
        let old = try Scanner.removalFingerprint(at: copyA)
        try fm.createDirectory(atPath: t.box.path("b/.dsh/skills"), withIntermediateDirectories: true)
        try fm.copyItem(atPath: copyA, toPath: copyB)
        try upstream.write("skills/tk-up/upstream.txt", "v2")
        try upstream.commit("v2")
        let installed = try #require(Activity.load(store: t.ops.store).first)
        let approvedRemoval = t.ops.planProjectRemove(name, project: project)
        let approvedUndo = t.ops.planUndo(installed)
        try #require(approvedRemoval.blocker == nil)
        try #require(approvedUndo.blocker == nil)
        if !legacy {
            try checker.projectList.save([project])
            let candidate = try #require(checker.run(includeProjects: true).updates.first)
            #expect(candidate.projectReview?.copies.count == 2)
            #expect(t.ops.planApplyUpdate(candidate).blocker == nil)
        }
        try fm.moveItem(atPath: project.path, toPath: t.box.path("b/app"))
        project.path = t.box.path("b/app")
        try checker.projectList.save([project])
        let result = checker.run(includeProjects: true)
        #expect(result.updates.isEmpty)
        #expect(result.scopedFailures[UpdateScopeKey(name: name, project: project)] == ProjectUpdateReview.unverifiedGitRoot)
        #expect(t.ops.planProjectRemove(name, project: project).blocker == ProjectUpdateReview.unverifiedGitRoot)
        #expect(t.ops.planUndo(installed).blocker == ProjectUpdateReview.unverifiedGitRoot)
        #expect(throws: TackroomError.self) { try t.ops.execute(approvedRemoval) }
        #expect(throws: TackroomError.self) { try t.ops.execute(approvedUndo) }
        #expect(try Scanner.removalFingerprint(at: copyA) == old)
        #expect(try Scanner.removalFingerprint(at: copyB) == old)
        #expect(t.ops.store.readProjectLock(project) == lock)
    }

    @Test(arguments: [false, true])
    func removalUndoRestoresTheEditedCopyAtItsNewAgentEntrance(legacy: Bool) throws {
        let f = try ProjectUpdateFixture()
        let name = ProjectUpdateFixture.name
        if legacy {
            var lock = f.store.readProjectLock(f.first)
            lock.skills[name]?.projectIdentity = nil
            lock.skills[name]?.projectGitIdentity = nil
            lock.skills[name]?.projectGitDirectory = nil
            lock.skills[name]?.projectCopyPaths = nil
            let url = f.store.projectLockURL(f.first)
            try f.ops.projectLockText(lock, f.first).write(to: url, atomically: true, encoding: .utf8)
            try f.store.git.run(["add", "--", try #require(f.store.relativePath(of: url.path))])
            try f.store.git.run(["commit", "-qm", "Receipt from parent version"])
        }
        let old = f.copies(in: f.first)[0]
        let edit = Data("local edits before removal".utf8)
        try edit.write(to: old.appendingPathComponent("mine.txt"))
        try f.ops.execute(f.ops.planProjectRemove(name, project: f.first))
        let removal = try #require(Activity.load(store: f.store).first)
        var ops = f.ops
        let claude = try #require(ops.adapters.firstIndex { $0.id == "claude-code" })
        ops.adapters[claude].projectWriteDir = ".new-claude/skills"
        let moved = URL(fileURLWithPath: f.first.path).appendingPathComponent(".new-claude/skills/" + name)
        try ops.execute(ops.planUndo(removal))
        #expect(try Data(contentsOf: moved.appendingPathComponent("mine.txt")) == edit)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(f.store.readProjectLock(f.first).skills[name]?.projectCopyPaths?["claude-code"] == "project:.new-claude/skills/tk-up")

        var checker = f.checker
        checker.adapters = ops.adapters
        let update = try #require(checker.run(includeProjects: true).updates.first { $0.project?.id == f.first.id })
        let merge = try checker.buildMerge(update, into: f.t.box.root.appendingPathComponent("restored-merge"))
        try ops.execute(ops.planMergeUpdate(update, merge: merge, checker: checker))
        #expect(try String(contentsOf: moved.appendingPathComponent("upstream.txt"), encoding: .utf8) == "upstream v2")
        #expect(try Data(contentsOf: moved.appendingPathComponent("mine.txt")) == edit)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(f.store.readProjectLock(f.first).skills[name]?.commit == update.toCommit)
    }

    @Test func undoRejectsRelocationBeforeAndAfterPreviewEvenWhenTheOldFolderStillExists() throws {
        let f = try ProjectUpdateFixture()
        let update = try f.candidate(in: f.first)
        try f.ops.execute(f.ops.planApplyUpdate(update))
        let activity = try #require(Activity.load(store: f.store).first)
        let approved = f.ops.planUndo(activity)
        try #require(approved.blocker == nil)
        var relocated = f.first
        relocated.path = f.t.box.path("copied-project")
        try FileManager.default.copyItem(atPath: f.first.path, toPath: relocated.path)
        try f.checker.projectList.save([relocated, f.second])
        #expect(f.ops.planUndo(activity).blocker?.contains("目前登記的專案位置") == true)
        #expect(throws: TackroomError.self) { try f.ops.execute(approved) }
        for copy in f.copies(in: f.first) + f.copies(in: relocated) {
            #expect(try Scanner.removalFingerprint(at: copy.path) == update.newHash)
        }
        #expect(f.store.readProjectLock(relocated).skills[update.name]?.commit == update.toCommit)
        #expect(f.ops.pendingPlan() == nil)
    }

    @Test func abandonedPartialUpdateResumesTheReviewedVersionAndKeepsUndoBackups() throws {
        let f = try ProjectUpdateFixture()
        let copies = f.copies(in: f.first).sorted { $0.path < $1.path }
        let second = try #require(copies.last)
        let localEdit = second.appendingPathComponent("my-edit.txt")
        try Data("before".utf8).write(to: localEdit)
        let update = try f.candidate(in: f.first)
        let plan = f.ops.planApplyUpdate(update)
        try #require(plan.blocker == nil)
        let parent = second.deletingLastPathComponent().path
        try #require(chmod(parent, 0o555) == 0)
        defer { _ = chmod(parent, 0o755) }
        #expect(throws: (any Error).self) { try f.ops.execute(plan) }
        try #require(f.ops.pendingPlan() != nil)
        #expect(try Scanner.removalFingerprint(at: f.store.projectSnapshot(f.first, update.name).path) == update.newHash)
        #expect(try Scanner.removalFingerprint(at: copies[0].path) == update.newHash)
        #expect(FileManager.default.fileExists(atPath: localEdit.path))
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.fromCommit)
        try f.ops.discardPending().get()
        #expect(f.ops.pendingPlan() == nil)
        try #require(chmod(parent, 0o755) == 0)
        try f.upstream.write("skills/tk-up/upstream.txt", "upstream v3")
        try f.upstream.commit("v3")
        let repair = try f.candidate(in: f.first)
        #expect(repair.isRepairingProjectUpdate)
        #expect(repair.toCommit == update.toCommit)
        #expect(repair.newHash == update.newHash)
        let repairPlan = f.ops.planApplyUpdate(repair)
        // A late edit must stop the retry before the receipt can advance.
        try Data("changed".utf8).write(to: localEdit)
        #expect(throws: (any Error).self) { try f.ops.execute(repairPlan) }
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.fromCommit)
        try Data("before".utf8).write(to: localEdit)
        try f.ops.execute(f.ops.planApplyUpdate(try f.candidate(in: f.first)))
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.toCommit)
        for copy in copies { #expect(try Scanner.removalFingerprint(at: copy.path) == update.newHash) }
        #expect(try f.candidate(in: f.first).toCommit != update.toCommit)
        try f.ops.execute(f.ops.planUndo(try #require(Activity.load(store: f.store).first)))
        #expect(try Data(contentsOf: localEdit) == Data("before".utf8))
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.fromCommit)
    }

    @Test func archivedUpdateUndoUsesTheReceiptFromBeforeAnotherSkillCommittedIt() throws {
        let f = try ProjectUpdateFixture()
        let other = try f.t.box.skill("other-source", "other")
        try f.ops.execute(f.ops.planProjectAdd(SkillFinder.find(in: other), project: f.first, harnesses: ["codex"], source: "local"))
        let update = try f.candidate(in: f.first)
        let before = try #require(f.store.readProjectLock(f.first).skills[update.name])
        let paths = f.copies(in: f.first) + [f.store.projectSnapshot(f.first, update.name)]
        let oldFiles = try paths.map { try Scanner.removalFingerprint(at: $0.path) }
        let gitLock = f.store.root.appendingPathComponent(".git/index.lock")
        try Data().write(to: gitLock)
        #expect(throws: (any Error).self) { try f.ops.execute(f.ops.planApplyUpdate(update)) }
        try FileManager.default.removeItem(at: gitLock)
        try #require(f.ops.pendingPlan() != nil)
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.toCommit)
        try f.ops.discardPending().get()

        try f.ops.execute(f.ops.planPin("other", pinned: true, project: f.first))
        let lockPath = try #require(f.store.relativePath(of: f.store.projectLockURL(f.first).path))
        let intervening = Lockfile.parse(try f.store.git.run(["show", "HEAD:" + lockPath]))
        #expect(intervening.skills[update.name]?.commit == update.toCommit)
        let recovery = try f.candidate(in: f.first)
        try #require(recovery.isRepairingProjectUpdate)
        try f.ops.execute(f.ops.planApplyUpdate(recovery))
        let activity = try #require(Activity.load(store: f.store).first)
        #expect(activity.canUndo)
        try f.ops.execute(f.ops.planUndo(activity))

        #expect(try paths.map { try Scanner.removalFingerprint(at: $0.path) } == oldFiles)
        let undone = f.store.readProjectLock(f.first)
        #expect(undone.skills[update.name] == before)
        #expect(undone.skills["other"]?.pinned == true)
        #expect(try f.candidate(in: f.first).toCommit == update.toCommit)
    }

    @Test(arguments: ["replace", "remove", "create", "worktree"])
    func gitAdministrationReplacementStopsUpdateResumeAndUndo(scenario: String) throws {
        let f = try ProjectUpdateFixture(firstRepository: scenario == "create" ? "none" : scenario == "worktree" ? "worktree" : "regular")
        let git = Git(directory: URL(fileURLWithPath: f.first.path))
        let fm = FileManager.default
        let gitDirectory: String
        if scenario == "worktree" {
            gitDirectory = try git.run(["rev-parse", "--absolute-git-dir"]).trimmingCharacters(in: .newlines)
        } else {
            gitDirectory = f.first.path + "/.git"
        }
        let originalDirectory = f.t.box.path("original-git")
        func changeGit() throws {
            if scenario != "create" { try fm.moveItem(atPath: gitDirectory, toPath: originalDirectory) }
            if scenario == "replace" || scenario == "create" {
                try git.run(["init", "-q", "-b", "main"])
                try git.run(["commit", "-qm", "different repository", "--allow-empty"])
            }
            if scenario == "worktree" {
                // The working directory and its gitfile are unchanged. The directory named by the gitfile is new.
                try fm.copyItem(atPath: originalDirectory, toPath: gitDirectory)
            }
        }
        func restoreGit() throws {
            if fm.fileExists(atPath: gitDirectory) { try fm.removeItem(atPath: gitDirectory) }
            if scenario != "create" { try fm.moveItem(atPath: originalDirectory, toPath: gitDirectory) }
        }
        let initialFolder = ProjectBinding(f.first.path)
        let update = try f.candidate(in: f.first)
        let approvedUpdate = f.ops.planApplyUpdate(update)
        try #require(approvedUpdate.blocker == nil)
        try changeGit()
        #expect(ProjectBinding(f.first.path) == initialFolder)
        let key = UpdateScopeKey(name: update.name, project: f.first)
        #expect(f.check(fetch: false).scopedFailures[key] == ProjectUpdateReview.unverifiedGitRoot)
        #expect(throws: TackroomError.self) { try f.ops.execute(approvedUpdate) }
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.fromCommit)
        #expect(f.ops.pendingPlan() == nil)
        try restoreGit()

        let gitLock = f.store.root.appendingPathComponent(".git/index.lock")
        try Data().write(to: gitLock)
        #expect(throws: (any Error).self) { try f.ops.execute(approvedUpdate) }
        try fm.removeItem(at: gitLock)
        let journal = try Data(contentsOf: f.ops.pendingURL)
        try changeGit()
        #expect(throws: TackroomError.self) { try f.ops.resumePending() }
        #expect(try Data(contentsOf: f.ops.pendingURL) == journal)
        try restoreGit()
        try f.ops.resumePending()

        let activity = try #require(Activity.load(store: f.store).first)
        let approvedUndo = f.ops.planUndo(activity)
        try #require(approvedUndo.blocker == nil)
        try changeGit()
        #expect(f.ops.planUndo(activity).blocker == ProjectUpdateReview.unverifiedGitRoot)
        #expect(throws: TackroomError.self) { try f.ops.execute(approvedUndo) }
        #expect(f.store.readProjectLock(f.first).skills[update.name]?.commit == update.toCommit)
        for copy in f.copies(in: f.first) {
            #expect(try Scanner.removalFingerprint(at: copy.path) == update.newHash)
        }
        #expect(f.ops.pendingPlan() == nil)
    }

    @Test(arguments: [false, true])
    func missingAdapterRequiresARecordedEntranceAndNeverSilentlyDropsItsCopy(hasEntrance: Bool) throws {
        let t = try OpsBox(extra: [DefaultAdapters.cursor])
        let upstream = try Upstream(in: t.box)
        var checker = UpdateChecker(store: t.ops.store, home: t.box.root, adapters: t.adapters)
        let project = Project(name: "app", path: t.box.path("app"))
        try FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        let old = try checker.head(upstream.dir)
        try t.ops.execute(t.ops.planProjectAdd(SkillFinder.find(in: upstream.dir.path), project: project, harnesses: ["cursor", "codex"],
                                               source: "git:" + upstream.url, commit: old))
        try checker.projectList.save([project])
        if !hasEntrance {
            var lock = t.ops.store.readProjectLock(project)
            lock.skills[ProjectUpdateFixture.name]?.projectCopyPaths?["cursor"] = nil
            try t.ops.projectLockText(lock, project).write(to: t.ops.store.projectLockURL(project), atomically: true, encoding: .utf8)
        }
        var ops = t.ops
        ops.adapters.removeAll { $0.id == "cursor" }
        checker.adapters = ops.adapters
        try upstream.write("skills/tk-up/upstream.txt", "v2")
        try upstream.commit("v2")
        let result = checker.run(includeProjects: true)
        let name = ProjectUpdateFixture.name
        let cursorFile = project.path + "/.cursor/skills/" + name + "/upstream.txt"
        if hasEntrance {
            let candidate = try #require(result.updates.first)
            try ops.execute(ops.planApplyUpdate(candidate))
            #expect(try String(contentsOfFile: cursorFile, encoding: .utf8) == "v2")
            #expect(ops.store.readProjectLock(project).skills[name]?.commit == candidate.toCommit)
        } else {
            #expect(result.updates.isEmpty)
            #expect(result.scopedFailures[UpdateScopeKey(name: name, project: project)]?.contains("cursor") == true)
            #expect(!FileManager.default.fileExists(atPath: cursorFile))
            #expect(ops.store.readProjectLock(project).skills[name]?.commit == old)
        }
    }

    @Test func rewrittenUpstreamCannotUseTheGlobalSkillTreeAsTheProjectBase() throws {
        let t = try OpsBox()
        let upstream = try Upstream(in: t.box)
        let checker = UpdateChecker(store: t.ops.store, home: t.box.root, adapters: t.adapters)
        let project = Project(name: "app", path: t.box.path("app"))
        try FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        let old = try checker.head(upstream.dir)
        try t.ops.execute(t.ops.planProjectAdd(SkillFinder.find(in: upstream.dir.path), project: project, harnesses: ["codex"],
                                               source: "git:" + upstream.url, commit: old))
        try checker.projectList.save([project])
        let git = Git(directory: upstream.dir)
        try git.run(["checkout", "--orphan", "rewritten"])
        try upstream.write("skills/tk-up/upstream.txt", "v2")
        try upstream.commit("rewritten history")
        try git.run(["branch", "-D", "main"])
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: upstream.dir.path), harnesses: ["codex"],
                                        source: "git:" + upstream.url, commit: checker.head(upstream.dir)))
        let result = checker.run(includeProjects: true)
        let update = try #require(result.updates.first { $0.project?.id == project.id })
        #expect(result.status[update.name] == .current)
        #expect(update.local == .unknown)
        #expect(update.basePath == nil)
        #expect(update.baseFingerprint == nil)
        #expect(result.scopedStatus[update.key] == .update)
    }

    @Test func unrelatedProjectFetchDoesNotBlockOfflineGlobalReview() async throws {
        let f = try ProjectUpdateFixture()
        let slow = try Upstream(in: Sandbox())
        let project = Project(name: "slow", path: f.t.box.path("slow"))
        try FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        var checker = f.checker
        checker.offlineLockWait = .seconds(4)
        try f.ops.execute(f.ops.planProjectAdd(SkillFinder.find(in: slow.dir.path), project: project, harnesses: ["codex"],
                                               source: "git:" + slow.url, commit: checker.head(slow.dir)))
        try checker.projectList.save([project])
        #expect(checker.run(includeProjects: true).updates.count == 1)
        let slowLock = checker.sourceLockURL(checker.cacheDir(for: slow.url, ref: nil))
        let fd = open(slowLock.path, O_RDWR | O_CLOEXEC)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        try f.upstream.write("skills/tk-up/upstream.txt", "upstream v3")
        try f.upstream.commit("v3")
        let v3 = try checker.head(f.upstream.dir)
        let appCheck = Task.detached { [checker] in checker.run(includeProjects: true) }
        let deadline = ContinuousClock.now + .seconds(6)
        var offline = checker.run(fetch: false)
        while offline.updates.first?.toCommit != v3 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
            offline = checker.run(fetch: false)
        }
        #expect(offline.updates.first?.toCommit == v3)
        #expect(try checker.withCachedCheck(for: ProjectUpdateFixture.name) { $0.updates.first?.toCommit } == v3)
        let start = ContinuousClock.now
        let scoped = checker.run(fetch: false, includeProjects: true)
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(scoped.updates.first?.toCommit == v3)
        #expect(scoped.scopedFailures[UpdateScopeKey(name: ProjectUpdateFixture.name, project: project)] != nil)
        try #require(flock(fd, LOCK_UN) == 0)
        #expect(await appCheck.value.updates.first?.toCommit == v3)
    }
}
