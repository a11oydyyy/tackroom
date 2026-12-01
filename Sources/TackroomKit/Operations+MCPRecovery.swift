import Foundation

extension Operations {
    func discardMCPPending(_ pending: Pending) throws {
        let planned = pending.plan.steps.enumerated().compactMap { index, step -> (Int, MCPChange)? in
            step.mcpChange.map { (index, $0) }
        }
        guard !planned.isEmpty, (0...pending.plan.steps.count).contains(pending.done) else {
            throw MCPWriteIssue.discardConflict
        }
        let changes = planned.prefix { $0.0 <= pending.done }.map(\.1)

        let dispositions = try changes.map(discardDisposition)
        for (change, disposition) in zip(changes, dispositions) {
            if let parked = disposition.parkedToRemove {
                let latest = try discardDisposition(change)
                guard latest.applied == disposition.applied,
                      latest.parkedToRemove == parked else { throw MCPWriteIssue.discardConflict }
                try mcp.removeParked(change.name, expected: parked)
            }
        }

        var applied: [MCPChange] = []
        for (change, disposition) in zip(changes, dispositions) {
            let current = try discardDisposition(change)
            guard current.applied == disposition.applied, current.parkedToRemove == nil else {
                throw MCPWriteIssue.discardConflict
            }
            if disposition.applied { applied.append(change) }
        }
        if !applied.isEmpty {
            let complete = applied.count == planned.count
            let targets = applied.map { $0.name + " · " + $0.agent.name }.joined(separator: L("、"))
            let title = complete ? pending.plan.title : L("已套用部分 MCP 變更 · \(targets)")
            let op: JournalOp
            if complete {
                op = pending.plan.op
            } else if case .mcpUndo(let original, let reviewed) = pending.plan.op {
                let transactions = Set(applied.map(\.transaction))
                op = .mcpUndo(of: original, changes: reviewed.filter { transactions.contains($0.transaction) })
            } else {
                op = .mcp(changes: applied)
            }
            try commit(title, op: op, actor: pending.plan.actor, paths: [], batch: pending.plan.batch, allowEmpty: true)
        }
        try FileManager.default.removeItem(at: pendingURL)
    }

    private func discardDisposition(_ change: MCPChange) throws -> (applied: Bool, parkedToRemove: MCPParked?) {
        guard MCPDraft.validName(change.name), change.file == change.agent.file(in: home).path else {
            throw MCPWriteIssue.discardConflict
        }
        let state: (active: MCPState?, parked: MCPState?)
        do {
            state = try mcp.states(change.agent, name: change.name, requireComparableCodexEntry: change.after == .missing)
        }
        catch { throw MCPWriteIssue.discardConflict }
        if let active = state.active, let parked = state.parked {
            let original = active == change.before && parked == change.after
            let applied = active == change.after && parked == change.before
            if original || applied {
                do { try mcp.verifyDefinition(change) } catch { throw MCPWriteIssue.discardConflict }
                return (applied, parked.parked)
            }
        } else {
            let current = state.active ?? state.parked ?? .missing
            if current == change.before { return (false, nil) }
            if current == change.after { return (true, nil) }
        }
        throw MCPWriteIssue.discardConflict
    }
}
