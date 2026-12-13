import Foundation
import Testing
@testable import TackroomKit

struct AssistantModelsTests {
    @Test func executableIsRequiredAndMustStayInsideAnIsolatedHome() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let fm = FileManager.default
        try box.skill(".codex/skills", "test")
        try fm.createDirectory(atPath: box.path(".local/bin/claude"), withIntermediateDirectories: true)
        try box.link(".local/bin/agy", to: "/usr/bin/true")
        let codex = box.path(".local/bin/codex")
        try "#!/bin/sh\nexit 1\n".write(toFile: codex, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: codex)
        Paths.$scopedHome.withValue(box.root) {
            for tool in SkillAssistant.Tool.allCases { #expect(tool.executable() == nil) }
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex)
        #expect(SkillAssistant.Tool.codex.executable(in: box.root) == codex)
        try fm.removeItem(atPath: codex)
        try box.link(".local/bin/codex", to: box.path("missing"))
        #expect(SkillAssistant.Tool.codex.executable(in: box.root) == nil)
    }

    @Test func commandOptionsAndLegacyAutoApprovalsRoundTrip() throws {
        for tool in SkillAssistant.Tool.allCases {
            let plain = try #require(SkillAssistant(rawValue: tool.rawValue))
            #expect(plain.rawValue == tool.rawValue)
            #expect(!plain.arguments.contains("--model"))
            #expect(!plain.arguments.contains("--effort"))
            let picked = SkillAssistant(tool: tool, model: "org.example/model:1", effort: "high")
            #expect(picked.isValid)
            #expect(!picked.rawValue.contains(":"))
            #expect(SkillAssistant(rawValue: picked.rawValue) == picked)
            let suffix = tool == .codex ? ["-c", "model_reasoning_effort=\"high\"", "-"] : ["--effort", "high"]
            #expect(picked.arguments.suffix(2 + suffix.count) == ["--model", picked.model] + suffix)
        }
        for id in ["--help", "evil\nflag", "bad model", "x;echo", String(repeating: "x", count: 161)] {
            #expect(!SkillAssistant(tool: .agy, model: id).isValid)
        }
        #expect(!SkillAssistant(tool: .claude, model: "opus", effort: "ultra").isValid)
        #expect(!SkillAssistant(tool: .claude, model: "haiku", effort: "high").isValid)
        #expect(SkillAssistant(rawValue: "codex..unknown") == nil)
        #expect(SkillAssistant(rawValue: "codex.invalid.") == nil)
    }

    @Test func codexOffersOnlyListedModelsWithTheirOwnEfforts() throws {
        let json = """
        {"models":[
            {"slug":"test-1","visibility":"list","display_name":"Test","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"}]},
            {"slug":"test-1"},{"slug":"off","visibility":"hide"},{"slug":"--flag"}
        ]}
        """
        let rows = SkillAssistant.Tool.codex.parseModels(Data(json.utf8))
        #expect(rows.map(\.id) == ["test-1"])
        let item = try #require(rows.first)
        #expect(item.title == "Test")
        #expect(item.efforts == ["low", "high"])
        #expect(item.selecting(.codex, effort: "ultra").effort == "")
        #expect(item.selecting(.codex, effort: "high").effort == "high")
        #expect(SkillAssistant.Tool.codex.parseModels(Data("not JSON".utf8)).isEmpty)
    }

    @Test func antigravitySelectsAConcreteModelForBoundEfforts() throws {
        let list = "Fetching available models...\nmodel-a-high\tModel A (High)\nmodel-a-low\tModel A (Low)\nmodel-b\tModel B\n"
        let rows = SkillAssistant.Tool.agy.parseModels(Data(list.utf8))
        #expect(rows.map(\.title) == ["Model A", "Model B"])
        let item = try #require(rows.first)
        #expect(item.efforts == ["low", "high"])
        #expect(item.matches("model-a-high"))
        let chosen = item.selecting(.agy, effort: "high")
        #expect(chosen.arguments.suffix(2) == ["--model", "model-a-high"])
        #expect(!chosen.arguments.contains("--effort"))
        #expect(!SkillAssistant(tool: .agy, model: "model-a-high", effort: "low").isValid)
        #expect(rows.last?.selecting(.agy, effort: "max").arguments.suffix(2) == ["--effort", "max"])
        let combined = SkillAssistant.Tool.agy.parseModels(Data((list + "model-a\tModel A\n").utf8))
        #expect(combined.map(\.id) == ["model-a", "model-b"])
        #expect(combined[0].selecting(.agy, effort: "").model == "model-a")
        #expect(combined[0].selecting(.agy, effort: "high").model == "model-a-high")
    }
}
