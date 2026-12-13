import Foundation
import SwiftUI
import TackroomKit

extension AppModel {
    // MARK: Agent proposals (M4)

    var pendingProposals: [Proposal] { proposals.filter { $0.status == .pending } }

    /// Prepares what approving a proposal would do (downloads first for installs).
    func preparePlan(for proposal: Proposal) async -> Plan {
        if proposal.approvalToken != nil {
            return Plan(title: proposal.summary, op: .setting(name: ""), actor: proposal.agent, preview: [], steps: [],
                        blocker: L("已核准，正在執行。若作業中斷，請在 App 處理未完成的操作。"))
        }
        let ops = operations
        let projects = self.projects
        let plan = await tracked(L("正在準備請求預覽…")) {
            let groups: [SkillGroup]
            if case .adopt = proposal.kind { groups = Overview.groups(from: Inventory.scan(adapters: ops.adapters)) }
            else { groups = [] }
            let receipts = ProjectReceipts(store: ops.store, adapters: ops.adapters, registered: projects)
            if case .projectRemove(let name, let path) = proposal.kind {
                let project = receipts.project(at: path, registered: projects, skill: name)
                return ops.plan(for: proposal, groups: groups, project: project)
            }
            guard case .install(let source, _, let agents, let projectPath) = proposal.kind else {
                return ops.plan(for: proposal, groups: groups)
            }
            if ops.installTargetProblem(agents, inProject: projectPath != nil) != nil {
                return ops.plan(for: proposal, groups: groups)
            }
            do {
                var folder: URL
                var label = source
                var commit: String?
                if source.hasPrefix("/") {
                    folder = URL(fileURLWithPath: source)
                    if folder.pathExtension.lowercased() == "zip" { folder = try SkillFinder.unzip(folder) }
                    label = "local:" + Paths.abbreviate(source)
                } else {
                    let fetched = try SkillFinder.fetchGitHub(source)
                    folder = fetched.folder
                    label = fetched.source
                    commit = fetched.commit
                }
                let project = projectPath.map { path in
                    receipts.project(at: path, registered: projects)
                }
                return ops.plan(for: proposal, groups: groups, found: SkillFinder.find(in: folder.path),
                                source: label, commit: commit, project: project)
            } catch {
                return Plan(title: proposal.summary, op: .add(name: ""), actor: "cli:" + proposal.agent,
                            preview: [], steps: [], blocker: error.localizedDescription)
            }
        }.value.made(with: ops)
        if proposal.batch == nil, let reason = plan.blocker {
            if plan.retryableBlocker == true {
                let queue = proposalQueue
                await tracked(L("正在儲存請求…"), writing: true) { try? queue.noteRetry(proposal, reason: reason) }.value
            } else {
                await decide(proposal, .failed, note: reason)
            }
        }
        return plan
    }

    func approve(_ proposal: Proposal, plan: Plan) {
        run(plan, approving: proposal) { _ in self.proposals = self.proposalQueue.all() }
    }

    func reject(_ proposal: Proposal) {
        Task { await decide(proposal, .rejected, note: L("使用者拒絕")) }
    }

    private func decide(_ proposal: Proposal, _ status: Proposal.Status, note: String) async {
        let queue = proposalQueue
        let (current, error) = await tracked(L("正在儲存請求…"), writing: true) {
            do {
                try queue.decide(proposal.id, status, note: note)
                return (queue.all(), nil as String?)
            } catch {
                let all = queue.all()
                let pending = all.contains { $0.id == proposal.id && $0.status == .pending }
                return (all, pending ? error.localizedDescription : nil)
            }
        }.value
        if let error { errorMessage = error }
        proposals = current
    }

    func approveBatch(_ requests: [Proposal], selected: [String: Plan]) async {
        guard !selected.isEmpty, beginWrite(Array(selected.values)) else { return }
        let interaction = interactionStamp
        let queue = proposalQueue
        let ops = operations
        let batchProgress = progress.begin(L("正在處理請求…"), priority: .write)
        let (current, error) = await Task.detached {
            do {
                try await queue.approveBatch(requests, selected: selected, operations: ops) { item in
                    var plan = await self.preparePlan(for: item)
                    if await self.planUsesOldFolders(plan) || plan.adaptersKey != ops.adaptersKey {
                        plan.blocker = L("Agent 的資料夾在這項變更之後改過了，請重新檢視再確認。")
                    }
                    return plan
                }
                return (queue.all(), nil as String?)
            } catch { return (queue.all(), error.localizedDescription) }
        }.value
        progress.finish(batchProgress)
        proposals = current
        isWriting = false
        let approved = Set(current.filter { $0.status == .approved }.map(\.id))
        await refreshAfterInstalling(requests.compactMap { approved.contains($0.id) ? selected[$0.id] : nil }, interaction: interaction)
        if let error { errorMessage = error }
        else { showToast(L("已同意所選請求")) }
    }

    func rejectBatch(_ requests: [Proposal]) {
        guard !isWriting else { return }
        isWriting = true
        let queue = proposalQueue
        Task {
            let (current, error) = await tracked(L("正在處理請求…"), writing: true) {
                do {
                    try queue.rejectBatch(requests)
                    return (queue.all(), nil as String?)
                } catch { return (queue.all(), error.localizedDescription) }
            }.value
            proposals = current
            isWriting = false
            if let error { errorMessage = error }
        }
    }

    func proposeUndoBatch(_ batch: String) {
        guard !isWriting else { return }
        let ops = operations
        let previous = proposal
        Task {
            let result = await tracked(L("正在準備變更預覽…")) { Result { try ops.prepareUndoBatch(batch) } }.value
            guard !isWriting, proposal == previous else { return }
            switch result {
            case .success(let review):
                proposal = review.confirmation
                undoBatchReview = review
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    func confirmProposal(_ plan: Plan) {
        guard proposal == plan else { return }
        if let review = deleteReview, review.confirmation == plan { runDelete(review); return }
        guard let review = undoBatchReview, review.confirmation == plan else { run(plan); return }
        guard beginWrite([plan]) else { return }
        let ops = operations
        Task {
            let error = await tracked(plan.title, writing: true) {
                do { try ops.undoBatch(review); return nil as String? }
                catch { return error.localizedDescription }
            }.value
            isWriting = false
            await refresh()
            if let error { errorMessage = error } else { showToast(L("已恢復")) }
        }
    }

    var updateRows: [UpdateCandidate] {
        guard case .found(let requested)? = updateRequest?.state,
              !updates.contains(where: { $0.id == requested.id }) else { return updates }
        return [requested] + updates
    }

    var currentUpdate: UpdateCandidate? {
        if let updateRequest {
            if case .found(let candidate) = updateRequest.state { return candidate }
            return nil
        }
        if let selected = updateSelection {
            if let candidate = updates.first(where: { $0.key == selected }) { return candidate }
            // Opened from 全部更新: show that it is gone rather than another skill.
            if updateSelectionPinned { return nil }
        }
        if Paths.standInHome() != nil,
           let name = UserDefaults.standard.string(forKey: "selectUpdate") {
            let projectName = UserDefaults.standard.string(forKey: "selectUpdateProject")
            if let candidate = updates.first(where: { $0.name == name && $0.project?.name == projectName }) {
                return candidate
            }
        }
        return updates.first
    }

    func showUpdate(for name: String, version: String) async {
        let request = ProposalUpdateReview(name: name, version: version)
        updateRequest = request
        selection = .updates
        let checker = UpdateChecker(store: operations.store)
        let review = progress.begin(L("正在讀取更新內容…"))
        let state = await request.load(from: updates) { checker.run(fetch: false) }
        progress.finish(review)
        guard updateRequest?.id == request.id else { return }
        if case .found(let candidate) = state, riskCounts[candidate.id] == nil {
            let risks = await tracked(L("正在檢查風險…"), priority: .utility) { candidate.authorRisks }.value
            guard updateRequest?.id == request.id else { return }
            severities[candidate.id] = risks.map(\.severity).max() ?? RiskSeverity.none
            riskCounts[candidate.id] = (risks.filter { $0.severity == .high }.count, risks.filter { $0.severity == .medium }.count)
        }
        updateRequest?.state = state
    }

    /// `pinned` keeps the choice when it leaves the list (an update opened
    /// from 全部更新). Otherwise the next pending update takes its place.
    func selectUpdate(_ candidate: UpdateCandidate, pinned: Bool = false) {
        recordInteraction()
        if case .found(let requested)? = updateRequest?.state, requested.id == candidate.id { return }
        updateRequest = nil
        updateSelection = candidate.key
        updateSelectionPinned = pinned
    }

    func toggle(_ name: String, harness: String, on: Bool, in item: SidebarItem, replacingSharedOwner: Bool = false) {
        if case .project(let id) = item {
            guard let selected = project(id) else { return }
            let change = ToggleChange(name: name, harness: harness, on: on)
            propose { $0.planProjectToggle([change], project: selected, replacingSharedOwner: replacingSharedOwner) }
            return
        }
        let ops = operations
        Task {
            let plan = await tracked(L("正在準備變更預覽…")) { ops.planToggle(name, harness: harness, on: on).made(with: ops) }.value
            if let blocker = plan.blocker { errorMessage = blocker }
            else if case .scope = plan.op { proposal = plan }
            else { run(plan) }
        }
    }

    func resumeInterrupted() {
        let interaction = interactionStamp
        let plan = interrupted
        interrupted = nil
        let ops = operations
        Task {
            let result: Result<Void, Error> = await tracked(L("正在繼續未完成的操作…"), writing: true) {
                do { try ops.resumePending(); return .success(()) } catch { return .failure(error) }
            }.value
            switch result {
            case .success: await refreshAfterInstalling([plan].compactMap { $0 }, interaction: interaction)
            case .failure(let error): errorMessage = error.localizedDescription; await refresh()
            }
        }
    }

    func discardInterrupted(archiveOnly: Bool = false) {
        do {
            try operations.discardPending(archiveOnly: archiveOnly).get()
            progress.saved()
            let wasProjectUpdate = if case .projectUpdate = interrupted?.op { true } else { false }
            let wasMCP = interrupted?.mcpFiles != nil
            interrupted = nil
            if wasProjectUpdate { checkUpdates(fetch: false) }
            if wasMCP { Task { await refresh() } }
        } catch {
            errorMessage = error.localizedDescription
            recoveryDeferred = true
            Task { await refresh() }
        }
    }

    /// The copy the detail pane shows (a project's own first), which Quick
    /// Look and dragging out use too, so what you read is what you share.
    func shownCopy(of group: SkillGroup) -> SkillCopy? {
        if let installed = spotlightInstallations[group.name], installed.matches(group) { return installed.copy }
        return group.placements.first(where: { $0.scope == .project && $0.state.isActive })?.copy
            ?? group.placements.first(where: { $0.state.isActive })?.copy ?? group.distinctCopies.first
    }

    /// The instruction file of the copy the detail pane shows, for Quick Look.
    func previewFile(for name: String, in item: SidebarItem) -> URL? {
        guard let group = detailGroup(named: name, in: item) else { return nil }
        return shownCopy(of: group)?.skillFile.map { URL(fileURLWithPath: $0) }
    }

    /// The folder (or single file) to pack when a skill is dragged out of the
    /// list. `recorded` = it is Tackroom's own kept single file, checked
    /// against the lockfile, which has no .md ending.
    func exportSource(for name: String, in item: SidebarItem) -> (path: String, recorded: Bool)? {
        // The same group the detail pane reads, so the same copy is picked.
        guard let group = detailGroup(named: name, in: item), let copy = shownCopy(of: group) else { return nil }
        let store = operations.store
        var keptFile: String?
        // Only a plain file Tackroom keeps in its own store (not a link, not
        // a file of yours that it points to).
        if let entry = lock.skills[name], entry.linkedPath == nil {
            let location = store.skillDir(name).path
            if (try? FileManager.default.attributesOfItem(atPath: location)[.type] as? FileAttributeType) == .typeRegular {
                keptFile = location
            }
        }
        func isKept(_ path: String?) -> Bool {
            guard let keptFile, let path else { return false }
            return (Paths.realpath(path) ?? path) == (Paths.realpath(keptFile) ?? keptFile)
        }
        if copy.isFlatFile {
            guard let file = copy.skillFile else { return nil }
            return isKept(file) ? (keptFile!, true) : (file, false)
        }
        // The folder Tackroom makes for a single-file skill: share the file
        // itself, kept in the store or your own .md it is recorded to point at.
        if let entry = lock.skills[name], let resolved = copy.resolvedPath,
           resolved == (Paths.realpath(store.flatFolder(name)) ?? store.flatFolder(name)) {
            if let keptFile { return (keptFile, true) }
            if let linked = entry.linkedPath.map(Paths.expand),
               Paths.realpath(store.flatFolder(name) + "/SKILL.md") == Paths.realpath(linked) {
                return (linked, false)
            }
        }
        return copy.resolvedPath.map { ($0, false) }
    }

    func adapter(_ id: String) -> HarnessAdapter? { adapters.first { $0.id == id } }

    /// Agent ids in a sentence replaced by their names (「對 codex 關閉」→「對 Codex 關閉」).
    /// Only whole ids, so a skill called codex-helper keeps its name.
    func readable(_ text: String) -> String {
        adapters.reduce(text) { t, a in
            t.replacingOccurrences(of: "(?<![\\w.-])" + NSRegularExpression.escapedPattern(for: a.id) + "(?![\\w-])",
                                   with: NSRegularExpression.escapedTemplate(for: a.name), options: .regularExpression)
        }
    }

    func project(_ id: UUID) -> Project? {
        projects.first { $0.id == id } ?? (installSpotlightProject?.id == id ? installSpotlightProject : nil)
    }

    /// Agents that exist on this Mac (an app is installed or a folder exists).
    var installedAdapters: [HarnessAdapter] {
        let installed = Set(globalResults.filter(\.isInstalled).map(\.adapter.id))
        return adapters.filter { agentVisibility[$0.id] ?? installed.contains($0.id) }
    }

    func projectSkillCount(_ id: UUID) -> Int? {
        guard let scan = projectScans[id], scan.access == .ok else { return nil }
        return Set(scan.results.filter { agentVisibility[$0.adapter.id] != false }.flatMap(\.placements).filter { $0.scope == .project }.map(\.copy.name)).count
    }
}

/// The Updates page keeps an explicit request separate from ordinary list selection.
struct ProposalUpdateReview: Sendable {
    enum State: Sendable, Equatable {
        case checking, found(UpdateCandidate), blocked(String)
    }

    let id = UUID()
    let name: String
    let version: String
    var state: State = .checking

    func load(from updates: [UpdateCandidate], check: @escaping @Sendable () -> UpdateCheckResult) async -> State {
        if let candidate = updates.first(where: { $0.project == nil && $0.name == name && $0.newHash == version }) {
            return .found(candidate)
        }
        return resolve(await Task.detached(priority: .utility) { check() }.value)
    }

    func resolve(_ result: UpdateCheckResult) -> State {
        if let candidate = result.candidate(named: name, version: version) { return .found(candidate) }
        return .blocked(result.verificationFailure(for: name) ?? L("請求中的更新版本已過期，請重新送出請求。"))
    }
}
