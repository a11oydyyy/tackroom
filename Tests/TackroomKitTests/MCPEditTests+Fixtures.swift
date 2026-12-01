import Foundation
import Testing
@testable import TackroomKit

let canary = "sk-CANARY-fake-mcp-secret-123456789"

final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: MCPLaunch] = [:]

    func put(_ id: String, _ launch: MCPLaunch) { lock.withLock { items[id] = launch } }
    func get(_ id: String) -> MCPLaunch? { lock.withLock { items[id] } }
    func delete(_ id: String) { lock.withLock { _ = items.removeValue(forKey: id) } }
}

final class TestClaude: ClaudeMCPCLI, @unchecked Sendable {
    enum Failure { case beforeRemove, afterAdd }
    let home: URL
    let isAvailable: Bool
    private let lock = NSLock()
    private var failure: Failure?

    init(_ home: URL, available: Bool = true) {
        self.home = home
        isAvailable = available
    }

    func failOnce(_ mode: Failure) { lock.withLock { failure = mode } }

    func add(_ name: String, json: Data) throws {
        try lock.withLock {
            let entry = try JSONSerialization.jsonObject(with: json)
            try write { $0[name] = entry }
            if failure == .afterAdd { failure = nil; throw MCPWriteIssue.claude }
        }
    }

    func remove(_ name: String) throws {
        try lock.withLock {
            if failure == .beforeRemove { failure = nil; throw MCPWriteIssue.claude }
            try write { $0[name] = nil }
        }
    }

    private func write(_ change: (inout [String: Any]) -> Void) throws {
        let target = MCPWriteAgent.claude.file(in: home)
        let data = (try? Data(contentsOf: target)) ?? Data("{}".utf8)
        var document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var servers = document["mcpServers"] as? [String: Any] ?? [:]
        change(&servers)
        document["mcpServers"] = servers
        try MCPDefinition.jsonData(document).write(to: target, options: .atomic)
    }
}

final class RotatingParkStore: SecretStore, @unchecked Sendable {
    private let backing: InMemorySecretStore
    private let parked: URL
    private let live: URL
    private let rotated: Data
    private let lock = NSLock()
    private var didRotate = false

    init(backing: InMemorySecretStore, home: URL, rotated: Data) {
        self.backing = backing
        parked = MCPParked.file("test", home: home)
        live = MCPWriteAgent.claude.file(in: home)
        self.rotated = rotated
    }

    func put(_ id: String, _ launch: MCPLaunch) throws { backing.put(id, launch) }

    func get(_ id: String) throws -> MCPLaunch? {
        try lock.withLock {
            if !didRotate && FileManager.default.fileExists(atPath: parked.path) {
                try rotated.write(to: live, options: .atomic)
                didRotate = true
            }
            return backing.get(id)
        }
    }
}

struct MCPEditBox {
    let home: URL
    let secrets = InMemorySecretStore()
    let cli: TestClaude
    let adapters: [HarnessAdapter]
    let ops: Operations

    init(claudeAvailable: Bool = true) throws {
        home = try Sandbox().root
        cli = TestClaude(home, available: claudeAvailable)
        let root = home
        adapters = [DefaultAdapters.claudeCode, DefaultAdapters.codex].map { base in
            var adapter = base
            adapter.mcpFiles = [MCPWriteAgent(rawValue: base.id)!.file(in: root).path]
            adapter.mcpPluginFiles = []
            return adapter
        }
        ops = Operations(store: Store(root: home.appendingPathComponent(".tackroom/store")), adapters: adapters,
                         home: home, mcpSecrets: secrets, claudeMCP: cli)
        let launcher = MCPLauncher.url(home: home)
        try FileManager.default.createDirectory(at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
    }

    func cleanup() { try? FileManager.default.removeItem(at: home) }

    func write(_ agent: MCPWriteAgent, _ string: String) throws {
        let file = agent.file(in: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try string.write(to: file, atomically: true, encoding: .utf8)
    }

    func text(_ agent: MCPWriteAgent) throws -> String { try String(contentsOf: agent.file(in: home), encoding: .utf8) }

    func servers(_ name: String) -> [MCPServer] {
        MCPInventory.scan(adapters: adapters, home: home).filter { $0.name == name }
    }

    func apply(_ review: MCPReview) throws {
        try ops.execute(review.plan, mcpLaunches: review.launches)
        try verifyCanary(review.plan)
    }

    func verifyCanary(_ plan: Plan, value: String = canary) throws {
        let planData = try JSONEncoder().encode(plan)
        let journal = try ops.store.git.run(["log", "-p", "--format=%B"])
        let diagnostics = Diagnostics.report(results: Inventory.scan(adapters: adapters), managed: 0, updates: 0, drifted: 0, projects: 0,
                                             mcp: servers("test"), pendingRequests: 0, appVersion: "0")
        let pending = (try? Data(contentsOf: ops.pendingURL)) ?? Data()
        let encodedOps = journal.components(separatedBy: "\n").compactMap { line in
            line.hasPrefix(ActivityEntry.opTrailer) ? Data(base64Encoded: String(line.dropFirst(ActivityEntry.opTrailer.count))) : nil
        }
        let sensitive = Data(value.utf8)
        func payloads(_ changes: [MCPChange]) -> [Data] {
            changes.flatMap { [$0.before.parked?.json, $0.after.parked?.json, $0.insertion].compactMap { $0 } }
        }
        let pendingPlan = try? JSONDecoder().decode(Operations.Pending.self, from: pending).plan
        let planChanges = (plan.steps + (pendingPlan?.steps ?? [])).compactMap(\.mcpChange)
        let journalPayloads = encodedOps.flatMap { data -> [Data] in
            guard case .mcp(let changes) = try? JSONDecoder().decode(JournalOp.self, from: data) else { return [] }
            return payloads(changes)
        }
        let texts = [planData, Data(journal.utf8), Data(diagnostics.utf8), pending,
                     Data(plan.preview.map(\.text).joined().utf8)] + encodedOps + payloads(planChanges) + journalPayloads
        let found = texts.contains { $0.range(of: sensitive) != nil }
        #expect(!found)
    }

    func activity() -> [ActivityEntry] { Activity.load(store: ops.store).filter { $0.op != nil } }
}
