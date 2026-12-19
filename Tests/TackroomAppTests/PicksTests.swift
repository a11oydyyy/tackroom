import Combine
import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

/// One click should tell the views once, and only those that show the selection.
@MainActor struct PicksTests {
    private final class Counter {
        var count = 0
        private var watching: AnyCancellable?
        init<O: ObservableObject>(_ object: O) where O.ObjectWillChangePublisher == ObservableObjectPublisher {
            watching = object.objectWillChange.sink { [unowned self] in count += 1 }
        }
    }

    @Test func pickingIsAnnouncedOnceAndLeavesTheModelAlone() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let picks = Counter(model.picks), rest = Counter(model)

        model.pickOnly("alpha")
        #expect(picks.count == 1)
        model.pickOnly("alpha")
        model.selectedSkill = "alpha"
        model.selectedSkills = []
        model.selectedDoc = nil
        #expect(picks.count == 1)
        model.selectedPackID = "pack"
        model.selectedSkill = "beta"
        #expect(picks.count == 3)
        #expect(rest.count == 0)
    }

    @Test func narrowingTheListDropsHiddenTargetsAndKeepsAVisibleAnchor() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.selectedSkill = "hidden"
        model.selectedSkills = ["first", "second", "hidden"]
        let picks = Counter(model.picks)
        model.retainVisibleSelection(in: ["other", "second", "first"])
        #expect(model.selectedSkills == ["first", "second"])
        #expect(model.selectedSkill == "second")
        #expect(picks.count == 1)
        model.retainVisibleSelection(in: ["first", "second"])
        #expect(model.selectedSkill == "second")
        #expect(picks.count == 1)
        model.retainVisibleSelection(in: ["other", "first"])
        #expect(model.picks.now == Picks.Now(skill: "first"))
        model.selectedSkills = ["first", "second"]
        model.retainVisibleSelection(in: [])
        #expect(model.picks.now == Picks.Now())
    }

    @Test func pickingAnythingLetsGoOfThePack() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)

        model.selectedPackID = "pack"
        model.selectedSkill = "alpha"
        #expect(model.selectedPackID == nil)
        model.selectedPackID = "pack"
        model.selectedSkills = ["alpha", "beta"]
        #expect(model.selectedPackID == nil)
        model.selectedPackID = "pack"
        model.selectedDoc = "/doc.md"
        #expect(model.selectedPackID == nil)

        // Clearing a part is not picking something else.
        model.selectedPackID = "pack"
        model.selectedSkill = nil
        model.selectedSkills = []
        model.selectedDoc = nil
        #expect(model.selectedPackID == "pack")

        model.selectedSkills = ["alpha", "beta"]
        model.selectedDoc = "/doc.md"
        model.pickOnly("gamma")
        #expect(model.picks.now == Picks.Now(skill: "gamma"))
    }
}
