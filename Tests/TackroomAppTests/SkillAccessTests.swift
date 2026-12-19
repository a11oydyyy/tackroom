import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor
struct SkillAccessTests {
    private func write(_ box: AppTestSandbox, _ root: String) throws {
        let folder = box.url(root + "/skills/sample")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: sample\ndescription: \(root)\n---\nExample."
            .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }

    @Test func directAndIndirectReadersAgreeWithListAndVersionColumns() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let adapters = [DefaultAdapters.claudeCode, DefaultAdapters.codex, DefaultAdapters.cursor, DefaultAdapters.opencode]
        try write(box, ".claude")
        try write(box, ".codex")
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, adapters: adapters, defaults: nil)
            model.globalResults = Inventory.scan(adapters: adapters, codexDisabled: [])
            let group = try #require(model.detailGroup(named: "sample", in: .agent("codex")))
            let access = SkillAccess(group: group, adapters: adapters, inProject: false)
            let pair = try #require(group.differingPair)
            #expect(access.available == Set(group.activeHarnessIDs))
            #expect(access.available == pair.left.harnessIDs.union(pair.right.harnessIDs))
            #expect(access.available.count == 4)
            #expect(access.indirect == ["cursor", "opencode"])
            #expect(pair.right.harnessIDs == ["codex"])
            model.agentVisibility["cursor"] = false
            let filtered = try #require(model.detailGroup(named: "sample", in: .overview))
            #expect(SkillAccess(group: filtered, adapters: adapters, inProject: false).available.count == 3)
        }
    }

    @Test func twoPathsToOneTargetHaveDifferentReadersAndOneCountPerAgent() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let adapters = [DefaultAdapters.codex, DefaultAdapters.deepseek, DefaultAdapters.cursor]
        try write(box, "source")
        for root in [".agents", ".codex"] {
            try FileManager.default.createDirectory(at: box.url(root + "/skills"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: box.url(root + "/skills/sample"),
                                                      withDestinationURL: box.url("source/skills/sample"))
        }
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, adapters: adapters, defaults: nil)
            model.globalResults = Inventory.scan(adapters: adapters, codexDisabled: [])
            let group = try #require(model.detailGroup(named: "sample", in: .overview))
            let pair = try #require(group.duplicateLoads.first).pair()
            #expect(pair.left.copy.resolvedPath == pair.right.copy.resolvedPath)
            #expect(model.readers(of: pair.left, in: .overview) == ["Codex", "DeepSeek Harness"])
            #expect(model.readers(of: pair.right, in: .overview) == ["Codex", "Cursor"])
            let access = SkillAccess(group: group, adapters: adapters, inProject: false)
            #expect(access.available.count == 3)
            #expect(access.indirect == ["deepseek", "cursor"])
            #expect(DuplicateComparison.retention(pair.left, pair.right, reasons: [:]) == nil)
            #expect(DuplicateComparison.retention(pair.left, pair.right, reasons: [pair.right.copy.entryPath: "needed"]) == "needed")
        }
    }

    @Test func projectInheritanceCountsOnceAndBrokenEntrancesCountZero() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let adapters = [DefaultAdapters.claudeCode]
        try write(box, ".claude")
        try FileManager.default.createSymbolicLink(at: box.url(".claude/skills/broken"),
                                                  withDestinationURL: box.url("missing"))
        try Paths.$scopedHome.withValue(box.root) {
            let groups = Overview.groups(from: Inventory.scan(adapters: adapters, codexDisabled: []))
            let sample = try #require(groups.first { $0.name == "sample" })
            let broken = try #require(groups.first { $0.name == "broken" })
            let inherited = SkillAccess(group: sample, adapters: adapters, inProject: true)
            #expect(inherited.available == ["claude-code"])
            #expect(inherited.indirect == inherited.available)
            #expect(SkillAccess(group: broken, adapters: adapters, inProject: false).available.isEmpty)
        }
    }

    @Test func disabledEntriesAndRuntimeChoiceNeverClaimAConfirmedPath() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let adapters = [DefaultAdapters.opencode, DefaultAdapters.codex]
        for folder in [".claude", ".config/opencode", ".codex"] { try write(box, folder) }
        try Paths.$scopedHome.withValue(box.root) {
            let model = AppModel(home: box.root, adapters: adapters, defaults: nil)
            let disabled = box.url(".codex/skills/sample/SKILL.md").path
            model.globalResults = Inventory.scan(adapters: adapters, codexDisabled: [disabled])
            let group = try #require(model.detailGroup(named: "sample", in: .overview))
            let access = SkillAccess(group: group, adapters: adapters, inProject: false)
            #expect(access.available == ["opencode"])
            #expect(access.candidates == ["opencode"])
            for entry in group.placements { #expect(model.readers(of: entry, in: .overview).isEmpty) }
            let inherited = SkillAccess(group: group, adapters: adapters, inProject: true)
            #expect(inherited.indirect.isEmpty)
        }
    }
}
