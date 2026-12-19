import Foundation
import Testing
@testable import TackroomKit

struct ProjectAdoptionTests {
    struct Fixture {
        let t: OpsBox
        let project: Project
        let folder: ProjectSkillFolder
        let git: Git
        let file: URL
        var ops: Operations { t.ops }
        var entry: LockEntry? { ops.store.readProjectLock(project).skills["sample"] }

        init() throws {
            let t = try OpsBox(extra: [DefaultAdapters.antigravity])
            let path = try t.box.skill("repo/.agents/skills", "sample")
            let project = Project(name: "Repo", path: try #require(Paths.realpath(t.box.path("repo"))))
            let git = Git(directory: URL(fileURLWithPath: project.path))
            try git.run(["init", "-q"])
            try git.run(["add", ".agents/skills/sample/SKILL.md"])
            try t.ops.projectList.save([project])
            let placements = Inventory.scan(project: project, adapters: t.adapters).1.flatMap(\.placements)
            let folder = try #require(placements.compactMap { ProjectSkillFolder(project: project, placement: $0) }.first)
            self.t = t
            self.project = project
            self.folder = folder
            self.git = git
            file = URL(fileURLWithPath: path).appendingPathComponent("SKILL.md")
        }

        func edit(_ text: String = "edited") throws {
            try "---\nname: sample\ndescription: Test\n---\n\(text)".write(to: file, atomically: true, encoding: .utf8)
        }

        func apply(_ plan: Plan) throws {
            try #require(plan.blocker == nil, "\(String(describing: plan.blocker))")
            try ops.execute(plan)
        }
    }

    @Test func originalAndGitIndexStayPutThroughAdoptionAndRelease() throws {
        let f = try Fixture()
        let index = try f.git.run(["ls-files", "-s"])
        let original = try Data(contentsOf: f.file)
        let binding = try #require(ProjectBinding(f.folder.path))
        #expect(f.folder.gitTracked)
        let plan = f.ops.planManageProjectSkill(f.folder)
        #expect(f.entry == nil)
        try f.apply(plan)
        let entry = try #require(f.entry)
        #expect(entry.managedInPlace && entry.harnesses.count == 2)
        let receipts = ProjectReceipts(store: f.ops.store, adapters: f.t.adapters, registered: [f.project])
        let placements = Inventory.scan(project: f.project, adapters: f.t.adapters).1.flatMap(\.placements)
        #expect(placements.filter { $0.scope == .project }.allSatisfy { receipts.owner(of: $0)?.entry == entry })
        #expect(try !f.ops.projectVersion("sample", project: f.project, entry: entry).changed)
        #expect(try Data(contentsOf: f.file) == original)
        #expect(f.ops.store.readLock().skills.isEmpty)
        try f.edit()
        try f.apply(f.ops.planProjectRemove("sample", project: f.project))
        #expect(f.entry == nil)
        #expect(try String(contentsOf: f.file, encoding: .utf8).hasSuffix("edited"))
        #expect(binding.matches(f.folder.path))
        #expect(try f.git.run(["ls-files", "-s"]) == index)
    }

    @Test func recordRestoreAndUndoUseReviewedProjectCopy() throws {
        let f = try Fixture()
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        let first = try #require(f.entry)
        try f.edit()
        #expect(try f.ops.projectVersion("sample", project: f.project, entry: first).changed)
        try f.apply(f.ops.planProjectVersion("sample", project: f.project, entry: first, action: .record))
        let next = try #require(f.entry)
        #expect(try !f.ops.projectVersion("sample", project: f.project, entry: next).changed)
        try f.edit("another edit")
        let restore = f.ops.planProjectVersion("sample", project: f.project, entry: next, action: .restore)
        try f.edit("later")
        #expect(throws: (any Error).self) { try f.ops.execute(restore) }
        #expect(f.ops.pendingPlan() == nil)
        try f.apply(f.ops.planProjectVersion("sample", project: f.project, entry: next, action: .restore))
        #expect(try String(contentsOf: f.file, encoding: .utf8).hasSuffix("edited"))
        let event = try #require(Activity.load(store: f.ops.store).first)
        try f.apply(f.ops.planUndo(event))
        #expect(try String(contentsOf: f.file, encoding: .utf8).hasSuffix("later"))
    }

    @Test func globalCopyDoesNotEnableAgentsOrChangeOriginal() throws {
        let f = try Fixture()
        let plan = f.ops.planManageProjectSkill(f.folder, globalCopy: true)
        try f.apply(plan)
        #expect(f.entry == nil)
        #expect(f.ops.store.readLock().skills["sample"]?.harnesses == [])
        let stored = f.ops.store.skillDir("sample").appendingPathComponent("SKILL.md")
        let data = try Data(contentsOf: f.file)
        try f.edit()
        #expect(try Data(contentsOf: stored) == data)
        #expect(f.ops.planManageProjectSkill(f.folder, globalCopy: true).blocker != nil)
    }

    @Test func staleRestoreCannotOverwriteAReAdoptedSkill() throws {
        let f = try Fixture()
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        let first = try #require(f.entry)
        try f.edit()
        let restore = f.ops.planProjectVersion("sample", project: f.project, entry: first, action: .restore)
        try #require(restore.blocker == nil)
        try f.apply(f.ops.planProjectVersion("sample", project: f.project, entry: first, action: .stop))
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        #expect(f.entry?.installationID != first.installationID)
        #expect(throws: (any Error).self) { try f.ops.execute(restore) }
        #expect(try String(contentsOf: f.file, encoding: .utf8).hasSuffix("edited"))
        #expect(f.ops.pendingPlan() == nil)
    }

    @Test func ancillaryEditsAndExternalLinksAreChecked() throws {
        let f = try Fixture()
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        let entry = try #require(f.entry)
        let extra = f.file.deletingLastPathComponent().appendingPathComponent("notes.txt")
        try "additional".write(to: extra, atomically: true, encoding: .utf8)
        #expect(try f.ops.projectVersion("sample", project: f.project, entry: entry).changed)
        let record = f.ops.planProjectVersion("sample", project: f.project, entry: entry, action: .record)
        try #require(record.blocker == nil)
        try "changed again".write(to: extra, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try f.ops.execute(record) }
        try f.t.box.link("repo/.agents/skills/sample/external", to: f.t.box.path("repo"))
        for action in [ProjectVersionAction.record, .restore] {
            #expect(f.ops.planProjectVersion("sample", project: f.project, entry: entry, action: action).blocker != nil)
        }
        #expect(f.entry == entry)
        try f.apply(f.ops.planProjectVersion("sample", project: f.project, entry: entry, action: .stop))
        #expect(try String(contentsOf: extra, encoding: .utf8) == "changed again")
    }

    @Test(arguments: ["changed", "unregistered", "anotherWriter", "redirected"])
    func stalePreviewDoesNotReplaceOriginal(_ action: String) throws {
        let f = try Fixture()
        let plan = f.ops.planManageProjectSkill(f.folder)
        try #require(plan.blocker == nil)
        switch action {
        case "changed": try f.edit()
        case "unregistered": try f.ops.projectList.save([])
        case "anotherWriter": try f.apply(plan)
        default:
            try FileManager.default.moveItem(atPath: f.folder.path, toPath: f.t.box.path("outside"))
            try f.t.box.link("repo/.agents/skills/sample", to: f.t.box.path("outside"))
        }
        let data = try Data(contentsOf: f.file)
        #expect(throws: (any Error).self) { try f.ops.execute(plan) }
        #expect(try Data(contentsOf: f.file) == data)
        #expect((f.entry != nil) == (action == "anotherWriter"))
        #expect(f.ops.pendingPlan() == nil)
    }

    @Test func undoCannotOverwriteAReplacementInstallation() throws {
        let f = try Fixture()
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        let first = try #require(f.entry)
        let original = try Data(contentsOf: f.file)
        try f.edit()
        try f.apply(f.ops.planProjectVersion("sample", project: f.project, entry: first, action: .restore))
        let event = try #require(Activity.load(store: f.ops.store).first)
        let undo = f.ops.planUndo(event)
        try #require(undo.blocker == nil)
        try f.apply(f.ops.planProjectVersion("sample", project: f.project, entry: first, action: .stop))
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        let replacement = try #require(f.entry)
        #expect(replacement.installationID != first.installationID)
        #expect(throws: (any Error).self) { try f.ops.execute(undo) }
        #expect(try Data(contentsOf: f.file) == original)
        #expect(f.entry == replacement && f.ops.pendingPlan() == nil)
    }

    @Test(arguments: [true, false])
    func stopKeepsSnapshotWhenOriginalChanges(remove: Bool) throws {
        let f = try Fixture()
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        let first = try #require(f.entry)
        let stop = f.ops.planProjectVersion("sample", project: f.project, entry: first, action: .stop)
        try #require(stop.blocker == nil)
        if remove { try FileManager.default.removeItem(at: f.file) } else { try f.edit() }
        #expect(throws: (any Error).self) { try f.ops.execute(stop) }
        #expect(f.entry == first && f.ops.pendingPlan() == nil)
        let snapshot = f.ops.store.projectSnapshot(f.project, "sample")
        #expect(try Scanner.removalFingerprint(at: snapshot.path) == first.projectSnapshotFingerprint)
    }

    @Test func interruptedLocalRestoreCanFinishAndUndoWithoutUpstream() throws {
        let f = try Fixture()
        try f.apply(f.ops.planManageProjectSkill(f.folder))
        let entry = try #require(f.entry)
        try f.edit()
        let restore = f.ops.planProjectVersion("sample", project: f.project, entry: entry, action: .restore)
        let gitLock = f.ops.store.root.appendingPathComponent(".git/index.lock")
        try Data().write(to: gitLock)
        #expect(throws: (any Error).self) { try f.ops.execute(restore) }
        try FileManager.default.removeItem(at: gitLock)
        try #require(f.ops.pendingPlan() != nil)
        try f.ops.discardPending().get()
        let checker = UpdateChecker(store: f.ops.store, home: f.ops.home, adapters: f.t.adapters)
        let result = checker.run(fetch: false, includeProjects: true)
        let repair = try #require(result.updates.first { $0.isRepairingProjectUpdate })
        try f.apply(f.ops.planApplyUpdate(repair))
        let event = try #require(Activity.load(store: f.ops.store).first)
        try f.apply(f.ops.planUndo(event))
        #expect(try String(contentsOf: f.file, encoding: .utf8).hasSuffix("edited"))
        try f.apply(f.ops.planProjectVersion("sample", project: f.project, entry: entry, action: .restore))
        #expect(f.entry == entry && f.ops.pendingPlan() == nil)
    }
}
