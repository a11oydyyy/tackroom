import Foundation
import Testing
@testable import TackroomKit

extension MCPEditTests {
    @Test(arguments: [#"args = ["--instructions", """Only use the staging database."""]"#,
                      #"env = { "COLOR" = "green", extra = 2026-01-01 }"#])
    func undoKeepsCodexEntryWithUncomparableAssignments(_ assignment: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"command":"echo","env":{"COLOR":"green"}}"#)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft))
        let entry = try #require(box.activity().first)
        let reviewed = box.ops.planUndo(entry)
        #expect(reviewed.blocker == nil)

        let original = try box.text(.codex)
        let edited = assignment.hasPrefix("env")
            ? original.replacingOccurrences(of: #"env = { "COLOR" = "green" }"#, with: assignment)
            : original + assignment + "\n"
        try #require(edited.contains(assignment))
        try box.write(.codex, edited)
        let current = box.ops.planUndo(entry)
        #expect(current.blocker == MCPWriteIssue.externalUndo.localizedDescription)
        #expect(throws: (any Error).self) { try box.ops.execute(reviewed) }
        #expect(box.ops.pendingPlan() == nil)
        #expect(try box.text(.codex) == edited)
    }

    @Test func codexLocatorPreservesEverythingOutsideAnEnabledValue() throws {
        let prefix = "model = \"x\"\r\n\r\n"
        let header = "[mcp_servers.\"has.dots\"] # target\r\n"
        let target = "command = \"/bin/tool\"\r\nenabled  =  true # keep\r\n"
        let suffix = "[mcp_servers.\"has.dots\".env]\r\nTOKEN = \"short\"\r\n# outside\r\n\r\n[another]\r\nvalue = 1"
        let original = prefix + header + target + suffix
        let document = MCPCodexConfig(original)
        let entry = try #require(try document.entry("has.dots"))
        #expect(entry.enabled == .on)
        let result = try document.toggling(entry, to: .off)
        #expect(Data(result.utf8) == Data((prefix + header + target.replacingOccurrences(of: "true", with: "false") + suffix).utf8))
        let reloaded = MCPCodexConfig(result)
        #expect(try reloaded.toggling(#require(try reloaded.entry("has.dots")), to: .on) == original)
        let bare = "[mcp_servers.bare]\ncommand = 'echo'"
        let without = MCPCodexConfig(bare)
        let bareEntry = try #require(try without.entry("bare"))
        #expect(bareEntry.enabled == .absent)
        let inserted = MCPCodexConfig(try without.toggling(bareEntry, to: .off))
        #expect(try inserted.toggling(#require(try inserted.entry("bare")), to: .absent) == bare)
        let trailing = MCPCodexConfig("[mcp_servers.'quoted']\ncommand = 'echo'\nenabled=false")
        #expect(try trailing.toggling(#require(try trailing.entry("quoted")), to: .on).hasSuffix("enabled=true"))
    }

    @Test(arguments: [
        "mcp_servers.x.command = 'echo'",
        "mcp_servers = { x = { command = 'echo' } }",
        "[mcp_servers]\nx = { command = 'echo' }",
        "[mcp_servers.x]\ncommand = 'echo'\n[other]\na = 'x'\n[mcp_servers.x.env]\nA='b'",
        "[mcp_servers.x]\ncommand = 'echo'\n[mcp_servers.x]\nenabled = true",
        "text = \"\"\"\n[mcp_servers.x]\ncommand='pretend'\n\"\"\"",
        #"""
        text = """
        \"""
        [mcp_servers.x]
        command = 'inside the string'
        [other]
        """
        """#,
        "[mcp_servers.x]\ncommand = \"\"\"\nmulti-line\n\"\"\""
    ]) func rejectsAmbiguousCodex(_ text: String) {
        #expect(throws: MCPWriteIssue.unsafeCodex) { try MCPCodexConfig(text).entry("x") }
    }

    @Test func codexToggleAndUndoPreserveImplicitStateAndSymlink() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let text = "# retained\n[mcp_servers.test]\ncommand='echo'\n"
        try box.write(.codex, text)
        let logical = MCPWriteAgent.codex.file(in: box.home)
        let actual = box.home.appendingPathComponent("linked.toml")
        try FileManager.default.moveItem(at: logical, to: actual)
        try FileManager.default.createSymbolicLink(at: logical, withDestinationURL: actual)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: actual.path)
        let off = box.ops.planMCP(name: "test", wishes: [.codex: .off], servers: box.servers("test"))
        #expect(off.plan.blocker == nil)
        try box.apply(off)
        #expect(try box.text(.codex).contains("enabled = false"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: logical.path) == actual.path)
        #expect(try FileManager.default.attributesOfItem(atPath: actual.path)[.posixPermissions] as? Int == 0o640)
        let on = box.ops.planMCP(name: "test", wishes: [.codex: .on], servers: box.servers("test"))
        try box.apply(on)
        #expect(try box.text(.codex) == text)
        let undoOn = box.ops.planUndo(try #require(box.activity().first))
        try box.ops.execute(undoOn)
        #expect(try box.text(.codex).contains("enabled = false"))
        let first = try #require(box.activity().last)
        try box.ops.execute(box.ops.planUndo(first))
        #expect(try box.text(.codex) == text)
    }

    @Test func fileHashStopsCompareAndReplaceAfterAnExternalWrite() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.codex, "model='reviewed'\n")
        let file = try box.ops.mcp.config(.codex)
        try box.write(.codex, "model='changed'\n")
        #expect(throws: MCPWriteIssue.changed) {
            try file.save("model='new'\n", logical: MCPWriteAgent.codex.file(in: box.home), home: box.home)
        }
        #expect(try box.text(.codex) == "model='changed'\n")
    }

    @Test(arguments: [false, true])
    func atomicCodexSavePreservesExternalWriteAfterHashCheck(_ existing: Bool) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        if existing { try box.write(.codex, "model='reviewed'\n") }
        let file = try box.ops.mcp.config(.codex)
        let logical = MCPWriteAgent.codex.file(in: box.home)
        #expect(throws: MCPWriteIssue.changed) {
            try file.save("model='tackroom'\n", logical: logical, home: box.home, simulateExternalWriteBeforeSwap: {
                try box.write(.codex, "model='external'\n")
            })
        }
        #expect(try box.text(.codex) == "model='external'\n")
        let files = try FileManager.default.contentsOfDirectory(atPath: logical.deletingLastPathComponent().path)
        #expect(files == ["config.toml"])
    }

    @Test func rollbackPreservesASecondRacingWriteWithPrivateMode() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.codex, "model='reviewed'\n")
        let file = try box.ops.mcp.config(.codex)
        let logical = MCPWriteAgent.codex.file(in: box.home)
        let first = "model='external-first'\n"
        let second = "model='external-second'\n"
        do {
            try file.save("model='tackroom'\n", logical: logical, home: box.home, simulateExternalWriteBeforeSwap: {
                try box.write(.codex, first)
            }, simulateExternalWriteBeforeRollback: {
                try box.write(.codex, second)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: logical.path)
            })
            Issue.record("Expected a saved rollback conflict")
        } catch MCPWriteIssue.rollbackConflict(let path) {
            let url = URL(fileURLWithPath: path)
            #expect(url.deletingLastPathComponent().path == file.url.deletingLastPathComponent().path)
            #expect(url.lastPathComponent.range(of: #"^config\.toml\.tackroom-conflict-\d{8}-\d{6}$"#,
                                                options: .regularExpression) != nil)
            #expect(try Data(contentsOf: url) == Data(second.utf8))
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
            #expect(mode?.uint16Value == 0o600)
            #expect(MCPWriteIssue.rollbackConflict(path).localizedDescription.contains(path))
        }
        #expect(try box.text(.codex) == first)
    }

    @Test(arguments: [
        "url = 'https://example.com/mcp'\nbearer_token_env_var = 'OLD_TOKEN'",
        "url = 'https://example.com/mcp'\nenv_http_headers = { Authorization = 'OLD_TOKEN' }",
        "command = 'echo'\nenv_vars = ['OLD_TOKEN']"
    ])
    func renameOfCodexVariableReferenceBlocksUndoingTheAdd(_ definition: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse("[mcp_servers.test]\n" + definition)
        let review = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft)
        try box.apply(review)

        let journal = try #require(box.activity().first)
        guard case .mcp(let changes) = journal.op else { Issue.record("Expected decoded MCP Activity data"); return }
        let change = try #require(changes.first)
        #expect(String(decoding: try #require(change.insertion), as: UTF8.self).contains("OLD_TOKEN"))
        #expect(box.ops.planUndo(journal).blocker == nil)
        let modified = try box.text(.codex).replacingOccurrences(of: "OLD_TOKEN", with: "NEW_TOKEN")
        try box.write(.codex, modified)

        let undo = box.ops.planUndo(journal)
        #expect(undo.blocker == MCPWriteIssue.externalUndo.localizedDescription)
        #expect(throws: (any Error).self) { try box.ops.execute(undo) }
        #expect(try box.text(.codex) == modified)
    }

    @Test func codexFingerprintDistinguishesReferencesAndNonSecretLiteralsFromSecrets() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        func state(_ text: String) throws -> MCPState {
            let entry = try #require(try MCPCodexConfig(text).entry("test"))
            return box.ops.mcp.codexState(entry)
        }
        let header = "[mcp_servers.test]\nurl='https://example.com/mcp'\n[mcp_servers.test.env_http_headers]\n"
        #expect(try state(header + "Authorization='OLD_TOKEN'") != state(header + "Authorization='NEW_TOKEN'"))

        let stdio = "[mcp_servers.test]\ncommand='echo'\n"
        #expect(try state(stdio + "env_vars=['sk_live_FixtureOldIdentifier']")
                != state(stdio + "env_vars=['sk_live_FixtureNewIdentifier']"))

        let env = stdio + "[mcp_servers.test.env]\n"
        let original = try state(env + "COLOR='green'\nAPI_KEY='fixture-old'")
        #expect(try original != state(env + "COLOR='blue'\nAPI_KEY='fixture-old'"))
        #expect(try original == state(env + "COLOR='green'\nAPI_KEY='fixture-new'"))
    }
}
