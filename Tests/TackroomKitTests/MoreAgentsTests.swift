import Foundation
import Testing
@testable import TackroomKit

/// OpenCode and Gemini CLI take links; agents that only read shared folders
/// are listed only when they are on this Mac.
@Suite(.serialized) struct MoreAgentsTests {
    @Test func openCodeGetsItsOwnLink() throws {
        let t = try OpsBox(extra: [DefaultAdapters.opencode])
        try t.box.skill(".codex/skills", "tk-oc")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-oc"))))
        try t.ops.execute(t.ops.planToggle("tk-oc", harness: "opencode", on: true))
        #expect(t.isLink(".config/opencode/skills/tk-oc"))
        #expect(t.group("tk-oc")?.activeHarnessIDs.sorted() == ["codex", "opencode"])
    }

    @Test func turningOnForClaudeSaysWhoElseReadsIt() throws {
        let t = try OpsBox(extra: [DefaultAdapters.opencode, DefaultAdapters.geminiCLI])
        try t.box.skill(".codex/skills", "tk-shared")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-shared"))))
        let on = t.ops.planToggle("tk-shared", harness: "claude-code", on: true)
        #expect(on.preview.contains { $0.text == "OpenCode 也會讀取此份" })
        try t.ops.execute(on)
        #expect(t.group("tk-shared")?.activeHarnessIDs.contains("opencode") == true)
        #expect(t.ops.planToggle("tk-shared", harness: "claude-code", on: false).preview.contains { $0.text == "OpenCode 也將無法讀取此份" })
    }

    @Test func geminiPrefersTheSharedAgentsFolder() throws {
        let t = try OpsBox(extra: [DefaultAdapters.geminiCLI])
        try t.box.skill(".codex/skills", "tk-gem")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-gem"))))
        try t.box.skill(".agents/skills", "tk-gem")
        let on = t.ops.planToggle("tk-gem", harness: "gemini-cli", on: true)
        #expect(on.preview.contains { $0.text.hasPrefix("Gemini 仍會優先使用") })
    }

    @Test func agentsNotOnThisMacAreLeftOut() {
        var gone = DefaultAdapters.devin
        gone.markers = ["~/.tackroom-test-not-here-\(UUID().uuidString)", "cmd:tackroom-test-not-here"]
        #expect(!gone.isPresent)
        #expect(DefaultAdapters.codex.isPresent)  // no markers: always listed
        #expect(DefaultAdapters.all.map(\.id) == [
            "claude-code", "codex", "antigravity", "deepseek", "cursor", "opencode", "gemini-cli", "copilot", "devin",
            "openclaw", "hermes", "cline", "kiro", "droid", "amp", "roo", "kilo", "qwen-code", "trae", "goose", "augment",
            "junie", "continue", "crush", "zed", "warp", "kimi", "openhands", "qoder", "mistral-vibe",
        ])
    }

    /// Agents known only from their documentation are shown, never written to,
    /// and listed only when something of theirs is on this Mac.
    @Test func documentedAgentsAreReadOnlyAndListedOnlyWhenThere() {
        let tested: Set = ["claude-code", "codex", "antigravity", "deepseek", "cursor", "opencode", "gemini-cli"]
        #expect(Set(DefaultAdapters.all.map(\.id)).count == DefaultAdapters.all.count)
        for a in DefaultAdapters.all where !tested.contains(a.id) {
            #expect(a.writeDir == nil && a.projectWriteDir == nil, "\(a.id) is read only")
            #expect(!a.markers.isEmpty, "\(a.id) is listed only when there")
            #expect(!a.globalRoots.isEmpty, "\(a.id) reads a global folder")
            if let own = a.ownDir { #expect(a.globalRoots.contains { $0.path == own }, "\(a.id) reads its own folder") }
            if let app = a.appPath { #expect(a.markers.contains(app), "\(a.id) is listed when its app is there") }
        }
        // Cline: a global skill beats a project's; elsewhere a project's wins.
        #expect(DefaultAdapters.cline.globalRoots.map(\.rank).max()! < DefaultAdapters.cline.projectRoots.map(\.rank).min()!)
        #expect(DefaultAdapters.kiro.projectRoots.map(\.rank).max()! < DefaultAdapters.kiro.globalRoots.map(\.rank).min()!)
        #expect(DefaultAdapters.hermes.projectRoot == .nearestGitRoot)
    }

    /// Every agent has an icon of its own in the app, so none falls back to letters.
    @Test func everyAgentHasAnIcon() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/AgentIcons").standardizedFileURL
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") })
        #expect(files == Set(DefaultAdapters.all.map { "\($0.id).png" }))
        let sources = try String(contentsOf: folder.appendingPathComponent("SOURCES.md"), encoding: .utf8)
        for file in files { #expect(sources.contains("| \(file) |"), "\(file) has its source noted") }
    }
}

@Suite(.serialized) struct CursorTests {
    @Test func cursorGetsItsOwnLinkAndItWinsOverClaudes() throws {
        let t = try OpsBox(extra: [DefaultAdapters.cursor])
        try t.box.skill(".codex/skills", "tk-cu")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-cu"))))
        // Cursor already reads ~/.codex/skills: Codex's link counts for it too.
        #expect(t.group("tk-cu")?.activeHarnessIDs.sorted() == ["codex", "cursor"])
        try t.ops.execute(t.ops.planToggle("tk-cu", harness: "cursor", on: true))
        #expect(t.isLink(".cursor/skills/tk-cu"))
        let off = t.ops.planToggle("tk-cu", harness: "cursor", on: false)
        #expect(off.preview.contains { $0.text.hasPrefix("關閉後 Cursor 會改用") })
    }
}
