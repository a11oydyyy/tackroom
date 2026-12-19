import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor struct WriteAdmissionTests {
    private func model(_ box: AppTestSandbox) -> AppModel {
        let adapters = Paths.$scopedHome.withValue(box.root) { AdapterConfig.load() }
        let model = AppModel(home: box.root, adapters: adapters, defaults: nil)
        model.updateTimerStarted = true
        return model
    }

    private func stop(_ model: AppModel) {
        model.changeTask?.cancel()
        model.watcher = nil
        model.usageTimer?.cancel()
        model.toastDismissal?.cancel()
    }

    private func plan(_ title: String) -> Plan {
        Plan(title: title, op: .setting(name: title), actor: "user", preview: [], steps: [], blocker: nil)
    }

    @Test func recoveryClaimsTheWriterBeforeDispatchAndReleasesIt() async throws {
        let box = try AppTestSandbox()
        let m = model(box)
        defer { stop(m); box.remove() }
        m.interrupted = plan("unfinished")
        m.isWriting = true
        #expect(m.resumeInterrupted() == nil)
        m.discardInterrupted()
        #expect(m.interrupted != nil)
        m.isWriting = false
        m.proposal = plan("stale")
        m.previewID = UUID()
        let task = try #require(m.resumeInterrupted())
        #expect(m.isWriting && m.proposal == nil && m.previewID == nil && !m.canReviewPack)
        #expect(!m.beginWrite([plan("other")]))
        await task.value
        #expect(!m.isWriting && m.interrupted == nil)
    }

    @Test func failedRecoveryReleasesTheWriterAndKeepsTheJournal() async throws {
        let box = try AppTestSandbox()
        let m = model(box)
        defer { stop(m); box.remove() }
        let journal = m.operations.pendingURL
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        let invalid = Data("unreadable".utf8)
        try invalid.write(to: journal)
        let pending = try #require(m.operations.pendingPlan())
        m.interrupted = pending
        let task = try #require(m.resumeInterrupted())
        await task.value
        #expect(!m.isWriting && m.interrupted != nil && m.errorMessage != nil)
        #expect(try Data(contentsOf: journal) == invalid)
    }

    @Test func busySaveFinishesAndLaterInputSurvivesASuccessfulSave() async throws {
        let box = try AppTestSandbox()
        let m = model(box)
        defer { stop(m); box.remove() }
        try FileManager.default.createDirectory(at: box.url(".claude"), withIntermediateDirectories: true)
        try "original".write(to: box.url(".claude/CLAUDE.md"), atomically: true, encoding: .utf8)
        let doc = try #require(Paths.$scopedHome.withValue(box.root) { AgentDocs.global().first })
        m.docDrafts[doc.path] = "submitted"
        m.isWriting = true
        var refused = 0
        m.saveDoc(doc, text: "submitted") { if $0 != nil { refused += 1 } }
        #expect(!m.beginWrite([plan("busy")]) { if $0 != nil { refused += 1 } })
        #expect(refused == 2 && m.docDrafts[doc.path] == "submitted")
        m.isWriting = false
        var completed = false
        m.saveDoc(doc, text: "submitted") { error in
            #expect(error == nil)
            completed = true
        }
        m.docDrafts[doc.path] = "later"
        let deadline = ContinuousClock.now + .seconds(15)
        while (!completed || m.isScanning) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(completed && m.readDoc(doc) == "submitted")
        #expect(m.docDrafts[doc.path] == "later")
    }

    @Test func aDirectWriteCannotRetireAnotherCard() throws {
        let box = try AppTestSandbox()
        let m = model(box)
        defer { stop(m); box.remove() }
        m.cardsOnScreen = 1
        m.proposal = plan("A")
        #expect(!m.beginWrite([plan("B")]))
        m.run(plan("A"))
        #expect(!m.isWriting && m.parting == nil && m.proposal == plan("A"))
        m.proposal = nil
        let batch = UpdateBatchReview()
        m.updateBatch = batch
        #expect(!m.beginWrite([plan("B")]))
        #expect(m.updateBatch?.id == batch.id && m.parting == nil)
    }

    @Test func lateDeleteMCPAndUndoCannotReplaceANewerCard() async throws {
        let box = try AppTestSandbox()
        let m = model(box)
        defer { stop(m); box.remove() }
        try FileManager.default.createDirectory(at: box.url(".claude/skills/check"), withIntermediateDirectories: true)
        try "---\nname: check\ndescription: Example\n---\nBody".write(to: box.url(".claude/skills/check/SKILL.md"),
                                                                          atomically: true, encoding: .utf8)
        await m.refresh()
        for start in [{ m.proposeDelete(["check"], in: .overview) },
                      { m.previewMCP(name: "sample", wishes: [:]) },
                      { m.proposeUndoBatch("missing") }] {
            let task = try #require(start())
            #expect(m.previewID != nil && !m.canReviewPack)
            m.proposal = plan("new")
            await task.value
            #expect(m.proposal == plan("new") && m.deleteReview == nil && m.errorMessage == nil)
            m.proposal = nil
        }
        m.showingCreate = true
        let request = try #require(m.claimPreview(creating: true))
        m.showingCreate = false
        m.showingCreate = true
        #expect(!m.finishPreview(request, creating: true))
    }

    @Test func repeatApplyAndNavigationWhilePreparingAnUpdate() async throws {
        let box = try AppTestSandbox()
        let m = model(box)
        defer { stop(m); box.remove() }
        m.selection = .updates
        let row = UpdateCandidate(name: "sample", fromCommit: "old", toCommit: "new", newPath: box.root.path,
                                  oldPath: box.root.path, newHash: "new", upstreamReceiptHash: "new",
                                  localHash: "old", reviewedLocal: "old", local: .none)
        m.updates = [row]
        let p = plan("late")
        let job = try #require(m.prepareUpdateWrite(row, title: "first") { _ in p })
        #expect(m.prepareUpdateWrite(row, title: "again") { _ in p } == nil)
        m.selection = .activity
        await job.value
        #expect(m.previewID == nil && !m.isWriting && m.proposal == nil)
        #expect(m.operations.pendingPlan() == nil)
    }
}
