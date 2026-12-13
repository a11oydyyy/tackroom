import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor struct SkillActionTests {
    private func addCopy(_ box: AppTestSandbox, in folder: String, contents: String = "Body", mode: Int = 0o644) throws {
        let dir = box.url(folder + "/sample")
        let file = dir.appendingPathComponent("SKILL.md")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "---\nname: sample\ndescription: Example\n---\n\(contents)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    private func nextPlan(_ model: AppModel) async throws -> Plan {
        let deadline = ContinuousClock.now + .seconds(20)
        while model.proposal == nil && model.errorMessage == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.errorMessage == nil)
        return try #require(model.proposal)
    }

    @Test func differentVersionsOfferComparisonBeforeManagement() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try addCopy(box, in: ".claude/skills")
        try addCopy(box, in: ".agents/skills", contents: "Other")
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, defaults: nil)
            model.globalResults = Inventory.scan(adapters: model.adapters)
            let group = try #require(model.singleGroup(named: "sample", in: .global))
            #expect(model.management(of: group, in: .global) == .chooseVersion)
        }
    }

    @Test func retryReadsTheNewlyAccessibleFileAndKeepsTheRequestedSwitch() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try addCopy(box, in: ".claude/skills", mode: 0)
        try await Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, defaults: nil)
            defer { model.changeTask?.cancel(); model.watcher = nil; model.usageTimer?.cancel() }
            model.updateTimerStarted = true
            model.globalResults = Inventory.scan(adapters: model.adapters)
            let group = try #require(model.singleGroup(named: "sample", in: .global))
            let change = ToggleChange(name: "sample", harness: DefaultAdapters.codex.id, on: true)
            model.proposeAdoption(group, then: change)
            let blocked = try await nextPlan(model)
            let file = try #require(blocked.adoptionAccessPath)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file)
            let hash = Scanner.hashFolder(box.url(".claude/skills/sample").path).0
            model.retryAdoption(blocked)
            let plan = try await nextPlan(model)
            try #require(plan.blocker == nil)
            #expect(model.operations.store.readLock().skills.isEmpty)
            #expect(model.skillFollowUp == .toggle(change))
            model.confirmProposal(plan)
            let toggle = try await nextPlan(model)
            #expect(toggle.op == .toggle(name: "sample", harness: change.harness, on: true))
            #expect(model.lock.skills["sample"]?.contentHash == hash)
            #expect(!model.drifted.contains("sample"))
            model.cancelProposal(toggle)
        }
    }

    @Test(arguments: [true, false])
    func adoptionKeepsSwitchIntentButRequiresASecondConfirmation(_ chooseMode: Bool) async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try addCopy(box, in: ".claude/skills")
        if chooseMode { try addCopy(box, in: ".agents/skills", mode: 0o600) }
        try await Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, defaults: nil)
            defer { model.changeTask?.cancel(); model.watcher = nil; model.usageTimer?.cancel() }
            model.updateTimerStarted = true
            model.globalResults = Inventory.scan(adapters: model.adapters)
            let group = try #require(model.singleGroup(named: "sample", in: .global))
            #expect(model.management(of: group, in: .global) == .adopt)
            let change = ToggleChange(name: "sample", harness: DefaultAdapters.claudeCode.id, on: false)
            model.proposeAdoption(group, then: change)
            var plan = try await nextPlan(model)
            model.cancelProposal(plan)
            #expect(model.skillFollowUp == nil)
            #expect(model.operations.store.readLock().skills.isEmpty)

            model.proposeAdoption(group, then: change)
            plan = try await nextPlan(model)
            if chooseMode {
                let review = try #require(plan.adoptionReview)
                let source = try #require(review.paths.first)
                model.choosePermissions(review, source: source, for: plan)
                plan = try await nextPlan(model)
            }
            try #require(plan.blocker == nil)
            #expect(model.skillFollowUp == .toggle(change))
            #expect(model.operations.store.readLock().skills.isEmpty)
            model.confirmProposal(plan)
            let toggle = try await nextPlan(model)
            #expect(toggle.op == .toggle(name: change.name, harness: change.harness, on: false))
            #expect(toggle.blocker == nil)
            model.cancelProposal(toggle)
            #expect(model.operations.store.readLock().skills["sample"]?.harnesses.contains(change.harness) == true)
            #expect(FileManager.default.fileExists(atPath: box.url(".claude/skills/sample/SKILL.md").path))
        }
    }
}
