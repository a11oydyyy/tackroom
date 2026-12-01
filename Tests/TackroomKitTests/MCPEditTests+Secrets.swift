import Foundation
import Testing
@testable import TackroomKit

extension MCPEditTests {
    @Test(arguments: [["-e", "API_KEY=round-five-fixture"],
                      ["--env", "API_KEY=round-five-fixture"],
                      ["--env=API_KEY=round-five-fixture"],
                      ["--env", "SETTING=Bearer round-five-fixture"]])
    func dockerEnvironmentArgumentsAreMaskedAndNeverEnterTheJournal(_ option: [String]) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let canary = "round-five-fixture"
        let arguments = ["run", "--rm"] + option + ["fixture/image"]
        let object: [String: Any] = ["command": "docker", "args": arguments]
        let draft = try MCPDraft.parse(String(decoding: MCPDefinition.jsonData(object), as: UTF8.self))
        #expect(draft.command?.contains("•••") == true)
        #expect(draft.command?.contains(canary) == false)

        let config = try MCPDefinition.jsonData(["mcpServers": ["original": object]])
        try box.write(.claude, String(decoding: config, as: UTF8.self))
        let original = try #require(box.servers("original").first)
        #expect(original.args.contains { $0.hasSuffix("•••") })
        #expect(!original.args.contains { $0.contains(canary) })
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .add], draft: draft)
        #expect(review.plan.blocker == MCPWriteIssue.secretArgument.localizedDescription)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        #expect(box.ops.pendingPlan() == nil)
        #expect(box.activity().isEmpty)

        let safeArgs = ["run", "-e", "API_KEY", "--env=COLOR=green", "fixture/image"]
        let safeData = try MCPDefinition.jsonData(["command": "docker", "args": safeArgs])
        let safeDraft = try MCPDraft.parse(String(decoding: safeData, as: UTF8.self))
        try box.apply(box.ops.planMCP(name: "test", wishes: [.claude: .add], draft: safeDraft))
        let activity = box.activity()
        #expect(activity.count == 1)
        let recorded = try #require(activity.first?.op)
        guard case .mcp(let changes) = recorded else { Issue.record("Expected decoded MCP Activity data"); return }
        let inserted = try #require(changes.first?.insertion)
        let entry = try #require(JSONSerialization.jsonObject(with: inserted) as? [String: Any])
        #expect(entry["args"] as? [String] == safeArgs)
        try box.verifyCanary(review.plan, value: canary)
    }

    @Test func uriPasswordStaysInKeychainAndArgumentsAreBlocked() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let password = "Hunter2Canary"
        let url = "postgres://bob:\(password)@db/x"
        let draft = try MCPDraft.parse("""
        {"command":"echo","env":{"DATABASE_URL":"\(url)"}}
        """)
        #expect(draft.secretKeys == ["DATABASE_URL"])
        #expect(Secrets.cleanArgs(["--db=" + url]).0 == ["--db=postgres://bob:•••@db/x"])
        let bad = try MCPDraft.parse("""
        {"command":"echo","args":["\(url)"]}
        """)
        let display = bad.command
        #expect(display == "echo postgres://bob:•••@db/x")
        let blocked = box.ops.planMCP(name: "blocked", wishes: [.codex: .add], draft: bad)
        #expect(blocked.plan.blocker == MCPWriteIssue.secretArgument.localizedDescription)
        #expect(blocked.plan.steps.isEmpty && blocked.plan.preview.isEmpty && blocked.launches.isEmpty)

        let review = box.ops.planMCP(name: "test", wishes: [.claude: .add, .codex: .add], draft: draft)
        let id = try #require(review.launches.keys.first)
        box.cli.failOnce(.afterAdd)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        #expect(box.ops.pendingPlan() != nil)
        try box.verifyCanary(review.plan, value: password)
        try box.ops.resumePending()
        try box.verifyCanary(review.plan, value: password)
        let kept = box.secrets.get(id)?.env["DATABASE_URL"] == url
        let containsSecret = try [box.text(.claude), box.text(.codex)].contains { $0.contains(password) }
        #expect(kept)
        #expect(!containsSecret)
    }

    @Test(arguments: ["password", "sslpassword", "%70rivate_signature"])
    func uriQueryCanaryStaysOutOfPendingAndJournal(_ key: String) throws {
        let password = "QueryCanary1795"
        let address = "postgres://db/x?mode=require&\(key)=\(password)"
        try verifyKeychainCanary(name: "DATABASE_URL", value: address, expected: address, canary: password)
        let args = Secrets.cleanArgs(["--db=" + address])
        #expect(args.0 == ["•••"])
        #expect(!args.1.isEmpty)
    }

    @Test(arguments: ["token", "outer-key", "reference-key"])
    func plaintextDefaultsStayOutOfPendingAndJournal(_ style: String) throws {
        let name: String
        let reference: String
        let password: String
        switch style {
        case "token": (name, reference, password) = ("SETTING", "X", "sk-RoundTwoFixtureCanary12345")
        case "outer-key": (name, reference, password) = ("API_KEY", "X", "DefaultCanary1634")
        default: (name, reference, password) = ("SETTING", "API_KEY", "ReferenceCanary1956")
        }
        let value = "$" + "{\(reference):-\(password)}"
        #expect(!Secrets.isReference(value))
        try verifyKeychainCanary(name: name, value: value, expected: password, canary: password)
        #expect(Secrets.isReference("$" + "{API_KEY}"))
        #expect(Secrets.isReference("$" + "{API_KEY:-}"))
        #expect(!Secrets.isSensitivePair("SETTING", "$" + "{X:-plain}"))
        let repeated = try MCPDefinition(json: ["command": "echo", "args": [password], "env": [name: value]])
        #expect(repeated.hasSecretArguments)
        #expect(Secrets.resolvingDefaults("before/" + "$" + "{X:-" + "$" + "{Y:-path}}") == "before/path")
    }

    private func verifyKeychainCanary(name: String, value: String, expected: String, canary: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let data = try MCPDefinition.jsonData(["command": "echo", "env": [name: value]])
        let draft = try MCPDraft.parse(String(decoding: data, as: UTF8.self))
        #expect(draft.secretKeys == [name])
        let review = box.ops.planMCP(name: "test", wishes: [.claude: .add, .codex: .add], draft: draft)
        let id = try #require(review.launches.keys.first)
        box.cli.failOnce(.afterAdd)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        #expect(box.ops.pendingPlan() != nil)
        try box.verifyCanary(review.plan, value: canary)
        try box.ops.resumePending()
        try box.verifyCanary(review.plan, value: canary)
        let correctValue = box.secrets.get(id)?.env[name] == expected
        #expect(correctValue)
    }

    @Test func undoKeepsTheItemReferencedByANonGlobalConfiguration() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"command":"echo","env":{"API_KEY":"fixture"}}"#)
        let review = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft)
        let id = try #require(review.launches.keys.first)
        try box.apply(review)
        let project = box.home.appendingPathComponent("unregistered/.codex")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let configuration = project.appendingPathComponent("config.toml")
        let original = try Data(contentsOf: MCPWriteAgent.codex.file(in: box.home))
        try original.write(to: configuration)
        let entry = try #require(box.activity().first)
        try box.ops.execute(box.ops.planUndo(entry))
        #expect(box.servers("test").isEmpty)
        #expect(try Data(contentsOf: configuration) == original)
        #expect(box.secrets.get(id) != nil)
    }

    @Test func operationsWithOnlyAStandInHomeSelectsItsFileKeychain() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        var observed: (URL, Bool)?
        let ops = Operations(store: box.ops.store, adapters: box.adapters, home: box.home, mcpSecrets: nil) { home, isolated in
            observed = (home, isolated)
            return box.secrets
        }
        let selection = try #require(observed)
        #expect(selection.0 == box.home)
        #expect(selection.1)
        #expect(ops.mcp.secrets as? InMemorySecretStore === box.secrets)
    }

    @Test func keychainPreviewMatchesWhatIsStoredForAddAndPark() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"command":"echo","args":["hello world"],"env":{"API_KEY":"fixture-value","COLOR":"green"}}"#)
        try box.write(.claude, #"{"mcpServers":{"parked":{"command":"echo","args":["hello world"],"env":{"API_KEY":"fixture-value","COLOR":"green"}}}}"#)
        let add = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft)
        let park = box.ops.planMCP(name: "parked", wishes: [.claude: .off], servers: box.servers("parked"))
        for review in [add, park] {
            try box.apply(review)
            let id = try #require(review.launches.keys.first)
            let stored = try #require(box.secrets.get(id))
            let lines = try #require(review.plan.mcpKeychainPreviews)
            let line = try #require(lines.first)
            #expect(lines.count == 1)
            #expect(line.command.hasPrefix("/"))
            #expect(line.command == stored.command)
            #expect(line.args == Secrets.cleanArgs(stored.args).0)
            #expect(line.names == stored.env.keys.sorted())
            try box.verifyCanary(review.plan, value: "fixture-value")
        }
        let unpark = box.ops.planMCP(name: "parked", wishes: [.claude: .on], servers: box.servers("parked"))
        try box.apply(unpark)
        let restored = try box.ops.mcp.claudeEntry("parked")
        #expect(restored?["command"] as? String == "echo")
    }

    @Test func overviewAndAddBothRecognizeRepeatedPlaintextAndFallbackValues() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let plain = "plain-fixture-value"
        let fallback = "default-fixture-value"
        let definition: [String: Any] = [
            "command": "echo \(fallback)",
            "args": ["keep", plain, "--label=\(fallback)"],
            "env": ["TOKEN": plain, "PASSWORD": "$" + "{X:-\(fallback)}"]
        ]
        let json = try MCPDefinition.jsonData(["mcpServers": ["test": definition]])
        try box.write(.claude, String(decoding: json, as: UTF8.self))
        let server = try #require(box.servers("test").first)
        #expect(server.program == "echo •••")
        #expect(server.args == ["keep", "•••", "•••"])
        let review = box.ops.planMCP(name: "test", wishes: [.codex: .add], servers: [server])
        #expect(review.plan.blocker == MCPWriteIssue.secretArgument.localizedDescription)
        let short = try MCPDefinition(json: ["command": "echo short", "env": ["TOKEN": "$" + "{X:-short}"]])
        #expect(short.hasSecretArguments)
    }

    @Test func copyingAKeychainManagedClaudeServerPreviewsTheReceivingProgram() throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let draft = try MCPDraft.parse(#"{"command":"echo","args":["hello"],"env":{"TOKEN":"fixture-token","COLOR":"green"}}"#)
        let add = box.ops.planMCP(name: "test", wishes: [.claude: .add], draft: draft)
        let id = try #require(add.launches.keys.first)
        try box.apply(add)
        let stored = try #require(box.secrets.get(id))

        let copy = box.ops.planMCP(name: "test", wishes: [.codex: .add], servers: box.servers("test"))
        #expect(copy.launches.isEmpty)
        let rows = try #require(copy.plan.mcpKeychainPreviews)
        let row = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(row.command.hasPrefix("/") && row.command == stored.command)
        #expect(row.args == Secrets.cleanArgs(stored.args).0)
        #expect(row.names == stored.env.keys.sorted())
        try box.apply(copy)
        #expect(box.secrets.get(id) == stored)
        #expect(box.servers("test").map(\.harnessID).sorted() == ["claude-code", "codex"])
    }

    @Test(arguments: [
        ["--header", "Authorization: HeaderCanaryLiteral"],
        ["-H", "Proxy-Authorization: HeaderCanaryLiteral"],
        ["--header=X-Api-Key: HeaderCanaryLiteral"],
        ["-H=X-Example: Bearer short"],
        ["--header", "X-Example: Basic Zml4dHVyZQ=="],
        ["-H", "X-Example: bEaReR Ab9"]
    ])
    func headerCredentialsAreMaskedAndBlockAdding(_ arguments: [String]) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let value = try #require(arguments.last)
        let canaryValue = try #require(value.split(separator: " ").last).description
        let definition: [String: Any] = ["command": "echo", "args": arguments]
        let json = try MCPDefinition.jsonData(["mcpServers": ["test": definition]])
        let draft = try MCPDraft.parse(String(decoding: json, as: UTF8.self))
        #expect(draft.command?.contains("•••") == true)
        #expect(draft.command?.contains(canaryValue) == false)

        try box.write(.claude, String(decoding: json, as: UTF8.self))
        let server = try #require(box.servers("test").first)
        #expect(server.args.last?.hasSuffix("•••") == true)
        #expect(server.args.last?.contains(canaryValue) == false)

        let review = box.ops.planMCP(name: "test", wishes: [.codex: .add], draft: draft)
        let decoded = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(review.plan))
        #expect(decoded.blocker == MCPWriteIssue.secretArgument.localizedDescription)
        #expect(decoded.steps.isEmpty && decoded.preview.isEmpty && review.launches.isEmpty)
        #expect(box.ops.pendingPlan() == nil)
        #expect(box.activity().isEmpty)

        let reference = "Authorization: Bearer $" + "{TOKEN}"
        #expect(Secrets.cleanArgs(["-H", reference]).0 == ["-H", reference])
        #expect(Secrets.cleanArgs(["--header=Accept: text/plain"]).1.isEmpty)
    }

    @Test(arguments: [
        "Server=db;PASSWORD=ConnectionCanary1827;Port=5432",
        "host=db user=fixture pWd = ConnectionCanary1827",
        "PASSWD=ConnectionCanary1827;Database=fixture"
    ])
    func connectionStringsStoreTheWholeValueAndStayOutOfTheDecodedRecords(_ connection: String) throws {
        let box = try MCPEditBox()
        defer { box.cleanup() }
        let canaryValue = "ConnectionCanary1827"
        let definition: [String: Any] = ["command": "echo", "env": ["DATABASE_DSN": connection]]
        let data = try MCPDefinition.jsonData(definition)
        let draft = try MCPDraft.parse(String(decoding: data, as: UTF8.self))
        #expect(draft.secretKeys == ["DATABASE_DSN"])
        let config = try MCPDefinition.jsonData(["mcpServers": ["original": definition]])
        try box.write(.claude, String(decoding: config, as: UTF8.self))
        let original = try #require(box.servers("original").first)
        #expect(original.plaintextSecrets == ["env DATABASE_DSN"])

        let review = box.ops.planMCP(name: "test", wishes: [.claude: .add, .codex: .add], draft: draft)
        let id = try #require(review.launches.keys.first)
        box.cli.failOnce(.afterAdd)
        #expect(throws: (any Error).self) { try box.ops.execute(review.plan, mcpLaunches: review.launches) }
        let pending = try JSONDecoder().decode(Operations.Pending.self, from: Data(contentsOf: box.ops.pendingURL))
        #expect(pending.plan.op == review.plan.op)
        try box.verifyCanary(pending.plan, value: canaryValue)
        try box.ops.resumePending()
        let journal = try #require(box.activity().first)
        #expect(journal.op == review.plan.op)
        try box.verifyCanary(review.plan, value: canaryValue)
        let storedTheWholeValue = box.secrets.get(id)?.env["DATABASE_DSN"] == connection
        #expect(storedTheWholeValue)
    }
}
