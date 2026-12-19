import Foundation
import Testing
import TackroomKit
@testable import TackroomApp

@MainActor struct NavigationTests {
    @Test func crossPageJumpsRetainTheirOwnFiltersAndSelection() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.selection = .activity
        model.searchText = "old"
        model.manageFilter = .managed
        model.openAttention()
        #expect(model.selection == .overview && model.listFilter == .attention)
        #expect(model.searchText.isEmpty && model.manageFilter == .all)
        model.selection = .overview
        #expect(model.listFilter == .attention)
        model.selection = .activity
        #expect(model.listFilter == .all)
        model.open(skill: "target")
        #expect(model.revealName == "target" && model.selectedSkill == "target")
    }

    @Test func customHomeAndDocumentFailureStayWithTheirOrigin() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let path = box.url(".claude/CLAUDE.md").path
        #expect(model.watchedLocations().0.contains(path))
        model.selection = .agent("codex")
        let page = model.resultPage
        model.selection = .docs
        model.reportFailure("error", on: .document(path), title: "save", origin: page)
        #expect(model.pageFailures(.skills).count == 1 && model.pageFailures(.docs).isEmpty)
        model.refreshDocs()
        let previous = try #require(model.docRead)
        model.refreshDocs()
        #expect(previous.isCancelled)
        await model.docRead?.value
        await previous.value
    }

    @Test func paletteSelectionSurvivesReorderingAndClampsAtTheEnds() {
        var cursor = PaletteCursor()
        let rows = ["a", "b", "c"]
        #expect(cursor.current(in: []) == nil)
        cursor.move(-1, in: rows)
        #expect(cursor.current(in: rows) == "a")
        cursor.move(1, in: rows)
        #expect(cursor.current(in: ["c", "a", "b"]) == "b")
        #expect(cursor.current(in: ["c", "a"]) == "c")
        cursor.move(1, in: ["c", "a", "b"])
        #expect(cursor.current(in: rows) == "b")
        cursor.move(1, in: rows)
        cursor.move(1, in: rows)
        #expect(cursor.current(in: rows) == "c")
        cursor.move(-1, in: [])
        #expect(cursor.current(in: rows) == "a")
    }

    @Test func paletteJumpReplacesFiltersAndPreviousSelection() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.selection = .activity
        model.paletteShown = true
        model.searchText = "old"
        model.listFilter = .attention
        model.manageFilter = .managed
        model.selectedSkills = ["a", "b"]
        model.open(skill: "library-115")
        #expect(!model.welcomeShown && !model.paletteShown)
        #expect(model.selection == .overview)
        #expect(model.listFilter == .all && model.manageFilter == .all && model.searchText.isEmpty)
        #expect(model.picks.now == Picks.Now(skill: "library-115"))
        let first = try #require(model.reveal)
        #expect(model.revealName == "library-115")
        model.open(skill: "library-115")
        #expect(model.reveal?.id != first.id)
        model.recordInteraction()
        model.pickOnly("newer")
        #expect(model.reveal == nil && model.selectedSkill == "newer")
    }

    @Test func rapidNavigationNeverReplaysAnEarlierTarget() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.selectedDoc = "guide"
        model.navigate(to: .agent("codex"), skill: "wanted")
        #expect(model.selectedDoc == nil && model.revealName == "wanted")
        model.selection = .docs
        model.selection = .agent("codex")
        #expect(model.reveal == nil)
        model.selectedPackID = "old-pack"
        model.navigate(to: .agent("codex"), skill: nil)
        #expect(model.picks.now == Picks.Now())
        model.showingCreate = true
        #expect(!model.paletteAvailable)
        model.showingCreate = false
        #expect(model.paletteAvailable)
    }

    @Test func searchReturnKeepsTheFilterAndOnlySelectsVisibleResults() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.searchText = "lib"
        model.manageFilter = .managed
        let rows = ["lib-a", "lib-b"]
        #expect(!model.focusResult(in: .overview, selected: nil, order: []))
        #expect(model.focusResult(in: .overview, selected: "hidden", order: rows))
        #expect(model.revealName == "lib-a" && !model.welcomeShown)
        #expect(model.focusResult(in: .overview, selected: "lib-b", order: rows))
        #expect(model.selectedSkill == "lib-b" && model.searchText == "lib" && model.manageFilter == .managed)
        model.paletteShown = true
        #expect(!model.focusResult(in: .overview, selected: "lib-a", order: rows))
        #expect(model.revealName == "lib-b")
    }

    @Test func undoFromToastKeepsTheSwitchOffUntilConfirmed() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try await Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, adapters: [DefaultAdapters.codex], defaults: nil)
            defer { model.toastDismissal?.cancel() }
            let ops = model.operations
            let file = box.url(".codex/skills/meeting-notes/SKILL.md")
            let content = NewSkill.document(name: "meeting-notes", description: "Meeting notes", body: "List decisions.")
            let skill = try NewSkill.stage(name: "meeting-notes", document: content, parent: box.root)
            try ops.execute(ops.planAdd([skill], harnesses: ["codex"], source: NewSkill.source))
            let original = try Data(contentsOf: file)
            try ops.execute(ops.planToggle("meeting-notes", harness: "codex", on: false))
            model.activity = Activity.load(store: ops.store)
            let entry = try #require(model.activity.first)
            model.showToast(entry.title)
            model.undoToast()
            for _ in 0..<200 where model.proposal == nil { try await Task.sleep(for: .milliseconds(20)) }
            let preview = try #require(model.proposal)
            #expect(model.toast == nil && !model.paletteAvailable)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            model.cancelProposal(preview)
            #expect(model.paletteAvailable && !FileManager.default.fileExists(atPath: file.path))
            let retry = ops.planUndo(entry)
            try ops.execute(retry)
            #expect(try Data(contentsOf: file) == original)
            #expect(Activity.load(store: ops.store).first(where: { $0.id == entry.id })?.undone == true)
        }
    }
}
