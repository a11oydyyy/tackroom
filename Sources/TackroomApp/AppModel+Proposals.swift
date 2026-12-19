import Foundation
import SwiftUI
import TackroomKit

private struct ProposalDecision: Sendable, WorkOutcome {
    let current: [Proposal]
    let error: String?
    var workFailed: Bool { error != nil }
}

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
        let plan = await tracked(L("正在準備請求預覽…"), at: WorkPlace.proposalPreview) {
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
        run(plan, approving: proposal, at: progress.takePressed()) { _ in withAnimation(Theme.settle) { self.proposals = self.proposalQueue.all() } }
    }

    func reject(_ proposal: Proposal) {
        guard !directWriteBlocked else { return }
        let place = progress.takePressed()
        Task { await decide(proposal, .rejected, note: L("使用者拒絕"), at: place) }
    }

    private func decide(_ proposal: Proposal, _ status: Proposal.Status, note: String, at place: String? = nil) async {
        let queue = proposalQueue
        let decision = await tracked(L("正在儲存請求…"), writing: true, at: place) {
            do {
                try queue.decide(proposal.id, status, note: note)
                return ProposalDecision(current: queue.all(), error: nil)
            } catch {
                let all = queue.all()
                let pending = all.contains { $0.id == proposal.id && $0.status == .pending }
                return ProposalDecision(current: all, error: pending ? error.localizedDescription : nil)
            }
        }.value
        if let error = decision.error { reportFailure(error, on: .page(.proposals), title: L("無法完成")) }
        else { resolveFailure(on: .page(.proposals)) }
        withAnimation(Theme.settle) { proposals = decision.current }
    }

    func approveBatch(_ requests: [Proposal], selected: [String: Plan], at place: String? = nil) async {
        guard !selected.isEmpty, !directWriteBlocked, beginWrite(Array(selected.values)) else { return }
        let interaction = interactionStamp
        let queue = proposalQueue
        let ops = operations
        let batchProgress = progress.begin(L("正在處理請求…"), priority: .write, at: place, section: .proposals)
        let decision = await detachedInHomeAsync {
            do {
                try await queue.approveBatch(requests, selected: selected, operations: ops) { item in
                    var plan = await self.preparePlan(for: item)
                    if await self.planUsesOldFolders(plan) || plan.adaptersKey != ops.adaptersKey {
                        plan.blocker = L("Agent 的資料夾在這項變更之後改過了，請重新檢視再確認。")
                    }
                    return plan
                }
                return ProposalDecision(current: queue.all(), error: nil)
            } catch { return ProposalDecision(current: queue.all(), error: error.localizedDescription) }
        }.value
        progress.finish(batchProgress, succeeded: !decision.workFailed)
        withAnimation(Theme.settle) { proposals = decision.current }
        isWriting = false
        let approved = Set(decision.current.filter { $0.status == .approved }.map(\.id))
        await refreshAfterInstalling(requests.compactMap { approved.contains($0.id) ? selected[$0.id] : nil }, interaction: interaction)
        if let error = decision.error { reportFailure(error, on: .page(.proposals), title: L("無法完成")) }
        else { resolveFailure(on: .page(.proposals)); showToast(L("已同意所選請求"), on: .page(.proposals)) }
    }

    func rejectBatch(_ requests: [Proposal]) {
        guard !directWriteBlocked else { return }
        isWriting = true
        let queue = proposalQueue, place = progress.takePressed()
        Task {
            let decision = await tracked(L("正在處理請求…"), writing: true, at: place) {
                do {
                    try queue.rejectBatch(requests)
                    return ProposalDecision(current: queue.all(), error: nil)
                } catch { return ProposalDecision(current: queue.all(), error: error.localizedDescription) }
            }.value
            withAnimation(Theme.settle) { proposals = decision.current }
            isWriting = false
            if let error = decision.error { reportFailure(error, on: .page(.proposals), title: L("無法完成")) }
            else { resolveFailure(on: .page(.proposals)) }
        }
    }

    @discardableResult
    func proposeUndoBatch(_ batch: String) -> Task<Void, Never>? {
        guard let request = claimPreview() else { return nil }
        let ops = operations
        let stamp = skillActionStamp
        return Task {
            let result = await tracked(L("正在準備變更預覽…")) { Result { try ops.prepareUndoBatch(batch) } }.value
            guard finishPreview(request), skillActionStamp == stamp else { return }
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
        guard let review = undoBatchReview, review.confirmation == plan else { run(plan, confirmingCard: true); return }
        let place = progress.takePressed()
        let page = resultPage
        guard beginWrite([plan]) else { return }
        let ops = operations
        Task {
            let result = await tracked(plan.title, writing: true, at: place) {
                Result { try ops.undoBatch(review) }
            }.value
            isWriting = false
            animateNextScan = !result.workFailed
            switch result {
            case .failure(let error): reportFailure(error.localizedDescription, on: .page(page), title: plan.title)
            case .success:
                resolveFailure(on: .page(page))
                showToast(L("已復原"), on: .page(page))
            }
            await refresh()
        }
    }

    /// 只接續使用者剛按下的那一筆更新。切頁、換列或重新掃描後不沿用舊計畫。
    @discardableResult
    func prepareUpdateWrite(_ candidate: UpdateCandidate, title: String,
                            make: @escaping @Sendable (Operations) -> Plan) -> Task<Void, Never>? {
        guard selection == .updates, currentUpdate == candidate, previewID == nil,
              let request = claimPreview() else { return nil }
        let ops = operations, place = WorkPlace.updateApply(candidate.id)
        return Task {
            guard previewID == request else { return }
            let plan = await tracked(title, at: place) { make(ops).made(with: ops) }.value
            guard finishPreview(request), selection == .updates, currentUpdate == candidate else { return }
            run(plan, at: place)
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
        let checker = UpdateChecker(store: operations.store, home: home, adapters: adapters)
        let review = progress.begin(L("正在讀取更新內容…"), section: .updates)
        let state = await request.load(from: updates, home: home) { checker.run(fetch: false) }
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
        if currentUpdate != candidate { previewID = nil }
        recordInteraction()
        if case .found(let requested)? = updateRequest?.state, requested.id == candidate.id { return }
        updateRequest = nil
        updateSelection = candidate.key
        updateSelectionPinned = pinned
    }

    func toggle(_ name: String, harness: String, on: Bool, in item: SidebarItem, replacingSharedOwner: Bool = false) {
        let change = ToggleChange(name: name, harness: harness, on: on)
        if case .project(let id) = item {
            guard let selected = project(id) else { return }
            propose(toggle: change) { $0.planProjectToggle([change], project: selected, replacingSharedOwner: replacingSharedOwner) }
        } else {
            propose(toggle: change) { $0.planToggle(name, harness: harness, on: on) }
        }
    }

    @discardableResult
    func resumeInterrupted() -> Task<Void, Never>? {
        guard !isWriting, let plan = interrupted else { return nil }
        let interaction = interactionStamp
        isWriting = true
        proposal = nil
        updateBatch = nil
        packPreviewID = nil
        packConflictReview = nil
        interrupted = nil
        let ops = operations
        return Task {
            let result: Result<Void, Error> = await tracked(L("正在繼續未完成的操作…"), writing: true) {
                do { try ops.resumePending(); return .success(()) } catch { return .failure(error) }
            }.value
            isWriting = false
            switch result {
            case .success: await refreshAfterInstalling([plan], interaction: interaction)
            case .failure(let error):
                interrupted = plan
                errorMessage = error.localizedDescription
                await refresh()
            }
        }
    }

    func discardInterrupted(archiveOnly: Bool = false) {
        guard !isWriting, interrupted != nil else { return }
        do {
            try operations.discardPending(archiveOnly: archiveOnly).get()
            let wasProjectUpdate = if case .projectUpdate = interrupted?.op { true } else { false }
            let wasMCP = interrupted?.mcpFiles != nil
            withAnimation(Theme.ease) { interrupted = nil }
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
        if let owner = group.projectOwner, let placement = group.placements.first(where: {
            $0.projectID == owner.project.id && owner.entry.harnesses.contains($0.harnessID) && $0.scope == .project
        }) { return placement.copy }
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

    func load(from updates: [UpdateCandidate], home: URL = Paths.home, check: @escaping @Sendable () -> UpdateCheckResult) async -> State {
        if let candidate = updates.first(where: { $0.project == nil && $0.name == name && $0.newHash == version }) {
            return .found(candidate)
        }
        return resolve(await Task.detached(priority: .utility) {
            Paths.$scopedHome.withValue(home, operation: check)
        }.value)
    }

    func resolve(_ result: UpdateCheckResult) -> State {
        if let candidate = result.candidate(named: name, version: version) { return .found(candidate) }
        return .blocked(result.verificationFailure(for: name) ?? L("請求中的更新版本已過期，請重新送出請求。"))
    }
}
