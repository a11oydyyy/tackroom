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

    @Test func crowdedReceiptsKeepEverySelectionInBounds() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try addCopy(box, in: ".claude/skills")
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, defaults: nil)
            model.globalResults = Inventory.scan(adapters: model.adapters)
            let copy = try #require(model.detailGroup(named: "sample", in: .overview)?.placements.first?.copy)
            var sheets = [VersionSheet(id: "shared", kind: .shared, copy: copy, readers: [])]
            for i in 0..<9 {
                sheets.append(VersionSheet(id: String(i), kind: .variant("codex"), copy: copy, readers: ["codex"]))
            }
            for sheet in sheets {
                for machine in [true, false] {
                    let width: CGFloat = machine ? 256 : 300
                    let specs = model.sheetSpecs(sheets, front: sheet.id, width: width,
                                                 inset: machine ? 12 : 0, gap: machine ? 6 : 0, pad: machine ? 24 : 34)
                    #expect(specs[sheet.id] != nil && specs.count < sheets.count)
                    #expect(specs.values.allSatisfy { $0.x >= 0 && $0.x + $0.width + 40 <= width - 12 })
                }
            }
            #expect(SkillDetail.stubColumns(3, width: 300) == 2)
            #expect(SkillDetail.stubColumns(3, width: 420) == 3)
        }
    }

    @Test func aClosedNewPreviewStillCancelsTheEarlierFollowUp() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, defaults: nil)
        model.isScanning = true
        let stamp = model.skillActionStamp
        let waiting = Task { await model.refreshForSkillAction(stamp) }
        await Task.yield()
        model.propose { $0.planPin("sample", pinned: true) }
        let preview = try await nextPlan(model)
        model.cancelProposal(preview)
        model.isScanning = false
        #expect(await waiting.value == false)
        #expect(model.proposal == nil && model.previewID == nil)
    }

    @Test func versionReceiptReviewsBeforeWritingAndUndoMatchesTheReceipt() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try addCopy(box, in: "src")
        try await Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, defaults: nil)
            defer { model.toastDismissal?.cancel() }
            let ops = model.operations
            let found = SkillFinder.find(in: box.url("src").path)
            try ops.execute(ops.planAdd(found, harnesses: ["codex"], source: "local:"))
            try ops.execute(ops.planIndependentVersion("sample", harness: "codex"))
            model.lock = ops.store.readLock()
            model.globalResults = Inventory.scan(adapters: model.adapters)
            let entry = try #require(model.lock.skills["sample"])
            model.storedCopies["sample"] = ops.store.storedCopy(of: "sample", entry: entry)
            let group = try #require(model.detailGroup(named: "sample", in: .overview))
            let sheets = model.versionSheets(group)
            let shared = try #require(sheets.first { $0.isShared })
            let selected = try #require(sheets.first { $0.matches("variant:codex") })
            #expect(selected.independent && selected.id != shared.id)
            model.propose { selected.plan(for: group, shared: shared.copy, promote: false, ops: $0) }
            let plan = try await nextPlan(model)
            try #require(plan.blocker == nil)
            #expect(plan.installedSkills == nil)
            model.cancelProposal(plan)
            #expect(ops.store.readLock().skills["sample"] == entry)
            try ops.execute(plan)
            model.activity = Activity.load(store: ops.store)
            model.showToast(plan.title, matching: .versionChange(name: "sample", receipt: UUID()))
            #expect(model.toastEntry == nil)
            model.showToast(plan.title, matching: plan.op)
            #expect(model.toastEntry?.op == plan.op)
            model.undoToast()
            let undo = try await nextPlan(model)
            #expect(undo.blocker == nil)
            #expect(ops.store.readLock().skills["sample"]?.variants == nil)
        }
    }

    @Test func aSkillWithOneCopyGetsOneChosenStubNamedForWhatItIs() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try addCopy(box, in: ".claude/skills")
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, defaults: nil)
            model.globalResults = Inventory.scan(adapters: model.adapters)
            var group = try #require(model.detailGroup(named: "sample", in: .overview))
            #expect(model.versionSheets(group).isEmpty)
            let local = model.loneSheet(group, copy: group.placements.first?.copy)
            #expect(local.count == 1 && local[0].isLone && !local[0].isShared)
            #expect(model.sheetTitle(local[0]) == L("目前版本") && local[0].owner == nil)
            #expect(model.loneSheet(group, copy: nil).isEmpty)
            model.selection = .project(UUID())
            #expect(model.loneSheet(group, copy: model.shownCopy(of: group)).first?.kind == .lone(.local))
            var project = group
            project.placements[0].root.scope = .project
            let projectSheet = try #require(model.loneSheet(project, copy: model.shownCopy(of: project)).first)
            #expect(model.sheetTitle(projectSheet) == L("專案版"))
            model.selection = .overview
            #expect(model.loneSheet(project, copy: model.shownCopy(of: project)).first?.kind == .lone(.project))
            let file = box.url("single.md")
            try "---\nname: single\ndescription: Example\n---\nBody\n".write(to: file, atomically: true, encoding: .utf8)
            let flat = try #require(Scanner.readEntry(file.path, name: "single.md", acceptFlatMarkdown: true))
            let single = SkillGroup(name: flat.name, description: flat.description, placements: [], issues: [], stored: flat)
            #expect(flat.isFlatFile)
            #expect(model.loneSheet(single, copy: flat).first?.kind == .lone(.local))

            let ops = model.operations
            try ops.execute(ops.planAdopt(group))
            model.lock = ops.store.readLock()
            model.globalResults = Inventory.scan(adapters: model.adapters)
            group = try #require(model.detailGroup(named: "sample", in: .overview))
            #expect(model.versionSheets(group).isEmpty)
            let lone = model.loneSheet(group, copy: group.placements.first?.copy)
            let managed = try #require(lone.first)
            #expect(model.sheetTitle(managed) == L("共用版"))
            #expect(model.sheetHint(managed) == L("所有 agent 讀取同一份內容"))
            model.selection = .project(UUID())
            #expect(model.loneSheet(group, copy: managed.copy).first?.kind == .lone(.shared))
            var owned = try #require(group.placements.first)
            owned.root.role = .builtin
            group.placements = [owned]
            #expect(model.loneSheet(group, copy: owned.copy).first?.kind == .lone(.local))
            owned.root.role = .user
            owned.plugin = SkillPlugin(harnessID: "codex", name: "tools", marketplace: "fixture",
                                       version: nil, enabled: true, directory: box.root.path)
            group.placements = [owned]
            #expect(model.loneSheet(group, copy: owned.copy).first?.kind == .lone(.local))
        }
    }

    @Test func theMachineLampLightsOnlyForFaults() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        try addCopy(box, in: ".claude/skills")
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, defaults: nil)
            model.globalResults = Inventory.scan(adapters: model.adapters)
            var group = try #require(model.detailGroup(named: "sample", in: .overview))
            #expect(model.lampFaults(group, sheets: []).isEmpty)
            model.updates = [UpdateCandidate(name: "sample", fromCommit: "old", toCommit: "new",
                newPath: box.root.path, oldPath: box.root.path, newHash: "new", upstreamReceiptHash: "new",
                localHash: "old", reviewedLocal: "old", local: .none)]
            #expect(model.update(for: group, in: .project(UUID())) != nil)
            #expect(model.lampFaults(group, sheets: []).isEmpty)
            model.updates = []
            group.issues = [.unused]
            #expect(model.lampFaults(group, sheets: []).isEmpty)
            group.issues = [.versionsDiffer, .drifted, .unused]
            let faults = model.lampFaults(group, sheets: [])
            #expect(faults.count == 2)
            #expect(faults.first?.hasPrefix(L("外部修改")) == true)
            try model.dismissed.set(group, .drifted, dismissed: true)
            let copy = try #require(model.shownCopy(of: group))
            let shared = VersionSheet(id: "a", kind: .shared, copy: copy, readers: ["codex"])
            var other = copy
            other.contentHash = "different"
            let same = VersionSheet(id: "b", kind: .stray, copy: copy, readers: ["codex"])
            let different = VersionSheet(id: "c", kind: .stray, copy: other, readers: ["codex"])
            let remaining = model.lampFaults(group, sheets: [shared, same])
            #expect(remaining.count == 1 && remaining.first?.hasPrefix(L("副本不同")) == true)
            #expect(model.lampFaults(group, sheets: [shared, different]) == [L("有 agent 同時讀到兩份不同的內容")])
            group.issues = [.problem("format"), .duplicate(harnessID: "codex"), .brokenLink(entry: "a"), .brokenLink(entry: "b")]
            let reasons = model.lampFaults(group, sheets: [])
            #expect(reasons.count == 3)
            #expect(reasons.first?.hasPrefix(L("捷徑失效")) == true)
            for index in group.placements.indices { group.placements[index].root.role = .builtin }
            #expect(model.lampFaults(group, sheets: []).isEmpty)
        }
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
