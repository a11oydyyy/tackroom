import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor
struct AgentVisibilityTests {
    @Test func assistantPreferencesAreIndependentAndADeletedToolCannotFallBack() async throws {
        let box = try AppTestSandbox()
        // A path keeps the preferences file in the sandbox instead of ~/Library/Preferences.
        let suite = box.url("defaults").path
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); box.remove() }
        let bin = box.url(".local/bin")
        let fm = FileManager.default
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let model = AppModel(home: box.root, defaults: defaults)
        #expect(model.installedAssistants.isEmpty)
        for name in ["codex", "claude"] {
            let file = bin.appendingPathComponent(name)
            try "#!/bin/sh\nexit 1\n".write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        model.refreshAssistants()
        #expect(model.installedAssistants == [.claude, .codex])
        #expect(!model.canUse(.agy))
        let first = SkillAssistant(tool: .codex, model: "test", effort: "high")
        model.assistant = first
        model.assistant = SkillAssistant(tool: .claude, model: "opus", effort: "max")
        model.assistMerge = true
        #expect(model.savedAssistant(.codex) == first)
        #expect(model.mergeAssistant == model.assistant)
        try await model.loadAssistantModels(.claude, refresh: false)
        #expect(!model.canUse(SkillAssistant(tool: .claude, model: "haiku", effort: "high")))
        try fm.removeItem(at: bin.appendingPathComponent("claude"))
        model.refreshAssistants()
        #expect(model.mergeAssistant == nil)
        let next = AppModel(home: box.root, defaults: defaults)
        #expect(next.assistant == model.assistant)
        #expect(next.mergeAssistant == nil)
        #expect(next.operations.variantMergeAssistant == nil)
        next.assistant = next.savedAssistant(.codex)
        #expect(next.mergeAssistant == first)
        try fm.createDirectory(at: box.url(".codex"), withIntermediateDirectories: true)
        try #"{"models":[{"slug":"test","supported_reasoning_levels":[{"effort":"low"}]}]}"#
            .write(to: box.url(".codex/models_cache.json"), atomically: true, encoding: .utf8)
        let stale = AppModel(home: box.root, defaults: defaults)
        #expect(stale.assistant == first)
        #expect(stale.mergeAssistant == nil)
        defaults.set("removed", forKey: "skillAssistant")
        let unknown = AppModel(home: box.root, defaults: defaults)
        #expect(!unknown.assistMerge)
        #expect(unknown.mergeAssistant == nil)
    }

    @Test func hidingFiltersCachedGroupsAndTargetsWithoutChangingOperations() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let adapters = [DefaultAdapters.codex, DefaultAdapters.claudeCode]
        let model = AppModel(home: box.root, adapters: adapters, defaults: nil)
        let folder = box.url(".codex/skills/demo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: demo\ndescription: Test\n---\nTest.".write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        model.globalResults = Paths.$scopedHome.withValue(box.root) { Inventory.scan(adapters: adapters, codexDisabled: []) }
        #expect(model.groups(for: .overview).count == 1)
        model.selection = .agent("codex")
        model.setVisibility(false, for: "codex")
        #expect(model.selection == .overview)
        #expect(model.groups(for: .overview).isEmpty)
        #expect(!model.mcpAdapters.contains { $0.id == "codex" })
        #expect(model.operations.adapters == adapters)
        let reloaded = AppModel(home: box.root, adapters: adapters, defaults: nil)
        #expect(reloaded.agentVisibility["codex"] == false)
        model.setVisibility(true, for: "codex")
        #expect(model.groups(for: .overview).count == 1)
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }
}
