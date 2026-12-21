import Foundation
import CoreServices
import Combine
import SwiftUI
import TackroomKit

enum SidebarItem: Hashable {
    case overview
    case global
    case shared
    case project(UUID)
    case agent(String)
    case activity
    case updates
    case proposals
    case tag(String)
    case untagged
    case mcp
    case docs

    var isProject: Bool {
        if case .project = self { return true }
        return false
    }

    /// Pages that show the 自動分類 button while some skill has no tag.
    var offersAutoTag: Bool {
        switch self {
        case .overview, .untagged, .tag: true
        default: false
        }
    }
}

struct ProjectScan: Sendable {
    var access: ProjectAccess
    var results: [HarnessResult]
}

struct UpdateCheckStatus: Equatable {
    private(set) var statusBySkill: [UpdateScopeKey: UpstreamStatus] = [:]
    private(set) var failures: [UpdateScopeKey: String] = [:]
    /// Set when the last check reached no upstream at all (offline, for example).
    var problem: String? {
        let checked = statusBySkill.keys.filter { $0.name != nil }
        let reasons = checked.compactMap { failures[$0] }
        guard !checked.isEmpty, reasons.count == checked.count else { return nil }
        return Set(reasons).count == 1 ? reasons.first : L("所有來源都無法檢查")
    }

    // A comparison against cached files cannot clear an upstream fetch failure.
    var fetchFailures: [UpdateScopeKey: String] = [:]
    mutating func recordCheck(status: [UpdateScopeKey: UpstreamStatus], fetched: Bool) {
        if fetched {
            fetchFailures = status.compactMapValues { if case .failed(let why) = $0 { why } else { nil } }
        } else {
            fetchFailures = fetchFailures.filter { status[$0.key] != nil }
        }
        statusBySkill = status.merging(fetchFailures.mapValues(UpstreamStatus.failed)) { _, failed in failed }
        failures = statusBySkill.compactMapValues { if case .failed(let why) = $0 { why } else { nil } }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Changing var adapters: [HarnessAdapter] { didSet { sharedTargetCache = nil } }
    // Display preferences never narrow the operations' view of shared directories.
    @Changing var agentVisibility: [String: Bool] = [:] { didSet { groupCache = [:] } }
    @Changing var projects: [Project] = []
    @Published var globalResults: [HarnessResult] = [] {
        didSet {
            groupCache = [:]
            let root = SharedSkills.path(in: home)
            var seen = Set<String>()
            sharedCopies = [:]
            sharedLoads = [:]
            for result in globalResults {
                for p in result.placements where p.scope == .global && !p.isHarnessOwned && p.rootPath == root {
                    if seen.insert(p.copy.entryPath).inserted {
                        sharedCopies[p.copy.name, default: []].append(p.copy)
                    }
                    if p.state.isActive { sharedLoads[p.harnessID, default: []].insert(p.copy.name) }
                }
            }
        }
    }
    private(set) var sharedCopies: [String: [SkillCopy]] = [:]
    private(set) var sharedLoads: [String: Set<String>] = [:]
    /// Asked for many times each time a page is drawn; worked out once per set of agents.
    var sharedTarget: HarnessAdapter? {
        if let hit = sharedTargetCache { return hit }
        let target = Paths.$scopedHome.withValue(home) { SharedSkills.target(in: home, adapters: adapters) }
        sharedTargetCache = .some(target)
        return target
    }
    private var sharedTargetCache: HarnessAdapter??

    func unclaimedSharedCopies(_ names: [String]) -> [SkillCopy] {
        names.flatMap { name -> [SkillCopy] in
            guard let entry = lock.skills[name], !entry.harnesses.contains(SharedSkills.id),
                  entry.removedUpstreamAt == nil, entry.linkedPath == nil else { return [] }
            return sharedCopies[name]?.filter { !$0.isBrokenLink } ?? []
        }
    }
    @Published var projectScans: [UUID: ProjectScan] = [:] { didSet { groupCache = [:] } }
    /// Grouped rows per page, reused across redraws until a scan or the tags change.
    var groupCache: [SidebarItem: [SkillGroup]] = [:]
    let progress = OperationProgress()
    var isScanning = false
    /// ⌘K: the quick command panel is open.
    @Changing var paletteShown = false
    @Changing var palettePreviewSkill: String?
    var paletteAvailable: Bool {
        proposal == nil && updateBatch == nil && packConflictReview == nil && !showingInstall && !showingCreate && adaptation == nil
    }

    /// 每次明確跳轉才定位一次。各視窗各自觀察，沒有延遲寫回選取的工作。
    @Changing var reveal: SkillReveal?
    var revealName: String? { reveal.flatMap { $0.page == (selection ?? .overview) ? $0.name : nil } }
    private var queuedRefresh: RefreshScope?
    @Changing var hasScanned = false
    @Published var lastScan: Date?
    @Changing var errorMessage: String?

    private(set) var interactionStamp: UInt64 = 0
    /// 新的預覽即使立即取消，也不能接續先前納管或切換的流程。
    private(set) var skillActionStamp: UInt64 = 0

    func recordInteraction() {
        if reveal != nil { reveal = nil }
        interactionStamp &+= 1
        skillActionStamp &+= 1
        if !spotlightInstallations.isEmpty { spotlightInstallations = [:] }
    }

    @Changing var selection: SidebarItem? = .overview {
        didSet {
            if selection != .updates {
                // Cleared only when set: each change announced redraws the window.
                if updateRequest != nil { updateRequest = nil }
                requestedPackID = nil
                packPreviewID = nil
                if packConflictReview != nil { packConflictReview = nil }
            }
            if selection != oldValue {
                if feedback.result != nil { dismissToast() }
                paletteShown = false
                previewID = nil
                requestedComparison = nil
                listFilter = .all
                pickOnly(nil)
                if autoTagDraft != nil { autoTagDraft = nil }
                recordInteraction()
                endSpotlight(immediately: true)
                if let project = installSpotlightProject, oldValue == .project(project.id) {
                    installSpotlightProject = nil
                    if !projects.contains(where: { $0.id == project.id }) {
                        projectScans[project.id] = nil
                    }
                }
            }
        }
    }
    @Changing var updateSelection: UpdateScopeKey?
    @Changing var updateSelectionPinned = false
    @Published var updateRequest: ProposalUpdateReview?
    /// The selection: `selectedSkill`, `selectedSkills`, `selectedPackID`, `selectedDoc` (see Picks).
    let picks = Picks()
    @Published var tagPrompt: TagPrompt?
    @Published var autoTagDraft: AutoTagDraft?

    func clearMultiSelection() {
        recordInteraction()
        withAnimation(Theme.spring) { selectedSkills = [] }
    }
    let skillQuery = SkillQuery()
    var searchText: String {
        get { skillQuery.text }
        set {
            guard newValue != skillQuery.text else { return }
            skillQuery.text = newValue
            documentHits.removeAll(keepingCapacity: true)
            recordInteraction()
        }
    }
    /// Resolve Quick Look through the current copy, including a same-name install.
    @Published var previewedSkill: (name: String, page: SidebarItem)?
    var previewURL: URL? {
        guard let previewedSkill else { return nil }
        return previewFile(for: previewedSkill.name, in: previewedSkill.page)
    }

    // Writing (M2)
    @Changing var lock = Lockfile() {
        didSet {
            groupCache = [:]
            packs = SkillPack.indexed(in: lock)
            discardStalePackReviews()
        }
    }
    @Changing private(set) var packs: [String: SkillPack] = [:]
    @Published var projectReceipts = ProjectReceipts()
    @Changing var drifted: Set<String> = []
    @Changing var activity: [ActivityEntry] = []
    @Changing var undoableActivityBatches: Set<String> = []
    var skillFollowUp: SkillFollowUp?
    @Changing var requestedComparison: String?
    /// A plan waiting for the user to look at and confirm.
    @Changing var proposal: Plan? {
        didSet {
            skillFollowUp = nil
            if proposal != nil { skillActionStamp &+= 1; updateBatch = nil; packConflictReview = nil; parting = nil }
            previewID = nil
            mcpInputs = [:]
            createDraft.keepPreview(for: proposal)
            // A card confirmed and still on screen keeps what it shows.
            let shown = proposal ?? parting?.plan
            if undoBatchReview?.confirmation != shown { undoBatchReview = nil }
            if deleteReview?.confirmation != shown { deleteReview = nil }
        }
    }
    /// A card that was confirmed stays while its change is written, so its
    /// button can turn and check where it was pressed; then it leaves and the
    /// toast follows (docs/operation-progress.md, "Where a change shows").
    private(set) var parting: Parting? {
        get { feedback.parting }
        set {
            guard feedback.parting != newValue else { return }
            toastAfterParting = nil
            if feedback.handoff != nil { feedback.handoff = nil }
            feedback.parting = newValue
        }
    }

    // 只有確認卡和結果欄位觀察這些變化，退場時不必重算整份技能清單。
    let feedback = ChangeFeedback()
    @MainActor final class ChangeFeedback: ObservableObject {
        @Published var parting: Parting?
        @Published var deleteReview: DeleteReview?
        @Published var toast: String?
        /// The result shown on the thing it changed (`ResultSlot`, `PageTitle`).
        @Published var result: ShownResult?
        /// An update's row kept where it was while its result shows.
        @Published var applied: AppliedUpdate?
        @Published var handoff: AppliedUpdate?
        @Published var failures: [ResultSubject: InlineFailure] = [:]
        /// Places on screen that show results, by subject.
        var hosts: [ResultSubject: Int] = [:]
    }

    struct Parting: Equatable {
        let id = UUID()
        let plan: Plan?
        let batch: UpdateBatchReview?

        var adopting: String? {
            guard case .adopt(let name, _, _) = plan?.op else { return nil }
            return name
        }

        static func == (a: Parting, b: Parting) -> Bool { a.id == b.id }
    }
    /// The toast of the change a parting card confirmed, shown once the card has gone.
    var toastAfterParting: (() -> Void)?
    /// Cards on screen; without one (a test, a headless check) nothing parts.
    var cardsOnScreen = 0

    /// Screen check: the card on screen confirmed, its write never ending.
    func mockParting() {
        guard Paths.standInHome() != nil, let plan = proposal else { return }
        isWriting = true
        parting = Parting(plan: plan, batch: nil)
        proposal = nil
        progress.begin(plan.title, priority: .write, at: WorkPlace.preview("pill:" + (plan.confirmTitle ?? L("確認"))))
    }

    func endParting(_ id: UUID) {
        guard parting?.id == id else { return }
        let toast = toastAfterParting
        parting = nil
        if undoBatchReview?.confirmation != proposal { undoBatchReview = nil }
        if deleteReview?.confirmation != proposal { deleteReview = nil }
        toast?()
    }
    var mcpInputs: [String: MCPLaunch] = [:]
    /// A plan that was cut off last time.
    @Changing var interrupted: Plan? {
        didSet { if interrupted != oldValue { recoveryDeferred = false } }
    }
    @Changing var recoveryDeferred = false
    var recoveryToShow: Plan? { recoveryDeferred ? nil : interrupted }
    func deferRecovery() {
        recoveryDeferred = true
        showToast(L("已保留操作紀錄。按 ⌘R 可再次查看。"), on: .page(resultPage), kind: .note)
    }
    func revisitRecovery() { recoveryDeferred = false }
    @Changing private(set) var pendingToggle: ToggleChange?
    @Changing var previewID: UUID? {
        didSet {
            if previewID != nil { skillActionStamp &+= 1 }
            else if pendingToggle != nil { pendingToggle = nil }
        }
    }
    @Changing var isWriting = false {
        didSet {
            if isWriting {
                skillActionStamp &+= 1
                previewID = nil
                packPreviewID = nil
            }
        }
    }
    @Published var updateBatch: UpdateBatchReview? {
        didSet { if updateBatch != nil { skillActionStamp &+= 1; previewID = nil; parting = nil } }
    }
    var openedUpdateBatchForScreenCheck = false
    var undoBatchReview: BatchUndoReview?
    var deleteReview: DeleteReview? {
        get { feedback.deleteReview }
        set { feedback.deleteReview = newValue }
    }
    /// The next scan's list changes animate (set after a confirmed change).
    var animateNextScan = false
    var completedDeletion: UUID?
    var selectionAfterDelete: DeleteHandoff?
    let deleteMotion = DeleteMotion()
    var remainingReaders: [String: Set<String>] = [:]
    /// Install sheet, optionally opened with something dropped on the window.
    @Changing var installSource: URL?
    @Changing var showingInstall = false {
        didSet { if showingInstall { skillActionStamp &+= 1; previewID = nil } }
    }
    @Changing var bindingPack: SkillPack?
    var packPreviewID: UUID? {
        didSet { if packPreviewID != nil { skillActionStamp &+= 1 } }
    }
    @Published var packConflictReview: PackConflictReview? {
        didSet { if packConflictReview != nil { previewID = nil } }
    }
    @Changing var requestedPackID: String?
    @Published var packChecks: [PackCheck] = []
    @Changing var packIssues: [String: String] = [:]
    @Published var adaptation: AdaptationRequest?
    @Changing var installedAssistants: Set<SkillAssistant.Tool> = []
    @Changing var assistantModels: [SkillAssistant.Tool: [AssistantModel]] = [:]
    @Changing var assistant: SkillAssistant = .codex {
        didSet {
            let tool = assistant.tool.rawValue
            defaults?.set(tool, forKey: "skillAssistant")
            defaults?.set(assistant.model, forKey: "assistantModel." + tool)
            defaults?.set(assistant.effort, forKey: "assistantEffort." + tool)
        }
    }
    @Changing var assistMerge = false {
        didSet {
            if assistMerge { defaults?.set(assistant.tool.rawValue, forKey: "skillAssistant") }
            defaults?.set(assistMerge, forKey: "assistMerge")
        }
    }
    var mergeAssistant: SkillAssistant? { assistMerge && canUse(assistant) ? assistant : nil }
    @Changing var pluginAliases: SkillNotes

    let home: URL
    let defaults: UserDefaults?
    var usageCountingEnabled: Bool

    nonisolated func detachedInHome<T: Sendable>(priority: TaskPriority? = nil,
                                                _ work: @escaping @Sendable () -> T) -> Task<T, Never> {
        let home = self.home
        return Task.detached(priority: priority) { Paths.$scopedHome.withValue(home, operation: work) }
    }
    nonisolated func detachedInHomeAsync<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> Task<T, Never> {
        let home = self.home
        return Task.detached { await Paths.$scopedHome.withValue(home) { await work() } }
    }

    var proposalQueue: ProposalQueue { ProposalQueue(dir: home.appendingPathComponent(".tackroom/proposals")) }
    var operations: Operations {
        var operations = Operations(store: Store(root: home.appendingPathComponent(".tackroom/store")), adapters: adapters, home: home)
        operations.permitsReadaptation = true
        operations.variantMergeAssistant = mergeAssistant
        return operations
    }

    // Updates (M3)
    @Changing var updates: [UpdateCandidate] = [] {
        didSet { updatesByName = Dictionary(grouping: updates, by: \.name) }
    }
    private(set) var updatesByName: [String: [UpdateCandidate]] = [:]
    @Changing var checkStatus = UpdateCheckStatus()
    var updateFailures: [UpdateScopeKey: String] { checkStatus.failures }
    @Changing var isCheckingUpdates = false
    /// A stand-in home (`TACKROOM_HOME`) keeps its own check time, so screen checks don't touch the real one.
    static let lastCheckKey = ProcessInfo.processInfo.environment["TACKROOM_HOME"] == nil ? "lastUpdateCheck" : "lastUpdateCheck.standin"
    @Changing var lastUpdateCheck: Date?
    @Changing var severities: [String: RiskSeverity] = [:]
    var updateTimerStarted = false

    func updateEntry(_ update: UpdateCandidate) -> LockEntry? {
        (update.project.map(operations.store.readProjectLock) ?? lock).skills[update.name]
    }

    func severity(of update: UpdateCandidate) -> RiskSeverity { severities[update.id] ?? .none }

    /// 「1 項高風險 · 3 項要注意」 or 「只改了說明文字，沒有風險」.
    func riskSummary(of update: UpdateCandidate) -> String {
        let (high, medium) = riskCounts[update.id] ?? (0, 0)
        if high == 0 && medium == 0 { return L("沒有發現風險") }
        return [high > 0 ? L("\(high) 項高風險") : nil, medium > 0 ? L("\(medium) 項需留意") : nil].compactMap { $0 }.joined(separator: " · ")
    }
    @Published var riskCounts: [String: (Int, Int)] = [:]

    static func keepsUpdate(_ update: UpdateCandidate, in lock: Lockfile) -> Bool {
        guard let entry = lock.skills[update.name] else { return false }
        return !entry.pinned && !update.isSkipped(by: entry)
            && (entry.commit != update.toCommit || entry.upstreamHash != update.upstreamReceiptHash)
    }

    var lastCheckProblem: String? { checkStatus.problem }
    static let checkInterval: TimeInterval = 6 * 3600
    var checkGeneration = 0
    var updateCheckInFlight = false
    var updateCheckFetching = false
    var pendingUpdateFetch: Bool?

    /// Checks every managed skill with an upstream. Runs on launch and then
    /// every six hours. With `fetch: false` nothing is downloaded: the copies
    /// fetched last time are compared again with the installed files (after
    /// a local change, so the list never shows a stale picture).
    func checkUpdates(fetch: Bool = true) {
        if packConflictReview != nil { packConflictReview = nil }
        if updateCheckInFlight {
            pendingUpdateFetch = fetch || pendingUpdateFetch == true
            // A download still running keeps its answer; the queued comparison runs next.
            if !updateCheckFetching || fetch { checkGeneration += 1 }
            return
        }
        checkGeneration += 1
        guard !lock.skills.isEmpty || !projects.isEmpty else {
            isCheckingUpdates = false
            updates = []
            if !packChecks.isEmpty { packChecks = [] }
            checkStatus.recordCheck(status: [:], fetched: true)
            return
        }
        updateCheckInFlight = true
        updateCheckFetching = fetch
        isCheckingUpdates = fetch
        let generation = checkGeneration
        let checker = UpdateChecker(store: operations.store, home: home, adapters: adapters)
        Task {
            let compare: @Sendable () -> (UpdateCheckResult, [String: RiskSeverity], [String: (Int, Int)]) = {
                let result = checker.run(fetch: fetch, includeProjects: true, inspectPacks: true)
                var sev: [String: RiskSeverity] = [:]
                var counts: [String: (Int, Int)] = [:]
                for u in result.updates {
                    // Only what the author changed is judged, not your own edits.
                    let risks = u.authorRisks
                    sev[u.id] = risks.map(\.severity).max() ?? RiskSeverity.none
                    counts[u.id] = (risks.filter { $0.severity == .high }.count, risks.filter { $0.severity == .medium }.count)
                }
                return (result, sev, counts)
            }
            let task = fetch ? tracked(L("正在檢查更新…"), at: WorkPlace.updateCheck, compare) : detachedInHome(priority: .utility, compare)
            let (result, sev, counts) = await task.value
            defer {
                updateCheckInFlight = false
                updateCheckFetching = false
                isCheckingUpdates = false
                if let pending = pendingUpdateFetch {
                    pendingUpdateFetch = nil
                    checkUpdates(fetch: pending)
                }
            }
            // A newer request supersedes this result, even if it is still queued.
            guard generation == checkGeneration else { return }
            if !counts.isEmpty || !riskCounts.isEmpty { riskCounts = counts }
            let registered = Set(projects.map(\.id))
            checkStatus.recordCheck(status: result.scopedStatus.filter { key, _ in
                key.project.map { registered.contains($0.id) } ?? true
            }, fetched: fetch)
            if fetch, lastCheckProblem != nil { progress.markFailed(at: WorkPlace.updateCheck) }
            updates = result.updates.filter { candidate in
                updateFailures[candidate.key] == nil && (candidate.project.map { registered.contains($0.id) } ?? true)
            }
            severities = sev
            if let request = updateRequest, request.state != .checking {
                updateRequest?.state = request.resolve(result)
            }
            let current = currentPackChecks(result.packChecks)
            let reviews = current.filter(\.needsReview)
            if !reviews.isEmpty || !packChecks.isEmpty { packChecks = reviews }
            if fetch { await processPackChecks(current, generation: generation) }
            guard generation == checkGeneration else { return }
            if fetch, lastCheckProblem == nil {
                lastUpdateCheck = Date()
                defaults?.set(lastUpdateCheck, forKey: Self.lastCheckKey)
            }
        }
    }

    func startDailyChecks() {
        guard !updateTimerStarted else { return }
        updateTimerStarted = true
        checkUpdates()
        _ = detachedInHome(priority: .background) { TempSweep.run() }
        Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
                guard let self else { return }
                if let last = self.lastUpdateCheck, Date().timeIntervalSince(last) < Self.checkInterval { continue }
                self.checkUpdates()
            }
        }
    }

    /// One line for a managed skill's upstream: where updates come from and
    /// what the last check found.
    func upstreamLine(_ name: String) -> (text: String, tone: Color)? {
        guard let entry = lock.skills[name] else { return nil }
        if entry.linkedPath != nil { return (L("檔案位於自訂資料夾，Tackroom 不檢查更新"), Theme.ink3) }
        guard entry.remoteURL != nil else { return (L("沒有上游來源，不會收到更新"), Theme.ink3) }
        if entry.pinned { return (L("已固定目前版本，不檢查更新"), Theme.ink2) }
        let when = lastUpdateCheck.map { L("（\(When.text($0)) \($0.formatted(date: .omitted, time: .shortened)) 檢查）") } ?? ""
        switch checkStatus.statusBySkill[UpdateScopeKey(name: name)] {
        case .current?: return (L("已是最新") + (entry.hasLocalEdits == true ? L("，已保留本機修改") : "") + when, Theme.ink2)
        case .update?: return (L("上游有新版本"), Theme.brand)
        case .skipped?: return (L("上游的新版本已略過") + when, Theme.ink2)
        case .failed(let why)?: return (L("無法檢查：") + why, Theme.amber)
        case nil: return (isCheckingUpdates ? L("檢查中…") : L("尚未檢查"), Theme.ink3)
        }
    }

    let projectList: ProjectList

    init(home: URL = Paths.home, adapters: [HarnessAdapter]? = nil, tagBook: TagBook? = nil,
         defaults: UserDefaults? = .standard) {
        self.home = home
        self.defaults = defaults
        usageCountingEnabled = defaults?.object(forKey: "usageCounting") == nil || defaults?.bool(forKey: "usageCounting") == true
        let state = home.appendingPathComponent(".tackroom")
        if let data = try? Data(contentsOf: state.appendingPathComponent("agent-visibility.json")) {
            agentVisibility = (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
        }
        self.adapters = adapters ?? Paths.$scopedHome.withValue(home) {
            AdapterConfig.load(from: state.appendingPathComponent("adapters.toml"))
        }
        pluginAliases = SkillNotes(url: state.appendingPathComponent("plugin-aliases.json"))
        self.tagBook = tagBook ?? TagBook(url: state.appendingPathComponent("tags.json"))
        projectList = ProjectList(url: home.appendingPathComponent("Library/Application Support/Tackroom/projects.json"))
        projects = projectList.load()
        docSync = DocSync.load(from: state.appendingPathComponent("docsync.json"))
        pins = Pins(url: state.appendingPathComponent("pins.json"))
        notes = SkillNotes(url: state.appendingPathComponent("notes.json"))
        originMarks = SkillNotes(url: state.appendingPathComponent("origins.json"))
        dismissed = DismissedNotices(url: state.appendingPathComponent("dismissed.json"))
        lastUpdateCheck = defaults?.object(forKey: Self.lastCheckKey) as? Date
        columns = ColumnLayout(defaults: defaults)
        welcomeShown = defaults?.bool(forKey: "welcomeSeen") != true
        let screenCheck = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        let arguments = defaults?.volatileDomain(forName: UserDefaults.argumentDomain)
        if screenCheck, let raw = arguments?["mockListWidth"] as? String, let width = Double(raw), width.isFinite {
            columns.listWidth = min(Self.listRange.upperBound, max(Self.listRange.lowerBound, width))
        }
        let sortSettings = screenCheck ? arguments : nil
        let savedSections = arguments?["sidebarCollapsed"] == nil ? defaults?.stringArray(forKey: "sidebarCollapsed")
            : defaults?.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)?["sidebarCollapsed"] as? [String]
        let launchSections = screenCheck ? (arguments?["sidebarCollapsed"] as? String)?.components(separatedBy: ",") : nil
        sidebarCollapsed = Set((launchSections ?? savedSections ?? []).compactMap(SidebarSection.init(rawValue:)))
        let savedSort = defaults?.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName)
        skillSort = SkillSort(rawValue: (sortSettings?["skillSort"] ?? savedSort?["skillSort"]) as? String ?? "") ?? .smart
        sortReversed = sortSettings?["sortReversed"] != nil
            ? defaults?.bool(forKey: "sortReversed") == true
            : (savedSort?["sortReversed"] as? Bool) ?? false
        let savedTool = defaults?.string(forKey: "skillAssistant").flatMap(SkillAssistant.Tool.init(rawValue:))
        if let savedTool { assistant = savedAssistant(savedTool) }
        refreshAssistants()
        if savedTool == nil, let first = SkillAssistant.Tool.allCases.first(where: installedAssistants.contains) {
            assistant = savedAssistant(first)
        }
        guard let defaults else { return }
        assistMerge = savedTool != nil && defaults.bool(forKey: "assistMerge")
        // `-selectSkill <name>` / `-selectAgent <id>` on launch, for checking screens.
        if let agent = defaults.string(forKey: "selectAgent") { selection = .agent(agent) }
        if defaults.bool(forKey: "selectActivity") { selection = .activity }
        if defaults.bool(forKey: "selectUpdates") { selection = .updates }
        launchProposalID = defaults.string(forKey: "selectProposal")
        if launchProposalID != nil || defaults.bool(forKey: "selectProposals") { selection = .proposals }
        if defaults.bool(forKey: "selectMCP") { selection = .mcp }
        if defaults.bool(forKey: "selectDocs") { selection = .docs }
        if let tag = defaults.string(forKey: "selectTag") { selection = .tag(tag) }
        if defaults.bool(forKey: "selectUntagged") { selection = .untagged }
        // `-listSearch <text>` starts the list filtered (stand-in home only).
        if Paths.standInHome() != nil, let q = defaults.string(forKey: "listSearch") { searchText = q }
        if Paths.standInHome() != nil, defaults.bool(forKey: "showCreate") { showingCreate = true }
        // `-paletteQuery <text>` opens ⌘K with that text (stand-in home only).
        if Paths.standInHome() != nil, defaults.string(forKey: "paletteQuery") != nil { paletteShown = true }
        if let project = defaults.string(forKey: "selectProject"), let p = projects.first(where: { $0.name == project }) {
            selection = .project(p.id)
        }
        pendingSkill = defaults.string(forKey: "selectSkill")
        if defaults.bool(forKey: "showAttention") { listFilter = .attention }
        demoAutoTag = screenCheck && defaults.bool(forKey: "showAutoTag")
        if screenCheck, defaults.bool(forKey: "showManual") { listFilter = .manual }
        if defaults.bool(forKey: "showUnmanaged") { manageFilter = .unmanaged }
        if let query = defaults.string(forKey: "activitySearch") { activitySearch = query }
        activitySkill = defaults.string(forKey: "activitySkill")
        // Screen checks in a stand-in home only: `-proposeAdopt <name>` opens that
        // preview after the first scan; `-autoConfirm <seconds>` then confirms it.
        if Paths.standInHome() != nil {
            if defaults.bool(forKey: "selectShared") { selection = .shared }
            demoShared = defaults.string(forKey: "proposeShared")
            demoVersion = defaults.string(forKey: "proposeVersion")
            demoAdopt = defaults.string(forKey: "proposeAdopt")
            demoVariant = defaults.string(forKey: "proposeVariant")
            demoAdaptation = defaults.string(forKey: "showAdaptation")
            demoProject = defaults.string(forKey: "proposeProject")
            demoPack = defaults.string(forKey: "proposePack")
            demoPackMember = defaults.string(forKey: "selectPack")
            // `-multiSelect a,b` opens with several skills picked.
            if let list = defaults.string(forKey: "multiSelect") { selectedSkills = Set(list.split(separator: ",").map(String.init)) }
            demoConfirmAfter = Paths.isIsolatedStandInHome(home) ? defaults.double(forKey: "autoConfirm") : 0
            demoInstall = defaults.string(forKey: "showInstall")
            demoDelete = defaults.string(forKey: "proposeDelete")
        }
    }

    private func verificationPlan() -> Plan? {
        guard Paths.standInHome() != nil else { return nil }
        let ops = operations
        defer { demoAdopt = nil; demoProject = nil; demoVariant = nil; demoPack = nil; demoAdaptation = nil; demoShared = nil; demoVersion = nil }
        if !launchSelectionApplied, let name = pendingSkill, let defaults {
            if Paths.isIsolatedStandInHome(home), let choice = defaults.string(forKey: "proposeProjectSkill"),
               let group = detailGroup(named: name, in: selection ?? .overview) {
                if case .project(let folder) = management(of: group, in: selection ?? .overview),
                   ["manage", "copy"].contains(choice) {
                    return ops.planManageProjectSkill(folder, globalCopy: choice == "copy").made(with: ops)
                }
                if let owner = group.projectOwner, owner.entry.managedInPlace,
                   let action = ["record": ProjectVersionAction.record, "restore": .restore, "stop": .stop][choice] {
                    return ops.planProjectVersion(name, project: owner.project, entry: owner.entry, action: action).made(with: ops)
                }
            }
            if Paths.isIsolatedStandInHome(home), let request = defaults.string(forKey: "proposeDistribution"),
               let group = detailGroup(named: name, in: .overview) {
                if request == "undo", let last = activity.first, last.isAbout(name), case .versionChange = last.op {
                    return ops.planUndo(last).made(with: ops)
                }
                if ["revert", "promote"].contains(request), let wanted = defaults.string(forKey: "showSheet") {
                    let sheets = versionSheets(group)
                    guard let selected = sheets.first(where: { $0.matches(wanted) }), !selected.isShared,
                          request == "revert" || selected.isStray, let shared = sheets.first(where: \.isShared) else { return nil }
                    return selected.plan(for: group, shared: shared.copy, promote: request == "promote", ops: ops).made(with: ops)
                }
                if request == "consolidate" { return ops.planConsolidateCopies(group).made(with: ops) }
                let parts = request.split(separator: "@").map(String.init)
                guard parts.count == 2 else { return nil }
                switch parts[0] {
                case "only": return ops.planOnly(name, harness: parts[1]).made(with: ops)
                case "fork": return ops.planIndependentVersion(name, harness: parts[1]).made(with: ops)
                case "merge": return ops.planMergeIndependentVersion(name, harness: parts[1]).made(with: ops)
                case "reset": return ops.planResetVariant(name, harness: parts[1]).made(with: ops)
                default: return nil
                }
            }
            if let input = defaults.string(forKey: "proposeSwitch") {
                let parts = input.split(separator: "@").map(String.init)
                guard parts.count == 2, ["on", "off"].contains(parts[1]) else { return nil }
                return ops.planToggle(name, harness: parts[0], on: parts[1] == "on").made(with: ops)
            }
            if let target = defaults.string(forKey: "repairFrom"), let group = singleGroup(named: name, in: .global) {
                return ops.planRepairBrokenLinks(group, targetPath: target).made(with: ops)
            }
        }
        if let side = demoVersion, ["left", "right"].contains(side), let name = pendingSkill,
           let group = detailGroup(named: name, in: selection ?? .overview), let pair = group.differingPair,
           let keep = (side == "left" ? pair.left : pair.right).copy.resolvedPath {
            return ops.planUseOneCopy(group, keepPath: keep).made(with: ops)
        }
        if let input = demoShared {
            let parts = input.split(separator: "@").map(String.init)
            guard parts.count == 2, let pack = packs[parts[0]] else { return nil }
            switch parts[1] {
            case "adopt": return ops.planAdoptSharedCopies(unclaimedSharedCopies(pack.members), pack: pack).made(with: ops)
            case "off", "on": return ops.planPackToggle(pack, harness: SharedSkills.id, on: parts[1] == "on").made(with: ops)
            default: return nil
            }
        }
        if let input = demoAdaptation {
            let parts = input.split(separator: "@").map(String.init)
            if parts.count == 2, lock.skills[parts[0]] != nil, let agent = adapter(parts[1]) {
                adaptation = AdaptationRequest(name: parts[0], agent: agent)
            }
            return nil
        }
        if let name = demoAdopt, let group = group(named: name, in: .overview) {
            let plan = ops.planAdopt(group)
            if let review = plan.adoptionReview, let choice = defaults?.integer(forKey: "permissionCopy"),
               choice > 0, review.paths.indices.contains(choice - 1) {
                return ops.planAdopt(group, reviewing: review, sourcePath: review.paths[choice - 1]).made(with: ops)
            }
            return plan.made(with: ops)
        }
        if let pack = demoPack {
            let found = SkillFinder.find(in: pack)
            return ops.planInstallSelection(found, harnesses: ["claude-code"], source: "local:" + pack).made(with: ops)
        }
        let parts = (demoProject ?? demoVariant ?? "").split(separator: "@").map(String.init)
        guard parts.count == 2 else { return nil }
        if demoProject != nil {
            guard let project = projects.first else { return nil }
            let change = ToggleChange(name: parts[0], harness: parts[1], on: true)
            return ops.planProjectToggle([change], project: project).made(with: ops)
        }
        return ops.planVariant(parts[0], harness: parts[1]).made(with: ops)
    }

    private var demoAutoTag = false
    var demoAdopt: String?
    private var demoVariant: String?
    private var demoAdaptation: String?
    private var demoProject: String?
    private var demoPack: String?
    private var demoShared: String?
    private var demoVersion: String?
    private var demoPackMember: String?
    var demoConfirmAfter: Double = 0
    var demoInstall: String?
    var demoDelete: String?

    /// Applied after the first scan, because selection changes clear it.
    var pendingSkill: String?

    // MARK: Scanning

    func refresh(forceUsage: Bool = false) async {
        await refresh(.full(forceUsage: forceUsage))
    }

    private func refresh(_ scope: RefreshScope) async {
        guard !isScanning else {
            queuedRefresh = queuedRefresh?.merging(scope) ?? scope
            return
        }
        isScanning = true
        var next: RefreshScope? = scope
        while let current = next {
            await Paths.$scopedHome.withValue(home) {
                switch current {
                case .full(let forceUsage): await scanAndPublish(forceUsage: forceUsage)
                case .switches(let changes):
                    if watcher != nil { scanEventID = FSEventsGetCurrentEventId() }
                    await refreshSwitches(changes)
                    startWatching()
                }
            }
            next = queuedRefresh
            queuedRefresh = nil
        }
        isScanning = false
    }

    private var skillTextRead: Task<Void, Never>?
    private var mcpRead: Task<Void, Never>?
    var docRead: Task<Void, Never>?

    private func scanAndPublish(forceUsage: Bool) async {
        skillTextRead?.cancel()
        mcpRead?.cancel()
        docRead?.cancel()
        // 已在進行的掃描可能仍含被刪除的列。只有寫入後開始的完整掃描能接手選取。
        let deletion = selectionAfterDelete
        selectionAfterDelete = nil
        // 卡片或結果仍在時，膠囊不會顯示自動掃描。慢掃描也不必逐步通知所有按鈕。
        let automatic = hasScanned && !forceUsage
        let covered = automatic && (parting != nil || toast != nil || deletion != nil)
        let scan = covered ? nil : progress.begin(L("正在掃描技能與專案…"),
                                                  priority: automatic ? .background : .foreground, at: WorkPlace.scan)
        refreshAssistants()
        let eventID = FSEventsGetCurrentEventId()
        let store = operations.store
        let adapters = AdapterConfig.load(from: home.appendingPathComponent(".tackroom/adapters.toml"))
        let temporaryProject = installSpotlightProject.flatMap { candidate in
            projects.contains(where: { $0.id == candidate.id }) ? nil : candidate
        }
        let scannedProjects = projects + (temporaryProject.map { [$0] } ?? [])
        let total = scannedProjects.count + 4
        if let scan { progress.report(scan, completed: 0, total: total) }
        let scanProgress = progress
        let (global, perProject, lock, drifted, activity, undoableBatches, interrupted, receipts, flatRepairError) = await detachedInHome(priority: .userInitiated) {
            let ops = Operations(store: store, adapters: adapters)
            var repairError: String?
            do {
                try ops.repairLegacyFlatLinks()
                try ops.repairNestedOpenCodeEntries()
            } catch { repairError = error.localizedDescription }
            let global = Inventory.scan(adapters: adapters)
            var perProject: [UUID: ProjectScan] = [:]
            if let scan { Task { @MainActor in scanProgress.report(scan, completed: 1, total: total) } }
            for (index, project) in scannedProjects.enumerated() {
                let (access, results) = Inventory.scan(project: project, adapters: adapters)
                perProject[project.id] = ProjectScan(access: access, results: results)
                if let scan { Task { @MainActor in scanProgress.report(scan, completed: index + 2, total: total) } }
            }
            let lock = store.readLock()
            let receipts = ProjectReceipts(store: ops.store, adapters: ops.adapters, registered: scannedProjects)
            let activity = Activity.load(store: store)
            return (global, perProject, lock, store.driftedNames(lock), activity, Activity.undoableBatches(in: activity, store: store),
                    ops.pendingPlan(), receipts, repairError)
        }.value
        if let scan { progress.report(scan, completed: total - 2, total: total) }
        if let flatRepairError { errorMessage = flatRepairError }
        let lockNow = lock
        let requestedOrigins = Set(provenanceCache.keys.map(\.name))
        let requestedDates = Set(dateCache.keys)
        let visibility = agentVisibility, marksURL = originMarks.url
        let (storedCopies, metadata, files) = await detachedInHome(priority: .userInitiated) {
            var out: [String: SkillCopy] = [:]
            for (name, entry) in lockNow.skills {
                if let copy = store.storedCopy(of: name, entry: entry) {
                    out[name] = copy
                }
            }
            let files = Set((global.flatMap(\.placements) + perProject.values.flatMap { $0.results.flatMap(\.placements) })
                .compactMap(\.copy.skillFile) + out.values.compactMap(\.skillFile))
            let metadata = ScanMetadata(global: global, lock: lockNow, visibility: visibility, marksURL: marksURL,
                                        requestedOrigins: requestedOrigins, requestedDates: requestedDates.intersection(files))
            return (out, metadata, files)
        }.value
        if let scan { progress.report(scan, completed: total - 1, total: total) }
        // What each SKILL.md says, so search also finds words inside it.
        skillTextRead = Task {
            let contents = await tracked(L("正在讀取技能內容…"), priority: .utility) { () -> [String: String] in
                var out: [String: String] = [:]
                for file in files {
                    guard let handle = FileHandle(forReadingAtPath: file) else { continue }
                    defer { try? handle.close() }
                    let data = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
                    out[file] = String(decoding: data, as: UTF8.self)
                }
                return out
            }.value
            guard !Task.isCancelled else { return }
            self.skillText = contents
        }
        let mcpProjects = self.projects
        let mcpAdapters = adapters
        let mcpHome = home
        let firstScan = !hasScanned
        mcpRead = Task {
            let servers = await tracked(L("正在讀取 MCP 設定…"), priority: .utility, at: WorkPlace.mcpRead) {
                var all = MCPInventory.scan(adapters: mcpAdapters, home: mcpHome)
                for p in mcpProjects {
                    let (_, found) = p.withAccess { path, access -> (ProjectAccess, [MCPServer]) in
                        guard access == .ok else { return (access, []) }
                        var q = p; q.path = path
                        return (access, MCPInventory.scan(adapters: mcpAdapters, project: q, home: mcpHome).filter { $0.scope == .project })
                    }
                    all += found
                }
                return all
            }.value
            guard !Task.isCancelled else { return }
            if firstScan || self.mcpServers != servers { self.mcpServers = servers }
        }
        let queue = proposalQueue
        let proposalOps = Operations(store: operations.store, adapters: adapters, home: home)
        self.proposals = await detachedInHome { (try? queue.refreshed(operations: proposalOps)) ?? queue.all() }.value
        if let deletion {
            let existing = Set(global.flatMap(\.placements).filter { !$0.isHarnessOwned }.map(\.copy.name))
            let projectCopies = perProject.values.flatMap { $0.results.flatMap(\.placements) }.filter { $0.scope == .project }
            await stageDeletion(deletion, surviving: existing.union(projectCopies.map(\.copy.name)).union(lock.skills.keys))
            for section in deletion.review.sections where !section.keeping.isEmpty {
                remainingReaders[section.name] = Set(section.keeping.map(\.id))
            }
        }
        if !remainingReaders.isEmpty {
            let current = Dictionary(grouping: global.flatMap(\.placements).filter { $0.state.isActive }, by: \.copy.name)
            remainingReaders = remainingReaders.filter { name, readers in
                lock.skills[name] == nil && Set((current[name] ?? []).map(\.harnessID)) == readers
            }
        }
        // Rows a confirmed change removed leave the list gently instead of vanishing.
        let animated = (animateNextScan || deletion != nil) && !Theme.reduceMotion
        animateNextScan = false
        withAnimation(animated ? (deletion == nil ? Theme.ease : .easeInOut(duration: 0.21)) : nil) {
            // 保管區、收據和清單取自同次掃描，等非同步讀取都結束再一起更新。
            self.storedCopies = storedCopies
            self.projectReceipts = receipts
            self.adapters = adapters
            self.lock = lock
            dateCache = metadata.dates
            realpathCache = [:]
            installedDates = [:]
            scriptCache = [:]
            tagBook = TagBook(url: tagBook.url)
            pins = Pins()
            notes = SkillNotes(url: notes.url)
            familyKeys = [:]
            skillsShLock = nil
            originMarks = SkillNotes(url: originMarks.url)
            provenanceRecords = metadata.records
            provenanceCache = metadata.origins
            moveLegacyTags()
            // Newly changed outside Tackroom: note it once (source unknown). On the
            // first scan, skip names already noted earlier.
            let alreadyNoted = hasScanned ? self.drifted : Set(ExternalLog().load().map(\.name))
            externalLog = ExternalLog().record(newlyDrifted: drifted.subtracting(alreadyNoted).sorted())
            self.drifted = drifted
            self.activity = activity
            self.undoableActivityBatches = undoableBatches
            self.interrupted = interrupted
            self.globalResults = global
            self.projectScans = perProject
            // 詳情依掃描時間更新。和清單一起發佈，避免另一次通知迫使 SwiftUI 先計算舊畫面。
            self.hasScanned = true
            scanEventID = eventID
            self.lastScan = Date()
            if let deletion, interactionStamp == deletion.interaction, picks.now == deletion.original,
               selection == deletion.page {
                let selected = deletion.original.skill
                let pickedMember = selected.map { deletion.review.names.contains($0) } ?? false
                let transfer = selected == nil && deletion.original.doc == nil && deletion.original.pack == deletion.review.pack?.id
                if isMultiSelecting || transfer || (pickedMember && !visibleGroups(in: deletion.page).contains { $0.name == selected }) {
                    picks.now = deletion.next
                }
            }
        }
        if let deletion { finishDeletion(deletion) }
        if let temporaryProject, installSpotlightProject?.id != temporaryProject.id {
            self.projectScans[temporaryProject.id] = nil
        }
        refreshUsage(force: forceUsage)
        recomputeUnused()
        refreshDocs()
        if let scan { progress.finish(scan) }
        // Updates that were just applied, skipped or pinned drop out at once;
        // then everything is compared again with the files as they are now.
        let updateStore = operations.store
        // After a confirmed change the applied row folds away and the next moves up.
        withAnimation(animated ? Theme.settle : nil) {
            updates.removeAll { update in
                if let project = update.project {
                    return !projects.contains(where: { $0.id == project.id }) || !Self.keepsUpdate(update, in: updateStore.readProjectLock(project))
                }
                return !Self.keepsUpdate(update, in: lock)
            }
        }
        if updateTimerStarted { checkUpdates(fetch: false) }
        startDailyChecks()
        startWatching()
        if let plan = verificationPlan() {
            proposal = plan
            if demoConfirmAfter > 0 {
                let wait = demoConfirmAfter
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(wait))
                    if plan.blocker == nil { self.confirmProposal(plan) }
                }
            }
        }
        // `-proposeDelete a,b` opens the delete preview (with `-autoConfirm`, confirms it);
        // `-proposeDelete name@2` opens 「從 agent 移除」's second choice instead.
        if let list = demoDelete, let at = list.firstIndex(of: "@"), let index = Int(list[list.index(after: at)...]),
           let group = detailGroup(named: String(list[..<at]), in: .overview) {
            demoDelete = nil
            let choices = removalChoices(group, in: .overview)
            if choices.indices.contains(index - 1) { choices[index - 1].run() }
        }
        if let list = demoDelete {
            demoDelete = nil
            let names = list.split(separator: ",").map(String.init)
            let pack = list.hasPrefix("pack:") ? packs[String(list.dropFirst(5))] : nil
            let ops = operations, groups = deletableGroups(pack?.members ?? names, in: .overview), wait = demoConfirmAfter
            Task { @MainActor in
                let review = await tracked(L("正在準備刪除預覽…")) { ops.prepareDelete(groups, pack: pack) }.value
                proposal = review.confirmation
                deleteReview = review
                guard wait > 0 else { return }
                try? await Task.sleep(for: .seconds(wait))
                guard review.confirmation.blocker == nil, self.proposal == review.confirmation else { return }
                progress.pressing(WorkPlace.preview("pill:" + (review.confirmation.confirmTitle ?? L("確認")))) {
                    self.confirmProposal(review.confirmation)
                }
            }
        }
        if let path = demoInstall {
            demoInstall = nil
            installSource = path.hasPrefix("https://github.com/") ? URL(string: path) : URL(fileURLWithPath: path)
            showingInstall = true
        }
        // Screen check in a stand-in home: `-selectSkills a,b,c` opens with several picked.
        if !launchSelectionApplied, Paths.standInHome() != nil,
           let list = UserDefaults.standard.string(forKey: "selectSkills") {
            launchSelectionApplied = true
            let names = Set(list.split(separator: ",").map(String.init))
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.5))
                self.selectedSkills = names
            }
        }
        if demoAutoTag {
            demoAutoTag = false
            openAutoTag()
        }
        if let member = demoPackMember, let group = singleGroup(named: member, in: selection ?? .overview),
           let id = packID(for: group) {
            demoPackMember = nil
            selectPack(id)
        }
        if let pending = pendingSkill {
            pendingSkill = nil
            // `-selectDelay <seconds>` waits first, so the opening can be recorded.
            let delay = defaults?.double(forKey: "selectDelay") ?? 0
            Task { @MainActor in
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                self.selectedSkill = pending
            }
        }
    }

    private var launchSelectionApplied = false

    /// Disk lookups the list and detail repeat on every redraw; cleared on each scan.
    let installDateFormatter = ISO8601DateFormatter()
    var installedDates: [String: Date?] = [:]
    var dateCache: [String: Date?] = [:]
    /// Resolved folder paths, until the next scan (views compare them many times per update).
    var realpathCache: [String: String] = [:]

    /// Whether two paths are the same folder once links are followed.
    func samePlace(_ a: String, _ b: String) -> Bool {
        func resolved(_ path: String) -> String {
            if let hit = realpathCache[path] { return hit }
            let real = Paths.realpath(path) ?? path
            realpathCache[path] = real
            return real
        }
        return resolved(a) == resolved(b)
    }
    var scriptCache: [String: Int] = [:]
    var familyKeys: [String: String?] = [:]
    var skillsShLock: SkillsShLock?
    var provenanceRecords: ProvenanceRecords?
    var provenanceCache: [OriginKey: SkillProvenance] = [:]

    let columns: ColumnLayout
    var statusController: StatusController?
    /// Set by the main window so the menu bar can bring it back after it was closed.
    var openMain: (() -> Void)?
    /// Set by the main window: opens Settings (used by the screen check).
    var openSettings: (() -> Void)?

    // MARK: What a page shows

    /// 同一個專案可能被幾個 agent 讀取，仍只列一次。未納管的副本也有專案 ID。
    func projectNames(for group: SkillGroup) -> [String] {
        guard group.hasProjectCopy else { return [] }
        let ids = Set(group.placements.filter { $0.scope == .project }.compactMap(\.projectID))
        let names = ids.compactMap { project($0)?.name }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return names.isEmpty ? [group.projectOwner?.project.name ?? L("專案")] : names
    }

    func scopeLabels(for group: SkillGroup) -> [String] {
        let names = projectNames(for: group)
        let global = names.isEmpty || group.placements.contains { $0.scope == .global }
        return global ? [L("全域")] + names : names
    }

    func groups(for item: SidebarItem, search: Bool = true) -> [SkillGroup] {
        if item == .untagged {
            return groups(for: .overview, search: search).filter { tag(of: $0.name) == nil }
        }
        var groups = inventoryGroups(for: item)
        decorate(&groups, in: item)
        if search, !searchText.isEmpty {
            groups = groups.filter { searchHit(for: $0, in: item) != nil }
        }
        return groups
    }

    /// 側欄計數只需要掃描和庫存結果，無需逐一比對管理狀態和使用紀錄。
    func inventoryGroups(for item: SidebarItem) -> [SkillGroup] {
        var groups = scannedGroups(for: item)
        if keepsStoredCopies(item), !storedCopies.isEmpty {
            let present = Set(groups.map(\.name))
            let tagged = taggedNames(item)
            for (name, copy) in storedCopies where showsStoredSkill(name) && !present.contains(name) && (tagged?.contains(name) ?? true) {
                groups.append(SkillGroup(name: name, description: copy.description, placements: [], issues: [], stored: copy))
            }
            // Overview.groups 已按名稱排序，只有補入未啟用的副本才需重排。
            if groups.count > present.count {
                groups.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        return groups
    }

    /// One skill as `groups(for:search: false)` would give it, without working
    /// out every other skill on the page. Menus and the detail pane ask for
    /// single skills many times per update, once for each row.
    func singleGroup(named name: String, in item: SidebarItem) -> SkillGroup? {
        if item == .untagged {
            return tag(of: name) == nil ? singleGroup(named: name, in: .overview) : nil
        }
        var found = scannedGroups(for: item).first { $0.name == name }
        if found == nil, keepsStoredCopies(item), showsStoredSkill(name), let copy = storedCopies[name], taggedNames(item)?.contains(name) ?? true {
            found = SkillGroup(name: name, description: copy.description, placements: [], issues: [], stored: copy)
        }
        guard let found else { return nil }
        var one = [found]
        decorate(&one, in: item)
        return one[0]
    }

    /// The skills found on disk for a page, grouped by name (cached until the next scan).
    private func scannedGroups(for item: SidebarItem) -> [SkillGroup] {
        let visibility = agentVisibility
        if let cached = groupCache[item] { return cached }
        let order = adapters.map(\.id)
        var placements: [Placement]
        switch item {
        case .overview:
            placements = globalResults.flatMap(\.placements)
            for scan in projectScans.values {
                placements += scan.results.flatMap(\.placements).filter { $0.scope == .project }
            }
        case .global:
            placements = globalResults.flatMap(\.placements)
        case .shared:
            let groups = scannedGroups(for: .global).filter { sharedCopies[$0.name] != nil }
            groupCache[item] = groups
            return groups
        case .project(let id):
            placements = projectScans[id]?.results.flatMap(\.placements) ?? []
        case .agent(let id):
            placements = globalResults.first { $0.adapter.id == id }?.placements ?? []
        case .activity, .updates, .proposals, .mcp, .docs, .untagged:
            placements = []
        case .tag(let name):
            // Same places as the overview (global and projects), so the count and the page agree.
            let names = tagBook.skills(tagged: name)
            placements = globalResults.flatMap(\.placements).filter { names.contains($0.copy.name) }
            for scan in projectScans.values {
                placements += scan.results.flatMap(\.placements).filter { $0.scope == .project && names.contains($0.copy.name) }
            }
        }
        placements.removeAll { visibility[$0.harnessID] == false }
        let groups = Overview.groups(placements: placements, harnessOrder: order, lock: lock, store: operations.store)
        groupCache[item] = groups
        return groups
    }

    /// Managed skills that no agent has on right now still belong in these lists.
    private func keepsStoredCopies(_ item: SidebarItem) -> Bool {
        switch item { case .overview, .global, .tag, .project: return true; default: return false }
    }

    private func taggedNames(_ item: SidebarItem) -> Set<String>? {
        if case .tag(let t) = item { return Set(tagBook.skills(tagged: t)) } else { return nil }
    }

    /// Management, drift and use, which change without a rescan.
    private func decorate(_ groups: inout [SkillGroup], in item: SidebarItem) {
        let scope: String? = { if case .project(let id) = item { return project(id)?.path }; return nil }()
        for i in groups.indices {
            let global = lock.skills[groups[i].name]
            if scope != nil || global == nil {
                groups[i].projectOwner = projectReceipts.owner(of: groups[i], at: scope)
            }
            let deployed = global?.projectDeployments?.contains { deployment in
                groups[i].placements.contains { deployment.matches($0) }
            } == true
            groups[i].managementEntry = groups[i].projectOwner?.entry ?? (scope != nil && groups[i].hasProjectCopy && !deployed ? nil : global)
        }
        for i in groups.indices where !item.isProject && drifted.contains(groups[i].name) { groups[i].issues.append(.drifted) }
        // Judged once from the overview (see `recomputeUnused`), so every page agrees.
        if usageCounting && !item.isProject {
            for i in groups.indices where unusedNames.contains(groups[i].name) { groups[i].issues.append(.unused) }
        }
    }

    func group(named name: String, in item: SidebarItem) -> SkillGroup? {
        groups(for: item).first { $0.name == name }
    }

    /// The whole picture of one skill for the detail pane: every agent's real
    /// state, whichever page (agent, tag, search) it was opened from.
    func detailGroup(named name: String, in item: SidebarItem) -> SkillGroup? {
        let scope: SidebarItem
        switch item {
        case .project, .global, .shared: scope = item
        default: scope = spotlightInstallations[name].map { $0.projectID == nil } == true ? .global : .overview
        }
        guard var group = singleGroup(named: name, in: scope) else { return nil }
        if let installed = spotlightInstallations[name], installed.matches(group) {
            group.description = installed.copy.description
        }
        return group
    }

    func copyStatus(_ placement: Placement) -> String {
        let managed = projectReceipts.owner(of: placement) != nil || lock.skills[placement.copy.name].map {
            operations.store.managesGlobalCopy(placement, entry: $0) || operations.store.deploymentSource(placement, entry: $0) != nil
        } == true
        let scope = placement.scope == .project ? L("專案") : L("全域")
        return scope + " · " + (managed ? L("已管理") : L("未管理"))
    }

    func isManaged(_ name: String) -> Bool { lock.skills[name] != nil }

    /// Each managed skill's copy in the store (read on every scan).
    @Changing var storedCopies: [String: SkillCopy] = [:]

    // MARK: Writing

    /// Settings changed an agent's folder: previews for the old one no longer apply.
    func agentFoldersChanged() {
        proposal = nil
        Task { await refresh() }
    }

    /// The plan was worked out with other folder settings than the ones in
    /// use now, or the settings on disk are newer than the ones last read.
    /// Plans from the app are marked (`made(with:)`); unmarked ones are
    /// checked by the operations themselves.
    func planUsesOldFolders(_ plan: Plan) -> Bool {
        operations.planUsesOldFolders(plan)
    }

    var directWriteBlocked: Bool {
        isWriting || proposal != nil || updateBatch != nil || packConflictReview != nil
    }

    /// 新的預覽取代舊的請求。已經顯示的確認卡只能由原操作確認或取消。
    func claimPreview(creating: Bool = false) -> UUID? {
        guard !directWriteBlocked, !showingInstall, showingCreate == creating else { return nil }
        packPreviewID = nil
        let id = UUID()
        previewID = id
        return id
    }

    func finishPreview(_ id: UUID, creating: Bool = false) -> Bool {
        guard previewID == id else { return false }
        previewID = nil
        return !directWriteBlocked && !showingInstall && showingCreate == creating
    }

    /// Shows a plan for the user to confirm.
    /// `at` names the control that asked (`WorkPlace.preview`): it turns while the
    /// preview is made. Without one, a preview shows only if it runs past 0.2 s.
    func propose(toggle: ToggleChange? = nil, next: SkillFollowUp? = nil, at place: String? = nil,
                 _ make: @escaping @Sendable (Operations) -> Plan) {
        guard let request = claimPreview() else { return }
        let ops = operations, place = place ?? progress.takePressed()
        pendingToggle = toggle
        Task {
            guard previewID == request else { return }
            let plan = await tracked(L("正在準備變更預覽…"), at: place, quiet: true) { make(ops).made(with: ops) }.value
            if let place { progress.endWithoutCheck(at: place) }
            guard finishPreview(request) else { return }
            proposal = plan
            skillFollowUp = next
        }
    }

    func cancelProposal(_ plan: Plan) {
        guard proposal == plan else { return }
        let reopenCreate = createDraft.returnToForm(from: plan)
        proposal = nil
        if reopenCreate { showingCreate = true }
    }

    /// Share the same recovery and folder checks for single and batch writes.
    func beginWrite(_ plans: [Plan], confirmingBatch batchID: UUID? = nil,
                    then done: (@MainActor (Error?) -> Void)? = nil) -> Bool {
        guard !isWriting, packConflictReview == nil, batchID == updateBatch?.id,
              proposal == nil || (plans.count == 1 && plans.first == proposal) else {
            done?(TackroomError.conflict(waitReason))
            return false
        }
        if let pending = interrupted {
            revisitRecovery()
            proposal = nil
            done?(TackroomError.conflict(pending.blocker ?? pending.title))
            return false
        }
        if plans.contains(where: { planUsesOldFolders($0) }) {
            proposal = nil
            let message = Operations.agentFoldersChangedMessage
            errorMessage = message
            done?(TackroomError.conflict(message))
            Task { await refresh() }
            return false
        }
        isWriting = true
        if cardsOnScreen > 0, proposal != nil || updateBatch != nil {
            parting = Parting(plan: proposal, batch: updateBatch)
        }
        proposal = nil
        updateBatch = nil
        releaseUpdatePin(for: plans)
        return true
    }

    /// Acting on the pinned update ends the pin: once applied it gives way to the next one.
    func releaseUpdatePin(for plans: [Plan]) {
        if let pinned = updateSelection?.name, plans.contains(where: { $0.op.actsOnUpdate(named: pinned) }) {
            updateSelectionPinned = false
        }
    }

    func run(_ plan: Plan, approving request: Proposal? = nil, at place: String? = nil,
             confirmingCard: Bool = false, then done: (@MainActor (Error?) -> Void)? = nil) {
        guard confirmingCard ? proposal == plan : !directWriteBlocked else {
            done?(TackroomError.conflict(waitReason))
            return
        }
        if let reason = plan.blocker {
            let subject = changeResult(of: plan, approving: request != nil).0
            reportFailure(reason, on: subject, title: plan.title, update: retainedUpdate(for: subject)?.candidate,
                          canRetry: plan.op.isUpdateWrite)
            done?(TackroomError.conflict(reason))
            return
        }
        let place = place ?? progress.takePressed()
        let next = proposal == plan ? skillFollowUp : nil
        let launches = proposal == plan ? mcpInputs : [:]
        let origin = selection, originPage = resultPage
        let (subject, words) = changeResult(of: plan, approving: request != nil)
        let retained = retainedUpdate(for: subject)
        guard beginWrite([plan], then: done) else { return }
        let interaction = interactionStamp, handoff = skillActionStamp
        let queue = proposalQueue
        let ops = operations
        Task {
            let result: Result<TagBook?, Error> = await tracked(plan.title, writing: true, at: place) {
                do {
                    if let request {
                        if case .tag = request.kind { return .success(try queue.approveTag(request, operations: ops)) }
                        try queue.approve(request, plan: plan, operations: ops)
                    } else if plan.mcpFiles != nil {
                        try ops.execute(plan, mcpLaunches: launches)
                    } else {
                        try ops.execute(plan)
                    }
                    return .success(nil)
                } catch { return .failure(error) }
            }.value
            isWriting = false
            switch result {
            case .failure(let error):
                if let check = packChecks.first(where: { $0.wasReviewed(in: plan) }) {
                    packIssues[check.id] = error.localizedDescription
                } else {
                    reportFailure(error.localizedDescription, on: subject, title: plan.title,
                                  update: retained?.candidate, canRetry: plan.op.isUpdateWrite, origin: originPage)
                }
                done?(error)
            case .success(let book):
                // 同一列納管後留在原處。勾號由確認鈕播放，內容不必跟著整頁移動。
                let staysInPlace = parting?.plan == plan && parting?.adopting != nil
                    && parting?.adopting == selectedSkill && listFilter == .all
                    && manageFilter == .all && skillQuery.text.isEmpty
                if !staysInPlace { animateNextScan = true }
                finishPackReview(plan)
                if let book { tagBook = TagBook(url: book.url) }
                resolveFailure(on: subject)
                let subject = origin == selection ? subject : nil
                switch plan.op {
                case .projectSetting, .setting:
                    showToast(plan.title, plain: true, on: subject, saying: words, retained: retained)
                case .adopt, .update, .projectUpdate, .editDoc:
                    showChangeWithUndo(plan.title, activityTitle: plan.title, on: subject, saying: words,
                                       operation: plan.op, retained: retained, undoName: undoName(of: plan, approving: request != nil))
                case .versionChange:
                    showToast(plan.title, matching: plan.op, on: subject, saying: words,
                              undoName: undoName(of: plan, approving: request != nil))
                default:
                    showToast(plan.title, on: subject, saying: words, undoName: undoName(of: plan, approving: request != nil))
                }
                done?(nil)
                if case .toggle(let name, let harness, let on) = plan.op, hasScanned, request == nil {
                    await refresh(.switches([ToggleChange(name: name, harness: harness, on: on)]))
                } else if let next {
                    if await refreshForSkillAction(handoff) { continueSkillAction(next) }
                } else {
                    await refreshAfterInstalling([plan], interaction: interaction)
                }
                return
            }
            await refresh()
        }
    }

    // MARK: Watching for outside changes (M4)

    @Changing var externalLog: [ExternalLog.Entry] = []
    var watcher: FolderWatcher?
    var changeTask: Task<Void, Never>?

    /// Rescans soon after any change in an agent folder or the store.
    func startWatching() {
        // Resolve the folders (which reads the disk) off the main thread. The
        // new subscription replays every change since the last scan began, so
        // nothing between that scan and now is missed.
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self else { return }
            let (wanted, roots, home) = self.watchedLocations()
            let next = await Task.detached(priority: .userInitiated) {
                var next = FolderWatcher.Locations.resolve(wanted, projectRoots: roots, home: home)
                next.history = Paths.realpath(home.appendingPathComponent(".tackroom/store/.git").path)
                return next
            }.value
            guard !Task.isCancelled else { return }
            if self.watcher == nil {
                self.watcher = FolderWatcher(externalChanges: { [weak self] change in
                    Task { @MainActor in self?.folderChanged(change) }
                })
            }
            if self.watcher?.watch(next, since: self.scanEventID) == true, self.watcher?.needsCatchUp == true {
                self.folderChanged()
            }
        }
    }
    private var watchTask: Task<Void, Never>?

    /// The file-system event just before the last scan read the disk.
    private var scanEventID: FSEventStreamEventId?

    func watchedLocations() -> (Set<String>, Set<String>, URL) {
        Paths.$scopedHome.withValue(home) { scopedWatchLocations() }
    }

    private func scopedWatchLocations() -> (Set<String>, Set<String>, URL) {
        let adapterPaths = adapters.flatMap { adapter in
            // Codex lists a cache directory here, where unrelated writes would trigger rescans.
            let pluginFiles = adapter.id == DefaultAdapters.codex.id ? [] : adapter.mcpPluginFiles
            return adapter.globalRoots.map(\.path) + adapter.mcpFiles + pluginFiles
        }
        let paths = (adapterPaths + AgentDocs.globalFiles + ClaudePlugins.inputs).map(Paths.expand) + GeminiTrust.watchedInputs
                    + [operations.store.root.path, proposalQueue.dir.path,
                       home.appendingPathComponent(".tackroom/mcp/parked").path]
        var projectRoots = Set(projectScans.values.flatMap { scan in
            scan.results.flatMap(\.roots).filter { $0.root.scope == .project }.map(\.path)
        })
        for project in projects where projectScans[project.id]?.access == .missing {
            projectRoots.insert(project.path)
        }
        return (Set(paths), projectRoots, home)
    }

    private var filesChanged = false

    func folderChanged(_ change: FolderWatcher.Change = .files) {
        filesChanged = filesChanged || change == .files
        changeTask?.cancel()
        changeTask = Task {
            do {
                try await Task.sleep(for: .seconds(1))
                while isWriting || isScanning { try await Task.sleep(for: .milliseconds(200)) }
                try Task.checkCancellation()
                if !filesChanged {
                    let store = operations.store
                    let head = await detachedInHome { Activity.load(store: store, limit: 1).first?.id }.value
                    try Task.checkCancellation()
                    if let head, head == activity.first?.id { return }
                }
                filesChanged = false
                await refresh()
            } catch { /* A later event has already scheduled the rescan. */ }
        }
    }

    // MARK: Round-9 view helpers

    @Changing var sidebarCollapsed: Set<SidebarSection> = []

    static let sidebarRange: ClosedRange<CGFloat> = 180...300
    static let listRange: ClosedRange<CGFloat> = 300...560
    static let detailMin: CGFloat = 380
    /// MCP servers each agent is set up with (read only; M6).
    @Published var mcpServers: [MCPServer] = []
    /// Short message after a change, e.g. 「已套用 web-search」.
    var toast: String? {
        get { feedback.toast }
        set { feedback.toast = newValue }
    }
    var toastPlain = false
    var toastOperation: JournalOp?
    var toastUndo: (() -> Void)?
    /// What the undo brings back, named as Apple asks (「復原加入」); nil says 「復原」.
    var toastUndoName: String?
    /// The undo opens a preview first (「復原…」).
    var toastUndoReviews = false
    var toastDismissal: Task<Void, Never>?
    /// 建立新 skill sheet, and what it held while its preview is open.
    @Changing var showingCreate = false {
        didSet { if showingCreate != oldValue { previewID = nil } }
    }
    var createDraft = CreateDraftHandoff.none
    /// 指令文件保持一致 (nil = off).
    @Changing var docSync: DocSync?
    /// First 64 KB per file. Different projects can have distinct skills with the same name.
    @Changing var skillText: [String: String] = [:] {
        didSet { documentHits.removeAll(keepingCapacity: true) }
    }
    /// 只保留當前查詢。多個 agent 共用的文件，命中或未命中都只掃一次。
    var documentHits: [String: SkillSearchHit?] = [:]
    /// The welcome panel shows once, until the user picks a way in or closes it.
    @Changing var welcomeShown: Bool
    @Changing var tagBook: TagBook { didSet { groupCache = [:] } }
    /// An instruction file opened from an agent or project page (instead of a skill).
    @Changing var globalDocs: [AgentDoc] = []
    @Changing var projectDocs: [UUID: [AgentDoc]] = [:]
    /// Unsaved edits, kept while the user looks at other documents.
    @Changing var docDrafts: [String: String] = [:]
    /// Conversations in the last 30 days that used each skill (Claude Code, Codex).
    @Changing var usage: [String: Int] = [:]
    /// Names the last count looked for, and the agents whose logs were read in full.
    @Changing var usageCounted: Set<String> = []
    @Changing var usageReadable: Set<String> = []
    var usageCompletedAt: ContinuousClock.Instant?
    var usageTimer: Task<Void, Never>?
    var usageWorker: (names: Set<String>, task: Task<UsageCounter.Report?, Never>)?
    var usagePending: (names: Set<String>, force: Bool)?
    /// Skills judged unused, from the whole picture (every agent that loads
    /// them), so every page agrees.
    @Changing var unusedNames: Set<String> = []
    @Published var pins: Pins
    /// The user's pencil notes on skills.
    @Changing var notes: SkillNotes { didSet { groupCache = [:] } }
    /// Where the user says skills without any install record came from (`origins.json`).
    @Changing var originMarks: SkillNotes
    /// The skill whose note is being written on its receipt, if any, and the text so far.
    @Changing var noteEditing: String?
    @Changing var noteDraft = ""
    /// The note as it was when writing began, to tell an edit from a reopen.
    var noteOriginal: String?
    @Published var dismissed: DismissedNotices
    /// The list column's filter, kept here so the detail pane follows it.
    var listFilter: ListFilter {
        get { skillQuery.listFilter }
        set {
            guard newValue != skillQuery.listFilter else { return }
            skillQuery.listFilter = newValue
            recordInteraction()
        }
    }
    /// The History page's search (a skill name when opened from a skill).
    @Changing var activitySearch = ""
    /// Opened from a skill's menu: History shows only that skill.
    @Changing var activitySkill: String?
    /// Managed by Tackroom or not, on top of `listFilter`.
    var manageFilter: ManageFilter {
        get { skillQuery.manageFilter }
        set {
            guard newValue != skillQuery.manageFilter else { return }
            skillQuery.manageFilter = newValue
            recordInteraction()
        }
    }
    /// How the skill list is ordered; pinned skills always stay on top.
    @Changing var skillSort: SkillSort {
        didSet {
            if skillSort != oldValue { recordInteraction() }
            defaults?.set(skillSort.rawValue, forKey: "skillSort")
        }
    }
    @Changing var sortReversed: Bool {
        didSet {
            if sortReversed != oldValue { recordInteraction() }
            defaults?.set(sortReversed, forKey: "sortReversed")
        }
    }
    /// Skills just added, lit up in the list for a moment (`spotlightID` starts each run).
    @Changing var spotlight: Set<String> = []
    @Changing var spotlightID = 0
    /// Hold the exact installed copies until the next user interaction.
    @Published var spotlightInstallations: [String: SpotlightInstallation] = [:]
    @Changing var installSpotlightProject: Project?
    @Changing var proposals: [Proposal] = []
    @Changing private(set) var launchProposalID: String?
}

private extension JournalOp {
    /// Applying, merging, skipping or pinning this skill's pending update.
    func actsOnUpdate(named name: String) -> Bool {
        switch self {
        case .update(let n, _), .setting(let n), .pin(let n, _), .projectUpdate(let n, _, _, _, _), .projectSetting(let n, _):
            return n == name
        default:
            return false
        }
    }
}

/// 和 Picks 一樣，只通知需要回應篩選的檢視。
@MainActor final class SkillQuery: ObservableObject {
    @Changing fileprivate(set) var text = ""
    @Changing fileprivate(set) var listFilter: ListFilter = .all
    @Changing fileprivate(set) var manageFilter: ManageFilter = .all
}
