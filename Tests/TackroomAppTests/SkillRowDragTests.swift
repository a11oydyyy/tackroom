import AppKit
import Testing
@testable import TackroomApp

/// A promise left by a dragged row kept the app from quitting.
@MainActor struct SkillRowDragTests {
    private func board(_ types: [String]) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("local.tackroom.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        for type in types { item.setData(Data([1]), forType: NSPasteboard.PasteboardType(type)) }
        pasteboard.writeObjects([item])
        return pasteboard
    }

    @Test func quittingTakesBackOnlyWhatARowPromised() {
        let row = board(["public.zip-archive", SkillRowDrag.type])
        let other = board(["public.zip-archive"])
        defer { row.releaseGlobally(); other.releaseGlobally() }
        SkillRowDrag.withdraw(from: row)
        SkillRowDrag.withdraw(from: other)
        #expect(row.types?.isEmpty != false)
        #expect(other.data(forType: NSPasteboard.PasteboardType("public.zip-archive")) == Data([1]))
    }
}
