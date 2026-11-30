import Foundation
import Testing
@testable import TackroomKit

@Suite struct AgentFolderTests {
    @Test func mainFolderCanBeChangedAndReset() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("adapters.toml")
        try "# mine\n[harness.claude-code]\nname = \"Claude\"\n".write(to: url, atomically: true, encoding: .utf8)
        try AdapterConfig.setMainDir("codex", to: "/Volumes/Work/codex-skills", url: url)
        try AdapterConfig.setMainDir("claude-code", to: "~/Dropbox/claude \"skills\"", url: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        let adapters = AdapterConfig.apply(MiniTOML.parse(text), to: DefaultAdapters.all)
        let codex = try #require(adapters.first { $0.id == "codex" })
        #expect(codex.writeDir == "/Volumes/Work/codex-skills")
        #expect(codex.roots.contains { $0.path == "/Volumes/Work/codex-skills" && $0.scope == .global })
        #expect(!codex.roots.contains { $0.path == "~/.codex/skills" })
        #expect(codex.roots.contains { $0.path == "~/.agents/skills" })
        #expect(AdapterConfig.mainDir("claude-code", url: url) == "~/Dropbox/claude \"skills\"")
        #expect(adapters.first { $0.id == "claude-code" }?.name == "Claude")

        try AdapterConfig.setMainDir("codex", to: nil, url: url)
        try AdapterConfig.setMainDir("claude-code", to: nil, url: url)
        let after = try String(contentsOf: url, encoding: .utf8)
        #expect(after.contains("# mine") && after.contains("name = \"Claude\""))
        #expect(!after.contains("main_dir") && !after.contains("[harness.codex]"))
    }

    @Test func headersWithCommentsAndSimilarKeysAreReadLikeTheParser() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("adapters.toml")
        try "[harness.codex] # local\nmain_dir_backup = \"/keep\"\n\"main_dir\" = \"/old\"\n".write(to: url, atomically: true, encoding: .utf8)
        try AdapterConfig.setMainDir("codex", to: "/new", url: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.components(separatedBy: "[harness.codex]").count == 2)
        #expect(text.contains("main_dir_backup = \"/keep\""))
        #expect(!text.contains("/old"))
        #expect(AdapterConfig.mainDir("codex", url: url) == "/new")
        try AdapterConfig.setMainDir("codex", to: nil, url: url)
        #expect(AdapterConfig.mainDir("codex", url: url) == nil)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("main_dir_backup"))
    }

    @Test func unreadableSettingsAreNeverWrittenOver() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("adapters.toml")
        let bytes = Data([0x5B, 0xFF, 0xFE, 0x0A])   // not UTF-8
        try bytes.write(to: url)
        #expect(throws: (any Error).self) { try AdapterConfig.setMainDir("codex", to: "/new", url: url) }
        #expect(try Data(contentsOf: url) == bytes)
        // A missing file is fine: it is created.
        let fresh = box.root.appendingPathComponent("sub/adapters.toml")
        try AdapterConfig.setMainDir("codex", to: "/new", url: fresh)
        #expect(AdapterConfig.mainDir("codex", url: fresh) == "/new")
    }

    @Test func codexBuiltInFolderMovesWithItsMainFolder() throws {
        let tables = MiniTOML.parse("[harness.codex]\nmain_dir = \"/Volumes/Work/codex\"\n")
        let codex = try #require(AdapterConfig.apply(tables, to: DefaultAdapters.all).first { $0.id == "codex" })
        #expect(codex.roots.contains { $0.path == "/Volumes/Work/codex/.system" && $0.role == .builtin })
        #expect(!codex.roots.contains { $0.path.hasPrefix("~/.codex/skills") })
        #expect(codex.roots.contains { $0.path == "~/.agents/skills" })
    }

    @Test func readOnlyAgentsMoveTheirOwnFolderNotTheSharedOne() throws {
        let tables = MiniTOML.parse("[harness.devin]\nmain_dir = \"~/devin-skills\"\n")
        let devin = try #require(AdapterConfig.apply(tables, to: DefaultAdapters.all).first { $0.id == "devin" })
        #expect(devin.writeDir == nil)
        #expect(devin.mainDir == "~/devin-skills")
        #expect(devin.roots.contains { $0.path == "~/.agents/skills" })
        #expect(devin.roots.contains { $0.path == "~/devin-skills" })
        #expect(!devin.roots.contains { $0.path == "~/.config/devin/skills" })
        #expect(DefaultAdapters.copilot.mainDir == "~/.copilot/skills")
    }

    @Test func foldersWrittenTwoWaysStillMoveTogether() throws {
        let home = Paths.home.path
        let tables = MiniTOML.parse("""
        [harness.codex]
        global_dirs = ["\(home)/.codex/skills/"]
        builtin_dirs = ["\(home)/.codex/skills/.system"]
        main_dir = "/Volumes/W/codex/"
        """)
        let codex = try #require(AdapterConfig.apply(tables, to: DefaultAdapters.all).first { $0.id == "codex" })
        #expect(codex.writeDir == "/Volumes/W/codex")
        #expect(Set(codex.roots.map(\.path)) == ["/Volumes/W/codex", "/Volumes/W/codex/.system"])
    }

    @Test func theWholeDiskIsRefusedAndOddNamesReadBack() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("adapters.toml")
        #expect(throws: (any Error).self) { try AdapterConfig.setMainDir("codex", to: "/", url: url) }
        #expect(throws: (any Error).self) { try AdapterConfig.setMainDir("codex", to: "/Volumes/Backup", url: url) }
        #expect(throws: (any Error).self) { try AdapterConfig.setMainDir("codex", to: "/Volumes/Backup/", url: url) }
        try AdapterConfig.setMainDir("codex", to: "/Volumes/Backup/skills", url: url)
        let odd = "/Volumes/W/two\nlines\t\u{7}"
        try AdapterConfig.setMainDir("codex", to: odd, url: url)
        #expect(AdapterConfig.mainDir("codex", url: url) == odd)
        // A `/` already in the file is ignored rather than turned into "".
        let codex = try #require(AdapterConfig.apply(MiniTOML.parse("[harness.codex]\nmain_dir = \"/\"\n"), to: DefaultAdapters.all).first { $0.id == "codex" })
        #expect(codex.writeDir == "~/.codex/skills")
    }

    @Test func headerLikeTextInsideAMultiLineValueIsLeftAlone() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("adapters.toml")
        let original = "[notes]\ntext = \"\"\"\n[harness.codex]\nmain_dir = \"/in-text\"\n\"\"\"\n"
        try original.write(to: url, atomically: true, encoding: .utf8)
        try AdapterConfig.setMainDir("codex", to: "/real", url: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix(original))
        #expect(text.hasSuffix("[harness.codex]\nmain_dir = \"/real\"\n"))
        #expect(AdapterConfig.mainDir("codex", url: url) == "/real")
        try AdapterConfig.setMainDir("codex", to: nil, url: url)
        #expect(try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .newlines) == original.trimmingCharacters(in: .newlines))
    }

    @Test func plansKnowWhichFolderSettingsTheyWereMadeWith() throws {
        let before = Operations(adapters: DefaultAdapters.all)
        let moved = Operations(adapters: AdapterConfig.apply(MiniTOML.parse("[harness.claude-code]\nmain_dir = \"/x\"\n"), to: DefaultAdapters.all))
        let plan = Plan(title: "t", op: .setting(name: ""), actor: "gui", preview: [], steps: [], blocker: nil).made(with: before)
        #expect(plan.adaptersKey == before.adaptersKey)
        #expect(plan.adaptersKey != moved.adaptersKey)
    }
}
