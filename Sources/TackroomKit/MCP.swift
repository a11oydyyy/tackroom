import Foundation

public enum MCPTransport: String, Sendable, Hashable {
    case stdio, http, sse
}

public struct MCPServer: Sendable, Hashable, Identifiable {
    public var id: String { harnessID + "|" + file + "|" + name }
    public var name: String
    public var harnessID: String
    public var scope: RootScope
    public var projectID: UUID?
    /// The plugin it comes with; such servers are shown, not managed.
    public var plugin: String?
    /// The settings file it was read from.
    public var file: String
    public var transport: MCPTransport
    /// The program that starts it (`npx`, a path…), stdio only.
    public var program: String?
    /// Arguments with anything secret-looking replaced by •••.
    public var args: [String]
    /// Address without credentials or query (`mcp.example.com/mcp`).
    public var address: String?
    public var enabled: Bool
    /// Where a secret is written in plain text, e.g. "env GITHUB_TOKEN". Never the value.
    public var plaintextSecrets: [String]
    /// Variable names it reads its settings from (safe to show).
    public var variables: [String]
    /// The package it downloads anew on every start (no version pinned).
    public var floatingPackage: String?

    /// Same server under different names or agents: the address or the launch line.
    public var identity: String {
        if let address { return address.lowercased() }
        return ([program ?? ""] + args).joined(separator: " ")
    }
}

// MARK: - Reading

/// One server entry in a generic shape, before cleaning.
struct RawServer {
    var name: String
    var command: String?
    var args: [String] = []
    var env: [String: String] = [:]
    var envNames: [String] = []
    var url: String?
    var headers: [String: String] = [:]
    var headerVariables: [String] = []
    var type: String?
    var enabled = true
}

public enum MCPInventory {
    /// Every MCP server each agent is set up with, global plus one project.
    public static func scan(adapters: [HarnessAdapter] = AdapterConfig.load(), project: Project? = nil, home: URL = Paths.home) -> [MCPServer] {
        var out: [MCPServer] = []
        for adapter in adapters {
            for file in adapter.mcpFiles.map(Paths.expand) {
                out += read(file, adapter: adapter, scope: .global, project: project, plugin: nil)
            }
            if let project {
                // Claude Code keeps per-project ("local") servers inside ~/.claude.json too.
                for file in adapter.mcpFiles.map(Paths.expand) where (file as NSString).lastPathComponent == ".claude.json" {
                    out += read(file, adapter: adapter, scope: .project, project: project, plugin: nil).map {
                        var s = $0; s.projectID = project.id; return s
                    }
                }
                for rel in adapter.mcpProjectFiles {
                    let file = (project.path as NSString).appendingPathComponent(rel)
                    out += read(file, adapter: adapter, scope: .project, project: project, plugin: nil).map {
                        var s = $0; s.projectID = project.id; return s
                    }
                }
            }
            if adapter.id == MCPWriteAgent.claude.rawValue {
                let file = MCPWriteAgent.claude.file(in: home).path
                let active = Set(out.filter { $0.harnessID == adapter.id && $0.file == file && $0.scope == .global }.map(\.name))
                for name in MCPParked.names(home: home) where !active.contains(name) {
                    guard let record = try? MCPParked.read(name, home: home), let json = try? record.definition() else { continue }
                    var raw = rawFromJSON(name, json)
                    raw.enabled = false
                    if record.restoreEnv {
                        raw.env = [:]
                        raw.envNames = record.reference?.keys ?? []
                    }
                    out.append(clean(raw, adapter: adapter, scope: .global, file: file, plugin: nil))
                }
            }
            out += plugins(adapter)
        }
        return out
    }

    static func read(_ file: String, adapter: HarnessAdapter, scope: RootScope, project: Project?, plugin: String?) -> [MCPServer] {
        guard let data = FileManager.default.contents(atPath: file), !data.isEmpty else { return [] }
        var raws: [RawServer] = []
        let ext = (file as NSString).pathExtension.lowercased()
        if ext == "toml" {
            raws = codexTOML(String(decoding: data, as: UTF8.self))
        } else if ext == "yml" || ext == "yaml" {
            raws = dshYAML(String(decoding: data, as: UTF8.self))
        } else if (file as NSString).lastPathComponent == ".claude.json" {
            raws = claudeHome(data, project: scope == .project ? project : nil)
        } else if (file as NSString).lastPathComponent.hasPrefix("opencode.json") {
            raws = openCodeServers(data)
        } else {
            raws = jsonServers(data)
            if adapter.id == "gemini-cli" { applyGeminiLists(data, to: &raws) }
        }
        return raws.map { clean($0, adapter: adapter, scope: scope, file: file, plugin: plugin) }
    }

    static func clean(_ r: RawServer, adapter: HarnessAdapter, scope: RootScope, file: String, plugin: String?) -> MCPServer {
        var secrets: [String] = []
        var variables = r.envNames + r.headerVariables
        for (k, v) in r.env {
            if Secrets.isPlaintextSecret(name: k, value: v) { secrets.append("env \(k)") }
            else if Secrets.isReference(v) && !v.isEmpty { variables.append(k) }
        }
        for (k, v) in r.headers where Secrets.isPlaintextSecret(name: k, value: v) || (k.lowercased() == "authorization" && !Secrets.isReference(v)) {
            secrets.append("header \(k)")
        }
        let values = r.env.filter(Secrets.isSensitivePair).values
        func repeatsSecret(_ value: String) -> Bool {
            Secrets.repeatsSecretEnvValue(value, secrets: values)
        }
        let (maskedArgs, argSpots) = Secrets.cleanArgs(r.args)
        let args = maskedArgs.map { repeatsSecret($0) ? "•••" : $0 }
        secrets += argSpots
        var address: String?
        if let url = r.url {
            let (a, spots) = Secrets.cleanURL(url)
            address = a
            secrets += spots
        }
        let sse = r.type.map { $0.lowercased().contains("sse") } ?? (r.url.map { URL(string: $0)?.path.hasSuffix("/sse") == true } ?? false)
        let transport: MCPTransport = r.url != nil ? (sse ? .sse : .http) : .stdio
        let program = r.command.map { cmd -> String in
            let words = Secrets.splitCommand(cmd)
            guard words.count > 1 else {
                if Secrets.hasSensitiveValue(cmd) || repeatsSecret(cmd) {
                    secrets.append(L("啟動指令"))
                    return "•••"
                }
                return cmd
            }
            let (rest, spots) = Secrets.cleanArgs(Array(words.dropFirst()))
            secrets += spots
            let executable = Secrets.hasSensitiveValue(words[0]) || repeatsSecret(words[0]) ? "•••" : words[0]
            return ([executable] + rest.map { repeatsSecret($0) ? "•••" : $0 }).joined(separator: " ")
        }
        return MCPServer(name: r.name, harnessID: adapter.id, scope: scope, projectID: nil, plugin: plugin, file: file,
                         transport: transport, program: program, args: args, address: address, enabled: r.enabled,
                         plaintextSecrets: Array(Set(secrets)).sorted(), variables: Array(Set(variables)).sorted(),
                         floatingPackage: Secrets.floatingPackage(program: program, args: args).flatMap { $0 == "•••" ? nil : $0 })
    }

    // MARK: JSON (Claude Code .mcp.json, Antigravity, plugin files)

    static func jsonServers(_ data: Data) -> [RawServer] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let servers = (json["mcpServers"] as? [String: Any]) ?? (json["servers"] as? [String: Any]) ?? [:]
        return servers.compactMap { name, value in
            guard let v = value as? [String: Any] else { return nil }
            return rawFromJSON(name, v)
        }.sorted { $0.name < $1.name }
    }

    static func rawFromJSON(_ name: String, _ v: [String: Any]) -> RawServer {
        var r = RawServer(name: name)
        r.command = v["command"] as? String
        r.args = (v["args"] as? [Any])?.map { "\($0)" } ?? []
        r.env = (v["env"] as? [String: Any])?.mapValues { "\($0)" } ?? [:]
        r.envNames = (v["env_vars"] as? [String]) ?? []
        r.url = (v["url"] as? String) ?? (v["serverUrl"] as? String) ?? (v["httpUrl"] as? String)
        r.headers = (v["headers"] as? [String: Any])?.mapValues { "\($0)" } ?? [:]
        if let bearer = v["bearer_token_env_var"] as? String { r.headerVariables.append(bearer) }
        r.type = (v["type"] as? String) ?? (v["transport"] as? String)
        if let disabled = v["disabled"] as? Bool { r.enabled = !disabled }
        if let enabled = v["enabled"] as? Bool { r.enabled = enabled }
        return r
    }

    /// Gemini CLI's `"mcp": {"allowed": [...], "excluded": [...]}`: servers it will not load are off.
    static func applyGeminiLists(_ data: Data, to raws: inout [RawServer]) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mcp = json["mcp"] as? [String: Any] else { return }
        let allowed = (mcp["allowed"] as? [String]).map(Set.init)
        let excluded = Set((mcp["excluded"] as? [String]) ?? [])
        for i in raws.indices where excluded.contains(raws[i].name) || allowed.map({ !$0.contains(raws[i].name) }) == true {
            raws[i].enabled = false
        }
    }

    // MARK: OpenCode (opencode.json / .jsonc)

    /// `"mcp": { name: { "type": "local", "command": [...], "environment": {...} } }`
    /// or `{ "type": "remote", "url": ..., "headers": {...} }`.
    static func openCodeServers(_ data: Data) -> [RawServer] {
        let text = stripJSONComments(String(decoding: data, as: UTF8.self))
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.json5Allowed]) as? [String: Any],
              let servers = json["mcp"] as? [String: Any] else { return [] }
        return servers.compactMap { name, value in
            guard let v = value as? [String: Any] else { return nil }
            var r = RawServer(name: name)
            if let command = v["command"] as? [Any] {
                let words = command.map { "\($0)" }
                r.command = words.first
                r.args = Array(words.dropFirst())
            } else {
                r.command = v["command"] as? String
            }
            r.env = (v["environment"] as? [String: Any])?.mapValues { "\($0)" } ?? [:]
            r.url = v["url"] as? String
            r.headers = (v["headers"] as? [String: Any])?.mapValues { "\($0)" } ?? [:]
            r.type = (v["type"] as? String) == "remote" ? "http" : nil
            if let enabled = v["enabled"] as? Bool { r.enabled = enabled }
            return r
        }.sorted { $0.name < $1.name }
    }

    /// Removes `//` and `/* */` comments outside strings (JSONC).
    static func stripJSONComments(_ text: String) -> String {
        var out = ""
        var chars = Array(text)[...]
        var inString = false
        while let c = chars.first {
            chars = chars.dropFirst()
            if inString {
                out.append(c)
                if c == "\\", let next = chars.first { out.append(next); chars = chars.dropFirst() }
                else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true; out.append(c)
            } else if c == "/", chars.first == "/" {
                while let n = chars.first, !n.isNewline { chars = chars.dropFirst() }
            } else if c == "/", chars.first == "*" {
                chars = chars.dropFirst()
                while let n = chars.first {
                    chars = chars.dropFirst()
                    if n == "*", chars.first == "/" { chars = chars.dropFirst(); break }
                }
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// `~/.claude.json`: user servers, or one project's local servers and switches.
    static func claudeHome(_ data: Data, project: Project?) -> [RawServer] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if let project {
            let projects = json["projects"] as? [String: Any] ?? [:]
            guard let p = (projects[project.path] ?? Paths.realpath(project.path).flatMap { projects[$0] }) as? [String: Any] else { return [] }
            let disabled = Set((p["disabledMcpServers"] as? [String]) ?? [])
            return ((p["mcpServers"] as? [String: Any]) ?? [:]).compactMap { name, v in
                guard let v = v as? [String: Any] else { return nil }
                var r = rawFromJSON(name, v)
                if disabled.contains(name) { r.enabled = false }
                return r
            }.sorted { $0.name < $1.name }
        }
        return ((json["mcpServers"] as? [String: Any]) ?? [:]).compactMap { name, v in
            guard let v = v as? [String: Any] else { return nil }
            return rawFromJSON(name, v)
        }.sorted { $0.name < $1.name }
    }

    // MARK: Codex TOML

    static func codexTOML(_ text: String) -> [RawServer] {
        var byName: [String: RawServer] = [:]
        var order: [String] = []
        func merge(_ name: String, section: String? = nil, values: [String: TOMLValue]) {
            if byName[name] == nil { order.append(name) }
            var raw = byName[name] ?? RawServer(name: name)
            switch section {
            case nil:
                raw.command = values["command"]?.string ?? raw.command
                raw.args = values["args"]?.strings ?? raw.args
                raw.url = values["url"]?.string ?? raw.url
                if let enabled = values["enabled"]?.bool { raw.enabled = enabled }
                raw.envNames += values["env_vars"]?.strings ?? []
                if let bearer = values["bearer_token_env_var"]?.string { raw.headerVariables.append(bearer) }
                for (key, value) in values["env"]?.table ?? [:] { raw.env[key] = value.string ?? "" }
                for (key, value) in values["http_headers"]?.table ?? [:] { raw.headers[key] = value.string ?? "" }
                if let variables = values["env_http_headers"]?.table { raw.headerVariables += Array(variables.keys) }
            case "env":
                for (key, value) in values { raw.env[key] = value.string ?? "" }
            case "http_headers":
                for (key, value) in values { raw.headers[key] = value.string ?? "" }
            case "env_http_headers":
                raw.headerVariables += Array(values.keys)
            default:
                break
            }
            byName[name] = raw
        }

        for table in MiniTOML.parse(text, preservingKeys: true) where !table.isArrayItem {
            let path = table.sourceName.flatMap { MCPCodexConfig.keyPath($0) } ?? []
            guard path.isEmpty || path.first == "mcp_servers" else { continue }
            if path.count == 2 { merge(path[1], values: [:]) }
            for (rawKey, value) in table.sourceValues.sorted(by: { $0.key < $1.key }) {
                guard let key = MCPCodexConfig.keyPath(rawKey) else { continue }
                let full = path + key
                guard full.first == "mcp_servers" else { continue }
                switch full.count {
                case 1:
                    for (name, item) in (value.table ?? [:]).sorted(by: { $0.key < $1.key }) {
                        if let values = item.table { merge(name, values: values) }
                    }
                case 2:
                    if let values = value.table { merge(full[1], values: values) }
                case 3: merge(full[1], values: [full[2]: value])
                case 4: merge(full[1], section: full[2], values: [full[3]: value])
                default: break
                }
            }
        }
        return order.compactMap { byName[$0] }
    }

    // MARK: DSH YAML

    static func dshYAML(_ text: String) -> [RawServer] {
        guard let root = MiniYAML.parse(text)?.seq else { return [] }
        var out: [RawServer] = []
        func visit(_ entry: YAMLValue) {
            guard let m = entry.map else { return }
            for inserted in m["insert"]?.seq ?? [] { visit(inserted) }
            let name = m["name"]?.string ?? ""
            let disabled = ["true", "yes"].contains(m["disabled"]?.string?.lowercased() ?? "")
            if name.hasSuffix("dsh-mcp-client"), let c = m["config"]?.map {
                var r = dshRaw(c["serverName"]?.string ?? m["id"]?.string ?? "mcp", c)
                if disabled { r.enabled = false }
                out.append(r)
            }
            if name.hasSuffix("dsh-mcp-manager") || m["id"]?.string == "mcp" {
                for (server, value) in m["config"]?["servers"]?.map ?? [:] {
                    guard let c = value.map else { continue }
                    var r = dshRaw(server, c)
                    if disabled { r.enabled = false }
                    out.append(r)
                }
            }
        }
        root.forEach(visit)
        return out
    }

    static func dshRaw(_ name: String, _ c: [String: YAMLValue]) -> RawServer {
        var r = RawServer(name: name)
        r.command = c["command"]?.string
        r.args = c["args"]?.seq?.compactMap(\.string) ?? []
        for (k, v) in c["env"]?.map ?? [:] { r.env[k] = v.string ?? "" }
        r.url = c["url"]?.string
        for (k, v) in c["headers"]?.map ?? [:] { r.headers[k] = v.string ?? "" }
        r.type = c["transport"]?.string
        if let e = c["enabled"]?.string?.lowercased() { r.enabled = !["false", "no"].contains(e) }
        if let d = c["disabled"]?.string?.lowercased() { r.enabled = !["true", "yes"].contains(d) }
        return r
    }

    // MARK: Plugins

    static func plugins(_ adapter: HarnessAdapter) -> [MCPServer] {
        var out: [MCPServer] = []
        if adapter.id == "codex" {
            // Enabled plugins in config.toml → newest cached version's .mcp.json.
            guard let cache = adapter.mcpPluginFiles.first.map(Paths.expand),
                  let config = adapter.mcpFiles.first.map(Paths.expand),
                  let text = try? String(contentsOfFile: config, encoding: .utf8) else { return [] }
            for table in MiniTOML.parse(text) where table.name.hasPrefix("plugins.") && table.values["enabled"]?.bool == true {
                let id = String(table.name.dropFirst("plugins.".count))
                let parts = id.split(separator: "@").map(String.init)
                guard parts.count == 2 else { continue }
                let dir = (cache as NSString).appendingPathComponent("\(parts[1])/\(parts[0])")
                let versions = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                    .filter { !$0.hasPrefix(".") }
                    .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
                guard let latest = versions.last else { continue }
                let file = (dir as NSString).appendingPathComponent("\(latest)/.mcp.json")
                out += read(file, adapter: adapter, scope: .global, project: nil, plugin: parts[0])
            }
            return out
        }
        for pattern in adapter.mcpPluginFiles {
            for file in Paths.glob(Paths.expand(pattern)) {
                let plugin = ((file as NSString).deletingLastPathComponent as NSString).lastPathComponent
                out += read(file, adapter: adapter, scope: .global, project: nil, plugin: plugin)
            }
        }
        return out
    }
}

// MARK: - Overview rows

/// One MCP name across agents (the MCP page lists these).
public struct MCPGroup: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var servers: [MCPServer]

    public var harnessIDs: [String] {
        var seen: [String] = []
        for s in servers where !seen.contains(s.harnessID) { seen.append(s.harnessID) }
        return seen
    }
    public var enabledHarnessIDs: [String] {
        var seen: [String] = []
        for s in servers where s.enabled && !seen.contains(s.harnessID) { seen.append(s.harnessID) }
        return seen
    }
    public var isPluginOnly: Bool { servers.allSatisfy { $0.plugin != nil } }
    public var hasPlaintextSecret: Bool { servers.contains { !$0.plaintextSecrets.isEmpty } }
    public var floating: String? { servers.compactMap(\.floatingPackage).first }
    public var allOff: Bool { servers.allSatisfy { !$0.enabled } }
    /// The same agent has it set up more than once (e.g. global and project).
    public var duplicateHarnessIDs: [String] {
        Dictionary(grouping: servers, by: \.harnessID).filter { $0.value.count > 1 }.keys.sorted()
    }
    /// Agents run different setups under this one name.
    public var setupsDiffer: Bool { Set(servers.map(\.identity)).count > 1 }
}

public extension MCPInventory {
    static func groups(_ servers: [MCPServer]) -> [MCPGroup] {
        Dictionary(grouping: servers, by: { $0.name })
            .map { MCPGroup(name: $0.key, servers: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
