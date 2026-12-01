import Foundation

public enum MCPWriteAgent: String, Codable, Sendable, Hashable, CaseIterable {
    case claude = "claude-code"
    case codex

    public var name: String { self == .claude ? "Claude Code" : "Codex" }
    func file(in home: URL) -> URL { home.appendingPathComponent(self == .claude ? ".claude.json" : ".codex/config.toml") }
}

public struct MCPDraft: Sendable {
    public let name: String?
    let definition: MCPDefinition

    public var transport: MCPTransport { definition.transport }
    public var command: String? {
        definition.command.map { command in
            let (args, flags) = Secrets.cleanArgs(definition.args)
            if definition.hasSecretArguments {
                var commandOnly = definition
                commandOnly.args = []
                guard !commandOnly.hasSecretArguments, !flags.isEmpty else { return "•••" }
            }
            return ([command] + args.map { definition.repeatsSecretEnvValue($0) ? "•••" : $0 }).joined(separator: " ")
        }
    }
    public var address: String? { definition.url.map(Secrets.maskURL) }
    public var secretKeys: [String] { definition.secretEnv.sorted() }
    public var floatingPackage: String? {
        definition.hasSecretArguments ? nil : Secrets.floatingPackage(program: definition.command, args: definition.args)
    }

    public static func validName(_ name: String) -> Bool {
        let bytes = name.utf8
        return (1...64).contains(bytes.count) && bytes.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45
        } && !Secrets.looksLikeToken(name)
    }

    public static func parse(_ text: String) throws -> Self {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any] else {
                throw MCPWriteIssue.invalidSnippet
            }
            if object["command"] is String || object["url"] is String || object["serverUrl"] is String || object["httpUrl"] is String {
                var entry = object
                let name = entry.removeValue(forKey: "name") as? String
                return Self(name: name, definition: try MCPDefinition(json: entry))
            }
            let servers: [String: Any]
            if let wrapper = object["mcpServers"] ?? object["servers"] {
                guard let wrapped = wrapper as? [String: Any], object.count == 1 else { throw MCPWriteIssue.invalidSnippet }
                servers = wrapped
            } else { servers = object }
            guard servers.count == 1, let (name, value) = servers.first, let entry = value as? [String: Any] else {
                throw MCPWriteIssue.invalidSnippet
            }
            return Self(name: name, definition: try MCPDefinition(json: entry))
        }
        let codex = MCPCodexConfig(trimmed)
        let first = codex.lines.map { MiniTOML.stripComment($0.trimmingCharacters(in: .newlines)).trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let first, first.hasPrefix("["), first.hasSuffix("]"),
              let path = MCPCodexConfig.keyPath(String(first.dropFirst().dropLast())), path.count == 2, path[0] == "mcp_servers",
              let entry = try? codex.entry(path[1]),
              codex.lines.dropFirst(entry.span.upperBound).allSatisfy({
                  MiniTOML.stripComment($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { throw MCPWriteIssue.invalidSnippet }
        return Self(name: path[1], definition: try MCPDefinition(codex: entry.body, name: path[1]))
    }
}
