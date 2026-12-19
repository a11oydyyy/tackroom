import Darwin
import Foundation
import os
import Testing
@testable import TackroomKit

@Suite struct UpdateBatchTests {
    private func configuredOperations(_ fixture: Operations) -> Operations {
        var ops = fixture
        ops.adapters = Paths.$scopedHome.withValue(ops.home) { AdapterConfig.load() }
        return ops
    }

    @Test func automationRequiresADifferentExistingHomeDirectory() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let reference = box.root.appendingPathComponent("reference-home", isDirectory: true)
        let separate = box.root.appendingPathComponent("stand-in", isDirectory: true)
        for url in [reference, separate] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try box.link("same-home-link", to: reference.path)
        try box.link("stand-in-link", to: separate.path)

        #expect(!Paths.isDifferentDirectory(reference, from: reference))
        #expect(!Paths.isDifferentDirectory(separate.appendingPathComponent("../reference-home"), from: reference))
        #expect(!Paths.isDifferentDirectory(box.root.appendingPathComponent("same-home-link"), from: reference))
        #expect(!Paths.isDifferentDirectory(box.root.appendingPathComponent("missing"), from: reference))
        #expect(Paths.isDifferentDirectory(separate, from: reference))
        #expect(Paths.isDifferentDirectory(box.root.appendingPathComponent("stand-in-link"), from: reference))
    }

    @Test func classificationUsesTheWorstFindingAndBlocksUnknownOrEditedCopies() {
        let plan = Plan(title: "update", op: .update(name: "skill"), actor: "test",
                        preview: [], steps: [], blocker: nil)
        func group(_ local: LocalChange, _ risk: RiskSeverity) -> UpdateBatch.Group {
            .classify(local: local, severity: risk, plan: plan)
        }
        #expect(group(.none, .none) == .direct)
        #expect(group(.none, .low) == .direct)
        #expect(group(.none, .medium) == .caution)
        #expect(group(.none, .high) == .individual)
        #expect(group(.edited(whitespaceOnly: false), .none) == .individual)
        #expect(group(.edited(whitespaceOnly: true), .medium) == .individual)
        #expect(group(.unknown, .none) == .individual)
        var blocked = plan
        blocked.blocker = "cannot write"
        #expect(UpdateBatch.Group.classify(local: .none, severity: .none, plan: blocked) == .individual)
    }

    @Test func mixedScopeBatchSharesActivityIDAndUndoRestoresEveryCopy() throws {
        let f = try ProjectUpdateFixture()
        try f.upstream.write("skills/tk-up/link.txt", "Documentation: https://example.com/guide")
        try f.upstream.commit("add reference")
        let ops = configuredOperations(f.ops)
        let items = ops.prepareUpdateBatch(f.check().updates)
        try #require(items.count == 3)
        #expect(items.allSatisfy { $0.group == .caution && $0.findings.contains { $0.text.contains("example.com") } })

        let reports = OSAllocatedUnfairLock(initialState: [Int]())
        let result = WorkProgress.$observer.withValue({ done, total in
            reports.withLock { $0.append(total == 3 ? done : -1) }
        }) { ops.executeUpdateBatch(items, checker: f.checker) }
        #expect(reports.withLock { $0 } == [0, 1, 2, 3])
        #expect(result.completed == 3)
        #expect(result.failures.isEmpty)
        let history = Activity.load(store: f.store)
        let entries = history.filter { $0.batch == result.batch }
        #expect(entries.count == 3)
        #expect(Set(entries.map(\.op)) == Set(items.map(\.plan.op)))
        #expect(entries.allSatisfy { $0.canUndo })
        #expect(Activity.undoableBatches(in: history, store: f.store).contains(result.batch))
        #expect(f.check(fetch: false).updates.isEmpty)

        let undo = try f.ops.prepareUndoBatch(result.batch)
        #expect(undo.confirmation.blocker == nil)
        try f.ops.undoBatch(undo)
        #expect(f.check(fetch: false).updates.count == 3)
        let paths = [f.store.skillDir(ProjectUpdateFixture.name)] + [f.first, f.second].flatMap {
            [f.store.projectSnapshot($0, ProjectUpdateFixture.name)] + f.copies(in: $0)
        }
        for path in paths {
            #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("upstream.txt").path))
            #expect(!FileManager.default.fileExists(atPath: path.appendingPathComponent("link.txt").path))
        }
    }

    @Test func retryRebuildsTheReviewedExportButNeverWritesOrReplacesLocalEdits() throws {
        let f = try ProjectUpdateFixture()
        let ops = configuredOperations(f.ops)
        let update = try #require(f.check().updates.first { $0.project == nil })
        let export = URL(fileURLWithPath: update.newPath).appendingPathComponent("upstream.txt")
        try "changed".write(to: export, atomically: true, encoding: .utf8)
        let original = ops.store.readLock()
        let retry = ops.planRetryUpdate(update)
        #expect(retry.blocker == nil)
        #expect(!retry.steps.isEmpty)
        #expect(ops.store.readLock() == original)
        let local = URL(fileURLWithPath: update.oldPath).appendingPathComponent("local.txt")
        try "draft".write(to: local, atomically: true, encoding: .utf8)
        let refused = ops.planRetryUpdate(update)
        #expect(refused.blocker != nil && refused.steps.isEmpty)
        #expect(try String(contentsOf: local, encoding: .utf8) == "draft")
        #expect(ops.store.readLock() == original)
    }

    @Test func aLateProjectEditFailsOnlyThatItemAndPreservesTheEdit() throws {
        let f = try ProjectUpdateFixture()
        let ops = configuredOperations(f.ops)
        let items = ops.prepareUpdateBatch(f.check().updates)
        try #require(items.map { $0.update.project?.id } == [nil, f.first.id, f.second.id])
        let copy = try #require(f.copies(in: f.first).first)
        let edit = copy.appendingPathComponent("local.txt")
        try "My local edit".write(to: edit, atomically: true, encoding: .utf8)

        let result = ops.executeUpdateBatch(items, checker: f.checker)
        #expect(result.completed == 2)
        #expect(result.failures.map(\.key) == [items[1].update.key])
        #expect(result.failures.first?.reason == UpdateBatch.changed.localizedDescription)
        #expect(try String(contentsOf: edit, encoding: .utf8) == "My local edit")
        #expect(f.check(fetch: false).updates.map(\.key) == [items[1].update.key])
        #expect(Activity.load(store: f.store).filter { $0.batch == result.batch }.count == 2)
    }

    @Test(arguments: ["A different plain-text change", "Uses $EXAMPLE_TOKEN"])
    func changedUpstreamRequiresAnotherReview(_ text: String) throws {
        let f = try ProjectUpdateFixture()
        let ops = configuredOperations(f.ops)
        let items = ops.prepareUpdateBatch(f.check().updates.filter { $0.project == nil })
        let item = try #require(items.first)
        #expect(item.group == .direct)
        try f.upstream.write("skills/tk-up/upstream.txt", text)
        try f.upstream.commit("v3")
        let new = try #require(f.check().updates.first { $0.project == nil })
        let expected: UpdateBatch.Group = text.contains("TOKEN") ? .individual : .direct
        #expect(ops.prepareUpdateBatch([new]).first?.group == expected)

        let result = ops.executeUpdateBatch(items, checker: f.checker)
        #expect(result.completed == 0)
        #expect(result.failures.first?.reason == UpdateBatch.changed.localizedDescription)
        #expect(!FileManager.default.fileExists(atPath: f.store.skillDir(item.update.name).appendingPathComponent("upstream.txt").path))
    }

    /// Renames move the folder that agent entries point at, so they are reviewed one at a time.
    @Test func renamedUpdateRequiresIndividualReview() throws {
        let (t, upstream, checker) = try UpdatesTests().installed()
        let ops = configuredOperations(t.ops)
        try upstream.write("skills/tk-up/SKILL.md", "---\nname: renamed\ndescription: v2\n---\nDo the thing.\n")
        try upstream.commit("rename")
        let update = try #require(checker.run().updates.first)
        let item = try #require(ops.prepareUpdateBatch([update]).first)

        #expect(update.local == .none)
        #expect(item.group == .individual)
        #expect(item.plan.blocker == L("新版改了名稱，請逐一審閱"))
        #expect(ops.executeUpdateBatch([item], checker: checker).completed == 0)
        #expect(FileManager.default.fileExists(atPath: ops.store.skillDir(update.name).path))
        #expect(checker.run(fetch: false).updates.map(\.id) == [item.id])
    }

    @Test func caseOnlyRenameRequiresIndividualReview() throws {
        let (t, upstream, checker) = try UpdatesTests().installed()
        let ops = configuredOperations(t.ops)
        try upstream.write("skills/tk-up/SKILL.md", "---\nname: TK-up\ndescription: v2\n---\nDo the thing.\n")
        try upstream.commit("change capitalization")
        let update = try #require(checker.run().updates.first)
        let item = try #require(ops.prepareUpdateBatch([update]).first)

        #expect(update.local == .none)
        #expect(item.group == .individual)
        #expect(item.plan.blocker == L("名稱僅大小寫不同，請逐一審閱"))
        #expect(ops.executeUpdateBatch([item], checker: checker).completed == 0)
        #expect(checker.run(fetch: false).updates.map(\.id) == [item.id])
    }

    @Test func changedAgentFoldersRefuseTheReviewedPlan() throws {
        let f = try ProjectUpdateFixture()
        let ops = configuredOperations(f.ops)
        let update = try #require(f.check().updates.first { $0.project == nil })
        let item = try #require(ops.prepareUpdateBatch([update]).first)
        try AdapterConfig.setMainDir("codex", to: f.t.box.path("new-codex-skills"),
                                     url: f.t.box.root.appendingPathComponent(".tackroom/adapters.toml"))

        let result = ops.executeUpdateBatch([item], checker: f.checker)
        #expect(result.completed == 0)
        #expect(result.failures.first?.reason == Operations.agentFoldersChangedMessage)
    }

    @Test func recheckWaitsForTheSourceWhileHoldingTheStoreWriterLock() throws {
        let f = try ProjectUpdateFixture()
        let ops = configuredOperations(f.ops)
        var checker = f.checker
        checker.offlineLockWait = .seconds(45)
        let update = try #require(f.check().updates.first { $0.project == nil })
        let items = ops.prepareUpdateBatch([update])
        try f.upstream.write("skills/tk-up/upstream.txt", "upstream v3")
        try f.upstream.commit("v3")
        let cache = checker.cacheDir(for: f.upstream.url, ref: nil)
        let sourceFD = open(checker.sourceLockURL(cache).path, O_RDWR | O_CLOEXEC)
        try #require(sourceFD >= 0)
        defer { close(sourceFD) }
        try #require(flock(sourceFD, LOCK_EX | LOCK_NB) == 0)

        // Both sides perform blocking flock / git work. Keep the observer and
        // writer on independent threads so other suites cannot starve the
        // observer's continuation until after the source-lock timeout.
        let finished = DispatchSemaphore(value: 0)
        let batch = OSAllocatedUnfairLock<UpdateBatch.Result?>(initialState: nil)
        Thread.detachNewThread { [checker] in
            let result = ops.executeUpdateBatch(items, checker: checker)
            batch.withLock { $0 = result }
            finished.signal()
        }
        // A background refresh owns the source lock while the batch approaches
        // validation. Observe the writer lock before advancing the cache head.
        let deadline = ContinuousClock.now + .seconds(20)
        var writerIsLocked = false
        repeat {
            let fd = open(ops.store.stateDir.path, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 {
                try #require(errno == EWOULDBLOCK)
                writerIsLocked = true
                break
            }
            close(fd)
            Thread.sleep(forTimeInterval: 0.02)
        } while ContinuousClock.now < deadline
        #expect(writerIsLocked)
        #expect(try checker.refresh(f.upstream.url, into: cache, ref: nil) != update.toCommit)
        #expect(FileManager.default.fileExists(atPath: update.newPath))
        try #require(flock(sourceFD, LOCK_UN) == 0)

        try #require(finished.wait(timeout: .now() + 45) == .success)
        let result = try #require(batch.withLock { $0 })
        #expect(result.completed == 0)
        #expect(result.failures.first?.reason == UpdateBatch.changed.localizedDescription)
        #expect(!FileManager.default.fileExists(atPath: ops.pendingURL.path))
    }
}
