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

struct UpdateCheckStatus {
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
    @Published var adapters: [HarnessAdapter]
    // Display preferences never narrow the operations' view of shared directories.
    @Published var agentVisibility: [String: Bool] = [:] { didSet { groupCache = [:] } }
    @Published var projects: [Project] = []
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
    var sharedTarget: HarnessAdapter? {
        Paths.$scopedHome.withValue(home) { SharedSkills.target(in: home, adapters: adapters) }
    }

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
    @Published var isScanning = false
    /// ⌘K: the quick command panel is open.
    @Published var paletteShown = false
    /// A skill to show once the page ⌘K switched to is up.
    var pendingOpen: String?
    /// A skill to select and bring into view on the page being opened (an
    /// agent icon in a list row). The page change selects it; the new list
    /// column scrolls to it when it appears, then clears it.
    var reveal: (name: String, page: SidebarItem)?
    /// The skill to reveal, while the page it was meant for is the one shown.
    var revealName: String? { reveal.flatMap { $0.page == (selection ?? .overview) ? $0.name : nil } }
    private var queuedRefresh: RefreshScope?
    @Published var hasScanned = false
    @Published var lastScan: Date?
    @Published var errorMessage: String?

    private(set) var interactionStamp: UInt64 = 0

    func recordInteraction() {
        interactionStamp &+= 1
        if !spotlightInstallations.isEmpty { spotlightInstallations = [:] }
    }

    @Published var selection: SidebarItem? = .overview {
        didSet {
            if selection != .updates {
                updateRequest = nil
                requestedPackID = nil
                packPreviewID = nil
            }
            if selection != oldValue {
                previewID = nil
                requestedComparison = nil
                selectedPackID = nil
                autoTagDraft = nil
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
    @Published var updateSelection: UpdateScopeKey?
    @Published var updateSelectionPinned = false
    @Published var updateRequest: ProposalUpdateReview?
    @Published var selectedPackID: String?
    @Published var selectedSkill: String? {
        didSet { if selectedSkill != nil { selectedPackID = nil } }
    }
    /// Several skills picked with ⌘/⇧-click; empty or one means normal single selection.
    @Published var selectedSkills: Set<String> = [] {
        didSet { if !selectedSkills.isEmpty { selectedPackID = nil } }
    }
    var isMultiSelecting: Bool { selectedSkills.count > 1 }
    @Published var tagPrompt: TagPrompt?
    @Published var autoTagDraft: AutoTagDraft?

    func clearMultiSelection() {
        recordInteraction()
        withAnimation(Theme.spring) { selectedSkills = [] }
    }
    @Published var searchText = "" {
        didSet { if searchText != oldValue { recordInteraction() } }
    }
    /// Resolve Quick Look through the current copy, including a same-name install.
    @Published var previewedSkill: (name: String, page: SidebarItem)?
    var previewURL: URL? {
        guard let previewedSkill else { return nil }
        return previewFile(for: previewedSkill.name, in: previewedSkill.page)
    }

    // Writing (M2)
    @Published var lock = Lockfile() {
        didSet {
            groupCache = [:]
            packs = SkillPack.indexed(in: lock)
        }
    }
    @Published private(set) var packs: [String: SkillPack] = [:]
    @Published var projectReceipts = ProjectReceipts()
    @Published var drifted: Set<String> = []
    @Published var activity: [ActivityEntry] = []
    @Published var undoableActivityBatches: Set<String> = []
    var skillFollowUp: SkillFollowUp?
    @Published var requestedComparison: String?
    /// A plan waiting for the user to look at and confirm.
    @Published var proposal: Plan? {
        didSet {
            skillFollowUp = nil
            if proposal != nil { updateBatch = nil }
            previewID = nil
            mcpInputs = [:]
            createDraft.keepPreview(for: proposal)
            if undoBatchReview?.confirmation != proposal { undoBatchReview = nil }
            if deleteReview?.confirmation != proposal { deleteReview = nil }
        }
    }
    var mcpInputs: [String: MCPLaunch] = [:]
    /// A plan that was cut off last time.
    @Published var interrupted: Plan? {
        didSet { if interrupted != oldValue { recoveryDeferred = false } }
    }
    @Published var recoveryDeferred = false
    var recoveryToShow: Plan? { recoveryDeferred ? nil : interrupted }
    func deferRecovery() {
        recoveryDeferred = true
        showToast(L("已保留操作紀錄。按 ⌘R 可再次查看。"))
    }
    func revisitRecovery() { recoveryDeferred = false }
    @Published private(set) var pendingToggle: ToggleChange?
    var previewID: UUID? {
        didSet { if previewID == nil, pendingToggle != nil { pendingToggle = nil } }
    }
    @Published var isWriting = false {
        didSet { if isWriting { previewID = nil } }
    }
    @Published var updateBatch: UpdateBatchReview?
    var openedUpdateBatchForScreenCheck = false
    @Published var undoBatchReview: BatchUndoReview?
    @Published var deleteReview: DeleteReview?
    /// The next scan's list changes animate (set after a confirmed change).
    var animateNextScan = false
    /// Install sheet, optionally opened with something dropped on the window.
    @Published var installSource: URL?
    @Published var showingInstall = false
    @Published var bindingPack: SkillPack?
    var packPreviewID: UUID?
    @Published var requestedPackID: String?
    @Published var packChecks: [PackCheck] = []
    @Published var packIssues: [String: String] = [:]
    @Published var adaptation: AdaptationRequest?
    @Published var installedAssistants: Set<SkillAssistant.Tool> = []
    @Published var assistantModels: [SkillAssistant.Tool: [AssistantModel]] = [:]
    @Published var assistant: SkillAssistant = .codex {
        didSet {
            let tool = assistant.tool.rawValue
            defaults?.set(tool, forKey: "skillAssistant")
            defaults?.set(assistant.model, forKey: "assistantModel." + tool)
            defaults?.set(assistant.effort, forKey: "assistantEffort." + tool)
        }
    }
    @Published var assistMerge = false {
        didSet {
            if assistMerge { defaults?.set(assistant.tool.rawValue, forKey: "skillAssistant") }
            defaults?.set(assistMerge, forKey: "assistMerge")
        }
    }
    var mergeAssistant: SkillAssistant? { assistMerge && canUse(assistant) ? assistant : nil }
    @Published var pluginAliases: SkillNotes

    let home: URL
    let defaults: UserDefaults?
    var usageCountingEnabled: Bool

    nonisolated func detachedInHome<T: Sendable>(priority: TaskPriority? = nil,
                                                _ work: @escaping @Sendable () -> T) -> Task<T, Never> {
        let home = self.home
        return Task.detached(priority: priority) { Paths.$scopedHome.withValue(home, operation: work) }
    }
    var proposalQueue: ProposalQueue { ProposalQueue(dir: home.appendingPathComponent(".tackroom/proposals")) }
    var operations: Operations {
        var operations = Operations(store: Store(root: home.appendingPathComponent(".tackroom/store")), adapters: adapters, home: home)
        operations.permitsReadaptation = true
        operations.variantMergeAssistant = mergeAssistant
        return operations
    }

    // Updates (M3)
    @Published var updates: [UpdateCandidate] = []
    @Published var checkStatus = UpdateCheckStatus()
    var updateFailures: [UpdateScopeKey: String] { checkStatus.failures }
    @Published var isCheckingUpdates = false
    /// A stand-in home (`TACKROOM_HOME`) keeps its own check time, so screen checks don't touch the real one.
    static let lastCheckKey = ProcessInfo.processInfo.environment["TACKROOM_HOME"] == nil ? "lastUpdateCheck" : "lastUpdateCheck.standin"
    @Published var lastUpdateCheck: Date?
    @Published var severities: [String: RiskSeverity] = [:]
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
            packChecks = []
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
            let task = fetch ? tracked(L("正在檢查更新…"), compare) : detachedInHome(priority: .utility, compare)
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
            riskCounts = counts
            let registered = Set(projects.map(\.id))
            checkStatus.recordCheck(status: result.scopedStatus.filter { key, _ in
                key.project.map { registered.contains($0.id) } ?? true
            }, fetched: fetch)
            updates = result.updates.filter { candidate in
                updateFailures[candidate.key] == nil && (candidate.project.map { registered.contains($0.id) } ?? true)
            }
            severities = sev
            if let request = updateRequest, request.state != .checking {
                updateRequest?.state = request.resolve(result)
            }
            packChecks = result.packChecks.filter(\.needsReview)
            if fetch { await processPackChecks(result.packChecks, generation: generation) }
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
        sidebarWidth = Self.storedWidth("sidebarWidth", 216, Self.sidebarRange, defaults: defaults)
        listWidth = Self.storedWidth("listWidth", 392, Self.listRange, defaults: defaults)
        welcomeShown = defaults?.bool(forKey: "welcomeSeen") != true
        let screenCheck = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        let arguments = defaults?.volatileDomain(forName: UserDefaults.argumentDomain)
        if screenCheck, let raw = arguments?["mockListWidth"] as? String, let width = Double(raw), width.isFinite {
            listWidth = min(Self.listRange.upperBound, max(Self.listRange.lowerBound, width))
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
        // For screenshots, `-showExplainFor <skill>` opens the skill with any matching seeded answer.
        if let name = defaults.string(forKey: "showExplainFor"), !name.isEmpty {
            selection = .overview
            welcomeShown = false
            pendingSkill = name
        }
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

    private func scanAndPublish(forceUsage: Bool) async {
        let scan = progress.begin(L("正在掃描技能與專案…"))
        refreshAssistants()
        let eventID = FSEventsGetCurrentEventId()
        let store = operations.store
        let adapters = AdapterConfig.load(from: home.appendingPathComponent(".tackroom/adapters.toml"))
        let temporaryProject = installSpotlightProject.flatMap { candidate in
            projects.contains(where: { $0.id == candidate.id }) ? nil : candidate
        }
        let scannedProjects = projects + (temporaryProject.map { [$0] } ?? [])
        let total = scannedProjects.count + 4
        progress.report(scan, completed: 0, total: total)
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
            Task { @MainActor in scanProgress.report(scan, completed: 1, total: total) }
            for (index, project) in scannedProjects.enumerated() {
                let (access, results) = Inventory.scan(project: project, adapters: adapters)
                perProject[project.id] = ProjectScan(access: access, results: results)
                Task { @MainActor in scanProgress.report(scan, completed: index + 2, total: total) }
            }
            let lock = store.readLock()
            let receipts = ProjectReceipts(store: ops.store, adapters: ops.adapters, registered: scannedProjects)
            let activity = Activity.load(store: store)
            return (global, perProject, lock, store.driftedNames(lock), activity, Activity.undoableBatches(in: activity, store: store),
                    ops.pendingPlan(), receipts, repairError)
        }.value
        progress.report(scan, completed: total - 2, total: total)
        if let flatRepairError { errorMessage = flatRepairError }
        let lockNow = lock
        storedCopies = await detachedInHome(priority: .userInitiated) { () -> [String: SkillCopy] in
            var out: [String: SkillCopy] = [:]
            for (name, entry) in lockNow.skills {
                if let copy = store.storedCopy(of: name, entry: entry) {
                    out[name] = copy
                }
            }
            return out
        }.value
        progress.report(scan, completed: total - 1, total: total)
        self.projectReceipts = receipts
        // What each SKILL.md says, so search also finds words inside it.
        let files = (global.flatMap(\.placements) + perProject.values.flatMap { $0.results.flatMap(\.placements) })
            .compactMap { p in p.copy.skillFile.map { (p.copy.name, $0) } }
        Task {
            self.skillText = await tracked(L("正在讀取技能內容…"), priority: .utility) { () -> [String: String] in
                var out: [String: String] = [:]
                for (name, file) in files where out[name] == nil {
                    guard let handle = FileHandle(forReadingAtPath: file) else { continue }
                    defer { try? handle.close() }
                    let data = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
                    out[name] = String(decoding: data, as: UTF8.self)
                }
                return out
            }.value
        }
        let mcpProjects = self.projects
        let mcpAdapters = adapters
        let mcpHome = home
        Task {
            let servers = await tracked(L("正在讀取 MCP 設定…"), priority: .utility) {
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
            self.mcpServers = servers
        }
        let queue = proposalQueue
        let proposalOps = Operations(store: operations.store, adapters: adapters, home: home)
        self.proposals = await detachedInHome { (try? queue.refreshed(operations: proposalOps)) ?? queue.all() }.value
        refreshExplanations()
        // Rows a confirmed change removed leave the list gently instead of vanishing.
        let animated = animateNextScan && !Theme.reduceMotion
        animateNextScan = false
        withAnimation(animated ? Theme.settle : nil) {
            self.adapters = adapters
            self.lock = lock
            dateCache = [:]
            realpathCache = [:]
            installedDates = [:]
            scriptCache = [:]
            tagBook = TagBook(url: tagBook.url)
            pins = Pins()
            notes = SkillNotes(url: notes.url)
            familyKeys = [:]
            skillsShLock = nil
            originMarks = SkillNotes(url: originMarks.url)
            provenanceRecords = nil
            provenanceCache = [:]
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
        }
        if let temporaryProject, installSpotlightProject?.id != temporaryProject.id {
            self.projectScans[temporaryProject.id] = nil
        }
        refreshUsage(force: forceUsage)
        recomputeUnused()
        refreshDocs()
        progress.finish(scan)
        self.hasScanned = true
        scanEventID = eventID
        self.lastScan = Date()
        // Updates that were just applied, skipped or pinned drop out at once;
        // then everything is compared again with the files as they are now.
        let updateStore = operations.store
        updates.removeAll { update in
            if let project = update.project {
                return !projects.contains(where: { $0.id == project.id }) || !Self.keepsUpdate(update, in: updateStore.readProjectLock(project))
            }
            return !Self.keepsUpdate(update, in: lock)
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
            let ops = operations, groups = deletableGroups(names, in: .overview), wait = demoConfirmAfter
            Task { @MainActor in
                let review = await tracked(L("正在準備刪除預覽…")) { ops.prepareDelete(groups) }.value
                proposal = review.confirmation
                deleteReview = review
                guard wait > 0 else { return }
                try? await Task.sleep(for: .seconds(wait))
                self.runDelete(review)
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
    var provenanceCache: [String: SkillProvenance] = [:]

    @Published var sidebarWidth: CGFloat {
        didSet { defaults?.set(Double(sidebarWidth), forKey: "sidebarWidth") }
    }
    @Published var listWidth: CGFloat {
        didSet { defaults?.set(Double(listWidth), forKey: "listWidth") }
    }
    var statusController: StatusController?
    /// Set by the main window so the menu bar can bring it back after it was closed.
    var openMain: (() -> Void)?
    /// Set by the main window: opens Settings (used by the screen check).
    var openSettings: (() -> Void)?

    // MARK: What a page shows

    func groups(for item: SidebarItem, search: Bool = true) -> [SkillGroup] {
        if item == .untagged {
            return groups(for: .overview, search: search).filter { tag(of: $0.name) == nil }
        }
        var groups = scannedGroups(for: item)
        if keepsStoredCopies(item) {
            let present = Set(groups.map(\.name))
            let tagged = taggedNames(item)
            for (name, copy) in storedCopies where showsStoredSkill(name) && !present.contains(name) && (tagged?.contains(name) ?? true) {
                groups.append(SkillGroup(name: name, description: copy.description, placements: [], issues: [], stored: copy))
            }
            groups.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        decorate(&groups, in: item)
        if search, !searchText.isEmpty {
            groups = groups.filter {
                $0.name.localizedCaseInsensitiveContains(searchText) || $0.description.localizedCaseInsensitiveContains(searchText)
                    || packTitle(for: $0)?.localizedCaseInsensitiveContains(searchText) == true
                    || tagBook.tags(of: $0.name).contains { $0.localizedCaseInsensitiveContains(searchText) }
                    || notes.note(of: $0.name)?.text.localizedCaseInsensitiveContains(searchText) == true
                    || skillText[$0.name]?.localizedCaseInsensitiveContains(searchText) == true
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
    @Published var storedCopies: [String: SkillCopy] = [:]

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

    /// Shows a plan for the user to confirm.
    func propose(toggle: ToggleChange? = nil, next: SkillFollowUp? = nil, _ make: @escaping @Sendable (Operations) -> Plan) {
        guard !isWriting, proposal == nil, updateBatch == nil else { return }
        packPreviewID = nil
        let ops = operations, request = UUID()
        previewID = request
        pendingToggle = toggle
        Task {
            guard previewID == request else { return }
            let plan = await tracked(L("正在準備變更預覽…")) { make(ops).made(with: ops) }.value
            guard previewID == request else { return }
            previewID = nil
            guard !isWriting, proposal == nil, !showingInstall else { return }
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
    func beginWrite(_ plans: [Plan], then done: (@MainActor (Error?) -> Void)? = nil) -> Bool {
        guard !isWriting else { return false }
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

    func run(_ plan: Plan, approving request: Proposal? = nil, then done: (@MainActor (Error?) -> Void)? = nil) {
        guard plan.blocker == nil else { return }
        let next = proposal == plan ? skillFollowUp : nil
        let launches = proposal == plan ? mcpInputs : [:]
        guard beginWrite([plan], then: done) else { return }
        let interaction = interactionStamp
        let queue = proposalQueue
        let ops = operations
        Task {
            let result: Result<TagBook?, Error> = await tracked(plan.title, writing: true) {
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
                errorMessage = error.localizedDescription; done?(error)
            case .success(let book):
                if let book { tagBook = TagBook(url: book.url) }
                showToast(plan.title)
                done?(nil)
                if case .toggle(let name, let harness, let on) = plan.op, hasScanned, request == nil {
                    await refresh(.switches([ToggleChange(name: name, harness: harness, on: on)]))
                } else if let next {
                    if await refreshForSkillAction(interaction) { continueSkillAction(next) }
                } else {
                    await refreshAfterInstalling([plan], interaction: interaction)
                }
                return
            }
            await refresh()
        }
    }

    // MARK: Watching for outside changes (M4)

    @Published var externalLog: [ExternalLog.Entry] = []
    var watcher: FolderWatcher?
    var changeTask: Task<Void, Never>?

    /// Rescans soon after any change in an agent folder or the store.
    func startWatching() {
        // Resolve the folders (which reads the disk) off the main thread. The
        // new subscription replays every change since the last scan began, so
        // nothing between that scan and now is missed.
        watchExplanation()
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

    /// The shown skill's folder, watched apart from everything else so that
    /// showing another skill moves only this small subscription. Waits a
    /// moment, so a quick run through the list resubscribes once.
    func watchExplanation() {
        explanationWatchTask?.cancel()
        // Replays from the moment the page asked, so an edit while this waits isn't missed.
        let since = FSEventsGetCurrentEventId()
        explanationWatchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let self else { return }
            let wanted = Set([self.explanationWatchedPath].compactMap { $0 })
            let home = self.home
            let next = await Task.detached(priority: .userInitiated) {
                FolderWatcher.Locations.resolve(wanted, home: home)
            }.value
            guard !Task.isCancelled else { return }
            if self.explanationWatcher == nil {
                self.explanationWatcher = FolderWatcher(externalChanges: { [weak self] change in
                    Task { @MainActor in self?.folderChanged(change) }
                })
            }
            // The folders it lives in are already watched above; this adds a
            // linked folder's own contents.
            _ = self.explanationWatcher?.watch(next, since: since)
        }
    }
    private var explanationWatchTask: Task<Void, Never>?
    private var explanationWatcher: FolderWatcher?
    /// The file-system event just before the last scan read the disk.
    private var scanEventID: FSEventStreamEventId?

    private func watchedLocations() -> (Set<String>, Set<String>, URL) {
        let adapterPaths = adapters.flatMap { adapter in
            // Codex lists a cache directory here, where unrelated writes would trigger rescans.
            let pluginFiles = adapter.id == DefaultAdapters.codex.id ? [] : adapter.mcpPluginFiles
            return adapter.globalRoots.map(\.path) + adapter.mcpFiles + pluginFiles
        }
        let paths = (adapterPaths + AgentDocs.globalFiles + ClaudePlugins.inputs).map(Paths.expand) + GeminiTrust.watchedInputs
                    + [operations.store.root.path, proposalQueue.dir.path, explainQueue.dir.path,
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

    @Published var sidebarShown = true
    @Published var sidebarCollapsed: Set<SidebarSection> = []

    static let sidebarRange: ClosedRange<CGFloat> = 180...300
    static let listRange: ClosedRange<CGFloat> = 300...560
    static let detailMin: CGFloat = 380
    /// The window's width, so the list never squeezes the detail pane below `detailMin`.
    @Published var windowWidth: CGFloat = 1180
    /// MCP servers each agent is set up with (read only; M6).
    @Published var mcpServers: [MCPServer] = []
    /// Short message after a change, e.g. 「已套用 web-search」.
    @Published var toast: String?
    @Published var toastPlain = false
    @Published var toastUndo: (() -> Void)?
    /// The undo opens a preview first (「復原…」).
    @Published var toastUndoReviews = false
    var toastDismissal: Task<Void, Never>?
    /// 建立新 skill sheet, and what it held while its preview is open.
    @Published var showingCreate = false
    var createDraft = CreateDraftHandoff.none
    /// 指令文件保持一致 (nil = off).
    @Published var docSync: DocSync?
    /// The start of each skill's SKILL.md (first 64 KB), for search.
    @Published var skillText: [String: String] = [:]
    /// The welcome panel shows once, until the user picks a way in or closes it.
    @Published var welcomeShown: Bool
    @Published var tagBook: TagBook { didSet { groupCache = [:] } }
    /// An instruction file opened from an agent or project page (instead of a skill).
    @Published var selectedDoc: String? {
        didSet { if selectedDoc != nil { selectedPackID = nil } }
    }
    @Published var globalDocs: [AgentDoc] = []
    @Published var projectDocs: [UUID: [AgentDoc]] = [:]
    /// Unsaved edits, kept while the user looks at other documents.
    @Published var docDrafts: [String: String] = [:]
    /// Conversations in the last 30 days that used each skill (Claude Code, Codex).
    @Published var usage: [String: Int] = [:]
    /// Names the last count looked for, and the agents whose logs were read in full.
    @Published var usageCounted: Set<String> = []
    @Published var usageReadable: Set<String> = []
    var usageCompletedAt: ContinuousClock.Instant?
    var usageTimer: Task<Void, Never>?
    var usageWorker: (names: Set<String>, task: Task<UsageCounter.Report?, Never>)?
    var usagePending: (names: Set<String>, force: Bool)?
    /// Skills judged unused, from the whole picture (every agent that loads
    /// them), so every page agrees.
    @Published var unusedNames: Set<String> = []
    @Published var pins: Pins
    /// The user's pencil notes on skills.
    @Published var notes: SkillNotes { didSet { groupCache = [:] } }
    /// Where the user says skills without any install record came from (`origins.json`).
    @Published var originMarks: SkillNotes
    /// The skill whose note is being written on its receipt, if any, and the text so far.
    @Published var noteEditing: String?
    @Published var noteDraft = ""
    /// The note as it was when writing began, to tell an edit from a reopen.
    var noteOriginal: String?
    @Published var dismissed: DismissedNotices
    /// The list column's filter, kept here so the detail pane follows it.
    @Published var listFilter: ListFilter = .all {
        didSet { if listFilter != oldValue { recordInteraction() } }
    }
    /// The History page's search (a skill name when opened from a skill).
    @Published var activitySearch = ""
    /// Opened from a skill's menu: History shows only that skill.
    @Published var activitySkill: String?
    /// Managed by Tackroom or not, on top of `listFilter`.
    @Published var manageFilter: ManageFilter = .all {
        didSet { if manageFilter != oldValue { recordInteraction() } }
    }
    /// How the skill list is ordered; pinned skills always stay on top.
    @Published var skillSort: SkillSort {
        didSet {
            if skillSort != oldValue { recordInteraction() }
            defaults?.set(skillSort.rawValue, forKey: "skillSort")
        }
    }
    @Published var sortReversed: Bool {
        didSet {
            if sortReversed != oldValue { recordInteraction() }
            defaults?.set(sortReversed, forKey: "sortReversed")
        }
    }
    /// Skills just added, lit up in the list for a moment (`spotlightID` starts each run).
    @Published var spotlight: Set<String> = []
    @Published var spotlightID = 0
    /// Hold the exact installed copies until the next user interaction.
    @Published var spotlightInstallations: [String: SpotlightInstallation] = [:]
    @Published var installSpotlightProject: Project?
    @Published var proposals: [Proposal] = []
    @Published var explainRequests: [ExplainRequest] = []
    var explainExpiryTask: Task<Void, Never>?
    var explanationWatchedPath: String?
    @Published private(set) var launchProposalID: String?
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
