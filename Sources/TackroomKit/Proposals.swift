import Foundation

/// Something an agent asked for. Agents can only ask; the user approves in the app.
public struct Proposal: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: Codable, Sendable, Hashable {
        /// Install from `owner/repo`, a GitHub URL or a local folder.
        case install(source: String, skills: [String], agents: [String], projectPath: String?)
        case toggle(name: String, agent: String, on: Bool)
        case remove(name: String, explicitlyGlobal: Bool? = true)
        case projectRemove(name: String, path: String)
        case adopt(name: String, explicitlyGlobal: Bool? = true)
        case update(name: String, version: String)
        case pin(name: String, pinned: Bool)
        case tag(name: String, tag: String, on: Bool)
    }

    public enum Status: String, Codable, Sendable {
        case pending, approved, rejected, failed
    }

    enum Basis: Hashable, Codable, Sendable {
        case managed(LockEntry)
        case adopt([String: String])
        case install([String])
        case update(LockEntry, String)
        case tag([String], exists: Bool)
    }
    var basis: Basis?
    public internal(set) var approvalToken: UUID?
    public var id: String
    public var createdAt: Date
    /// Who asked, e.g. `codex`.
    public var agent: String
    public var kind: Kind
    /// The agent's own words: why it wants this.
    public var reason: String
    public internal(set) var batch: String?
    public internal(set) var itemReason: String?
    public var status: Status
    public var decidedAt: Date?
    public var note: String?

    public init(agent: String, kind: Kind, reason: String, itemReason: String? = nil) {
        self.id = UUID().uuidString.lowercased()
        self.createdAt = Date()
        self.agent = agent
        self.kind = kind
        self.reason = reason
        self.itemReason = itemReason
        self.status = .pending
    }

    public static func tagName(_ raw: String) throws -> String {
        let tag = raw.trimmingCharacters(in: .whitespaces)
        guard (1...40).contains(tag.count), raw.rangeOfCharacter(from: .newlines) == nil, !raw.utf8.contains(0) else {
            throw TackroomError.invalid(L("標籤須為 1 到 40 個字元，且不能換行。"))
        }
        return tag
    }

    /// One plain sentence.
    public var summary: String {
        switch kind {
        case .install(let source, let skills, let agents, let project):
            let from = source.hasPrefix("/") ? Paths.abbreviate(source) : source
            let what = skills.isEmpty ? from : skills.joined(separator: L("、")) + L("（\(from)）")
            let to = project.map { L("專案 \(Paths.abbreviate($0))") } ?? L("全域")
            return L("安裝 \(what) 到\(to)，給 \(agents.joined(separator: L("、")))")
        case .toggle(let name, let agent, let on):
            return on ? L("對 \(agent) 開啟 \(name)") : L("對 \(agent) 關閉 \(name)")
        case .projectRemove(let name, let path):
            return L("從專案 \(Paths.abbreviate(path)) 移除 \(name)")
        case .remove(let name, _):
            return L("移除 \(name)")
        case .adopt(let name, _):
            return L("將 \(name) 納入 Tackroom 管理")
        case .update(let name, _):
            return L("套用 \(name) 的上游更新")
        case .pin(let name, let pinned):
            return pinned ? L("固定 \(name) 目前的版本") : L("取消固定 \(name) 目前的版本")
        case .tag(let name, let tag, let on):
            return on ? L("為 \(name) 加上標籤「\(tag)」") : L("從 \(name) 移除標籤「\(tag)」")
        }
    }
}

/// Proposals live as small JSON files next to the store (not in its history).
public struct ProposalQueue: Sendable {
    public var dir: URL

    public init(dir: URL = Paths.home.appendingPathComponent(".tackroom/proposals", isDirectory: true)) {
        self.dir = dir
    }

    func url(_ id: String) -> URL { dir.appendingPathComponent("\(id).json") }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileLock.withDirectory(at: dir, body)
    }

    @discardableResult
    public func submit(_ request: Proposal, operations: Operations = Operations()) throws -> Proposal {
        try withLock {
            var proposal = try normalized(request, operations: operations)
            proposal.batch = nil
            for old in pending where old.kind == proposal.kind {
                if old.approvalToken != nil || old.basis == proposal.basis {
                    throw TackroomError.conflict(L("已有相同的待處理提案：\(old.id)"))
                }
                try finish(old, .failed, note: Self.stale)
            }
            try save(proposal)
            return proposal
        }
    }

    func normalized(_ request: Proposal, operations: Operations) throws -> Proposal {
        var proposal = request
        if case .tag(let name, let tag, let on) = proposal.kind {
            proposal.kind = .tag(name: name, tag: try Proposal.tagName(tag), on: on)
        }
        proposal.basis = try operations.proposalBasis(proposal, submitting: true)
        // An empty version at the CLI boundary means use the current candidate.
        if case .update(let name, _) = proposal.kind, case .update(_, let version)? = proposal.basis {
            proposal.kind = .update(name: name, version: version)
        }
        return proposal
    }

    static var stale: String { L("提案的對象或狀態已變更，請重新送出。") }

    public func refreshed(operations: Operations = Operations()) throws -> [Proposal] {
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try withLock {
            var updates: UpdateCheckResult?
            for p in pending {
                if let token = p.approvalToken {
                    if case .tag = p.kind, p.batch == nil {
                        try finishTagApproval(p, token: token, book: operations.readTagBook())
                        continue
                    }
                    if operations.pendingPlan()?.approvalToken == token { continue }
                    let marker = operations.completionURL(token)
                    if FileManager.default.fileExists(atPath: marker.path) {
                        try finish(p, .approved, note: nil)
                        try? FileManager.default.removeItem(at: marker)
                    } else {
                        try finish(p, .failed, note: Self.stale)
                    }
                    continue
                }
                // A batch keeps blocked items in its review card.
                guard p.batch == nil else { continue }
                if case .update = p.kind, updates == nil {
                    updates = UpdateChecker(store: operations.store, home: operations.home).run(fetch: false)
                }
                do {
                    try operations.validateProposalBasis(p, updates: updates)
                    if p.note != nil { try setPendingNote(p, nil) }
                } catch let error as UpdateVerificationUnavailable {
                    try setPendingNote(p, error.localizedDescription)
                } catch { try finish(p, .failed, note: error.localizedDescription) }
            }
            return all()
        }
    }

    /// Only the app calls this after the user approves the displayed plan.
    public func approve(_ proposal: Proposal, plan: Plan, operations: Operations) throws {
        if case .tag = proposal.kind, proposal.batch == nil { throw TackroomError.conflict(Self.stale) }
        try withLock {
            var current = try pendingForApproval(proposal)
            let token = UUID()
            var approved = plan
            approved.approvalToken = token
            approved.batch = current.batch
            do {
                switch current.kind {
                case .tag:
                    try operations.execute(approved) {
                        let expected = operations.plan(for: current, groups: [])
                        guard expected.blocker == nil, approved.steps == expected.steps, approved.op == expected.op else {
                            throw TackroomError.conflict(Self.stale)
                        }
                        try startApproval(&current, token: token)
                    }
                case .pin:
                    let expected = operations.plan(for: current, groups: [])
                    guard expected.blocker == nil, approved.steps == expected.steps, approved.op == expected.op else {
                        throw TackroomError.invalid(Operations.proposalAlreadySet)
                    }
                    try operations.execute(approved) {
                        try operations.validateProposalBasis(current)
                        try startApproval(&current, token: token)
                    }
                case .update(let name, let version):
                    try operations.validateProposalBasis(current)
                    guard approved.steps.contains(where: { step in
                        if case .publishUpdate(_, let target, _, let reviewed) = step {
                            return target == operations.store.skillDir(name).path && reviewed == version
                        }
                        return false
                    }) else { throw TackroomError.conflict(Self.stale) }
                    try startApproval(&current, token: token)
                    try operations.execute(approved)
                default:
                    try operations.execute(approved) {
                        try operations.validateProposalBasis(current)
                        try startApproval(&current, token: token)
                    }
                }
            } catch let error as UpdateVerificationUnavailable {
                try setPendingNote(current, error.localizedDescription)
                throw error
            } catch {
                if operations.pendingPlan()?.approvalToken != token {
                    if current.approvalToken == token, case .update(_, let version) = current.kind,
                       let source = approved.steps.lazy.compactMap({ step -> String? in
                           if case .verifyUpdateSource(let path, let hash) = step, hash == version { return path }
                           return nil
                       }).first,
                       (try? Scanner.removalFingerprint(at: source)) != version {
                        let retry = UpdateVerificationUnavailable()
                        current.approvalToken = nil
                        try setPendingNote(current, retry.localizedDescription)
                        throw retry
                    }
                    try finish(current, .failed, note: error.localizedDescription)
                }
                throw error
            }
            try finish(current, .approved, note: nil)
            try? FileManager.default.removeItem(at: operations.completionURL(token))
        }
    }

    /// Tags are edited outside the store's history, after the user approves the preview.
    @discardableResult
    public func approveTag(_ proposal: Proposal, operations: Operations) throws -> TagBook {
        try withLock {
            var book = operations.readTagBook()
            var current = try pendingForApproval(proposal)
            guard current.batch == nil, case .tag(let name, let tag, let on) = current.kind else { throw TackroomError.conflict(Self.stale) }
            let token = UUID()
            do {
                try book.set(tag, on: on, for: [name], approval: token) { latest in
                    // Settle any interrupted tag approval before overwriting its receipt.
                    for prior in pending {
                        if case .tag = prior.kind, prior.batch == nil, let priorToken = prior.approvalToken {
                            try finishTagApproval(prior, token: priorToken, book: latest)
                        }
                    }
                    guard let expected = current.basis,
                          try operations.proposalBasis(current, tagBook: latest) == expected else {
                        throw TackroomError.conflict(Self.stale)
                    }
                    try startApproval(&current, token: token)
                }
            } catch {
                try finish(current, .failed, note: error.localizedDescription)
                throw error
            }
            try finish(current, .approved, note: nil)
            return book
        }
    }

    public func noteRetry(_ proposal: Proposal, reason: String) throws {
        try withLock { try setPendingNote(pendingForApproval(proposal), reason) }
    }

    private func setPendingNote(_ proposal: Proposal, _ note: String?) throws {
        guard proposal.note != note else { return }
        var updated = proposal
        updated.note = note
        try save(updated)
    }

    private func startApproval(_ current: inout Proposal, token: UUID) throws {
        current.approvalToken = token
        current.note = L("已核准，正在執行。若作業中斷，請在 App 處理未完成的操作。")
        try save(current)
    }

    private func finishTagApproval(_ proposal: Proposal, token: UUID, book: TagBook) throws {
        let saved = book.lastApproval == token
        try finish(proposal, saved ? .approved : .failed, note: saved ? nil : Self.stale)
    }

    func pendingForApproval(_ proposal: Proposal) throws -> Proposal {
        guard let current = get(proposal.id), current.status == .pending, current.approvalToken == nil,
              current.kind == proposal.kind, current.basis == proposal.basis, current.batch == proposal.batch else {
            throw TackroomError.conflict(Self.stale)
        }
        return current
    }

    func write<T: Encodable>(_ item: T, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(item).write(to: file, options: .atomic)
    }

    private func save(_ proposal: Proposal) throws {
        guard let batch = proposal.batch else { return try write(proposal, to: url(proposal.id)) }
        var items = readBatch(batch)
        guard let index = items.firstIndex(where: { $0.id == proposal.id }) else {
            throw TackroomError.conflict(Self.stale)
        }
        items[index] = proposal
        try write(items, to: batchURL(batch))
    }

    var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func all() -> [Proposal] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let decoder = decoder
        return files.flatMap { file -> [Proposal] in
            let id = file.deletingPathExtension().lastPathComponent
            switch file.pathExtension {
            case "batch": return readBatch(id)
            case "json":
                guard let p = try? decoder.decode(Proposal.self, from: Data(contentsOf: file)),
                      p.id == id, p.batch == nil else { return [] }
                return [p]
            default: return []
            }
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    public var pending: [Proposal] { all().filter { $0.status == .pending } }

    public func get(_ id: String) -> Proposal? { all().first { $0.id == id } }

    public func decide(_ id: String, _ status: Proposal.Status, note: String? = nil) throws {
        try withLock {
            guard let p = get(id), p.status == .pending, p.approvalToken == nil else { throw TackroomError.conflict(Self.stale) }
            try finish(p, status, note: note)
        }
    }

    func finish(_ proposal: Proposal, _ status: Proposal.Status, note: String?) throws {
        var p = proposal
        p.status = status
        p.decidedAt = Date()
        p.note = note
        try save(p)
    }
}

public extension Operations {
    /// Turns a proposal into a plan, recorded as done by the agent that asked.
    /// Install proposals that need a download are prepared by the caller,
    /// which passes the found skills in.
    func plan(for proposal: Proposal, groups: [SkillGroup], found: [FoundSkill] = [],
              source: String = "", commit: String? = nil, project: Project? = nil) -> Plan {
        var ops = self
        ops.actor = "cli:" + proposal.agent
        if proposal.batch != nil {
            do {
                switch proposal.kind {
                case .install, .tag, .update: break
                default: try validateProposalBasis(proposal)
                }
            }
            catch {
                return Plan(title: proposal.summary, op: .setting(name: ""), actor: ops.actor, preview: [], steps: [],
                            blocker: error.localizedDescription)
            }
        }
        var plan: Plan
        switch proposal.kind {
        case .toggle(let name, let agent, let on):
            plan = ops.planToggle(name, harness: agent, on: on)
            if plan.blocker == nil && !plan.steps.contains(where: { step in
                switch step {
                case .link, .unlinkMatching: return true
                case .patchLock(let base, let next, _):
                    return base.skills[name] != next.skills[name]
                default: return false
                }
            }) { plan.blocker = L("已是要求的狀態，沒有需要套用的變更。") }
        case .remove(let name, true):
            plan = ops.planRemove(name)
        case .projectRemove(let name, let path):
            guard let project, let requested = Paths.realpath(path),
                  Paths.realpath(project.path) == requested else {
                return Plan(title: proposal.summary, op: .setting(name: name), actor: ops.actor, preview: [], steps: [],
                            blocker: L("找不到這個已登記的專案，請確認專案路徑再送出移除請求。"))
            }
            plan = project.withAccess { resolved, access in
                var target = project
                target.path = resolved
                guard access == .ok else {
                    return Plan(title: proposal.summary, op: .projectRemove(name: name, project: target), actor: ops.actor,
                                preview: [], steps: [], blocker: L("無法讀取要移除 skill 的專案。"))
                }
                return ops.planProjectRemove(name, project: target)
            }
        case .remove(let name, _):
            // 舊 CLI 沒有保存 --project，核准時已無法判斷原先要求的範圍。
            return Plan(title: proposal.summary, op: .setting(name: name), actor: ops.actor, preview: [], steps: [],
                        blocker: L("這筆舊版移除請求沒有記錄作用範圍，請用新版命令列重新送出。"))
        case .adopt(let name, let scope):
            guard scope == true, project == nil else {
                return Plan(title: proposal.summary, op: .setting(name: name), actor: ops.actor, preview: [], steps: [],
                            blocker: L("這筆收編請求沒有明確指定全域，請用新版命令列重新送出。"))
            }
            if let group = groups.first(where: { $0.name == name }) {
                plan = ops.planAdopt(group)
            } else {
                plan = Plan(title: proposal.summary, op: .adopt(name: name, originals: []), actor: ops.actor,
                            preview: [], steps: [], blocker: L("找不到「\(name)」。"))
            }
        case .update(let name, let version):
            do {
                let (record, candidate) = try ops.proposalUpdate(name: name, version: version)
                if proposal.batch != nil, proposal.basis != .update(record, candidate.newHash) {
                    throw TackroomError.conflict(ProposalQueue.stale)
                }
                plan = ops.planApplyUpdate(candidate, listFiles: true)
                if plan.blocker == nil {
                    let risks = candidate.authorRisks.filter { $0.severity >= .medium }
                    var warnings = risks.prefix(5).map { PreviewLine(kind: .warning, text: $0.text) }
                    if risks.count > 5 {
                        warnings.append(PreviewLine(kind: .warning, text: L("還有 \(risks.count - 5) 項")))
                    }
                    plan.preview.insert(contentsOf: warnings, at: 0)
                } else if (try? Scanner.removalFingerprint(at: candidate.newPath)) != version {
                    throw UpdateVerificationUnavailable()
                }
            } catch {
                plan = Plan(title: proposal.summary, op: .update(name: name), actor: ops.actor, preview: [], steps: [],
                            blocker: error.localizedDescription)
                if error is UpdateVerificationUnavailable { plan.retryableBlocker = true }
            }
        case .pin(let name, let pinned):
            guard case .managed(let record)? = proposal.basis else {
                return Plan(title: proposal.summary, op: .setting(name: name), actor: ops.actor,
                            preview: [], steps: [], blocker: ProposalQueue.stale)
            }
            plan = ops.planPin(name, pinned: pinned, original: Lockfile(skills: [name: record]))
            if record.pinned == pinned { plan.blocker = Operations.proposalAlreadySet }
            plan.preview = [PreviewLine(kind: .change, text: plan.title)]
            if proposal.batch != nil { plan.op = .pin(name: name, wasPinned: record.pinned) }
        case .tag(let name, let tag, let on):
            if proposal.batch != nil { return ops.planBatchTag(proposal, name: name, tag: tag, on: on) }
            guard case .tag(let tags, let exists)? = proposal.basis else {
                return Plan(title: proposal.summary, op: .setting(name: name), actor: ops.actor,
                            preview: [], steps: [], blocker: ProposalQueue.stale)
            }
            var lines = [PreviewLine(kind: on ? .add : .remove, text: proposal.summary)]
            if on && !exists {
                lines.insert(PreviewLine(kind: .add, text: L("新建標籤「\(tag)」")), at: 0)
            }
            plan = Plan(title: proposal.summary, op: .setting(name: name), actor: ops.actor, preview: lines, steps: [],
                        blocker: tags.contains(tag) == on ? Operations.proposalAlreadySet : nil)
        case .install(_, let skills, let agents, let path):
            if let problem = ops.installTargetProblem(agents, inProject: path != nil || project != nil) {
                return Plan(title: proposal.summary, op: .setting(name: ""), actor: ops.actor, preview: [], steps: [], blocker: problem)
            }
            let picked = skills.isEmpty ? found : found.filter { skills.contains($0.name) }
            if !Set(skills).isSubset(of: picked.map(\.name)) || (path != nil && project == nil) {
                return Plan(title: proposal.summary, op: .setting(name: ""), actor: ops.actor, preview: [], steps: [],
                            blocker: L("找不到指定的 skill 或專案。"))
            }
            if let project {
                plan = ops.planProjectAdd(picked, project: project, harnesses: agents, source: source, commit: commit)
            } else {
                plan = ops.planAdd(picked, harnesses: agents, source: source, commit: commit)
            }
        }
        if proposal.batch != nil, plan.blocker == nil, case .install = proposal.kind {
            let names = plan.steps.compactMap { step -> String? in
                if case .commitAs(_, .add(let name)) = step { return name }
                if case .commitAs(_, .projectAdd(let name, _)) = step { return name }
                return nil
            }
            if !names.isEmpty {
                plan.op = .installMany(names: names, project: project)
                plan.steps.removeAll { if case .commitAs = $0 { return true }; return false }
                plan.steps.append(.commit(plan.title))
            }
        }
        return plan
    }
}
