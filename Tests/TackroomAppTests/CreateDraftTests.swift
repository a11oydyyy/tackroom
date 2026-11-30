import Testing
import TackroomKit
@testable import TackroomApp

struct CreateDraftTests {
    private let draft = CreateDraft(name: "meeting-notes", purpose: "Summarize meetings", instructions: "List decisions.",
                                    edited: true, agents: ["codex"])

    private func plan(_ source: String) -> Plan {
        Plan(title: "Add meeting-notes", op: .add(name: "meeting-notes"), actor: "gui", preview: [],
             steps: [.include(source)], blocker: nil)
    }

    @Test func onlyCancellingTheOwningPreviewReturnsItsSnapshot() {
        let owner = plan("created"), other = plan("imported")
        var handoff = CreateDraftHandoff.preview(owner, draft)
        #expect(handoff.takeReturned() == nil)
        let cancelledOther = handoff.returnToForm(from: other)
        #expect(!cancelledOther)
        #expect(handoff.takeReturned() == nil)

        let cancelledOwner = handoff.returnToForm(from: owner)
        #expect(cancelledOwner)
        handoff.keepPreview(for: nil)
        let returned = handoff.takeReturned()
        #expect(returned == draft)
        #expect(returned?.document == "---\nname: meeting-notes\ndescription: \"Summarize meetings\"\n---\n\nList decisions.\n")
        #expect(handoff.takeReturned() == nil)
    }

    @Test func confirmingOrReplacingThePreviewDiscardsItsDraft() {
        let owner = plan("created")
        for next in [nil, plan("imported")] {
            var handoff = CreateDraftHandoff.preview(owner, draft)
            handoff.keepPreview(for: owner)
            handoff.keepPreview(for: next)
            let cancelled = handoff.returnToForm(from: owner)
            #expect(!cancelled)
            #expect(handoff.takeReturned() == nil)
        }
    }
}
