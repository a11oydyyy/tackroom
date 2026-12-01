import Foundation

struct MCPDefinition: Sendable {
    var type: String?
    var command: String?
    var args: [String] = []
    var env: [String: String] = [:]
    var url: String?
    var headers: [String: String] = [:]
    var envVars: [String] = []
    var headerEnv: [String: String] = [:]
    var bearerEnv: String?
    var unsupported = false
    private var isCodex = false

    init() {}

    init(json: [String: Any]) throws {
        guard ["type", "transport"].filter({ json[$0] != nil }).count <= 1,
              ["url", "serverUrl", "httpUrl"].filter({ json[$0] != nil }).count <= 1 else {
            throw MCPWriteIssue.invalidSnippet
        }
        let allowed = Set(["type", "transport", "command", "args", "env", "url", "serverUrl", "httpUrl", "headers"])
        unsupported = json.keys.contains { !allowed.contains($0) }
        type = try Self.field(json, "type") ?? Self.field(json, "transport")
        command = try Self.field(json, "command")
        args = try Self.field(json, "args") ?? []
        env = try Self.field(json, "env") ?? [:]
        url = try Self.field(json, "url") ?? Self.field(json, "serverUrl") ?? Self.field(json, "httpUrl")
        headers = try Self.field(json, "headers") ?? [:]
        try validate()
    }

    init(codex: String, name: String) throws {
        isCodex = true
        let tables = try MCPCodexConfig(codex).comparableTables()
        guard let main = tables.dropFirst().first else { throw MCPWriteIssue.invalidSnippet }
        var fields = main.values
        for table in tables.dropFirst(2) {
            // Read the original dotted path before MiniTOML flattens quoted names.
            let suffix = table.name.dropFirst(("mcp_servers." + name + ".").count)
            guard ["env", "http_headers", "env_http_headers"].contains(suffix), fields[String(suffix)] == nil else {
                unsupported = true
                continue
            }
            fields[String(suffix)] = .table(table.values)
        }
        let allowed = Set(["command", "args", "env", "env_vars", "url", "http_headers", "env_http_headers", "bearer_token_env_var", "enabled"])
        unsupported = unsupported || fields.keys.contains { !allowed.contains($0) }

        command = fields["command"]?.string
        args = fields["args"]?.strings ?? []
        env = try Self.strings(fields["env"])
        envVars = fields["env_vars"]?.strings ?? []
        url = fields["url"]?.string
        headers = try Self.strings(fields["http_headers"])
        headerEnv = try Self.strings(fields["env_http_headers"])
        bearerEnv = fields["bearer_token_env_var"]?.string
        for key in ["command", "url", "bearer_token_env_var"] where fields[key] != nil && fields[key]?.string == nil {
            throw MCPWriteIssue.invalidSnippet
        }
        for key in ["args", "env_vars"] where fields[key] != nil && fields[key]?.strings == nil {
            throw MCPWriteIssue.invalidSnippet
        }
        try validate()
    }

    private static func field<T>(_ dictionary: [String: Any], _ key: String) throws -> T? {
        guard let value = dictionary[key] else { return nil }
        guard let cast = value as? T else { throw MCPWriteIssue.invalidSnippet }
        return cast
    }

    private static func strings(_ value: TOMLValue?) throws -> [String: String] {
        guard let value else { return [:] }
        guard let table = value.table else { throw MCPWriteIssue.invalidSnippet }
        return try table.mapValues {
            guard let value = $0.string else { throw MCPWriteIssue.invalidSnippet }
            return value
        }
    }

    private func validate() throws {
        guard (command == nil) != (url == nil) else { throw MCPWriteIssue.invalidSnippet }
        if let command {
            guard ["stdio", nil].contains(type), MCPLaunch(command: command, args: args, env: env).isExecutable,
                  headers.isEmpty, headerEnv.isEmpty, bearerEnv == nil else { throw MCPWriteIssue.invalidSnippet }
        } else if let url {
            guard ["http", "sse", "streamable-http", "streamable_http", nil].contains(type),
                  let components = URLComponents(string: url), ["http", "https"].contains(components.scheme?.lowercased()),
                  components.host != nil, env.isEmpty, args.isEmpty, envVars.isEmpty else { throw MCPWriteIssue.invalidSnippet }
        }
        guard (Array(env.keys) + Array(headers.keys) + envVars + Array(headerEnv.keys) + Array(headerEnv.values) + (bearerEnv.map { [$0] } ?? []))
            .allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) && !Secrets.looksLikeToken($0) }) else { throw MCPWriteIssue.invalidSnippet }
    }

    var transport: MCPTransport {
        if type == "sse" || (type == nil && url.flatMap { URLComponents(string: $0)?.path.hasSuffix("/sse") } == true) {
            return .sse
        }
        return url != nil ? .http : .stdio
    }

    func checkClaudeRemoval() throws {
        guard transport == .stdio else { throw MCPWriteIssue.remoteClaude }
    }

    var secretEnv: Set<String> {
        Set(env.filter(Secrets.isSensitivePair).keys)
    }

    func repeatsSecretEnvValue(_ value: String) -> Bool {
        Secrets.repeatsSecretEnvValue(value, secrets: secretEnv.compactMap { env[$0] })
    }

    var hasSecretArguments: Bool {
        guard let command else { return false }
        let parts = Secrets.splitCommand(command)
        return Secrets.hasSensitiveValue(command) || !Secrets.cleanArgs(Array(parts.dropFirst())).1.isEmpty ||
            !Secrets.cleanArgs(args).1.isEmpty || repeatsSecretEnvValue(command) ||
            parts.contains(where: repeatsSecretEnvValue) || args.contains(where: repeatsSecretEnvValue)
    }

    var hasSecretHTTP: Bool {
        guard let url, let components = URLComponents(string: url) else { return false }
        return headers.contains(where: Secrets.isSensitivePair) || Secrets.hasSensitiveValue(url) ||
            components.user != nil || components.password != nil || components.fragment != nil ||
            (components.queryItems ?? []).contains { Secrets.isSensitivePair($0.name, $0.value ?? "") }
    }

    private var inheritedEnv: [String] {
        env.filter { name, value in Self.validEnvName(name) && value == "${" + name + "}" }.keys.sorted()
    }

    var launchEnv: [String: String] { env.mapValues(Secrets.resolvingDefaults) }

    func copyProblem(to agent: MCPWriteAgent) -> MCPWriteIssue? {
        if transport == .sse && agent == .codex { return .sse }
        if hasSecretHTTP { return .secretHTTP }
        if hasSecretArguments { return .secretArgument }
        if unsupported || (!secretEnv.isEmpty && (!envVars.isEmpty || launchEnv.values.contains(where: { $0.contains("${") })))
            || (agent == .claude && (!headerEnv.isEmpty || bearerEnv != nil)) {
            return .unsupported
        }
        if agent == .codex && !isCodex {
            let expansions = [command, url].compactMap { $0 } + args + Array(headers.values)
            if expansions.contains(where: { $0.contains("${") }) ||
                launchEnv.contains(where: { $0.value.contains("${") && !inheritedEnv.contains($0.key) }) {
                return .unsupported
            }
        }
        if agent == .claude && isCodex, envVars.contains(where: { !Self.validEnvName($0) }) {
            return .unsupported
        }
        return nil
    }

    private static func validEnvName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil
    }

    func converted(to agent: MCPWriteAgent) -> Self {
        var definition = self
        if agent == .codex && !isCodex {
            definition.env = launchEnv
            for name in inheritedEnv {
                definition.env[name] = nil
                if !definition.envVars.contains(name) { definition.envVars.append(name) }
            }
        } else if agent == .claude && isCodex {
            for name in envVars where definition.env[name] == nil {
                definition.env[name] = "${" + name + "}"
            }
            definition.envVars = []
        }
        return definition
    }

    func launcherID(home: URL) -> String? {
        guard command == MCPLauncher.url(home: home).path, args.count == 3,
              args[0] == "mcp", args[1] == "run", MCPLauncher.validID(args[2]), env.isEmpty else { return nil }
        return args[2]
    }

    static func launcher(_ id: String, home: URL) -> Self {
        var result = Self()
        result.command = MCPLauncher.url(home: home).path
        result.args = ["mcp", "run", id]
        return result
    }
}
