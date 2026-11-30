import Foundation
import Testing
@testable import TackroomKit

struct RecoveryAndArchiveTests {
    @Test func unfinishedLegacyUpdateStopsAndDiscardPreservesItsJournal() throws {
        let t = try OpsBox()
        let store = t.ops.store
        try store.ensureExists()
        let source = try t.box.skill("upstream", "one")
        let current = store.skillDir("one")
        try FileManager.default.copyItem(atPath: source, toPath: current.path)
        let file = current.appendingPathComponent("my-notes")
        try Data("local edit".utf8).write(to: file)
        let lock = try Data(contentsOf: store.lockURL)
        let op = Plan(title: "legacy", op: .update(name: "one"), actor: "gui", preview: [],
                      steps: [.copyDir(from: source, to: current.path), .writeLock(Lockfile()), .commit("legacy")], blocker: nil)
        let journal = try JSONEncoder().encode(Operations.Pending(plan: op, done: 1))
        try journal.write(to: t.ops.pendingURL)
        #expect(t.ops.pendingPlan()?.blocker?.contains("abandoned-updates") == true)
        #expect(throws: (any Error).self) { try t.ops.resumePending() }
        #expect(try Data(contentsOf: t.ops.pendingURL) == journal)
        try t.ops.discardPending(archiveOnly: true).get()
        let archive = store.stateDir.appendingPathComponent("abandoned-updates")
        let saved = try #require(FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: saved) == journal)
        #expect(t.ops.pendingPlan() == nil)
        #expect(try Data(contentsOf: store.lockURL) == lock)
        #expect(try String(contentsOf: file, encoding: .utf8) == "local edit")
    }

    @Test func unrecognizedJournalRemainsAvailableIfArchivingFails() throws {
        let t = try OpsBox()
        try t.ops.store.ensureExists()
        let journal = Data(#"{"done":1}"#.utf8)
        try journal.write(to: t.ops.pendingURL)
        let archive = t.ops.store.stateDir.appendingPathComponent("abandoned-updates")
        try Data().write(to: archive)
        #expect(t.ops.pendingPlan()?.blocker != nil)
        #expect(throws: (any Error).self) { try t.ops.resumePending() }
        #expect(throws: (any Error).self) { try t.ops.discardPending().get() }
        #expect(try Data(contentsOf: t.ops.pendingURL) == journal)
        try FileManager.default.removeItem(at: archive)
        try t.ops.discardPending().get()
        let saved = try #require(FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).first)
        #expect(try Data(contentsOf: saved) == journal)
    }

    @Test func fullyCommittedLegacyJournalCanCloseWithoutReadingItsSource() throws {
        let t = try OpsBox()
        let source = try t.box.skill("upstream", "one")
        let store = t.ops.store
        try t.ops.execute(t.ops.planAdd(SkillFinder.find(in: source), harnesses: ["codex"], source: "local"))
        let head = try store.git.run(["rev-parse", "HEAD"])
        let plan = Plan(title: "legacy", op: .update(name: "one"), actor: "gui", preview: [], steps: [
            .copyDir(from: t.box.path("source-removed"), to: store.skillDir("one").path), .commit("legacy")
        ], blocker: nil)
        try JSONEncoder().encode(Operations.Pending(plan: plan, done: plan.steps.count)).write(to: t.ops.pendingURL)
        #expect(t.ops.pendingPlan()?.blocker == nil)
        #expect(throws: (any Error).self) { try t.ops.discardPending(archiveOnly: true).get() }
        try t.ops.resumePending()
        #expect(t.ops.pendingPlan() == nil)
        #expect(try store.git.run(["rev-parse", "HEAD"]) == head)
        #expect(t.isLink(".codex/skills/one"))
    }

    @Test func ordinaryZipRespectsCumulativeLimitsAndCleansPartialOutput() throws {
        let t = try OpsBox()
        let source = URL(fileURLWithPath: try t.box.skill("src", "bundle"))
        let note = source.appendingPathComponent("筆記.txt")
        try Data(repeating: 65, count: 2048).write(to: note)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: note.path)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("ref").path,
                                                   withDestinationPath: "筆記.txt")
        let zip = t.box.root.appendingPathComponent("fixture.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", source.path, zip.path]
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let parent = t.box.root.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        for (bytes, entries) in [(2048, 100), (4096, 2)] {
            #expect(throws: (any Error).self) { try SkillArchive.extract(zip, into: parent, byteLimit: bytes, entryLimit: entries) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
        let out = try SkillArchive.extract(zip, into: parent, byteLimit: 4096, entryLimit: 100)
        let found = SkillFinder.find(in: out.path)
        #expect(found.map(\.name) == ["bundle"])
        try t.ops.execute(t.ops.planAdd(found, harnesses: ["codex"], source: "local"))
        let installed = t.ops.store.skillDir("bundle")
        #expect(try Data(contentsOf: installed.appendingPathComponent("ref")) == Data(contentsOf: note))
        #expect(FileManager.default.isExecutableFile(atPath: installed.appendingPathComponent("筆記.txt").path))
    }
}
