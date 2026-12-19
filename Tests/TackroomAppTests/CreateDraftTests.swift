import Foundation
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

    private func check(_ name: String, _ purpose: String, agents: Set<String> = ["codex"]) -> CreateReadiness {
        let targets = InstallTargets(choices: [DefaultAdapters.codex, DefaultAdapters.claudeCode],
                                     installedIDs: ["codex", "claude-code"], page: .overview, inProject: false)
        return CreateReadiness(name: name, purpose: purpose, taken: ["alpha-skill"], agents: agents, targets: targets)
    }

    @Test func onlyTheNextMissingFieldIsPrompted() {
        let empty = check("", "", agents: [])
        #expect(!empty.ready && empty.nameIssue == nil && empty.purposeIssue == nil)
        #expect(empty.next == L("請輸入名稱。"))
        #expect(check("demo", " \n\t").next == L("請填寫用途。"))
        #expect(check("demo", "Notes", agents: []).next == L("請選擇套用位置。"))
        #expect(check("demo", "Notes").ready)
    }

    @Test func invalidValuesStayBesideTheFieldAndBlockPreview() {
        for name in ["Bad Name", "alpha-skill", "a--b", String(repeating: "a", count: 65)] {
            let invalid = check(name, "")
            #expect(!invalid.ready && invalid.nameIssue != nil && invalid.next == nil)
        }
        let long = check("demo", String(repeating: "文", count: 1025))
        #expect(!long.ready && long.purposeIssue != nil && long.next == nil)
        #expect(check("demo", String(repeating: "文", count: 1024)).ready)
    }

    @Test func staleTargetsCannotTurnIntoAnEmptyInstallPlan() {
        let unavailable = check("demo", "Notes", agents: ["hidden"])
        #expect(!unavailable.ready && unavailable.harnesses.isEmpty)
        let selected = check("demo", "Notes", agents: ["hidden", "claude-code", "codex"])
        #expect(selected.harnesses == ["codex", "claude-code"])
    }

    @MainActor @Test func cancellingAnActualCreationPreviewPreservesEditsWithoutInstalling() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, adapters: [DefaultAdapters.codex], defaults: nil)
            let found = try NewSkill.stage(name: draft.name, document: draft.document, parent: box.root)
            let plan = model.operations.planAdd([found], harnesses: ["codex"], source: NewSkill.source)
            try #require(plan.blocker == nil)
            model.createDraft = .preview(plan, draft)
            model.proposal = plan
            model.cancelProposal(plan)
            #expect(model.showingCreate && model.proposal == nil)
            let returned = model.createDraft.takeReturned()
            #expect(returned == draft)
            #expect(model.operations.store.readLock().skills.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: box.url(".codex/skills/meeting-notes").path))
        }
    }

    @MainActor @Test func browsingClosesWelcomeWithoutStartingAnotherFlow() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [DefaultAdapters.codex], defaults: nil)
        let selection = model.selection
        #expect(model.welcomeShown)
        model.closeWelcome()
        #expect(!model.welcomeShown && model.selection == selection)
        #expect(!model.showingInstall && !model.showingCreate && model.proposal == nil)
    }
}
