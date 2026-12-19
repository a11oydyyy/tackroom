import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor
struct SkillOverviewTests {
    @Test func longNamesKeepTheirExactSpellingAndDistinguishingWord() {
        let regions = ["canada", "europe", "taiwan", "台北", "台中"]
        let names = regions.map { "customer-support-order-\($0)-delivery-status-investigation" }
        let labels = SkillNameDifference.find(in: names + ["edit-a-tag", "edit-b-tag"])
        #expect(labels.count == names.count)
        for (name, region) in zip(names, regions) {
            #expect(labels[name] == SkillNameDifference(prefix: "customer-support-order-", word: region,
                                                        suffix: "-delivery-status-investigation"))
        }
        #expect(SkillNameDifference.find(in: [names[0], names[1] + "-copy"]).isEmpty)
    }

    @Test func projectSearchIncludesUnmanagedAndMixedScopesOnlyOnce() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let adapters = [DefaultAdapters.claudeCode, DefaultAdapters.codex]
        let model = AppModel(home: box.root, adapters: adapters, defaults: nil)
        let project = Project(name: "North Studio", path: box.url("north").path)
        for (root, name) in [("north/.claude", "local"), ("north/.claude", "both"),
                             ("north/.codex", "both"), (".claude", "both"), (".claude", "global")] {
            let folder = box.url(root + "/skills/" + name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: Test\n---\nExample."
                .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        try Paths.$scopedHome.withValue(box.root) {
            model.projects = [project]
            model.globalResults = Inventory.scan(adapters: adapters, codexDisabled: [])
            let results = Inventory.scan(adapters: adapters, project: project, codexDisabled: [])
            model.projectScans[project.id] = ProjectScan(access: .ok, results: results)
            model.searchText = "north stu"
            let matches = model.groups(for: .overview)
            #expect(Set(matches.map(\.name)) == ["both", "local"])
            let local = try #require(matches.first { $0.name == "local" })
            let both = try #require(matches.first { $0.name == "both" })
            #expect(model.scopeLabels(for: local) == [project.name])
            #expect(model.scopeLabels(for: both) == [L("全域"), project.name])
            #expect(model.groups(for: .global).isEmpty)
            #expect(model.groups(for: .project(project.id)).isEmpty)
        }
    }

    @Test func searchSelectsPluginMatchesWithoutDisplacingPersonalResults() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let adapter = DefaultAdapters.codex
        let model = AppModel(home: box.root, adapters: [adapter], defaults: nil)
        let plugins = ".codex/plugins/cache/market/tools/1.0/skills"
        for (root, name) in [(plugins, "demo-a"), (plugins, "demo-b"), (".codex/skills", "z-personal")] {
            let folder = box.url(root + "/" + name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: Review notes\n---\nBody."
                .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        try "[plugins.\"tools@market\"]\nenabled = true\n"
            .write(to: box.url(".codex/config.toml"), atomically: true, encoding: .utf8)
        try Paths.$scopedHome.withValue(box.root) {
            model.globalResults = Inventory.scan(adapters: [adapter], codexDisabled: [])
            #expect(model.firstVisibleSkill(in: .overview) == "z-personal")
            model.searchText = "review"
            #expect(model.shownSkill(in: .overview) == "z-personal")
            model.selectedSkill = "z-personal"
            model.searchText = "demo-"
            let matches = model.visibleGroups(in: .overview)
            try #require(matches.count == 2)
            #expect(matches.allSatisfy { $0.isHarnessOwned })
            #expect(model.shownSkill(in: .overview) == matches.first?.name)
            model.selectedSkill = matches[1].name
            #expect(model.shownSkill(in: .overview, from: matches) == matches[1].name)
            model.manageFilter = .unmanaged
            #expect(model.shownSkill(in: .overview) == nil)
            model.manageFilter = .all
            model.searchText = "no-such-skill"
            #expect(model.visibleGroups(in: .overview).isEmpty)
            #expect(model.shownSkill(in: .overview) == nil)
        }
    }

    @Test func onlyCompleteNonemptyTextGetsReadingStats() {
        typealias Doc = SkillDocument.Doc
        #expect(!Doc.missing.hasReadingStats)
        #expect(!Doc(lines: []).hasReadingStats)
        #expect(!Doc(lines: [], state: .binary).hasReadingStats)
        #expect(!Doc(lines: ["start"], state: .tooBig(500_000), latin: 1).hasReadingStats)
        #expect(Doc(lines: ["Hello"], latin: 1).hasReadingStats)
        #expect(Doc(lines: ["正文"], cjk: 2).hasReadingStats)
    }
}
