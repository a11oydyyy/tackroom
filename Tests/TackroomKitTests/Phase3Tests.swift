import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct Phase3Tests {
    @Test func manySwitchesAreOneEntryAndUndoTogether() throws {
        let t = try OpsBox()
        for name in ["tk-m1", "tk-m2"] {
            try t.box.skill(".codex/skills", name)
            try t.ops.execute(t.ops.planAdopt(try #require(t.group(name))))
        }
        let plan = t.ops.planToggleMany([ToggleChange(name: "tk-m1", harness: "codex", on: false),
                                         ToggleChange(name: "tk-m2", harness: "codex", on: false),
                                         ToggleChange(name: "tk-m1", harness: "claude-code", on: true),
                                         ToggleChange(name: "nope", harness: "codex", on: false)])
        #expect(plan.blocker == nil)
        #expect(plan.preview.contains { $0.text.hasPrefix("略過 nope") })
        try t.ops.execute(plan)
        #expect(!t.isLink(".codex/skills/tk-m1") && !t.isLink(".codex/skills/tk-m2"))
        #expect(t.isLink(".claude/skills/tk-m1"))
        #expect(t.ops.store.readLock().skills["tk-m1"]?.harnesses == ["claude-code"])
        let entries = Activity.load(store: t.ops.store)
        #expect(entries.first?.title == "切換 3 個 skill 開關")
        try t.ops.execute(t.ops.planUndo(try #require(entries.first)))
        #expect(t.isLink(".codex/skills/tk-m1") && t.isLink(".codex/skills/tk-m2"))
        #expect(!t.isLink(".claude/skills/tk-m1"))
    }

    @Test func healthAndContextSize() throws {
        let box = try Sandbox()
        let short = try box.skill("s", "tk-short", description: "pdf")
        try "SECRET=1".write(toFile: short + "/.env", atomically: true, encoding: .utf8)
        let copy = try #require(Scanner.readEntry(short, name: "tk-short", acceptFlatMarkdown: false))
        let kinds = Set(SkillHealth.check(copy).map(\.kind))
        #expect(kinds == [.shortDescription, .privateFiles])
        let fine = try box.skill("s", "tk-fine", description: "Turn meeting notes into decisions and to-dos.")
        let fineCopy = try #require(Scanner.readEntry(fine, name: "tk-fine", acceptFlatMarkdown: false))
        #expect(SkillHealth.check(fineCopy).isEmpty)
        #expect(ContextBudget.characters(of: fineCopy, harnessID: "claude-code") == "tk-fine".count + fineCopy.description.count + 4)
        let manual = try box.skill("s", "tk-manual", description: "x", extra: "disable-model-invocation: true\n")
        let manualCopy = try #require(Scanner.readEntry(manual, name: "tk-manual", acceptFlatMarkdown: false))
        #expect(ContextBudget.characters(of: manualCopy, harnessID: "claude-code") == 0)
    }

    @Test func healthRequiresReadableInstructions() throws {
        let box = try Sandbox()
        let path = try box.skill("s", "receipt", description: "Review meeting notes.")
        let copy = try #require(Scanner.readEntry(path, name: "receipt", acceptFlatMarkdown: false))
        #expect(SkillHealth.report(copy) == .checked([]))
        let file = URL(fileURLWithPath: try #require(copy.skillFile))
        try Data([0, 1, 2]).write(to: file)
        #expect(SkillHealth.report(copy) == .unavailable)
        try FileManager.default.removeItem(at: file)
        #expect(SkillHealth.report(copy) == .unavailable)
        #expect(SkillHealth.report(nil) == .unavailable)
        let link = path + "-broken"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path + "-missing")
        let broken = try #require(Scanner.readEntry(link, name: "broken", acceptFlatMarkdown: false))
        #expect(SkillHealth.report(broken) == .unavailable)
    }

    @Test func unusedOnlyForAgentsWithLogs() throws {
        let box = try Sandbox()
        let path = try box.skill(".claude/skills", "tk-idle")
        let copy = try #require(Scanner.readEntry(path, name: "tk-idle", acceptFlatMarkdown: false))
        func group(_ harness: String) -> SkillGroup {
            SkillGroup(name: "tk-idle", description: "", placements: [
                Placement(harnessID: harness, copy: copy, root: SkillRoot("~/.x", .global, rank: 1), rootPath: "/x", state: .loaded)
            ], issues: [])
        }
        let old = Date().addingTimeInterval(-60 * 86400)
        #expect(UnusedSkills.isUnused(group("claude-code"), uses: 0, lastChanged: old))
        #expect(!UnusedSkills.isUnused(group("claude-code"), uses: 2, lastChanged: old))
        #expect(!UnusedSkills.isUnused(group("claude-code"), uses: 0, lastChanged: Date()))
        #expect(!UnusedSkills.isUnused(group("antigravity"), uses: 0, lastChanged: old))
    }

    @Test func batchTurnsOnRebuildsAMissingEntryAndSkipsWhatIsInPlace() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-r1")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-r1"))))
        // Already on, entry in place: nothing to do.
        #expect(t.ops.planToggleMany([ToggleChange(name: "tk-r1", harness: "codex", on: true)]).blocker != nil)
        // The entry was removed in Finder: turning on puts it back.
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/tk-r1"))
        let plan = t.ops.planToggleMany([ToggleChange(name: "tk-r1", harness: "codex", on: true)])
        #expect(plan.blocker == nil)
        #expect(plan.preview.contains { $0.kind == .add })
        try t.ops.execute(plan)
        #expect(t.isLink(".codex/skills/tk-r1"))
        // One record update for the batch, and it shows in History though the record is unchanged.
        #expect(plan.steps.filter { if case .patchLock = $0 { return true }; return false }.count == 1)
        #expect(Activity.load(store: t.ops.store).first?.title == "整理 1 個 skill 的入口")
    }

    @Test func undoingABatchLeavesRepairedEntriesOn() throws {
        let t = try OpsBox()
        for name in ["tk-a", "tk-b"] {
            try t.box.skill(".codex/skills", name)
            try t.ops.execute(t.ops.planAdopt(try #require(t.group(name))))
        }
        try t.ops.execute(t.ops.planToggle("tk-b", harness: "codex", on: false))
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/tk-a"))
        let plan = t.ops.planToggleMany([ToggleChange(name: "tk-a", harness: "codex", on: true),
                                         ToggleChange(name: "tk-b", harness: "codex", on: true)])
        try t.ops.execute(plan)
        #expect(t.isLink(".codex/skills/tk-a") && t.isLink(".codex/skills/tk-b"))
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.ops.store.readLock().skills["tk-a"]?.harnesses == ["codex"])
        #expect(t.ops.store.readLock().skills["tk-b"]?.harnesses == [])
        #expect(t.isLink(".codex/skills/tk-a") && !t.isLink(".codex/skills/tk-b"))
    }

    @Test func anEntryIsNotPutBackForASkillTurnedOffMeanwhile() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-c")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-c"))))
        try FileManager.default.removeItem(atPath: t.box.path(".codex/skills/tk-c"))
        try t.box.skill(".codex/skills", "tk-d")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-d"))))
        try t.ops.execute(t.ops.planToggle("tk-d", harness: "codex", on: false))
        let plan = t.ops.planToggleMany([ToggleChange(name: "tk-d", harness: "codex", on: true),
                                         ToggleChange(name: "tk-c", harness: "codex", on: true)])
        try t.ops.execute(t.ops.planToggle("tk-c", harness: "codex", on: false))
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        // Stopped before any write: nothing half done, nothing waiting.
        #expect(!t.isLink(".codex/skills/tk-c") && !t.isLink(".codex/skills/tk-d"))
        #expect(t.ops.pendingPlan() == nil)
    }

    @Test func aPartialUndoIsRefused() throws {
        let t = try OpsBox()
        for name in ["tk-u1", "tk-u2"] {
            try t.box.skill(".codex/skills", name)
            try t.ops.execute(t.ops.planAdopt(try #require(t.group(name))))
        }
        try t.ops.execute(t.ops.planToggleMany([ToggleChange(name: "tk-u1", harness: "codex", on: false),
                                                ToggleChange(name: "tk-u2", harness: "codex", on: false)]))
        // Something else now sits where tk-u1's entry was.
        try FileManager.default.createDirectory(atPath: t.box.path(".codex/skills/tk-u1"), withIntermediateDirectories: true)
        let undo = t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first))
        #expect(undo.blocker?.contains("tk-u1") == true)
    }

    @Test func unusedNeedsReadableLogsAndCountsRuntimeCandidates() throws {
        let box = try Sandbox()
        let path = try box.skill(".claude/skills", "tk-idle2")
        let copy = try #require(Scanner.readEntry(path, name: "tk-idle2", acceptFlatMarkdown: false))
        let root = SkillRoot("~/.x", .global, rank: 1)
        let group = SkillGroup(name: "tk-idle2", description: "", placements: [
            Placement(harnessID: "claude-code", copy: copy, root: root, rootPath: "/x", state: .loaded)
        ], issues: [])
        let old = Date().addingTimeInterval(-60 * 86400)
        #expect(!UnusedSkills.isUnused(group, uses: 0, lastChanged: old, readable: ["codex"]))
        #expect(UnusedSkills.isUnused(group, uses: 0, lastChanged: old, readable: ["claude-code"]))
        let candidates = [copy, copy].enumerated().map { i, c -> Placement in
            var c = c
            c.entryPath += "\(i)"
            return Placement(harnessID: "opencode", copy: c, root: root, rootPath: "/x", state: .runtimeCandidate)
        }
        let budget = ContextBudget.byAgent(candidates)["opencode"]
        #expect(budget?.skills.count == 1)
        #expect(budget?.total == ContextBudget.characters(of: copy, harnessID: "opencode"))
    }

    @Test func ignoringUnusedLastsThirtyDaysFromThatDay() throws {
        let box = try Sandbox()
        var notes = DismissedNotices(url: box.root.appendingPathComponent("d.json"))
        let group = SkillGroup(name: "tk-q", description: "", placements: [], issues: [.unused])
        let day = DismissedNotices.day.date(from: "2026-11-30")!
        try notes.set(group, .unused, dismissed: true, now: day)
        #expect(notes.contains(group, .unused, now: day.addingTimeInterval(86400)))
        #expect(notes.contains(group, .unused, now: day.addingTimeInterval(29 * 86400)))
        #expect(!notes.contains(group, .unused, now: day.addingTimeInterval(31 * 86400)))
        // Written by the earlier version as year-month: kept to that month's end.
        var old = DismissedNotices(url: box.root.appendingPathComponent("old.json"))
        try JSONEncoder().encode(["tk-q|unused|2026-11"]).write(to: old.url)
        old = DismissedNotices(url: old.url)
        #expect(old.contains(group, .unused, now: day))
        #expect(!old.contains(group, .unused, now: day.addingTimeInterval(2 * 86400)))
    }

    @Test func usageReportSaysWhichLogsWereRead() throws {
        let box = try Sandbox()
        let claude = box.root.appendingPathComponent("home/.claude/projects/p")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try "{}\n".write(to: claude.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        let codex = box.root.appendingPathComponent("home/.codex/sessions")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try "{}\n".write(to: codex.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: codex.appendingPathComponent("b.jsonl").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: codex.appendingPathComponent("b.jsonl").path) }
        let report = UsageCounter.report(names: ["x"], roots: [box.path("home/.claude/projects"), codex.path], cache: nil)
        #expect(report.readable == ["claude-code"])
    }

    @Test func turningAllOffDoesNotRecordSkillsThatWereAlreadyOff() throws {
        let t = try OpsBox()
        for name in ["tk-e", "tk-f"] {
            try t.box.skill(".codex/skills", name)
            try t.ops.execute(t.ops.planAdopt(try #require(t.group(name))))
        }
        try t.ops.execute(t.ops.planToggle("tk-f", harness: "codex", on: false))
        let plan = t.ops.planToggleMany([ToggleChange(name: "tk-e", harness: "codex", on: false),
                                         ToggleChange(name: "tk-f", harness: "codex", on: false)])
        guard case .toggleMany(let changes, _) = plan.op else { Issue.record("not a batch"); return }
        #expect(changes.map(\.name) == ["tk-e"])
        try t.ops.execute(plan)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(t.ops.store.readLock().skills["tk-f"]?.harnesses == [])
        #expect(t.ops.store.readLock().skills["tk-e"]?.harnesses == ["codex"])
    }

    @Test func clearingAStrayEntryStopsIfTheSkillWasTurnedOnMeanwhile() throws {
        let t = try OpsBox()
        try t.box.skill(".codex/skills", "tk-g")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-g"))))
        // Off in the record, yet its link is still there.
        var lock = t.ops.store.readLock()
        lock.skills["tk-g"]?.harnesses = []
        try t.ops.execute(Plan(title: "t", op: .setting(name: "tk-g"), actor: "gui", preview: [],
                               steps: [.patchLock(base: t.ops.store.readLock(), new: lock), .commit("t")], blocker: nil))
        #expect(t.isLink(".codex/skills/tk-g"))
        let plan = t.ops.planToggleMany([ToggleChange(name: "tk-g", harness: "codex", on: false)])
        #expect(plan.title == "整理 1 個 skill 的入口")
        // Turned on again before the clean-up is confirmed.
        var again = t.ops.store.readLock()
        again.skills["tk-g"]?.harnesses = ["codex"]
        try t.ops.execute(Plan(title: "t", op: .setting(name: "tk-g"), actor: "gui", preview: [],
                               steps: [.patchLock(base: t.ops.store.readLock(), new: again), .commit("t")], blocker: nil))
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.isLink(".codex/skills/tk-g"))
    }

    @Test func aSingleFileSkillAlreadyInPlaceIsNotAChange() throws {
        let t = try OpsBox(withDSH: true)
        let file = t.box.path(".dsh/skills/tk-flat.md")
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "---\nname: tk-flat\ndescription: d\n---\n".write(toFile: file, atomically: true, encoding: .utf8)
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-flat"))))
        try t.ops.execute(t.ops.planToggle("tk-flat", harness: "claude-code", on: true))
        let again = t.ops.planToggleMany([ToggleChange(name: "tk-flat", harness: "claude-code", on: true)])
        #expect(again.blocker != nil)
    }

    @Test func unfinishedPlansFromTheEarlierBuildStillRead() throws {
        let json = #"{"verifyEnabled":{"name":"a","harness":"codex"}}"#
        let step = try JSONDecoder().decode(Step.self, from: Data(json.utf8))
        #expect(step == .verifyEnabled(name: "a", harness: "codex"))
    }
}
