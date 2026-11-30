import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct Phase4Tests {
    private func globalDoc(_ relative: String) throws -> String {
        try #require(AgentDocs.globalFiles.first { $0.hasSuffix("/" + relative) })
    }

    private func writeDoc(_ text: String, to path: String, in box: Sandbox) throws {
        let url = box.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func pause(_ plan: Plan, after count: Int, resumingAt cursor: Int, in t: OpsBox) throws {
        var prefix = plan
        prefix.steps = Array(plan.steps.prefix(count))
        try t.ops.execute(prefix)
        let pending = Operations.Pending(plan: plan, done: cursor)
        try JSONEncoder().encode(pending).write(to: t.ops.pendingURL, options: .atomic)
    }

    @Test func newSkillNamesFollowTheRule() {
        #expect(NewSkill.nameProblem("meeting-notes") == nil)
        #expect(NewSkill.nameProblem("Meeting") != nil)
        #expect(NewSkill.nameProblem("a--b") != nil)
        #expect(NewSkill.nameProblem("-a") != nil)
        #expect(NewSkill.nameProblem("../x") != nil)
        #expect(NewSkill.nameProblem("ok", taken: ["ok"]) != nil)
        #expect(NewSkill.descriptionProblem("  ") != nil)
    }

    @Test func aCreatedSkillReadsBackAndInstallsLikeAnyOther() throws {
        let t = try OpsBox()
        let description = "Turn notes into: decisions, \"owners\" and dates"
        let doc = NewSkill.document(name: "tk-new", description: description,
                                    body: NewSkill.starterBody(name: "tk-new", description: description))
        let found = try NewSkill.stage(name: "tk-new", document: doc, parent: t.box.root)
        #expect(found.description == description)
        let plan = t.ops.planAdd([found], harnesses: ["claude-code"], source: NewSkill.source)
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(t.isLink(".claude/skills/tk-new"))
        #expect(t.ops.store.readLock().skills["tk-new"]?.source == "created")
    }

    @Test func aSetHoldsOnlyWhatOthersCanFetch() throws {
        var lock = Lockfile()
        lock.skills["a"] = LockEntry(source: "github:o/r", contentHash: "h", harnesses: [])
        lock.skills["a"]?.path = "skills/a"
        lock.skills["a"]?.commit = "abc1234"
        lock.skills["b"] = LockEntry(source: "created", contentHash: "h", harnesses: [])
        let (set, left) = SkillSet.make(name: "dev", entries: ["a", "b", "c"].map { ($0, lock.skills[$0]) })
        #expect(set.skills == [SkillSet.Item(name: "a", source: "github:o/r", path: "skills/a", commit: "abc1234")])
        #expect(left == ["b", "c"])
        let back = try SkillSet.read(try set.encoded())
        #expect(back == set)
        #expect(back.repos == ["github:o/r"])
        // Anything else is refused.
        let evil = #"{"format":"tackroom-skill-set","version":1,"name":"x","skills":[{"name":"a","source":"git:file:///etc","path":null,"commit":null}]}"#
        #expect(throws: (any Error).self) { try SkillSet.read(Data(evil.utf8)) }
        let climb = #"{"format":"tackroom-skill-set","version":1,"name":"x","skills":[{"name":"a","source":"github:o/r","path":"../../x","commit":null}]}"#
        #expect(throws: (any Error).self) { try SkillSet.read(Data(climb.utf8)) }
        #expect(throws: (any Error).self) { try SkillSet.read(Data("{}".utf8)) }
    }

    @Test func followersTakeTheMainTextOneEntryEach() throws {
        let t = try OpsBox()
        let fm = FileManager.default
        for dir in [".claude", ".codex", ".gemini"] { try fm.createDirectory(atPath: t.box.path(dir), withIntermediateDirectories: true) }
        try "main text\n".write(toFile: t.box.path(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
        try "old codex\n".write(toFile: t.box.path(".codex/AGENTS.md"), atomically: true, encoding: .utf8)
        let sync = try DocSync(primary: globalDoc(".claude/CLAUDE.md"), followers: [globalDoc(".codex/AGENTS.md"), globalDoc(".gemini/GEMINI.md")])
        #expect(sync.outOfStep(home: t.box.root)?.count == 2)
        let plan = t.ops.planSyncDocs(sync, home: t.box.root)
        #expect(plan.blocker == nil)
        try t.ops.execute(plan)
        #expect(try String(contentsOfFile: t.box.path(".codex/AGENTS.md"), encoding: .utf8) == "main text\n")
        #expect(try String(contentsOfFile: t.box.path(".gemini/GEMINI.md"), encoding: .utf8) == "main text\n")
        #expect(sync.outOfStep(home: t.box.root) == [])
        #expect(t.ops.planSyncDocs(sync, home: t.box.root).blocker != nil)
        // Each file is its own entry: Codex's old text comes back; Gemini's file, made here, goes away.
        let entries = Activity.load(store: t.ops.store)
        let codex = try #require(entries.first { $0.title.contains(".codex/AGENTS.md") })
        try t.ops.execute(t.ops.planUndo(codex))
        #expect(try String(contentsOfFile: t.box.path(".codex/AGENTS.md"), encoding: .utf8) == "old codex\n")
        let gemini = try #require(entries.first { $0.title.contains(".gemini/GEMINI.md") })
        try t.ops.execute(t.ops.planUndo(gemini))
        #expect(!fm.fileExists(atPath: t.box.path(".gemini/GEMINI.md")))
    }

    @Test func syncStopsWhenAFileChangedAfterThePreviewOrCantBeRead() throws {
        let t = try OpsBox()
        let fm = FileManager.default
        for dir in [".claude", ".codex"] { try fm.createDirectory(atPath: t.box.path(dir), withIntermediateDirectories: true) }
        try "main\n".write(toFile: t.box.path(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
        try "old\n".write(toFile: t.box.path(".codex/AGENTS.md"), atomically: true, encoding: .utf8)
        let sync = try DocSync(primary: globalDoc(".claude/CLAUDE.md"), followers: [globalDoc(".codex/AGENTS.md")])
        let plan = t.ops.planSyncDocs(sync, home: t.box.root)
        try "edited meanwhile\n".write(toFile: t.box.path(".codex/AGENTS.md"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(try String(contentsOfFile: t.box.path(".codex/AGENTS.md"), encoding: .utf8) == "edited meanwhile\n")
        #expect(t.ops.pendingPlan() == nil)
        // Not UTF-8: never treated as empty or missing.
        try Data([0xFF, 0xFE, 0x41, 0x00]).write(to: URL(fileURLWithPath: t.box.path(".codex/AGENTS.md")))
        #expect(sync.outOfStep(home: t.box.root) == nil)
        #expect(t.ops.planSyncDocs(sync, home: t.box.root).blocker != nil)
        // Only the agents' own global files may take part.
        #expect(!DocSync(primary: sync.primary, followers: [t.box.path("Documents/notes.md")]).isValid)
        #expect(throws: (any Error).self) {
            try DocSync.save(DocSync(primary: t.box.path("hosts"), followers: []), to: t.box.root.appendingPathComponent("d.json"))
        }
    }

    @Test(arguments: [false, true], [false, true])
    func resumingSyncAfterBackupProtectsEdits(editMain: Bool, legacy: Bool) throws {
        let t = try OpsBox()
        let main = ".claude/CLAUDE.md", follower = ".codex/AGENTS.md"
        try writeDoc("main\n", to: main, in: t.box)
        try writeDoc("old\n", to: follower, in: t.box)
        let sync = try DocSync(primary: globalDoc(main), followers: [globalDoc(follower)])
        var plan = t.ops.planSyncDocs(sync, home: t.box.root)
        let replace = try #require(plan.steps.firstIndex { if case .replaceText = $0 { return true }; return false })
        if legacy { plan.steps[replace] = .writeFile(path: t.box.path(follower), contents: "main\n") }
        let backup = t.ops.store.root.appendingPathComponent(AgentDocs.backupPath(for: t.box.path(follower)))
        let firstWrite = try #require(plan.steps.firstIndex { $0.writtenPaths == [backup.path] })
        try pause(plan, after: firstWrite + 1, resumingAt: firstWrite + 1, in: t)
        #expect(try String(contentsOf: backup, encoding: .utf8) == "old\n")
        #expect(t.ops.pendingPlan() == plan)

        let changed = editMain ? main : follower
        try writeDoc("edited meanwhile\n", to: changed, in: t.box)
        do {
            try t.ops.resumePending()
            Issue.record("Expected a sync conflict")
        } catch TackroomError.conflict(let message) {
            #expect(message.contains(changed))
        }
        #expect(try String(contentsOfFile: t.box.path(changed), encoding: .utf8) == "edited meanwhile\n")
        #expect(try String(contentsOfFile: t.box.path(follower), encoding: .utf8) == (editMain ? "old\n" : "edited meanwhile\n"))
        #expect(t.ops.pendingPlan() != nil)
    }

    @Test(arguments: [false, true])
    func resumingSyncAfterReplacingTheFollowerCompletesHistory(existed: Bool) throws {
        let t = try OpsBox()
        let main = ".claude/CLAUDE.md", follower = ".codex/AGENTS.md"
        try writeDoc("main\n", to: main, in: t.box)
        try FileManager.default.createDirectory(atPath: t.box.path(".codex"), withIntermediateDirectories: true)
        if existed { try writeDoc("old\n", to: follower, in: t.box) }
        let sync = try DocSync(primary: globalDoc(main), followers: [globalDoc(follower)])
        let plan = t.ops.planSyncDocs(sync, home: t.box.root)
        let replace = try #require(plan.steps.firstIndex { if case .replaceText = $0 { return true }; return false })
        #expect(plan.steps[replace].writtenPaths == [t.box.path(follower)])
        try pause(plan, after: replace + 1, resumingAt: replace, in: t)
        try t.ops.resumePending()
        #expect(t.ops.pendingPlan() == nil)
        #expect(try String(contentsOfFile: t.box.path(follower), encoding: .utf8) == "main\n")
        #expect(Activity.load(store: t.ops.store).filter { $0.op == .editDoc(path: t.box.path(follower), project: nil) }.count == 1)
    }

    @Test func resumingSyncDoesNotReplaceADanglingLinkAtAnAbsentFollower() throws {
        let t = try OpsBox()
        let main = ".claude/CLAUDE.md", follower = ".codex/AGENTS.md"
        try writeDoc("main\n", to: main, in: t.box)
        try FileManager.default.createDirectory(atPath: t.box.path(".codex"), withIntermediateDirectories: true)
        let sync = try DocSync(primary: globalDoc(main), followers: [globalDoc(follower)])
        let plan = t.ops.planSyncDocs(sync, home: t.box.root)
        let backup = try #require(plan.steps.firstIndex { if case .writeFile = $0 { return true }; return false })
        try pause(plan, after: backup + 1, resumingAt: backup + 1, in: t)
        try t.box.link(follower, to: t.box.path("missing"))
        do {
            try t.ops.resumePending()
            Issue.record("Expected a sync conflict")
        } catch TackroomError.conflict(let message) {
            #expect(message.contains(follower))
        }
        #expect(t.isLink(follower))
    }

    @Test func syncRejectsDuplicateFollowerPathsAndTheMainPath() throws {
        let t = try OpsBox()
        let main = try globalDoc(".claude/CLAUDE.md"), follower = try globalDoc(".codex/AGENTS.md")
        try writeDoc("main\n", to: ".claude/CLAUDE.md", in: t.box)
        try writeDoc("old\n", to: ".codex/AGENTS.md", in: t.box)
        for followers in [[follower, follower], [main]] {
            let plan = t.ops.planSyncDocs(DocSync(primary: main, followers: followers), home: t.box.root)
            #expect(plan.blocker?.contains("指向同一份文件") == true)
            #expect(plan.steps.isEmpty)
        }
    }

    @Test func syncRejectsAFollowerThroughASymlinkToTheMainFolder() throws {
        let t = try OpsBox()
        try writeDoc("main\n", to: ".codex/AGENTS.md", in: t.box)
        try t.box.link(".dsh", to: t.box.path(".codex"))
        let sync = try DocSync(primary: globalDoc(".codex/AGENTS.md"), followers: [globalDoc(".dsh/AGENTS.md")])
        let plan = t.ops.planSyncDocs(sync, home: t.box.root)
        #expect(plan.blocker?.contains(".codex/AGENTS.md") == true)
        #expect(plan.blocker?.contains(".dsh/AGENTS.md") == true)
        #expect(plan.steps.isEmpty)
    }

    @Test func syncRejectsTwoAliasesOfTheSameMissingFollower() throws {
        let t = try OpsBox()
        try writeDoc("main\n", to: ".claude/CLAUDE.md", in: t.box)
        try FileManager.default.createDirectory(atPath: t.box.path(".codex"), withIntermediateDirectories: true)
        try t.box.link(".dsh", to: t.box.path(".codex"))
        let sync = try DocSync(primary: globalDoc(".claude/CLAUDE.md"), followers: [globalDoc(".codex/AGENTS.md"), globalDoc(".dsh/AGENTS.md")])
        let plan = t.ops.planSyncDocs(sync, home: t.box.root)
        #expect(plan.blocker?.contains("指向同一份文件") == true)
        #expect(plan.steps.isEmpty)
    }

    @Test func aSetFetchesEachRepoOnceAndInstallsWithItsOwnOrigin() throws {
        let t = try OpsBox()
        let repo = t.box.root.appendingPathComponent("repo")
        try t.box.skill("repo/skills", "tk-s1")
        try t.box.skill("repo/skills", "tk-s2")
        let set = SkillSet(name: "x", skills: [
            .init(name: "tk-s1", source: "github:o/r", path: "skills/tk-s1", commit: "old0000"),
            .init(name: "tk-s2", source: "github:o/r", path: "skills/tk-s2", commit: "new1111"),
            .init(name: "tk-gone", source: "github:o/r", path: nil, commit: nil),
        ])
        var downloads = 0
        let result = set.fetch { spec in downloads += 1; return (repo, spec, "new1111") }
        #expect(downloads == 1)
        #expect(Set(result.found.map(\.name)) == ["tk-s1", "tk-s2"])
        #expect(result.notes.count == 2)   // tk-gone missing; tk-s1 moved on
        let plan = t.ops.planAdd(result.found, harnesses: ["claude-code"], source: "", origins: result.origins)
        try t.ops.execute(plan)
        #expect(t.ops.store.readLock().skills["tk-s1"]?.source == "github:o/r")
        #expect(t.ops.store.readLock().skills["tk-s2"]?.commit == "new1111")
    }

    @Test func aSetFindsTheRecordedFolderEvenWhenDeepOrHidden() throws {
        let box = try Sandbox()
        let repo = box.root.appendingPathComponent("repo")
        try box.skill("repo/.hidden/a/b/c", "tk-deep")
        try box.skill("repo/other", "tk-deep")   // same name elsewhere: not picked
        let set = SkillSet(name: "x", skills: [.init(name: "tk-deep", source: "github:o/r", path: ".hidden/a/b/c/tk-deep", commit: nil)])
        let result = set.fetch { spec in (repo, spec, "c0ffee0") }
        #expect(result.found.first?.pathInSource == ".hidden/a/b/c/tk-deep")
        #expect(result.notes.isEmpty)
        // A list too long to read back is refused when written.
        let big = SkillSet(name: "big", skills: (0...SkillSet.limit).map { .init(name: "s\($0)", source: "github:o/r", path: nil, commit: nil) })
        #expect(throws: (any Error).self) { try big.encoded() }
    }
}
