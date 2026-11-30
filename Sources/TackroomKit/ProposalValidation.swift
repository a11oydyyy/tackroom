import Foundation

struct UpdateVerificationUnavailable: LocalizedError {
    var reason: String? = nil
    var errorDescription: String? {
        let message = L("目前無法核對這個更新，請稍後再試。")
        guard let reason, reason != message else { return message }
        return message + " " + reason
    }
}

extension Operations {
    public func readTagBook() -> TagBook {
        TagBook(url: store.root.deletingLastPathComponent().appendingPathComponent("tags.json"))
    }

    private var proposalProjects: [Project] {
        ProjectList(url: home.appendingPathComponent("Library/Application Support/Tackroom/projects.json")).load()
    }

    func proposalProject(path: String, skill: String? = nil) -> Project {
        let registered = proposalProjects
        return ProjectReceipts(store: store, adapters: adapters, registered: registered)
            .project(at: path, registered: registered, skill: skill)
    }

    func validateProposalBasis(_ proposal: Proposal, updates: UpdateCheckResult? = nil) throws {
        let current = try proposalBasis(proposal, updates: updates)
        if proposal.basis == current { return }
        // Several switches on different agents can target the same installation.
        // Keep the receipt and this agent's entrance bound to submission.
        if proposal.batch != nil, case .toggle(_, let agent, _) = proposal.kind,
           case .managed(let expected)? = proposal.basis, case .managed(let actual) = current {
            func target(_ entry: LockEntry) -> LockEntry {
                var result = entry
                result.harnesses = entry.harnesses.filter { $0 == agent }
                result.entryFolders = entry.entryFolders?[agent].map { [agent: $0] }
                return result
            }
            if target(expected) == target(actual) { return }
        }
        throw TackroomError.conflict(ProposalQueue.stale)
    }

    /// Bind each request to the installation or unmanaged entrances it was submitted for.
    func proposalBasis(_ proposal: Proposal, submitting: Bool = false, tagBook: TagBook? = nil, updates: UpdateCheckResult? = nil) throws -> Proposal.Basis {
        var unbatched = proposal
        unbatched.batch = nil
        switch proposal.kind {
        case .install(let source, let skills, let agents, let path):
            if let problem = installTargetProblem(agents, inProject: path != nil) { throw TackroomError.invalid(problem) }
            if let path {
                var directory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else {
                    throw TackroomError.notFound(L("無法讀取要安裝 skill 的專案。"))
                }
            }
            var names = skills
            if source.hasPrefix("/") {
                var directory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: source, isDirectory: &directory) else { throw TackroomError.notFound(L("找不到安裝來源。")) }
                if directory.boolValue {
                    let found = SkillFinder.find(in: source)
                    let selected = found.filter { skills.isEmpty || skills.contains($0.name) }
                    names = selected.map(\.name)
                    guard !names.isEmpty, Set(skills).isSubset(of: names) else { throw TackroomError.notFound(L("找不到指定的 skill。")) }
                    let project = path.map { proposalProject(path: $0) }
                    let plan = self.plan(for: unbatched, groups: [], found: selected, source: source, project: project)
                    if let blocker = plan.blocker { throw TackroomError.invalid(blocker) }
                }
            }
            let lock = path.map { store.readProjectLock(proposalProject(path: $0)) } ?? store.readLock()
            if let existing = names.first(where: { lock.skills[$0] != nil }) {
                throw TackroomError.invalid(L("「\(existing)」已經由 Tackroom 管理。"))
            }
            return .install(names.sorted())

        case .adopt(let name, _):
            let groups = Overview.groups(from: Inventory.scan(adapters: adapters))
            let plan = self.plan(for: unbatched, groups: groups)
            if let blocker = plan.blocker { throw TackroomError.invalid(blocker) }
            let placements = groups.first { $0.name == name }?.placements ?? []
            var files: [String: String] = [:]
            for p in placements where !p.isHarnessOwned {
                if let real = p.copy.resolvedPath, let digest = try Scanner.removalFingerprint(at: real) {
                    files[p.copy.entryPath] = real + "|" + digest
                }
            }
            return .adopt(files)

        case .toggle(let name, _, _), .remove(let name, _), .projectRemove(let name, _):
            var project: Project?
            if case .projectRemove(_, let path) = proposal.kind { project = proposalProject(path: path, skill: name) }
            let plan = self.plan(for: unbatched, groups: [], project: project)
            if let blocker = plan.blocker { throw TackroomError.invalid(blocker) }
            let lock = project.map(store.readProjectLock) ?? store.readLock()
            guard let record = lock.skills[name] else { throw TackroomError.invalid(L("「\(name)」尚未納入 Tackroom 管理。")) }
            return .managed(record)

        case .update(let name, let version):
            let (record, candidate) = try proposalUpdate(name: name, version: submitting && version.isEmpty ? nil : version, updates: updates)
            return .update(record, candidate.newHash)

        case .pin(let name, let pinned):
            let record = try managedProposalRecord(name)
            guard record.pinned != pinned else { throw TackroomError.invalid(Self.proposalAlreadySet) }
            return .managed(record)

        case .tag(let name, let tag, let on):
            _ = try Proposal.tagName(tag)
            guard proposalSkillExists(name) else { throw TackroomError.notFound(L("找不到 skill「\(name)」")) }
            let book = tagBook ?? readTagBook()
            let tags = book.tags(of: name)
            guard tags.contains(tag) != on else { throw TackroomError.invalid(Self.proposalAlreadySet) }
            return .tag(tags, exists: book.tag(named: tag) != nil)
        }
    }

    static var proposalAlreadySet: String { L("已是要求的狀態，沒有需要套用的變更。") }

    private func managedProposalRecord(_ name: String) throws -> LockEntry {
        guard let record = store.readLock().skills[name] else {
            throw TackroomError.invalid(L("「\(name)」尚未納入 Tackroom 管理。"))
        }
        return record
    }

    func proposalUpdate(name: String, version: String?, updates: UpdateCheckResult? = nil) throws -> (LockEntry, UpdateCandidate) {
        let record = try managedProposalRecord(name)
        guard !record.pinned else { throw TackroomError.invalid(L("這個 skill 的版本已固定。")) }
        let checker = UpdateChecker(store: store, home: home)
        let result = updates ?? checker.run(fetch: false)
        let candidate = if let version { result.candidate(named: name, version: version) }
            else { result.updates.first { $0.project == nil && $0.name == name } }
        guard let candidate else {
            if let reason = result.verificationFailure(for: name) { throw UpdateVerificationUnavailable(reason: reason) }
            throw TackroomError.notFound(L("這個更新已經不在了（可能已套用，或上游又有更新的版本），請 agent 重新查詢。"))
        }
        if candidate.local == .unknown { throw UpdateVerificationUnavailable() }
        guard candidate.local == .none else {
            throw TackroomError.invalid(L("這個 skill 在本機有修改，要保留哪些需要你在「更新」頁自己決定。"))
        }
        guard candidate.renamedTo == nil else {
            throw TackroomError.invalid(L("這個更新會改名，請在「更新」頁審閱。"))
        }
        return (record, candidate)
    }

    private func proposalSkillExists(_ name: String) -> Bool {
        if store.readLock().skills[name] != nil { return true }
        let disabled = CodexConfig.disabledSkillFiles(configURL: home.appendingPathComponent(".codex/config.toml"))
        func scanned(_ project: Project? = nil) -> Bool {
            Inventory.scan(adapters: adapters, project: project, codexDisabled: disabled).contains { result in
                result.placements.contains { $0.copy.name == name }
            }
        }
        if scanned() { return true }
        let registered = proposalProjects
        let receipts = ProjectReceipts(store: store, adapters: adapters, registered: registered)
        return (registered + receipts.knownProjects.filter { known in !registered.contains { $0.id == known.id } }).contains { project in
            project.withAccess { path, access in
                guard access == .ok else { return false }
                var resolved = project
                resolved.path = path
                return scanned(resolved)
            }
        }
    }
}
