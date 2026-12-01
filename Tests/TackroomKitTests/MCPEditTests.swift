import Foundation
import Testing
@testable import TackroomKit

@Suite struct MCPEditTests {
    @Test func inventoryKeepsUnsafeFormsVisibleForReadOnlyUse() throws {
        let text = """
        mcp_servers.dotted.command = 'echo'
        [mcp_servers]
        inline = { command = 'echo', enabled = false }
        [mcp_servers."has.dots"]
        command = 'echo'
        """
        let servers = MCPInventory.codexTOML(text)
        #expect(Set(servers.map(\.name)) == ["dotted", "inline", "has.dots"])
        #expect(servers.first { $0.name == "inline" }?.enabled == false)
        #expect(try MCPCodexConfig(text).entry("has.dots")?.enabled == .absent)
        #expect(throws: MCPWriteIssue.unsafeCodex) { try MCPCodexConfig(text).entry("inline") }
    }

    @Test func parsesSupportedShapesAndRejectsInvalidValues() throws {
        for text in [
            #"{"mcpServers":{"test":{"command":"echo"}}}"#,
            #"{"servers":{"test":{"command":"echo"}}}"#,
            #"{"test":{"command":"echo"}}"#,
            #"{"name":"test","command":"echo"}"#,
            "[mcp_servers.test]\ncommand = 'echo'\nargs = [\n 'a', # comment\n 'b',\n]\n[mcp_servers.test.env]\nKEY = 'some-value'"
        ] {
            let parsed = try MCPDraft.parse(text)
            #expect(parsed.name == "test")
            #expect(parsed.transport == .stdio)
        }
        #expect(try MCPDraft.parse(#"{"command":"echo"}"#).name == nil)
        #expect(try MCPDraft.parse(#"{"test":{"type":"sse","url":"https://example.com/events"}}"#).transport == .sse)
        #expect(try MCPDraft.parse(#"{"test":{"url":"https://example.com/sse"}}"#).transport == .sse)
        #expect(try MCPDraft.parse(#"{"command":"npx","args":["-y","example"],"env":{"API_KEY":"x"}}"#).secretKeys == ["API_KEY"])
        #expect(try MCPDraft.parse(#"{"command":"npx","args":["-y","example"]}"#).floatingPackage == "example")
        #expect(MCPDraft.validName("Ab-0_"))
        #expect(MCPDraft.validName(String(repeating: "a", count: 64)))
        #expect(!MCPDraft.validName(String(repeating: "a", count: 65)))
        #expect(!MCPDraft.validName("../test"))
        #expect(!MCPDraft.validName("伺服器"))
        for invalid in [#"{"broken":}"#, #"{"command":"echo","args":"bad"}"#,
                        "[mcp_servers.test]\ncommand = 'echo'\nargs = [broken]",
                        "[mcp_servers.test]\ncommand = 'echo'\nargs = ['unclosed'",
                        "[mcp_servers.test]\ncommand = 'echo'\n[unrelated]\nkey = 'value'",
                        "[mcp_servers.test]\ncommand = 'echo'\ncommand = 'other'"] {
            #expect(throws: (any Error).self) { try MCPDraft.parse(invalid) }
        }
    }

    @Test func addsBothWaysWithAndWithoutSecret() throws {
        for source in MCPWriteAgent.allCases {
            for secret in [false, true] {
                let box = try MCPEditBox()
                defer { box.cleanup() }
                if source == .claude {
                    try box.write(.claude, """
                    {"mcpServers":{"test":{"type":"stdio","command":"echo","args":["ok"]\(secret ? ",\"env\":{\"API_KEY\":\"\(canary)\"}" : "")}}}
                    """)
                } else {
                    try box.write(.codex, """
                    [mcp_servers.test]
                    command = 'echo'
                    args = ['ok']
                    \(secret ? "env = { API_KEY = '\(canary)' }" : "")
                    """)
                }
                let target: MCPWriteAgent = source == .codex ? .claude : .codex
                let review = box.ops.planMCP(name: "test", wishes: [target: .add], servers: box.servers("test"))
                #expect(review.plan.blocker == nil)
                try box.apply(review)
                let output = try box.text(target)
                let omittedSecret = !output.contains(canary)
                #expect(omittedSecret)
                #expect(output.contains("tackroom") == secret)
                #expect(review.launches.count == (secret ? 1 : 0))
                #expect(box.activity().count == 1)
                let undo = box.ops.planUndo(try #require(box.activity().first))
                try box.ops.execute(undo)
                try box.verifyCanary(undo)
                #expect(box.servers("test").map(\.harnessID) == [source.rawValue])
                for id in review.launches.keys { #expect(box.secrets.get(id) != nil) }
            }
        }
    }

    @Test func copiesASecretFromParkedClaude() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.claude, """
        {"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"\(canary)"}}}}
        """)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .off], servers: box.servers("test")))
        let copy = box.ops.planMCP(name: "test", wishes: [.codex: .add], servers: box.servers("test"))
        let preservedValue = copy.launches.values.first?.env["API_KEY"] == canary
        #expect(preservedValue)
        try box.apply(copy)
    }

    @Test func batchAddsOnceAndRetainsTheSecretWhileAnotherEntryReferencesIt() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse("""
        {"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"\(canary)"}}}}
        """)
        let one = box.ops.planMCP(name: "test", wishes: [.claude: .add], draft: draft)
        try box.apply(one)
        let id = try #require(one.launches.keys.first)
        let first = try #require(box.activity().first)
        let two = box.ops.planMCP(name: "test", wishes: [.codex: .add], servers: box.servers("test"))
        #expect(two.launches.isEmpty)
        try box.apply(two)
        let second = try #require(box.activity().first)
        try box.ops.execute(box.ops.planUndo(first))
        #expect(box.secrets.get(id) != nil)
        try box.ops.execute(box.ops.planUndo(second))
        #expect(box.secrets.get(id) != nil)

        let batch = box.ops.planMCP(name: "test", wishes: [.codex: .add, .claude: .add], draft: draft)
        #expect(batch.plan.mcpFiles?.count == 2)
        #expect(batch.launches.count == 1)
        let prior = box.activity().count
        try box.apply(batch)
        #expect(box.activity().count == prior + 1)
        let undo = box.ops.planUndo(try #require(box.activity().first))
        try box.ops.execute(undo)
        #expect(box.servers("test").isEmpty)
        for id in batch.launches.keys { #expect(box.secrets.get(id) != nil) }
    }

    @Test func convertsSameNameInheritedEnvironmentWithoutPersistingValues() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let json = try MCPDraft.parse(#"{"command":"echo","env":{"DEMO_TOKEN":"${DEMO_TOKEN}"}}"#)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: json))
        let codex = try box.text(.codex)
        #expect(codex.contains(#"env_vars = ["DEMO_TOKEN"]"#))
        #expect(!codex.contains("${"))
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .add], servers: box.servers("test")))
        let claude = try box.text(.claude)
        #expect(claude.contains("${DEMO_TOKEN}"))
    }

    @Test func streamableHTTPAndBlockers() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let http = try MCPDraft.parse(#"{"test":{"type":"http","url":"https://example.com/mcp","headers":{"Accept":"application/json"}}}"#)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.codex: .add, .claude: .add], draft: http))
        #expect(box.servers("test").map(\.transport) == [.http, .http])
        #expect(box.ops.mcpBlocker(agent: .codex, name: "test", draft: http) == MCPWriteIssue.exists.localizedDescription)
        let sse = try MCPDraft.parse(#"{"type":"sse","url":"https://example.com/sse"}"#)
        #expect(box.ops.mcpBlocker(agent: .codex, name: "sse", draft: sse) == MCPWriteIssue.sse.localizedDescription)
        #expect(box.ops.mcpBlocker(agent: .claude, name: "sse", draft: sse) == nil)
        let headers = try MCPDraft.parse(#"{"url":"https://example.com/mcp","headers":{"Authorization":"x"}}"#)
        for agent in MCPWriteAgent.allCases {
            #expect(box.ops.mcpBlocker(agent: agent, name: "secret", draft: headers) == MCPWriteIssue.secretHTTP.localizedDescription)
        }
        let unavailable = try MCPEditBox(claudeAvailable: false)
        defer { unavailable.cleanup() }
        #expect(unavailable.ops.mcpBlocker(agent: .claude, name: "test", draft: http) == MCPWriteIssue.missingClaude.localizedDescription)
    }

    @Test(arguments: ["http", "sse"])
    func claudeRemoteCanBeAddedButCannotBeParked(_ transport: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse("""
        {"type":"\(transport)","url":"https://example.com/mcp"}
        """)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .add], draft: draft))
        let server = try #require(box.servers("test").first)
        let blocker = MCPWriteIssue.remoteClaude.localizedDescription
        #expect(box.ops.mcpBlocker(agent: .claude, name: "test", switching: server) == blocker)
        let off = box.ops.planMCP(name: "test", wishes: [.claude: .off], servers: [server])
        #expect(off.plan.blocker == blocker)
        #expect(off.plan.steps.isEmpty)
        #expect(try box.ops.mcp.claudeEntry("test") != nil)
    }

    @Test(arguments: ["http", "sse"])
    func remoteClaudeAddCannotBeUndone(_ type: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse("""
        {"type":"\(type)","url":"https://example.com/mcp"}
        """)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .add], draft: draft))
        let active = try box.text(.claude)
        let entry = try #require(box.activity().first)
        let undo = box.ops.planUndo(entry)
        #expect(undo.blocker == MCPWriteIssue.remoteClaude.localizedDescription)
        #expect(undo.steps.isEmpty)
        #expect(throws: (any Error).self) { try box.ops.execute(undo) }
        #expect(try box.text(.claude) == active)
    }

    @Test(arguments: [false, true])
    func mixedRemoteUndoWarnsAndRecordsOnlyTheCodexChange(_ discardAfterWrite: Bool) async throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"type":"http","url":"https://example.com/mcp"}"#)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .add, .codex: .add], draft: draft))
        let claude = try box.text(.claude)
        let added = try #require(box.activity().first)
        guard case .mcp(let changes) = added.op else { Issue.record("Expected decoded MCP add"); return }
        let codex = try #require(changes.first { $0.agent == .codex })

        let undo = box.ops.planUndo(added)
        #expect(undo.blocker == nil)
        let warning = L("Claude Code 的 \(codex.name) 保持不變，請在 Claude Code 中移除。")
        #expect(undo.preview.contains(PreviewLine(kind: .warning, text: warning)))
        #expect(undo.steps.compactMap(\.mcpChange) == [codex.reversed])
        if discardAfterWrite {
            let pending = Operations.Pending(plan: undo, done: 0)
            try JSONEncoder().encode(pending).write(to: box.ops.pendingURL, options: .atomic)
            try box.ops.mcp.apply(codex.reversed, replay: false)
            async let first: Void = box.ops.discardPending().get()
            async let second: Void = box.ops.discardPending().get()
            _ = try await (first, second)
        } else {
            try box.ops.execute(undo)
        }
        #expect(try box.text(.claude) == claude)
        #expect(box.servers("test").map(\.harnessID) == ["claude-code"])

        let history = box.activity()
        let recorded = try #require(history.first)
        #expect(recorded.op == .mcpUndo(of: added.id, changes: [codex]))
        #expect(recorded.undid == .mcp(changes: [codex]))
        #expect(recorded.title.contains("Codex") && !recorded.title.contains("Claude Code"))
        #expect(!recorded.canUndo)
        #expect(history.first(where: { $0.id == added.id })?.undone == false)
        #expect(box.ops.planUndo(added).blocker == MCPWriteIssue.remoteClaude.localizedDescription)

        try box.apply(box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft))
        let readded = try box.text(.codex)
        #expect(throws: (any Error).self) { try box.ops.execute(undo) }
        #expect(try box.text(.codex) == readded)
    }
}
