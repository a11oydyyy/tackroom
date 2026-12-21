import AppKit
import SwiftUI
import Combine
import Foundation
import Testing
import TackroomKit
@testable import TackroomApp

/// docs/operation-progress.md, "Where a change shows": a confirmed card parts
/// before its toast, and a short reason stays beside the control pressed.
@MainActor struct ChangeInPlaceTests {
    /// A model whose folders match the sandbox's settings, so writes may begin.
    private func model(in box: AppTestSandbox) -> AppModel {
        AppModel(home: box.root, adapters: Paths.$scopedHome.withValue(box.root) { AdapterConfig.load() }, defaults: nil)
    }

    private func plan(_ title: String) -> Plan {
        Plan(title: title, op: .setting(name: title), actor: "user", preview: [], steps: [], blocker: nil)
    }

    @Test func aSeparatorRequiresBothNeighboursOnTheSameLine() {
        #expect(!FlowSeparator.fits(x: 0, width: 4, spacing: 6, next: 30, available: 120))
        #expect(!FlowSeparator.fits(x: 81, width: 4, spacing: 6, next: 30, available: 120))
        #expect(FlowSeparator.fits(x: 80, width: 4, spacing: 6, next: 30, available: 120))
    }

    @Test func anItemWhoseDotDoesNotFitStartsTheNextRow() {
        func height(_ width: CGFloat) -> CGFloat {
            NSHostingView(rootView: FlowRow(spacing: 6) {
                Color.clear.frame(width: 80, height: 20)
                Color.clear.frame(width: 4, height: 20).layoutValue(key: FlowSeparator.self, value: true)
                Color.clear.frame(width: 30, height: 20)
            }.frame(width: width)).fittingSize.height
        }
        #expect(height(126) == 20) // 80 + 6 + 4 + 6 + 30
        #expect(height(120) == 46) // the item fits, its dot does not
        #expect(height(100) == 46)
    }

    @Test func darkAgentNamesAndWhiteSyncTextStayReadable() throws {
        let appearance = try #require(NSAppearance(named: .darkAqua))
        func luminance(_ color: NSColor) -> CGFloat {
            let rgb = color.usingColorSpace(.sRGB)!
            func linear(_ c: CGFloat) -> CGFloat {
                c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        appearance.performAsCurrentDrawingAppearance {
            let background = luminance(NSColor(Theme.win))
            for adapter in [DefaultAdapters.codex, DefaultAdapters.cursor] {
                let text = luminance(NSColor(AgentLogo.color(adapter)))
                #expect((text + 0.05) / (background + 0.05) >= 4.5)
            }
            #expect(1.05 / (luminance(NSColor(Theme.brandFill)) + 0.05) >= 4.5)
        }
    }

    @Test func updatingAConfirmedPillDoesNotRestartItsAnimation() throws {
        let view = ConfirmationGlyphView(frame: NSRect(x: 0, y: 0, width: 36, height: 16))
        let ink = NSColor.white
        view.show(.working(nil), title: "Confirm", ink: ink)
        let rotation = try #require(view.arc.animation(forKey: "turn"))
        #expect(rotation.duration == 1.1)
        view.show(.working(nil), title: "Confirm", ink: ink)
        #expect(view.arc.animation(forKey: "turn") === rotation)
        view.show(.working(0.75), title: "Confirm", ink: ink)
        #expect(view.arc.animationKeys() == nil)
        #expect(view.arc.strokeEnd == 0.75)
        view.show(.done, title: "Confirm", ink: ink)
        #expect(view.arc.animationKeys() == nil)
        #expect(view.check.opacity == 1)
        let incoming = try #require(view.check.animation(forKey: "swap"))
        view.show(.done, title: "Confirm", ink: ink)
        #expect(view.check.animation(forKey: "swap") === incoming)
    }

    @Test func aConfirmedCardPartsOnlyWhileOneIsOnScreenAndItsToastWaits() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }

        // Headless: nothing parts, the toast shows at once.
        model.proposal = plan("A")
        #expect(model.beginWrite([plan("A")]))
        #expect(model.parting == nil && model.proposal == nil)
        model.isWriting = false
        model.showToast("A")
        #expect(model.toast == "A")
        model.toast = nil

        // A card on screen: it stays as the parting card, and its toast waits for it to go.
        model.cardsOnScreen = 1
        model.proposal = plan("B")
        #expect(model.beginWrite([plan("B")]))
        let parting = try #require(model.parting)
        #expect(parting.plan == plan("B") && model.proposal == nil)
        model.isWriting = false
        model.showToast("B")
        #expect(model.toast == nil)
        model.endParting(UUID())
        #expect(model.parting != nil)
        model.endParting(parting.id)
        #expect(model.parting == nil && model.toast == "B")
    }

    @Test func aNewCardReplacesTheOneParting() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        model.cardsOnScreen = 1
        model.proposal = plan("A")
        #expect(model.beginWrite([plan("A")]))
        #expect(model.parting != nil)
        model.isWriting = false
        model.proposal = plan("C")
        #expect(model.parting == nil)
        // A toast asked for after the card is gone is not held back.
        model.showToast("C")
        #expect(model.toast == "C")
    }

    @Test func releasingTheToastDoesNotInvalidateTheInventory() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        model.cardsOnScreen = 1
        model.proposal = plan("A")
        try #require(model.beginWrite([plan("A")]))
        let id = try #require(model.parting?.id)
        model.isWriting = false
        var changes = 0
        let subscription = model.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        var undone = false
        model.showToast("A", undo: { undone = true }, undoReviews: true)
        #expect(model.toastDismissal == nil)
        model.endParting(id)
        #expect(model.toast == "A" && model.toastUndoReviews)
        model.undoToast()
        #expect(undone && model.toast == nil)
        #expect(changes == 0)
    }

    @Test func aScanDoesNotDisplaceTheResultOrShowUnderTheCard() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer { model.toastDismissal?.cancel() }
        model.cardsOnScreen = 1
        model.proposal = plan("A")
        try #require(model.beginWrite([plan("A")]))
        let id = try #require(model.parting?.id)
        model.isWriting = false
        model.showToast("A")
        let read = model.progress.begin("read", priority: .background)
        for _ in 0..<100 where model.progress.current == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.progress.current?.id == read)
        #expect(model.progress.sidebar[.overview]?.id == read)
        model.endParting(id)
        // 背景工作與操作結果各自保持可見。
        #expect(model.toast == "A")
        #expect(model.progress.sidebar[.overview]?.id == read)
        let write = model.progress.begin("write", priority: .write)
        #expect(model.progress.sidebar[.overview]?.id == write)
        model.progress.finish(write)
        #expect(model.progress.sidebar[.overview]?.id == read)
        model.progress.finish(read)
    }

    @Test func replacingAPartingCardDiscardsItsPendingUndo() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        model.cardsOnScreen = 1
        model.proposal = plan("A")
        try #require(model.beginWrite([plan("A")]))
        let old = try #require(model.parting?.id)
        model.isWriting = false
        model.showToast("A", undo: { Issue.record("Stale undo") })
        model.updateBatch = UpdateBatchReview()
        model.endParting(old)
        #expect(model.toastAfterParting == nil)
        #expect(model.toast == nil && model.toastUndo == nil && model.updateBatch != nil)
    }

    @Test func quietWorkDoesNotRedrawEveryControlAfterTheCardLeaves() {
        let progress = OperationProgress()
        progress.host("confirm")
        let write = progress.begin("write", priority: .write, at: "confirm")
        progress.finish(write)
        progress.unhost("confirm")
        let scan = progress.begin("scan", priority: .background)
        progress.report(scan, completed: 1, total: 2)
        progress.finish(scan)
        #expect(progress.current == nil)
        #expect(progress.settled == nil)
    }

    @Test func aResultCoversOnlyAutomaticScanProgress() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        defer {
            model.changeTask?.cancel()
            model.watcher = nil
            model.usageTimer?.cancel()
        }
        // 只驗證掃描的顯示條件，不讓平行測試的負載和提示期限互相影響。
        model.toast = "result"
        await model.refresh()
        let first = try #require(model.progress.finished[WorkPlace.scan]?.id)
        let previous = model.lastScan
        await model.refresh()
        #expect(model.lastScan != previous)
        #expect(model.progress.finished[WorkPlace.scan]?.id == first)
        #expect(model.toast == "result")
        await model.refresh(forceUsage: true)
        #expect(model.progress.finished[WorkPlace.scan]?.id != first)
    }

    @Test func aScanThatNeverAppearedDoesNotNotifyWorkingButtons() {
        let progress = OperationProgress()
        progress.host("confirm")
        let write = progress.begin("save", priority: .write, at: "confirm")
        var changes = 0
        let token = progress.objectWillChange.sink { changes += 1 }
        defer { token.cancel() }
        let read = progress.begin("scan", priority: .background, at: WorkPlace.scan)
        progress.report(read, completed: 1, total: 2)
        progress.finish(read)
        #expect(changes == 0)
        #expect(progress.placed["confirm"]?.id == write)
        progress.finish(write, succeeded: false)
        #expect(progress.finished["confirm"]?.succeeded == false)
        #expect(changes == 1)
    }

    @Test func rescanningPreparesFreshListMetadataBeforeRowsRequestIt() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let dir = box.url(".claude/skills/remaining")
        let file = dir.appendingPathComponent("SKILL.md")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "---\nname: remaining\ndescription: Test\n---\nText"
            .write(to: file, atomically: true, encoding: .utf8)
        let model = model(in: box)
        defer { model.changeTask?.cancel(); model.watcher = nil; model.usageTimer?.cancel() }
        await model.refresh()
        let group = try #require(model.singleGroup(named: "remaining", in: .overview))
        let path = try #require(group.placements.first?.copy.skillFile)
        let initial = try #require(model.provenance(of: group))
        let firstDate = try #require(model.updatedDate(file: path))
        let changed = Date(timeIntervalSince1970: 1_690_000_000)
        try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: path)
        var marks = SkillNotes(url: model.originMarks.url)
        try marks.set("local", for: "remaining", now: changed)
        await model.refresh()
        #expect(!model.provenanceCache.values.contains(initial))
        #expect(model.provenanceCache.values.contains(.marked(text: "local", date: changed)))
        #expect(firstDate != changed)
        #expect(model.dateCache[path] == .some(changed))
        #expect(model.provenance(of: group) == .marked(text: "local", date: changed))
        #expect(model.updatedDate(file: path) == changed)
    }

    @Test(arguments: [false, true])
    func adoptionOffersItsUndoPreviewBeforeTheInventoryArrives(filtered: Bool) async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try await Paths.$scopedHome.withValue(box.root) {
            let dir = box.url(".claude/skills/demo")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "---\nname: demo\ndescription: Test\n---\nText"
                .write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            let model = model(in: box)
            defer { model.toastDismissal?.cancel() }
            model.globalResults = Inventory.scan(adapters: model.adapters)
            let group = try #require(model.singleGroup(named: "demo", in: .overview))
            let plan = model.operations.planAdopt(group)
            try #require(plan.blocker == nil)
            model.isScanning = true
            model.cardsOnScreen = 1
            model.pickOnly("demo")
            if filtered { model.manageFilter = .unmanaged }
            model.proposal = plan
            model.confirmProposal(plan)
            let card = try #require(model.parting?.id)
            let deadline = ContinuousClock.now + .seconds(15)
            while model.isWriting && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!model.isWriting && model.errorMessage == nil)
            #expect(model.parting?.adopting == "demo")
            #expect(model.animateNextScan == filtered)
            #expect(model.toast == nil)
            model.endParting(card)
            #expect(model.parting?.adopting == nil)
            #expect(model.activity.isEmpty && model.toast == plan.title)
            try #require(model.toastUndo != nil && model.toastUndoReviews)
            model.undoToast()
            while model.proposal == nil && model.errorMessage == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let entry = try #require(Activity.load(store: model.operations.store).first)
            let undo = try #require(model.proposal)
            #expect(undo.op == .undo(of: entry.id) && undo.blocker == nil)
            #expect(model.operations.store.readLock().skills["demo"] != nil)
        }
    }

    @Test(arguments: [false, true])
    func deletingWhileAScanIsBusyAllowsImmediateUndoPreview(navigated: Bool) async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try await Paths.$scopedHome.withValue(box.root) {
            for name in ["alpha", "beta"] {
                let dir = box.url(".claude/skills/" + name)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try "---\nname: \(name)\ndescription: Test\n---\nText"
                    .write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            }
            let model = model(in: box)
            defer {
                model.toastDismissal?.cancel()
                model.changeTask?.cancel()
                model.watcher = nil
                model.usageTimer?.cancel()
            }
            model.globalResults = Inventory.scan(adapters: model.adapters)
            let group = try #require(model.singleGroup(named: "alpha", in: .overview))
            let review = model.operations.prepareDelete([group])
            try #require(review.confirmation.blocker == nil && review.batch == nil)
            model.pickOnly("alpha")
            model.cardsOnScreen = 1
            model.proposal = review.confirmation
            model.isScanning = true
            model.runDelete(review)
            let id = try #require(model.parting?.id)
            let deadline = ContinuousClock.now + .seconds(15)
            while model.isWriting && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(model.errorMessage == nil && !model.isWriting)
            #expect(model.selectedSkill == "alpha")
            #expect(model.toast == nil)
            model.endParting(id)
            try #require(model.toastUndo != nil && model.activity.isEmpty)
            model.undoToast()
            while model.proposal == nil && model.errorMessage == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(model.errorMessage == nil)
            let undo = try #require(model.proposal)
            #expect(undo.blocker == nil)
            let entry = try #require(Activity.load(store: model.operations.store).first)
            #expect(undo.op == .undo(of: entry.id))
            #expect(!FileManager.default.fileExists(atPath: box.url(".claude/skills/alpha").path))
            model.cancelProposal(undo)
            if navigated {
                model.recordInteraction()
                model.pickOnly(nil)
            }
            model.isScanning = false
            await model.refresh()
            #expect(model.selectedSkill == (navigated ? nil : "beta"))
        }
    }

    @Test func deletionUsesTheDisplayedOrderAndDoesNotExpandACollapsedPack() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try await Paths.$scopedHome.withValue(box.root) {
            for name in ["alpha", "beta", "charlie"] {
                let dir = box.url(".claude/skills/" + name)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try "---\nname: \(name)\ndescription: Test\n---\nText"
                    .write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            }
            let model = model(in: box)
            defer {
                model.toastDismissal?.cancel()
                model.changeTask?.cancel()
                model.watcher = nil
                model.usageTimer?.cancel()
            }
            model.globalResults = Inventory.scan(adapters: model.adapters)
            model.feedback.host(.page(.skills))
            model.deleteMotion.page = .overview
            model.deleteMotion.order = [Picks.Now(pack: "closed"), Picks.Now(skill: "alpha"), Picks.Now(skill: "charlie")]
            model.pickOnly("alpha")
            await model.proposeDelete(["alpha"], in: .overview)?.value
            let plan = try #require(model.proposal)
            model.confirmProposal(plan)
            let deadline = ContinuousClock.now + .seconds(15)
            while model.toastUndoLabel == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(model.toastUndoLabel == "復原刪除…")
            #expect(model.selectedSkill == "charlie")
            #expect(model.deleteMotion.rows.isEmpty)
        }
    }

    @Test func anEmptyUpdateCheckDoesNotInvalidateTheInventory() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = model(in: box)
        var changes = 0
        let subscription = model.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        model.checkUpdates(fetch: false)
        #expect(changes == 0)
    }

    @Test func aShortReasonStaysBesideTheControlPressed() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let place = WorkPlace.preview("pill:匯出")

        // The control is on screen and was pressed: the reason shows beside it.
        model.progress.host(place)
        model.progress.pressing(place) { model.fail("一份清單最多 50 個 skill") }
        #expect(model.progress.problems[place]?.message == "一份清單最多 50 個 skill")
        #expect(model.errorMessage == nil)

        // Long or many-line messages keep the alert.
        model.progress.pressing(place) { model.fail(String(repeating: "長", count: 61)) }
        #expect(model.errorMessage != nil)
        model.errorMessage = nil
        model.progress.pressing(place) { model.fail("第一行\n第二行") }
        #expect(model.errorMessage == "第一行\n第二行")
        model.errorMessage = nil

        // No control pressed, or the control gone: the alert.
        model.fail("無法完成")
        #expect(model.errorMessage == "無法完成")
        model.errorMessage = nil
        model.progress.unhost(place)
        model.fail("無法完成", at: place)
        #expect(model.errorMessage == "無法完成")
    }
}
