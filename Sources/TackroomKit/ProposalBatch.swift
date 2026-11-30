import Foundation

public extension ProposalQueue {
    /// Preflight the whole request before publishing its single queue file.
    @discardableResult
    func submitBatch(_ requests: [Proposal], operations: Operations = Operations()) throws -> [Proposal] {
        guard (2...20).contains(requests.count), let first = requests.first else {
            throw TackroomError.invalid(L("一批請求須包含 2 到 20 項。"))
        }
        return try withLock {
            let batch = UUID().uuidString.lowercased()
            let pending = self.pending
            var items: [Proposal] = []
            var outdated: Set<Proposal> = []
            for (index, request) in requests.enumerated() {
                do {
                    guard request.agent == first.agent else {
                        throw TackroomError.invalid(L("同一批請求須由同一個 agent 送出。"))
                    }
                    var item = try normalized(Proposal(agent: request.agent, kind: request.kind, reason: first.reason,
                                                       itemReason: request.itemReason ?? (request.reason == first.reason ? nil : request.reason)),
                                              operations: operations)
                    item.batch = batch
                    item.createdAt = first.createdAt
                    if let conflict = items.firstIndex(where: { item.conflicts(with: $0) }) {
                        throw TackroomError.conflict(L("與第 \(conflict + 1) 項重複或衝突。"))
                    }
                    for old in pending where item.conflicts(with: old) {
                        guard old.kind == item.kind else {
                            throw TackroomError.conflict(L("與待處理的提案 \(old.id) 重複或衝突。"))
                        }
                        if old.approvalToken != nil || old.basis == item.basis {
                            throw TackroomError.conflict(L("已有相同的待處理提案：\(old.id)"))
                        }
                        outdated.insert(old)
                    }
                    items.append(item)
                } catch {
                    throw TackroomError.invalid(L("第 \(index + 1) 項「\(request.summary)」：\(error.localizedDescription)"))
                }
            }
            try write(items, to: batchURL(batch))
            // A stale request can be replaced, as in single submission. Its cleanup
            // is separate from publishing the new batch and can be retried on refresh.
            for old in outdated { try? finish(old, .failed, note: Self.stale) }
            return items
        }
    }

    /// Only the app calls this with the plans the user chose on the review card.
    func approveBatch(_ requests: [Proposal], selected: [String: Plan], operations: Operations,
                      prepare: (Proposal) async -> Plan) async throws {
        guard !selected.isEmpty else { return }
        var globalInstalls: [String: Int] = [:]
        var installPaths: [String: Int] = [:]
        for (index, item) in requests.enumerated() {
            guard let op = selected[item.id]?.op else { continue }
            switch op {
            case .add, .installMany(_, nil):
                for name in op.skillNames {
                    globalInstalls[name] = index
                    installPaths[Operations.clashKey(operations.store.skillDir(name).path)] = index
                }
            default: break
            }
        }
        for (index, item) in requests.enumerated() {
            guard let plan = selected[item.id], case .adopt(let name, _, _) = plan.op else { continue }
            let other = globalInstalls[name] ?? plan.steps.lazy.compactMap { step -> Int? in
                guard case .createCopy(_, let path) = step else { return nil }
                return installPaths[Operations.clashKey(path)]
            }.first
            guard let other else { continue }
            let conflict = L("與第 \(other + 1) 項重複或衝突。")
            throw TackroomError.conflict(L("第 \(index + 1) 項「\(item.summary)」：\(conflict)"))
        }
        let ordered = try decideBatch(requests, selected: Set(selected.keys), rejection: L("使用者沒有選這一項"))
        for (index, item) in ordered.enumerated() {
            guard let reviewed = selected[item.id] else { continue }
            let plan = await prepare(item)
            guard plan.blocker == nil, plan.preview == reviewed.preview, plan.blocker == reviewed.blocker,
                  plan.op == reviewed.op, plan.approvalTargets == reviewed.approvalTargets,
                  plan.projectBinding == reviewed.projectBinding,
                  plan.installFingerprints == reviewed.installFingerprints else {
                throw TackroomError.conflict(L("第 \(index + 1) 項在預覽後有變化，請重新檢視。"))
            }
            do {
                try approve(item, plan: plan, operations: operations)
            } catch {
                throw TackroomError.conflict(L("第 \(index + 1) 項「\(item.summary)」：\(error.localizedDescription)"))
            }
        }
    }

    func rejectBatch(_ requests: [Proposal]) throws {
        _ = try decideBatch(requests, selected: [], rejection: L("使用者拒絕"))
    }
}

private extension Plan {
    var approvalTargets: [Step] {
        steps.filter {
            switch $0 {
            case .link, .unlinkMatching, .trash, .trashPath, .verifyEntry, .verifyProjectRoot,
                 .verifyRemovalFingerprint, .ensureFlatDocument: return true
            default: return false
            }
        }
    }
}

extension ProposalQueue {
    func batchURL(_ id: String) -> URL { dir.appendingPathComponent(id).appendingPathExtension("batch") }

    func readBatch(_ id: String) -> [Proposal] {
        guard UUID(uuidString: id) != nil,
              let data = try? Data(contentsOf: batchURL(id)),
              let items = try? decoder.decode([Proposal].self, from: data),
              items.allSatisfy({ $0.batch == id }) else { return [] }
        return items
    }

    /// Validate and save the unchecked decisions together before executing any plan.
    private func decideBatch(_ requests: [Proposal], selected: Set<String>, rejection: String) throws -> [Proposal] {
        try withLock {
            guard let batch = requests.first?.batch,
                  requests.allSatisfy({ $0.batch == batch }),
                  selected.isSubset(of: requests.map(\.id)) else { throw TackroomError.conflict(Self.stale) }
            var items = readBatch(batch)
            let pending = items.filter { $0.status == .pending }
            guard Set(pending.map(\.id)) == Set(requests.map(\.id)) else {
                throw TackroomError.conflict(Self.stale)
            }
            for request in requests { _ = try pendingForApproval(request) }
            for i in items.indices where items[i].status == .pending && !selected.contains(items[i].id) {
                items[i].status = .rejected
                items[i].decidedAt = Date()
                items[i].note = rejection
            }
            if selected.count != requests.count { try write(items, to: batchURL(batch)) }
            return items
        }
    }
}

private extension Proposal {
    func conflicts(with other: Proposal) -> Bool {
        if kind == other.kind { return true }
        switch (kind, other.kind) {
        case (.toggle(let a, let x, _), .toggle(let b, let y, _)):
            return a == b && x == y
        case (.tag(let a, let x, _), .tag(let b, let y, _)):
            return a == b && x == y
        case (.update(let a, _), .update(let b, _)), (.pin(let a, _), .pin(let b, _)),
             (.pin(let a, _), .update(let b, _)), (.update(let a, _), .pin(let b, _)):
            return a == b
        case (.install(let source, _, _, let a), .install(let otherSource, _, _, let b)):
            guard (a.map { Paths.realpath($0) ?? $0 }) == (b.map { Paths.realpath($0) ?? $0 }),
                  case .install(let x)? = basis, case .install(let y)? = other.basis else { return false }
            return !Set(x).isDisjoint(with: y) || (source == otherSource && (x.isEmpty || y.isEmpty))
        case (.install(_, _, _, nil), .adopt(let name, _)):
            return installs(name)
        case (.adopt(let name, _), .install(_, _, _, nil)):
            return other.installs(name)
        case (.projectRemove(let a, let x), .projectRemove(let b, let y)):
            return a == b && (Paths.realpath(x) ?? x) == (Paths.realpath(y) ?? y)
        case (.remove(let name, _), _):
            return other.globalTarget == name
        case (_, .remove(let name, _)):
            return globalTarget == name
        default:
            return false
        }
    }

    func installs(_ name: String) -> Bool {
        guard case .install(let names)? = basis else { return false }
        return names.contains(name)
    }

    var globalTarget: String? {
        switch kind {
        case .toggle(let name, _, _), .remove(let name, _), .adopt(let name, _),
             .update(let name, _), .pin(let name, _), .tag(let name, _, _):
            return name
        default: return nil
        }
    }
}

extension Operations {
    func planBatchTag(_ proposal: Proposal, name: String, tag: String, on: Bool) -> Plan {
        do {
            guard case .tag(let before, let exists) = try proposalBasis(proposal),
                  case .tag(let submitted, _)? = proposal.basis,
                  submitted.contains(tag) == before.contains(tag) else {
                throw TackroomError.conflict(ProposalQueue.stale)
            }
            let change = ProposalTagEdit(name: name, tag: tag, before: before,
                                         after: on ? before + [tag] : before.filter { $0 != tag },
                                         createsTag: !exists, removesTag: false)
            var lines = [PreviewLine(kind: on ? .add : .remove, text: proposal.summary)]
            if change.createsTag { lines.insert(PreviewLine(kind: .add, text: L("新建標籤「\(tag)」")), at: 0) }
            return Plan(title: proposal.summary, op: .proposalTag(change), actor: actor, preview: lines,
                        steps: [.editProposalTag(change), .commit(proposal.summary)], blocker: nil)
        } catch {
            return Plan(title: proposal.summary, op: .setting(name: name), actor: actor, preview: [], steps: [],
                        blocker: error.localizedDescription)
        }
    }
}
