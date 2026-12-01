import Foundation
import Testing
@testable import TackroomKit

extension MCPEditTests {
    @Test func secretOnlyClaudeEditStopsParkingBeforeItRemovesTheLiveEntry() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.claude, #"{"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"old"}}}}"#)
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .off], servers: box.servers("test"))
        try box.write(.claude, #"{"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"new"}}}}"#)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        #expect(try box.ops.mcp.claudeEntry("test") != nil)
        #expect(box.ops.pendingPlan() == nil)
    }

    @Test func stalePreviewAndUndoStopBeforeAnyTargetChanges() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.claude, #"{"mcpServers":{"test":{"type":"stdio","command":"echo"}}}"#)
        try box.write(.codex, "[mcp_servers.test]\ncommand='echo'\n")
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .off, .codex: .off], servers: box.servers("test"))
        try box.write(.codex, "[mcp_servers.test]\ncommand='changed'\n")
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan) }
        #expect(try box.ops.mcp.claudeEntry("test") != nil)
        #expect(box.ops.pendingPlan() == nil)
        let fresh = box.ops.planMCP(name: "test", wishes: [.claude: .off, .codex: .off], servers: box.servers("test"))
        try box.apply(fresh)
        #expect(box.activity().count == 1)
        try box.write(.codex, "[mcp_servers.test]\ncommand='changed-elsewhere'\nenabled=false")
        let undo = box.ops.planUndo(try #require(box.activity().first))
        #expect(undo.blocker == MCPWriteIssue.externalUndo.localizedDescription)
        #expect(try box.ops.mcp.claudeEntry("test") == nil)
    }

    @Test func parksAndRestoresClaudeWithExactDefinitionAndCrashReplay() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let original = """
        {"mcpServers":{"test":{"command":"echo","args":[],"env":{"API_KEY":"\(canary)","COLOR":"pink"}}},"anotherSetting":123}
        """
        try box.write(.claude, original)
        let parked = box.ops.planMCP(name: "test", wishes: [.claude: .off], servers: box.servers("test"))
        let id = try #require(parked.launches.keys.first)
        box.cli.failOnce(.beforeRemove)
        #expect(throws: (any Error).self) { try box.ops.execute(parked.plan, mcpLaunches: parked.launches) }
        try box.verifyCanary(parked.plan)
        let parkedData = try Data(contentsOf: MCPParked.file("test", home: box.home))
        let noSecret = parkedData.range(of: Data(canary.utf8)) == nil
        #expect(noSecret)
        box.secrets.delete(id)
        do {
            try box.ops.resumePending()
            Issue.record("Missing Keychain item should block the pending change")
        } catch {
            #expect(error.localizedDescription == MCPWriteIssue.missingSecret.localizedDescription)
        }
        box.secrets.put(id, try #require(parked.launches[id]))
        try box.ops.resumePending()
        #expect(box.servers("test").first?.enabled == false)
        #expect(try box.ops.mcp.claudeEntry("test") == nil)
        let on = box.ops.planMCP(name: "test", wishes: [.claude: .on], servers: box.servers("test"))
        #expect(on.plan.blocker == nil)
        box.cli.failOnce(.afterAdd)
        #expect(throws: (any Error).self) { try box.ops.execute(on.plan) }
        try box.ops.resumePending()
        let actual = try JSONSerialization.jsonObject(with: Data(box.text(.claude).utf8)) as? NSDictionary
        let expected = try JSONSerialization.jsonObject(with: Data(original.utf8)) as? NSDictionary
        let isExact = actual == expected
        #expect(isExact)
        #expect(try MCPParked.read("test", home: box.home) == nil)
        #expect(box.activity().count == 2)
        try box.verifyCanary(on.plan)
        try box.ops.execute(box.ops.planUndo(try #require(box.activity().first)))
        #expect(box.servers("test").first?.enabled == false)
    }

    @Test func alreadyWrittenCodexResumesAndOnlyMakesOneCommit() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.codex, "[mcp_servers.test]\ncommand='echo'\n")
        let off = box.ops.planMCP(name: "test", wishes: [.codex: .off], servers: box.servers("test"))
        try box.ops.store.ensureExists()
        try Data(try JSONEncoder().encode(Operations.Pending(plan: off.plan, done: 0))).write(to: box.ops.pendingURL)
        try box.write(.codex, "[mcp_servers.test]\ncommand='echo'\nenabled=false\n")
        try box.ops.resumePending()
        try box.ops.resumePending()
        #expect(box.activity().count == 1)
    }

    @Test func concurrentPlansSerializeAndStalePlanWritesNothing() async throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"test":{"command":"echo"}}"#)
        let first = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft).plan
        let second = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft).plan
        let firstTask = Task.detached { (try? box.ops.execute(first)) != nil }
        let secondTask = Task.detached { (try? box.ops.execute(second)) != nil }
        let successes = await [firstTask.value, secondTask.value].filter { $0 }.count
        #expect(successes == 1)
        #expect(box.activity().count == 1)
    }

    @Test(arguments: ["command", "args", "names", "fingerprint"])
    func rejectsTamperedParkedDefinitionBeforeClaudeAdd(_ field: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.claude, #"{"mcpServers":{"test":{"command":"echo","args":["first"],"env":{"API_KEY":"fixture","OTHER":"value"}}}}"#)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .off], servers: box.servers("test")))
        let parked = try #require(try MCPParked.read("test", home: box.home))
        var definition = try parked.definition()
        var fingerprint = parked.originalFingerprint
        switch field {
        case "command": definition["command"] = "/usr/bin/false"
        case "args": definition["args"] = ["changed"]
        case "names": definition["env"] = ["API_KEY": "•••"]
        default: fingerprint = String(repeating: "0", count: 64)
        }
        let altered = MCPParked(json: try MCPDefinition.jsonData(definition), originalFingerprint: fingerprint,
                                reference: parked.reference, restoreEnv: true)
        try JSONEncoder().encode(altered).write(to: MCPParked.file("test", home: box.home), options: .atomic)
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .on], servers: box.servers("test"))
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        #expect(try box.ops.mcp.claudeEntry("test") == nil)
        #expect(try MCPParked.read("test", home: box.home) == altered)
    }

    @Test func rejectsParkedLauncherThatNoLongerUsesItsKeychainReference() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"command":"echo","env":{"API_KEY":"fixture"}}"#)
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .add], draft: draft))
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .off], servers: box.servers("test")))
        let parked = try #require(try MCPParked.read("test", home: box.home))
        var clear = try parked.definition()
        clear["command"] = "/usr/bin/false"
        let fingerprint = try box.ops.mcp.claudeState(clear).fingerprint
        let changed = MCPParked(json: try MCPDefinition.jsonData(clear),
                                originalFingerprint: try #require(fingerprint),
                                reference: parked.reference, restoreEnv: false)
        try JSONEncoder().encode(changed).write(to: MCPParked.file("test", home: box.home), options: .atomic)
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .on], servers: box.servers("test"))
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        #expect(try box.ops.mcp.claudeEntry("test") == nil)
    }

    @Test(arguments: [false, true])
    func discardBeforeRemoveCleansOnlyUnappliedState(_ externallyChanged: Bool) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        try box.write(.claude, #"{"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"fixture"}}}}"#)
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .off], servers: box.servers("test"))
        let id = try #require(review.launches.keys.first)
        box.cli.failOnce(.beforeRemove)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        #expect(try MCPParked.read("test", home: box.home) != nil)
        let pending = try Data(contentsOf: box.ops.pendingURL)
        if externallyChanged {
            try box.write(.claude, #"{"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"outside"}}}}"#)
            #expect(throws: (any Error).self) { try box.ops.discardPending().get() }
            #expect(try Data(contentsOf: box.ops.pendingURL) == pending)
            #expect(try MCPParked.read("test", home: box.home) != nil)
            #expect(box.secrets.get(id) != nil)
        } else {
            try box.ops.discardPending().get()
            #expect(box.ops.pendingPlan() == nil)
            #expect(try box.ops.mcp.claudeEntry("test") != nil)
            #expect(try MCPParked.read("test", home: box.home) == nil)
            #expect(box.secrets.get(id) != nil)
        }
        #expect(box.activity().isEmpty)
    }

    @Test func concurrentDiscardsRecordOnlyTheAppliedTargetOnce() async throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"command":"echo","env":{"API_KEY":"fixture"}}"#)
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .add, .codex: .add], draft: draft)
        let id = try #require(review.launches.keys.first)
        box.cli.failOnce(.afterAdd)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        async let first: Void = box.ops.discardPending().get()
        async let second: Void = box.ops.discardPending().get()
        _ = try await (first, second)

        #expect(box.ops.pendingPlan() == nil)
        #expect(box.activity().count == 1)
        let entry = try #require(box.activity().first)
        if case .mcp(let changes) = entry.op {
            #expect(changes.map(\.agent) == [.claude])
        } else { Issue.record("Expected a partial MCP Activity entry") }
        #expect(box.secrets.get(id) != nil)
        #expect(box.servers("test").map(\.harnessID) == ["claude-code"])
        try box.ops.execute(box.ops.planUndo(entry))
        #expect(box.secrets.get(id) != nil)
    }

    @Test func rotationAfterWritingParkedRecordDoesNotRemoveClaudeServer() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let original = #"{"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"original-fixture","COLOR":"green"}}}}"#
        let rotated = #"{"mcpServers":{"test":{"command":"echo","env":{"API_KEY":"rotated-fixture","COLOR":"green"}}}}"#
        try box.write(.claude, original)
        let store = RotatingParkStore(backing: box.secrets, home: box.home, rotated: Data(rotated.utf8))
        let ops = Operations(store: box.ops.store, adapters: box.adapters, home: box.home,
                             mcpSecrets: store, claudeMCP: box.cli)
        let review = ops.planMCP(name: "test", wishes: [.claude: .off], servers: box.servers("test"))
        let id = try #require(review.launches.keys.first)
        do {
            try ops.execute(review.plan, mcpLaunches: review.launches)
            Issue.record("Expected conflict after the live environment changed")
        } catch { #expect(error.localizedDescription == MCPWriteIssue.changed.localizedDescription) }
        let liveWasKept = try box.text(.claude) == rotated
        #expect(liveWasKept)
        #expect(ops.pendingPlan() != nil)
        #expect(try MCPParked.read("test", home: box.home) != nil)
        let savedWasKept = box.secrets.get(id)?.env["API_KEY"] == "original-fixture"
        #expect(savedWasKept)
        #expect(box.activity().isEmpty)
        #expect(throws: (any Error).self) { try ops.resumePending() }
        #expect(throws: (any Error).self) { try ops.discardPending().get() }
        try box.write(.claude, original)
        try ops.discardPending().get()
        #expect(ops.pendingPlan() == nil)
        #expect(try MCPParked.read("test", home: box.home) == nil)
        #expect(box.secrets.get(id) != nil)
    }

    @Test(arguments: [false, true])
    func discardIgnoresAnExternalChangeToAnUnattemptedStep(_ matchesPlan: Bool) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"command":"echo"}"#)
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .add, .codex: .add], draft: draft)
        let inserted = try #require(review.plan.steps.compactMap { step -> Data? in
            if case .applyMCP(let change) = step, change.agent == .codex { return change.insertion }
            return nil
        }.first)
        box.cli.failOnce(.afterAdd)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan) }
        let external = matchesPlan ? String(decoding: inserted, as: UTF8.self) : "[mcp_servers.test]\ncommand = 'date'\n"
        try box.write(.codex, external)
        try box.ops.discardPending().get()

        #expect(box.ops.pendingPlan() == nil)
        #expect(try box.text(.codex) == external)
        #expect(box.activity().count == 1)
        let entry = try #require(box.activity().first)
        #expect(entry.title.contains("Claude Code"))
        #expect(!entry.title.contains("Codex"))
        if case .mcp(let changes) = entry.op {
            #expect(changes.map(\.agent) == [.claude])
        } else { Issue.record("Expected only the in-flight Claude change in Activity") }
    }
}
