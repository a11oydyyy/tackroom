import Foundation

public enum MCPWish: Sendable, Equatable { case on, off, add }

public struct MCPFilePreview: Codable, Sendable, Hashable, Identifiable {
    public var id: String { file }
    public let file: String
    public let agent: MCPWriteAgent
    public var lines: [PreviewLine]
}

public struct MCPReview: Sendable {
    public let plan: Plan
    public let launches: [String: MCPLaunch]
}

public struct MCPKeychainPreview: Codable, Sendable, Hashable {
    public let command: String
    public let args: [String]
    public let names: [String]

    init(_ launch: MCPLaunch) {
        command = launch.command
        let secrets = launch.env.filter(Secrets.isSensitivePair).values
        args = Secrets.cleanArgs(launch.args).0.map { Secrets.repeatsSecretEnvValue($0, secrets: secrets) ? "•••" : $0 }
        names = launch.env.keys.sorted()
    }
}

public struct MCPSecretReference: Codable, Sendable, Hashable {
    let id: String
    let fingerprint: String
    let keys: [String]

    init(id: String, launch: MCPLaunch, keys: [String]) {
        self.id = id
        fingerprint = launch.fingerprint
        self.keys = keys.sorted()
    }
}

struct MCPParked: Codable, Sendable, Hashable {
    let json: Data
    let originalFingerprint: String
    let reference: MCPSecretReference?
    let restoreEnv: Bool

    static func directory(_ home: URL) -> URL { home.appendingPathComponent(".tackroom/mcp/parked", isDirectory: true) }

    static func file(_ name: String, home: URL) -> URL {
        directory(home).appendingPathComponent(name + ".json")
    }

    static func names(home: URL) -> [String] {
        let folder = directory(home)
        if Paths.standInHome() != nil,
           !Paths.resolveAllowingMissing(folder).path.hasPrefix(Paths.resolveAllowingMissing(home).path + "/") { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.filter(MCPDraft.validName)
    }

    static func read(_ name: String, home: URL) throws -> Self? {
        let file = try MCPConfigFile(url: file(name, home: home), home: home)
        guard let data = file.data else { return nil }
        guard let record = try? JSONDecoder().decode(Self.self, from: data) else { throw MCPWriteIssue.io }
        return record
    }

    func definition() throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw MCPWriteIssue.io }
        return object
    }

    func write(_ name: String, home: URL) throws {
        let url = Self.file(name, home: home)
        let target = try MCPConfigFile(url: url, home: home)
        guard target.data == nil else { throw MCPWriteIssue.changed }
        let encoded = try JSONEncoder().encode(self)
        try target.save(String(decoding: encoded, as: UTF8.self), logical: url, home: home)
    }
}

struct MCPState: Codable, Sendable, Hashable {
    var fingerprint: String?
    var enabled: MCPEnabled?
    var parked: MCPParked?

    static let missing = Self()
    static func active(_ fingerprint: String, enabled: MCPEnabled? = nil) -> Self {
        Self(fingerprint: fingerprint, enabled: enabled)
    }
    static func off(_ parked: MCPParked) -> Self { Self(parked: parked) }
}

public struct MCPChange: Codable, Sendable, Hashable {
    let transaction: UUID
    let agent: MCPWriteAgent
    let file: String
    let name: String
    let before: MCPState
    let after: MCPState
    let insertion: Data?
    let reference: MCPSecretReference?
    var undo = false

    var reversed: Self {
        Self(transaction: transaction, agent: agent, file: file, name: name, before: after, after: before,
             insertion: insertion, reference: reference, undo: true)
    }

    var requiredReference: MCPSecretReference? {
        if let parked = before.parked ?? after.parked { return parked.reference }
        return after == .missing ? nil : reference
    }
}

extension Step {
    var mcpChange: MCPChange? {
        guard case .applyMCP(let change) = self else { return nil }
        return change
    }
}
