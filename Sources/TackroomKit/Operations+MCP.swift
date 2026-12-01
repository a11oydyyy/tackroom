import Foundation

extension Operations {
    public func mcpBlocker(agent: MCPWriteAgent, name: String, draft: MCPDraft? = nil, source: MCPServer? = nil,
                           switching: MCPServer? = nil) -> String? {
        do {
            if let switching {
                try validateMCPAgent(agent, name: name, existing: switching)
                if agent == .claude, let current = try mcp.claudeEntry(name) {
                    let definition = try MCPDefinition(json: current)
                    try definition.checkClaudeRemoval()
                    if definition.unsupported { throw MCPWriteIssue.unsupported }
                    if definition.hasSecretHTTP { throw MCPWriteIssue.secretHTTP }
                    if definition.hasSecretArguments { throw MCPWriteIssue.secretArgument }
                }
                _ = try mcp.state(agent, name: name)
            } else {
                if let source, source.plugin != nil { throw MCPWriteIssue.plugin }
                try validateMCPAgent(agent, name: name)
                if let definition = try draft?.definition ?? source.map({ try mcp.source($0) }) {
                    if let problem = definition.copyProblem(to: agent) { throw problem }
                    if !definition.secretEnv.isEmpty, let command = definition.command {
                        _ = try MCPLauncher.pinKeyed(MCPLaunch(command: command, args: definition.args, env: definition.launchEnv), home: home)
                    }
                }
            }
            return nil
        } catch { return mcpMessage(error) }
    }

    private func validateMCPAgent(_ agent: MCPWriteAgent, name: String, existing: MCPServer? = nil) throws {
        guard MCPDraft.validName(name) else { throw MCPWriteIssue.invalidName }
        if let existing {
            guard existing.plugin == nil else { throw MCPWriteIssue.plugin }
            guard existing.scope == .global, existing.harnessID == agent.rawValue, existing.file == agent.file(in: home).path else {
                throw MCPWriteIssue.scope
            }
        } else {
            guard try !mcp.existingName(agent, name: name) else { throw MCPWriteIssue.exists }
            if let adapter = adapters.first(where: { $0.id == agent.rawValue }),
               MCPInventory.plugins(adapter).contains(where: { $0.name == name }) { throw MCPWriteIssue.exists }
        }
        if agent == .claude { try mcp.claude.checkWriteSupport() }
    }

    public func planMCP(name: String, wishes: [MCPWriteAgent: MCPWish], servers: [MCPServer] = [], draft: MCPDraft? = nil) -> MCPReview {
        let targets = MCPWriteAgent.allCases.compactMap { agent in wishes[agent].map { (agent, $0) } }
        let names = targets.map { $0.0.name }.joined(separator: L("、"))
        let title: String
        if targets.allSatisfy({ $0.1 == .add }) { title = L("將 \(name) 加入 \(names)") }
        else if targets.count == 1 && targets.first?.1 == .on { title = L("在 \(names) 開啟 MCP \(name)") }
        else if targets.count == 1 && targets.first?.1 == .off { title = L("在 \(names) 關閉 MCP \(name)") }
        else { title = L("更新 \(names) 的 MCP \(name)") }

        guard MCPDraft.validName(name) else { return blockedMCP(L("預覽 MCP 變更"), MCPWriteIssue.invalidName) }
        do {
            guard !targets.isEmpty else { throw MCPWriteIssue.invalidSnippet }
            var launches: [String: MCPLaunch] = [:]
            var changes: [MCPChange] = []
            let portable = servers.first {
                $0.scope == .global && $0.plugin == nil && MCPWriteAgent(rawValue: $0.harnessID)?.file(in: home).path == $0.file
            }
            var addition: (MCPDefinition, MCPSecretReference?)?
            for (agent, wish) in targets {
                let file = agent.file(in: home).path
                if wish == .add {
                    try validateMCPAgent(agent, name: name)
                    if addition == nil {
                        guard let definition = try draft?.definition ?? portable.map({ try mcp.source($0, restoringEnv: true) }) else {
                            throw servers.contains(where: { $0.plugin != nil }) ? MCPWriteIssue.plugin : MCPWriteIssue.scope
                        }
                        addition = try prepareAddition(definition, targets: targets.filter { $0.1 == .add }.map(\.0), launches: &launches)
                    }
                    guard let (sharedDefinition, reference) = addition else { throw MCPWriteIssue.invalidSnippet }
                    let definition = sharedDefinition.converted(to: agent)
                    let data: Data
                    let after: MCPState
                    if agent == .claude {
                        let object = definition.claudeJSON
                        data = try MCPDefinition.jsonData(object)
                        after = try mcp.claudeState(object)
                    } else {
                        let block = definition.codexTOML(name: name)
                        guard let entry = try MCPCodexConfig(block).entry(name) else { throw MCPWriteIssue.unsafeCodex }
                        data = Data(block.utf8)
                        after = mcp.codexState(entry)
                    }
                    changes.append(MCPChange(transaction: UUID(), agent: agent, file: file, name: name, before: .missing,
                                             after: after, insertion: data, reference: reference))
                } else {
                    if let server = servers.first(where: { $0.harnessID == agent.rawValue && $0.scope == .global && $0.plugin == nil }) {
                        try validateMCPAgent(agent, name: name, existing: server)
                    } else { throw MCPWriteIssue.scope }
                    let before = try mcp.state(agent, name: name)
                    let after: MCPState
                    if agent == .codex, let enabled = before.enabled {
                        if wish == .on && enabled == .off && codexWasImplicit(name, state: before) {
                            after = MCPState(fingerprint: before.fingerprint, enabled: .absent)
                        } else if wish == .off {
                            after = MCPState(fingerprint: before.fingerprint, enabled: .off)
                        } else if enabled != .off { after = before }
                        else { after = MCPState(fingerprint: before.fingerprint, enabled: .on) }
                    } else if let parked = before.parked {
                        after = wish == .on ? .active(parked.originalFingerprint) : before
                    } else if agent == .claude, let fingerprint = before.fingerprint, let object = try mcp.claudeEntry(name) {
                        after = wish == .off ? .off(try park(object, fingerprint: fingerprint, launches: &launches)) : before
                    } else { throw MCPWriteIssue.changed }
                    if after != before {
                        changes.append(MCPChange(transaction: UUID(), agent: agent, file: file, name: name, before: before,
                                                 after: after, insertion: nil, reference: nil))
                    }
                }
            }
            guard !changes.isEmpty else { throw MCPWriteIssue.changed }
            return MCPReview(plan: try makeMCPPlan(title, op: .mcp(changes: changes), changes: changes, launches: launches), launches: launches)
        } catch { return blockedMCP(title, error) }
    }

    private func prepareAddition(_ definition: MCPDefinition, targets: [MCPWriteAgent],
                                 launches: inout [String: MCPLaunch]) throws -> (MCPDefinition, MCPSecretReference?) {
        for target in targets {
            if let problem = definition.copyProblem(to: target) { throw problem }
        }
        if let id = definition.launcherID(home: home) {
            guard let launch = try mcp.secrets.get(id) else { throw MCPWriteIssue.missingSecret }
            _ = try MCPLauncher.launchEnvironment(launch, inherited: [:])
            return (definition, MCPSecretReference(id: id, launch: launch, keys: Array(launch.env.keys)))
        }
        guard !definition.secretEnv.isEmpty, let command = definition.command else { return (definition, nil) }
        let launch = try MCPLauncher.pinKeyed(MCPLaunch(command: command, args: definition.args, env: definition.launchEnv), home: home)
        guard FileManager.default.isExecutableFile(atPath: MCPLauncher.url(home: home).path) else { throw MCPWriteIssue.launcher }
        let id = UUID().uuidString.lowercased()
        launches[id] = launch
        return (.launcher(id, home: home), MCPSecretReference(id: id, launch: launch, keys: Array(definition.secretEnv)))
    }

    private func park(_ object: [String: Any], fingerprint: String, launches: inout [String: MCPLaunch]) throws -> MCPParked {
        let definition = try MCPDefinition(json: object)
        try definition.checkClaudeRemoval()
        if definition.unsupported { throw MCPWriteIssue.unsupported }
        if definition.hasSecretHTTP { throw MCPWriteIssue.secretHTTP }
        if definition.hasSecretArguments { throw MCPWriteIssue.secretArgument }
        if let id = definition.launcherID(home: home) {
            guard let launch = try mcp.secrets.get(id) else { throw MCPWriteIssue.missingSecret }
            return try MCPParked(json: MCPDefinition.jsonData(object), originalFingerprint: fingerprint,
                                 reference: MCPSecretReference(id: id, launch: launch, keys: Array(launch.env.keys)), restoreEnv: false)
        }
        guard !definition.secretEnv.isEmpty, let command = definition.command else {
            return try MCPParked(json: MCPDefinition.jsonData(object), originalFingerprint: fingerprint, reference: nil, restoreEnv: false)
        }
        let id = UUID().uuidString.lowercased()
        let pinned = try MCPLauncher.pin(MCPLaunch(command: command, args: definition.args, env: definition.env), home: home)
        let launch = MCPLaunch(command: pinned.command, args: pinned.args, env: pinned.env, searchPath: nil, originalCommand: command)
        launches[id] = launch
        return try MCPParked(json: MCPDefinition.jsonData(definition.maskedJSON(object, allValues: true)),
                             originalFingerprint: fingerprint,
                             reference: MCPSecretReference(id: id, launch: launch, keys: Array(definition.secretEnv)), restoreEnv: true)
    }

    private func codexWasImplicit(_ name: String, state: MCPState) -> Bool {
        for item in Activity.load(store: store, limit: Int(Int32.max)) where !item.undone {
            guard case .mcp(let changes) = item.op,
                  let change = changes.first(where: { $0.agent == .codex && $0.name == name }) else { continue }
            return change.after == state && change.before.enabled == .absent
        }
        return false
    }

    func planMCPUndo(_ entry: ActivityEntry, changes: [MCPChange]) -> Plan {
        let title = L("恢復：\(entry.title)")
        do {
            let previouslyUndone = changes.count > 1 ? try Activity.mcpUndoTransactions(of: entry.id, store: store) : []
            var undoable: [MCPChange] = []
            var warnings: [PreviewLine] = []
            for original in changes.reversed() where !previouslyUndone.contains(original.transaction) {
                let change = original.reversed
                if change.agent == .claude, change.after == .missing, let insertion = change.insertion,
                   let object = try JSONSerialization.jsonObject(with: insertion) as? [String: Any],
                   try MCPDefinition(json: object).transport != .stdio {
                    warnings.append(PreviewLine(kind: .warning, text: L("Claude Code 的 \(change.name) 保持不變，請在 Claude Code 中移除。")))
                } else {
                    try mcp.check(change, replay: false)
                    try mcp.verifyDefinition(change)
                    undoable.append(original)
                }
            }
            guard !undoable.isEmpty else {
                throw warnings.isEmpty ? MCPWriteIssue.externalUndo : MCPWriteIssue.remoteClaude
            }
            if undoable.count == changes.count {
                return try makeMCPPlan(title, op: .undo(of: entry.id), changes: undoable.map(\.reversed))
            }
            let targets = undoable.map { $0.name + " · " + $0.agent.name }.joined(separator: L("、"))
            var plan = try makeMCPPlan(L("恢復：\(targets)"), op: .mcpUndo(of: entry.id, changes: undoable),
                                       changes: undoable.map(\.reversed))
            plan.preview += warnings
            return plan
        } catch { return blockedMCP(title, error, op: .undo(of: entry.id)).plan }
    }

    private func makeMCPPlan(_ title: String, op: JournalOp, changes: [MCPChange], launches: [String: MCPLaunch] = [:]) throws -> Plan {
        var files: [MCPFilePreview] = []
        for change in changes {
            let lines = try mcp.diff(change)
            if let index = files.firstIndex(where: { $0.file == change.file }) { files[index].lines += lines }
            else { files.append(MCPFilePreview(file: change.file, agent: change.agent, lines: lines)) }
        }
        let references = changes.compactMap(\.requiredReference)
        var steps = references.isEmpty ? [] : [Step.verifyMCPSecrets(references)]
        steps += changes.map(Step.applyMCP)
        steps.append(.commit(title))
        var plan = Plan(title: title, op: op, actor: actor, preview: files.flatMap(\.lines), steps: steps, blocker: nil)
        plan.mcpFiles = files
        plan.mcpKeyNames = Array(Set(references.flatMap(\.keys))).sorted()
        var previewLaunches = launches
        for change in changes where change.before == .missing {
            if let reference = change.requiredReference, previewLaunches[reference.id] == nil {
                let launch = try mcp.verify(reference)
                _ = try MCPLauncher.launchEnvironment(launch, inherited: [:])
                previewLaunches[reference.id] = launch
            }
        }
        let reviewed = previewLaunches.values.map(MCPKeychainPreview.init).sorted {
            ($0.command, $0.args.joined(separator: "\n"), $0.names.joined(separator: "\n"))
                < ($1.command, $1.args.joined(separator: "\n"), $1.names.joined(separator: "\n"))
        }
        if !reviewed.isEmpty { plan.mcpKeychainPreviews = reviewed }
        plan.recordEmptyCommit = true
        return plan
    }

    private func blockedMCP(_ title: String, _ error: Error, op: JournalOp = .mcp(changes: [])) -> MCPReview {
        var plan = Plan(title: title, op: op, actor: actor, preview: [], steps: [], blocker: mcpMessage(error))
        plan.mcpFiles = []
        return MCPReview(plan: plan, launches: [:])
    }
}

func mcpMessage(_ error: Error) -> String {
    (error as? MCPWriteIssue)?.localizedDescription ?? MCPWriteIssue.io.localizedDescription
}
