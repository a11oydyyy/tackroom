import Foundation

struct MCPEditor: Sendable {
    let home: URL
    let secrets: any SecretStore
    let claude: any ClaudeMCPCLI

    func config(_ agent: MCPWriteAgent) throws -> MCPConfigFile {
        try MCPConfigFile(url: agent.file(in: home), home: home)
    }

    func claudeEntry(_ name: String) throws -> [String: Any]? {
        guard let data = try config(.claude).data else { return nil }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MCPWriteIssue.io }
        guard let servers = root["mcpServers"] else { return nil }
        guard let map = servers as? [String: Any] else { throw MCPWriteIssue.io }
        guard let value = map[name] else { return nil }
        guard let object = value as? [String: Any] else { throw MCPWriteIssue.io }
        return object
    }

    func claudeState(_ object: [String: Any]) throws -> MCPState {
        let definition = try MCPDefinition(json: object)
        return .active(MCPFingerprint.hash(try MCPDefinition.jsonData(definition.maskedJSON(object, allValues: false))))
    }

    func codexState(_ entry: MCPCodexConfig.Entry) -> MCPState {
        codexState(entry, tables: MCPCodexConfig(entry.body).parsedTables())
    }

    private func codexState(_ entry: MCPCodexConfig.Entry, requireComparableEntry: Bool) throws -> MCPState {
        guard requireComparableEntry else { return codexState(entry) }
        let tables = try MCPCodexConfig(entry.body).comparableTables()
        return codexState(entry, tables: tables)
    }

    private func codexState(_ entry: MCPCodexConfig.Entry, tables: [TOMLTable]) -> MCPState {
        let shape = tables.dropFirst().enumerated().map { index, table in
            let nested = index != 0
            let path = MCPCodexConfig.keyPath(table.name) ?? []
            let literalTable = nested && path.count == 3 && ["env", "http_headers"].contains(path.last ?? "")
            return table.name + "\n" + table.values.keys.sorted().compactMap { key -> String? in
                if !nested && key == "enabled" { return nil }
                guard let value = table.values[key] else { return nil }
                let references = nested ? path.last == "env_http_headers" && path.count == 3
                    : ["bearer_token_env_var", "env_vars", "env_http_headers"].contains(key)
                return MiniTOML.quote(key) + "=" + maskedTOML(value, field: key, references: references, literalTable: literalTable)
            }.joined(separator: "\n")
        }.joined(separator: "\n")
        return .active(MCPFingerprint.hash(Data(shape.utf8)), enabled: entry.enabled)
    }

    private func maskedTOML(_ value: TOMLValue, field: String, references: Bool, literalTable: Bool) -> String {
        switch value {
        case .table(let fields):
            let literals = literalTable || ["env", "http_headers"].contains(field)
            return "{" + fields.keys.sorted().map { key in
                MiniTOML.quote(key) + ":" + maskedTOML(fields[key]!, field: key, references: references, literalTable: literals)
            }.joined(separator: ",") + "}"
        case .strings(let values):
            let safe = references ? values : Secrets.cleanArgs(values).0
            return "[" + safe.map(MiniTOML.quote).joined(separator: ",") + "]"
        case .string(let value):
            if references { return MiniTOML.quote(value) }
            if !literalTable && field == "url" { return MiniTOML.quote(Secrets.fingerprintURL(value)) }
            if Secrets.isSensitivePair(field, value) { return "•••" }
            if !literalTable && field == "command" {
                let words = Secrets.splitCommand(value)
                if !Secrets.cleanArgs(Array(words.dropFirst())).1.isEmpty { return "•••" }
            }
            return MiniTOML.quote(value)
        case .bool(let value): return String(value)
        case .number(let value): return String(value)
        }
    }

    func states(_ agent: MCPWriteAgent, name: String, requireComparableCodexEntry: Bool = false) throws -> (active: MCPState?, parked: MCPState?) {
        if agent == .codex {
            let entry = try MCPCodexConfig(config(agent).text).entry(name)
            return (try entry.map { try codexState($0, requireComparableEntry: requireComparableCodexEntry) }, nil)
        }
        let entry = try claudeEntry(name)
        let parked = try MCPParked.read(name, home: home)
        return (try entry.map(claudeState), parked.map(MCPState.off))
    }

    func state(_ agent: MCPWriteAgent, name: String) throws -> MCPState {
        let current = try states(agent, name: name)
        if let active = current.active, current.parked == nil { return active }
        if current.active == nil { return current.parked ?? .missing }
        throw MCPWriteIssue.changed
    }

    func existingName(_ agent: MCPWriteAgent, name: String) throws -> Bool {
        if agent == .codex { return try MCPCodexConfig(config(agent).text).entry(name) != nil }
        return try claudeEntry(name) != nil || MCPParked.read(name, home: home) != nil
    }

    func source(_ server: MCPServer, restoringEnv: Bool = false) throws -> MCPDefinition {
        guard server.scope == .global else { throw MCPWriteIssue.scope }
        guard server.plugin == nil else { throw MCPWriteIssue.plugin }
        guard let agent = MCPWriteAgent(rawValue: server.harnessID), server.file == agent.file(in: home).path else {
            throw MCPWriteIssue.scope
        }
        if agent == .codex {
            guard let entry = try MCPCodexConfig(config(agent).text).entry(server.name) else { throw MCPWriteIssue.changed }
            return try MCPDefinition(codex: entry.body, name: server.name)
        }
        if let object = try claudeEntry(server.name) { return try MCPDefinition(json: object) }
        guard let parked = try MCPParked.read(server.name, home: home) else { throw MCPWriteIssue.changed }
        let object = try restoringEnv ? restoredDefinition(parked) : parked.definition()
        return try MCPDefinition(json: object)
    }

    func verify(_ reference: MCPSecretReference, supplied: [String: MCPLaunch] = [:]) throws -> MCPLaunch {
        guard MCPLauncher.validID(reference.id) else { throw MCPWriteIssue.missingSecret }
        let launch = try supplied[reference.id] ?? secrets.get(reference.id)
        guard let launch, launch.isExecutable, launch.fingerprint == reference.fingerprint else { throw MCPWriteIssue.missingSecret }
        if launch.searchPath != nil {
            guard launch.command.hasPrefix("/"), try MCPLauncher.pin(launch, home: home) == launch else {
                throw MCPWriteIssue.launcher
            }
        }
        return launch
    }

    func check(_ change: MCPChange, replay: Bool, complete: Bool = false) throws {
        guard MCPDraft.validName(change.name), change.file == change.agent.file(in: home).path else {
            throw MCPWriteIssue.invalidName
        }
        let current: (active: MCPState?, parked: MCPState?)
        do {
            current = try states(change.agent, name: change.name, requireComparableCodexEntry: change.after == .missing)
        }
        catch {
            if change.undo { throw MCPWriteIssue.externalUndo }
            throw error
        }
        if let active = current.active, let parked = current.parked {
            if replay && !complete && ((change.before == active && change.after == parked) ||
                (change.before == parked && change.after == active)) {
                if change.agent == .claude && active == change.before { try checkClaudeWrite(change) }
                return
            }
        } else {
            let actual = current.active ?? current.parked ?? .missing
            if ((replay || complete) && actual == change.after) { return }
            if !complete && actual == change.before {
                if change.agent == .claude { try checkClaudeWrite(change) }
                return
            }
        }
        throw change.undo ? MCPWriteIssue.externalUndo : MCPWriteIssue.changed
    }

    private func checkClaudeWrite(_ change: MCPChange) throws {
        if (change.after.parked != nil || change.after == .missing), let entry = try claudeEntry(change.name) {
            try MCPDefinition(json: entry).checkClaudeRemoval()
        }
        try claude.checkWriteSupport()
    }

    private func restoredDefinition(_ parked: MCPParked, supplied: [String: MCPLaunch] = [:]) throws -> [String: Any] {
        var object = try parked.definition()
        if parked.restoreEnv {
            guard let reference = parked.reference else { throw MCPWriteIssue.changed }
            let launch = try verify(reference, supplied: supplied)
            let definition = try MCPDefinition(json: object)
            guard launch.searchPath == nil, (launch.originalCommand ?? launch.command) == definition.command, launch.args == definition.args,
                  Set(launch.env.keys) == Set(definition.env.keys) else { throw MCPWriteIssue.changed }
            object["env"] = launch.env
        } else if let reference = parked.reference {
            guard try MCPDefinition(json: object).launcherID(home: home) == reference.id else { throw MCPWriteIssue.changed }
        }
        guard try claudeState(object).fingerprint == parked.originalFingerprint else { throw MCPWriteIssue.changed }
        return object
    }

    func verifyDefinition(_ change: MCPChange, supplied: [String: MCPLaunch] = [:]) throws {
        if let parked = change.before.parked ?? change.after.parked {
            let restored = try restoredDefinition(parked, supplied: supplied)
            let active = change.before.parked == nil ? change.before : change.after
            guard active.fingerprint == parked.originalFingerprint else { throw MCPWriteIssue.changed }
            // The fingerprint omits plaintext. When both copies exist, compare the live values in memory.
            if parked.restoreEnv, let live = try claudeEntry(change.name),
               live["env"] as? [String: String] != restored["env"] as? [String: String] {
                throw change.undo ? MCPWriteIssue.externalUndo : MCPWriteIssue.changed
            }
        }
        if let reference = change.requiredReference {
            let launch = try verify(reference, supplied: supplied)
            if change.before == .missing { _ = try MCPLauncher.launchEnvironment(launch, inherited: [:]) }
        }
    }

    func apply(_ change: MCPChange, replay: Bool) throws {
        try check(change, replay: replay)
        try verifyDefinition(change)
        if replay, (try? state(change.agent, name: change.name)) == change.after { return }
        if change.agent == .codex {
            try applyCodex(change)
        } else {
            try applyClaude(change)
        }
        try check(change, replay: false, complete: true)
    }

    private func applyCodex(_ change: MCPChange) throws {
        let logical = change.agent.file(in: home)
        let file = try config(.codex)
        let codex = try MCPCodexConfig(file.text)
        let entry = try codex.entry(change.name)
        let current: MCPState
        do {
            current = try entry.map { try codexState($0, requireComparableEntry: change.after == .missing) } ?? .missing
        } catch {
            if change.undo { throw MCPWriteIssue.externalUndo }
            throw error
        }
        guard current == change.before else {
            throw change.undo ? MCPWriteIssue.externalUndo : MCPWriteIssue.changed
        }
        let replacement: String
        if let entry {
            if let enabled = change.after.enabled {
                replacement = try codex.toggling(entry, to: enabled)
            } else { replacement = codex.removing(entry) }
        } else if let insertion = change.insertion {
            replacement = codex.appending(String(decoding: insertion, as: UTF8.self))
        } else { throw MCPWriteIssue.io }
        let next = try MCPCodexConfig(replacement).entry(change.name).map(codexState) ?? .missing
        guard next == change.after else { throw MCPWriteIssue.unsafeCodex }
        try file.save(replacement, logical: logical, home: home)
    }

    private func applyClaude(_ change: MCPChange) throws {
        let name = change.name
        if let parked = change.after.parked {
            try MCPDefinition(json: parked.definition()).checkClaudeRemoval()
            if try MCPParked.read(name, home: home) == nil { try parked.write(name, home: home) }
            // Read the saved values before re-reading the live entry for removal.
            let savedEnv = try parked.restoreEnv ? restoredDefinition(parked)["env"] as? [String: String] : nil
            if let entry = try claudeEntry(name) {
                guard try claudeState(entry) == change.before else { throw MCPWriteIssue.changed }
                try MCPDefinition(json: entry).checkClaudeRemoval()
                if let savedEnv, entry["env"] as? [String: String] != savedEnv { throw MCPWriteIssue.changed }
                try claude.remove(name)
            }
        } else if change.after == .missing {
            guard let entry = try claudeEntry(name), try claudeState(entry) == change.before else {
                throw change.undo ? MCPWriteIssue.externalUndo : MCPWriteIssue.changed
            }
            try MCPDefinition(json: entry).checkClaudeRemoval()
            try claude.remove(name)
        } else {
            if try claudeEntry(name) == nil {
                let json: Data
                if let parked = change.before.parked {
                    json = try MCPDefinition.jsonData(restoredDefinition(parked))
                } else if let insertion = change.insertion { json = insertion }
                else { throw MCPWriteIssue.io }
                try claude.add(name, json: json)
            }
            if let parked = change.before.parked {
                guard let active = try claudeEntry(name), try claudeState(active) == change.after,
                      try MCPParked.read(name, home: home) == parked else { throw MCPWriteIssue.changed }
                try removeParked(name, expected: parked)
            }
        }
    }

    func removeParked(_ name: String, expected: MCPParked) throws {
        let logical = MCPParked.file(name, home: home)
        let file = try MCPConfigFile(url: logical, home: home)
        guard file.url.path == Paths.resolveAllowingMissing(logical.deletingLastPathComponent()).appendingPathComponent(logical.lastPathComponent).path,
              let data = file.data, try JSONDecoder().decode(MCPParked.self, from: data) == expected else {
            throw MCPWriteIssue.changed
        }
        try FileManager.default.removeItem(at: logical)
    }

    func diff(_ change: MCPChange) throws -> [PreviewLine] {
        func lines(_ string: String, _ kind: PreviewLine.Kind) -> [PreviewLine] {
            string.components(separatedBy: "\n").map { PreviewLine(kind: kind, text: $0) }
        }
        if let before = change.before.enabled, let after = change.after.enabled {
            var result = [PreviewLine(kind: .keep, text: "[mcp_servers.\(change.name)]")]
            if before != .absent { result += lines("enabled = \(before == .on ? "true" : "false")", .remove) }
            if after != .absent { result += lines("enabled = \(after == .on ? "true" : "false")", .add) }
            return result
        }
        let kind: PreviewLine.Kind = change.after == .missing || change.after.parked != nil ? .remove : .add
        if change.agent == .codex, let data = change.insertion {
            let definition = try MCPDefinition(codex: String(decoding: data, as: UTF8.self), name: change.name)
            return lines(definition.codexTOML(name: change.name, masked: true), kind)
        }
        guard let json = change.before.parked?.json ?? change.after.parked?.json ?? change.insertion,
              let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw MCPWriteIssue.io }
        let definition = try MCPDefinition(json: object)
        let masked = definition.maskedJSON(object, allValues: true)
        return lines(String(decoding: try MCPDefinition.jsonData([change.name: masked], pretty: true), as: UTF8.self), kind)
    }
}
