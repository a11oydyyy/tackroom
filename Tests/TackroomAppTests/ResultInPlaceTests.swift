import AppKit
import Foundation
import Testing
@testable import TackroomKit
@testable import TackroomApp

/// docs/operation-progress.md, "Where a change shows": a change's result shows
/// on the thing it changed, falls back to the page's subtitle, and never to a box.
@MainActor struct ResultInPlaceTests {
    private func model(in box: AppTestSandbox) -> AppModel {
        AppModel(home: box.root, adapters: Paths.$scopedHome.withValue(box.root) { AdapterConfig.load() }, defaults: nil)
    }

    private func plan(_ op: JournalOp, _ title: String = "t") -> Plan {
        Plan(title: title, op: op, actor: "user", preview: [], steps: [], blocker: nil)
    }

    @Test func aResultShowsOnItsSubjectThenThePageThenNowhere() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        model.selection = .global

        // Nothing on screen shows results: the toast is kept for 紀錄 and tests, nothing shows.
        model.showToast("採用 a", on: .skill("a"), saying: "已管理")
        #expect(model.toast == "採用 a" && model.feedback.result == nil)

        // The page is on screen: the result takes its subtitle.
        model.feedback.host(.page(.skills))
        model.showToast("採用 a", on: .skill("a"), saying: "已管理")
        #expect(model.feedback.result?.subject == .page(.skills))

        // The skill's own line is on screen: the result shows there, in its short words.
        model.feedback.host(.skill("a"))
        model.showToast("採用 a", on: .skill("a"), saying: "已管理")
        #expect(model.feedback.result?.subject == .skill("a") && model.feedback.result?.text == "已管理")

        // A result about another page never borrows this one's subtitle.
        model.showToast("已同意所選請求", on: .page(.proposals))
        #expect(model.feedback.result == nil)

        model.feedback.unhost(.skill("a"))
        model.feedback.unhost(.page(.skills))
        #expect(!model.feedback.isHosted(.skill("a")) && !model.feedback.isHosted(.page(.skills)))
    }

    @Test func aResultNeverStartsSidebarWork() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        model.showToast("已刪除 a", undo: {})
        #expect(model.toast != nil)
        #expect(model.progress.sidebar.isEmpty)
    }

    @Test func anUpdatedRowStaysWhereItWasWhileItsResultShows() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        model.selection = .updates
        model.feedback.host(.page(.updates))
        let candidate = UpdateCandidate(name: "a", fromCommit: "old", toCommit: "new", newPath: box.root.path,
                                        oldPath: box.root.path, newHash: "new", upstreamReceiptHash: "new",
                                        localHash: "old", reviewedLocal: "old", local: .none)
        let retained = AppliedUpdate(candidate: candidate, index: 2)
        model.showToast("更新 a", on: .update(candidate.id), saying: "已更新", retained: retained)
        #expect(model.feedback.result?.subject == .update(candidate.id))
        #expect(model.feedback.applied?.index == 2 && model.feedback.handoff == nil)

        // A result elsewhere does not keep the row.
        model.showToast("已同意所選請求", on: .page(.proposals))
        #expect(model.feedback.applied == nil)
    }

    @Test func eachPlanSaysItsResultOnWhatItChanged() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        model.selection = .global
        #expect(model.changeResult(of: plan(.adopt(name: "a", originals: [])), approving: false) == (.skill("a"), "已管理"))
        #expect(model.changeResult(of: plan(.remove(name: "a")), approving: false) == (.page(.skills), "已刪除 a"))
        #expect(model.changeResult(of: plan(.pin(name: "a", wasPinned: false)), approving: false).1 == "已固定目前版本")
        #expect(model.changeResult(of: model.operations.planPin("a", pinned: true), approving: false).1 == "已固定目前版本")
        #expect(model.changeResult(of: model.operations.planPin("a", pinned: false), approving: false).1 == "已恢復檢查更新")
        #expect(model.changeResult(of: plan(.update(name: "a", renamedTo: nil)), approving: false) == (.skill("a"), "已更新"))
        #expect(model.changeResult(of: plan(.update(name: "a", renamedTo: nil)), approving: true) == (.page(.proposals), "已同意請求"))
        let codex = model.adapters.first { $0.id == "codex" }?.name ?? "codex"
        #expect(model.changeResult(of: plan(.toggle(name: "a", harness: "codex", on: false)), approving: false).1 == "已對 \(codex) 關閉")
    }

    @Test func theUndoNamesWhatItBringsBack() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        #expect(model.undoName(of: plan(.add(name: "a")), approving: false) == "復原加入")
        #expect(model.undoName(of: plan(.toggle(name: "a", harness: "codex", on: true)), approving: false) == "改回關閉")
        #expect(model.undoName(of: plan(.toggle(name: "a", harness: "codex", on: false)), approving: false) == "改回開啟")
        #expect(model.undoName(of: plan(.pin(name: "a", wasPinned: true)), approving: false) == "改回固定")
        #expect(model.undoName(of: plan(.add(name: "a")), approving: true) == "復原同意")
        #expect(model.undoName(of: plan(.setting(name: "a")), approving: false) == nil)
    }

    @Test func commandZRunsTheUndoOnScreenOnce() throws {
        _ = NSApplication.shared
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        model.selection = .global
        model.feedback.host(.page(.skills))
        var undone = 0
        #expect(model.toastUndoLabel == nil)
        model.showToast("已加入 a", undo: { undone += 1 }, on: .page(.skills), undoName: "復原加入")
        #expect(model.toastUndoLabel == "復原加入")
        model.performUndo()
        #expect(undone == 1 && model.toastUndoLabel == nil && model.toastUndoName == nil && model.feedback.result == nil)
        model.performUndo() // nothing of ours left to undo
        #expect(undone == 1)
        // An undo that opens a preview first says so; one without a name is plain.
        model.showToast("已刪除 a", undo: {}, undoReviews: true, on: .page(.skills), undoName: "復原刪除")
        #expect(model.toastUndoLabel == "復原刪除…")
        model.feedback.unhost(.page(.skills))
        #expect(model.toastUndoLabel == nil)
        model.showToast("hidden", undo: { undone += 1 }, on: nil)
        model.performUndo()
        #expect(undone == 1 && model.toastUndoLabel == nil)
        model.feedback.host(.page(.skills))
        model.showToast("b", undo: {}, on: .page(.skills))
        #expect(model.toastUndoLabel == "復原")
        model.showToast("c", plain: true, on: .page(.skills))
        #expect(model.toastUndoLabel == nil)
    }

    @Test func unhostedWorkFollowsItsSectionUntilTheButtonReturns() {
        let progress = OperationProgress()
        let scan = progress.begin("scan", at: WorkPlace.scan)
        let check = progress.begin("check", at: WorkPlace.updateCheck)
        let pack = progress.begin("sync", priority: .write, at: WorkPlace.pack("one"))
        #expect(progress.sidebar[.updates]?.id == pack)
        #expect(progress.sidebar[.overview]?.id == scan)
        progress.host(WorkPlace.pack("one"))
        #expect(progress.sidebar[.updates]?.id == check)
        progress.host(WorkPlace.updateCheck)
        #expect(progress.sidebar[.updates] == nil)
        progress.unhost(WorkPlace.pack("one"))
        #expect(progress.sidebar[.updates]?.id == pack)
        for id in [pack, check, scan] { progress.finish(id) }
        #expect(progress.sidebar.isEmpty)
    }

    @Test func aLateSkillResultNeverBorrowsAnotherPageAndDocumentFollowsItsEditor() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        model.selection = .mcp
        model.feedback.host(.page(.mcp))
        model.feedback.host(.skill("a"))
        #expect(model.resultPlace(for: .skill("a")) == nil)
        #expect(model.resultPlace(for: .update("a")) == nil)
        model.selection = .agent("codex")
        let path = box.url("AGENTS.md").path
        model.feedback.host(.document(path))
        let edited = plan(.editDoc(path: path, project: nil))
        #expect(model.resultPlace(for: model.changeResult(of: edited, approving: false).0) == .document(path))
        #expect(model.resultPlace(for: .document("other")) == nil)
    }

    @Test func scopedUpdatesKeepTheirOwnRowsAcrossCardAndRescan() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        let project = Project(name: "p", path: box.root.path)
        func row(_ project: Project?) -> UpdateCandidate {
            UpdateCandidate(name: "a", fromCommit: "old", toCommit: "new", newPath: box.root.path,
                            oldPath: box.root.path, newHash: "new", upstreamReceiptHash: "new",
                            localHash: "old", reviewedLocal: "old", local: .none, project: project)
        }
        let global = row(nil), local = row(project)
        model.updates = [global, local]
        model.selection = .updates
        model.feedback.host(.page(.updates))
        let change = plan(.projectUpdate(name: "a", project: project, backup: UUID(), fingerprints: [:]))
        let subject = model.changeResult(of: change, approving: false).0
        #expect(subject == .update(local.id))
        #expect(model.changeResult(of: plan(.update(name: "a", renamedTo: "b")), approving: false).0 == .update(global.id))
        let retained = try #require(model.retainedUpdate(for: subject))
        #expect(retained.index == 1)
        model.cardsOnScreen = 1
        model.proposal = change
        try #require(model.beginWrite([change]))
        let card = try #require(model.parting?.id)
        model.isWriting = false
        model.showToast("done", on: subject, retained: retained)
        model.updates = [global]
        #expect(model.feedback.visibleUpdates(model.updateRows) == [global, local])
        #expect(model.feedback.result == nil && model.toastDismissal == nil)
        model.endParting(card)
        #expect(model.feedback.visibleUpdates(model.updateRows) == [global, local])
        #expect(model.feedback.result?.subject == .update(local.id))
        model.dismissToast()
        #expect(model.feedback.visibleUpdates(model.updateRows) == [global])
        model.reportFailure("failure", on: subject, title: "a", update: local, canRetry: true)
        let problem = try #require(model.feedback.failures[.update(local.id)])
        model.retryUpdate(problem)
        #expect(model.previewID == nil && !model.isWriting)
        #expect(model.pageFailures(.updates) == [problem])
        model.showToast("other", on: .page(.updates))
        model.dismissToast()
        #expect(model.feedback.failures[.update(local.id)] == problem)
        #expect(model.feedback.failures[.update(global.id)] == nil)
        model.resolveFailure(on: subject)
        #expect(model.feedback.failures.isEmpty)
    }

    @Test func packSyncAndRetryAreBoundToTheReviewedChange() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        model.selection = .updates
        let first = UpdateCandidate(name: "a", fromCommit: "old", toCommit: "new", newPath: box.root.path,
            oldPath: box.root.path, newHash: "new", upstreamReceiptHash: "new",
            localHash: "old", reviewedLocal: "old", local: .none)
        model.updates = [first]
        let skipped = model.operations.planSkipUpdate(first)
        #expect(model.changeResult(of: skipped, approving: false).1 == "已略過這一版")
        var sync = plan(.setting(name: "a"))
        sync.packAuthorization = [:]
        #expect(model.changeResult(of: sync, approving: false) == (.page(.updates), "已同步技能包"))
        model.reportFailure("failure", on: .update(first.id), title: "a", update: first, canRetry: true)
        let issue = try #require(model.feedback.failures[.update(first.id)])
        #expect(model.retryCandidate(for: issue) == first)
        var replacement = first
        replacement.fromCommit = "other"
        #expect(replacement.id == first.id)
        model.updates = [replacement]
        #expect(model.retryCandidate(for: issue) == nil)
    }
}
