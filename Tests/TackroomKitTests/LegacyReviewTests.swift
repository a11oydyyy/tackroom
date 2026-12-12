import Foundation
import Testing
@testable import TackroomKit

/// Problems listed in the 2026-11-25/26 reviews that were still open on 2026-11-28.
@Suite(.serialized) struct LegacyReviewTests {
    @Test func renamedProjectStillFindsItsRecords() throws {
        let t = try OpsBox()
        try t.box.skill("download", "tk-rename")
        try FileManager.default.createDirectory(atPath: t.box.path("repo/.git"), withIntermediateDirectories: true)
        var project = Project(name: "repo", path: t.box.path("repo"))
        try t.ops.execute(t.ops.planProjectAdd(SkillFinder.find(in: t.box.path("download/tk-rename")), project: project,
                                               harnesses: ["claude-code"], source: "local:download"))
        project.name = "repo-renamed"
        #expect(t.ops.store.readProjectLock(project).skills["tk-rename"] != nil)
        #expect(t.ops.planProjectRemove("tk-rename", project: project).blocker == nil)
    }

    @Test func undoingAProjectRemovalBringsBackTheEdits() throws {
        let t = try OpsBox()
        try t.box.skill("download", "tk-edited")
        try FileManager.default.createDirectory(atPath: t.box.path("repo/.git"), withIntermediateDirectories: true)
        let project = Project(name: "repo", path: t.box.path("repo"))
        try t.ops.execute(t.ops.planProjectAdd(SkillFinder.find(in: t.box.path("download/tk-edited")), project: project,
                                               harnesses: ["claude-code"], source: "local:download"))
        let file = t.box.path("repo/.claude/skills/tk-edited/notes.md")
        try "my notes".write(toFile: file, atomically: true, encoding: .utf8)
        let removal = t.ops.planProjectRemove("tk-edited", project: project)
        #expect(removal.preview.contains { $0.text.contains("恢復時會放回") })
        try t.ops.execute(removal)
        #expect(!FileManager.default.fileExists(atPath: file))
        let undo = t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first))
        #expect(undo.blocker == nil)
        #expect(undo.preview.contains { $0.text.contains("移除前的樣子") })
        try t.ops.execute(undo)
        #expect((try? String(contentsOfFile: file, encoding: .utf8)) == "my notes")
    }

    @Test func eachRemovalRestoresItsOwnCopy() throws {
        let t = try OpsBox()
        try t.box.skill("download", "tk-twice")
        try FileManager.default.createDirectory(atPath: t.box.path("repo/.git"), withIntermediateDirectories: true)
        let project = Project(name: "repo", path: t.box.path("repo"))
        func install() throws {
            try t.ops.execute(t.ops.planProjectAdd(SkillFinder.find(in: t.box.path("download/tk-twice")), project: project,
                                                   harnesses: ["claude-code"], source: "local:download"))
        }
        let script = t.box.path("repo/.claude/skills/tk-twice/run.sh")
        try install()
        try "echo first".write(toFile: script, atomically: true, encoding: .utf8)
        try t.ops.execute(t.ops.planProjectRemove("tk-twice", project: project))
        // Second install: only the permission of a new file differs from what was installed.
        try install()
        try "echo first".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        try t.ops.execute(t.ops.planProjectRemove("tk-twice", project: project))
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        let mode = (try FileManager.default.attributesOfItem(atPath: script)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o755)
    }

    @Test func comparisonUsesOnlyActiveCopiesAndTheirActualAgents() throws {
        let box = try Sandbox()
        let root = try #require(DefaultAdapters.claudeCode.globalRoots.first)
        func placement(_ folder: String, _ agent: String, _ state: LoadState) throws -> Placement {
            let path = try box.skill(folder, "tk-compare", description: folder)
            let copy = try #require(Scanner.readEntry(path, name: "tk-compare", acceptFlatMarkdown: false))
            return Placement(harnessID: agent, copy: copy, root: root, rootPath: box.path(folder), state: state)
        }
        let left = try placement("one", "claude-code", .loaded)
        let right = try placement("two", "codex", .loaded)
        var cursor = left
        cursor.harnessID = "cursor"
        var hidden = right
        hidden.harnessID = "cursor"
        hidden.state = .shadowed(byEntry: left.copy.entryPath)
        let disabled = try placement("ignored", "disabled", .disabledInConfig)
        let group = try #require(Overview.groups(placements: [disabled, hidden, cursor, left, right],
                                                 harnessOrder: ["disabled", "claude-code", "codex", "cursor"]).first)
        let pair = try #require(group.differingPair)
        #expect(pair.left.copy.resolvedPath == left.copy.resolvedPath)
        #expect(pair.right.copy.resolvedPath == right.copy.resolvedPath)
        #expect(pair.left.harnessIDs == ["claude-code", "cursor"])
        #expect(pair.right.harnessIDs == ["codex"])
    }

    @Test func twoProjectsWithTheirOwnVersionsAreNotAConflict() throws {
        let box = try Sandbox()
        let adapters = [box.adapt(DefaultAdapters.claudeCode)]
        try box.skill("one/.claude/skills", "tk-each", description: "one")
        try box.skill("two/.claude/skills", "tk-each", description: "two")
        let one = Project(name: "one", path: box.path("one")), two = Project(name: "two", path: box.path("two"))
        let placements = (Inventory.scan(adapters: adapters, project: one) + Inventory.scan(adapters: adapters, project: two))
            .flatMap(\.placements).filter { $0.scope == .project }
        let group = try #require(Overview.groups(placements: placements, harnessOrder: ["claude-code"]).first)
        #expect(!group.issues.contains(.versionsDiffer))
        #expect(group.differingPair == nil)

        // A global copy that differs from a project's own one still counts.
        try box.skill(".claude/skills", "tk-each", description: "global")
        let withGlobal = Inventory.scan(adapters: adapters).flatMap(\.placements) + placements
        let mixed = try #require(Overview.groups(placements: withGlobal, harnessOrder: ["claude-code"]).first)
        #expect(mixed.issues.contains(.versionsDiffer))
        let pair = try #require(mixed.differingPair)
        #expect(pair.left.copy.description == "global")
        #expect(["one", "two"].contains(pair.right.copy.description))
    }
}
