import SwiftUI
import UniformTypeIdentifiers
import TackroomKit

/// Install from a GitHub repo, a folder or a .zip: pick skills and agents, see
/// what will change, then install.
struct InstallSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var loading: String?
    @State private var github: GitHubSource?
    @State private var closed = false
    @State private var checkingRisks = false
    @State private var checkedCount = 0
    @State private var requestID = UUID()
    @FocusState private var editingAddress: Bool
    @State private var choices = InstallChoices([])
    @State private var tab = InstallTab.skills
    private var found: [FoundSkill] { choices.skills }
    @State private var agents: Set<String> = []
    @State private var source = ""
    @State private var commit: String?
    @State private var error: String?
    @State private var picking = false
    @StateObject private var preview = ReviewLoader<InstallSelection, Plan>()
    @State private var takingOver = false
    @State private var keepEdits = true
    @State private var excludeFromGit = true
    /// nil = global; otherwise a registered project.
    @State private var target: UUID?
    @State private var findings: [String: [RiskFinding]] = [:]
    /// A skill list from a friend: where each skill comes from, and notes.
    @State private var origins: [String: SkillOrigin] = [:]
    @State private var notes: [String] = []
    private var review: InstallReview {
        let local = model.globalResults.flatMap(\.placements).filter { !$0.isHarnessOwned && $0.scope == .global }
        return InstallReview(found, source: source, ref: github?.ref, sourceFolder: github?.sourceFolder,
                             origins: origins, lock: model.lock, localNames: Set(local.map(\.declaredName)),
                             binding: model.bindingPack, takingOver: takingOver && target == nil && origins.isEmpty)
    }

    private func selection(_ review: InstallReview) -> InstallSelection? {
        let selected = review.members.filter { !$0.reuse && choices.contains($0.skill) }.map(\.skill)
        return InstallSelection(skills: selected, harnesses: choosableAgents.map(\.id).filter(agents.contains),
                         target: target, project: target.flatMap(model.project), source: source, commit: commit, origins: origins,
                         review: review, excludeFromGit: excludeFromGit, keepEdits: keepEdits)
    }

    var body: some View {
        let review = self.review
        let request = selection(review)
        let plan = preview.value(for: request)
        let count = review.members.filter { !$0.reuse && choices.contains($0.skill) }.count
        let reused = !found.isEmpty && review.members.allSatisfy(\.reuse)
        VStack(alignment: .leading, spacing: 16) {
            TwoTone(strong: found.isEmpty ? L("安裝 skill") : reused ? L("同來源沿用 \(found.count) 個") : L("安裝 \(count) 個"),
                    rest: "", size: 20,
                    hint: reused ? L("這些技能已納管。可檢查更新或調整啟用範圍。") : !found.isEmpty ? L("請先檢視內容與風險，按「安裝」後才會安裝。") :
                        model.bindingPack == nil ? L("貼上 GitHub 網址，或拖入資料夾、.zip 檔。") : L("請確認來源包含本機技能包的全部成員。"))

            if found.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "link").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                    TextField("", text: Binding(get: { address }, set: { value in
                        if value != address { address = value; error = nil }
                    }), prompt: Text("GitHub 網址或 owner/repo").foregroundColor(Theme.ink3))
                        .textFieldStyle(.plain).focused($editingAddress)
                        .onSubmit(fetch)
                }
                .padding(.horizontal, 10).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
                .contentShape(Rectangle())
                .onTapGesture { editingAddress = true }
                .disabled(loading != nil)
                if model.bindingPack == nil {
                    dropZone.disabled(loading != nil)
                    HStack(spacing: 4) {
                        Text("自行建立 skill").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                        Button("建立新 skill…") { close(); DispatchQueue.main.async { model.showingCreate = true } }
                            .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.brand)
                            .disabled(loading != nil)
                    }
                }
            }

            if !found.isEmpty {
                if !reused { destination(review) }
                InstallReviewPanel(review: review, choices: $choices, agents: $agents, tab: $tab, plan: plan,
                                   findings: findings, checking: checkingRisks, notes: notes, open: open)
            } else if !notes.isEmpty {
                ScrollView {
                    ReviewPages(items: notes, limit: 4) { page in
                        ForEach(Array(page.enumerated()), id: \.offset) { _, note in Text(note).font(Typeface.aux) }
                    }
                }.frame(maxHeight: 100)
            }
            footer(plan: plan, request: request, count: count, reused: reused)
        }
        .padding(24)
        .frame(width: 620)
        .background(Theme.win)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .zip, SkillSetFile.type]) { result in
            if case .success(let url) = result { load(url) }
        }
        .onAppear {
            if model.bindingPack == nil, case .project(let id) = model.selection { target = id }
            agents = defaultAgents
            editingAddress = model.installSource == nil
            if let url = model.installSource { load(url) }
        }
        .onDisappear { closed = true }
        .whenChanged(of: target) {
            agents = defaultAgents
            takingOver = false
        }
        .whenChanged(of: model.lock) { takingOver = false }
        .whenChanged(of: request) { if tab == .preview { tab = .skills } }
        .task(id: request) {
            let ops = model.operations, home = model.home
            await preview.load(request) { input in
                Paths.$scopedHome.withValue(home) { input.plan(with: ops) }
            }
        }
    }

    private func destination(_ review: InstallReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let pack = model.bindingPack {
                Text(L("綁定上游倉庫：\(pack.title)"))
            } else if target == nil && origins.isEmpty && review.members.contains(where: \.canTakeOver) {
                Toggle(L("接管同名的本機副本"), isOn: $takingOver)
            }
            if target != nil {
                Toggle(L("從 Git 排除並使用捷徑"), isOn: $excludeFromGit)
            } else if takingOver || model.bindingPack != nil {
                Toggle(L("保留本機差異與各 agent 適配版"), isOn: $keepEdits)
            }
            FlowRow(spacing: 10) {
                Text("安裝至").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                Picker("", selection: $target) {
                    // A list from a friend installs globally.
                    Text("全域").tag(UUID?.none)
                    ForEach(model.projects) { project in
                        Text("專案：\(project.name)").tag(UUID?.some(project.id))
                    }
                }
                .labelsHidden().fixedSize()
                .disabled(!origins.isEmpty || model.bindingPack != nil)
                Text("套用於").font(.system(size: 12)).foregroundStyle(Theme.ink2).padding(.leading, 6)
                ForEach(choosableAgents) { adapter in
                    Button {
                        if agents.contains(adapter.id) { agents.remove(adapter.id) } else { agents.insert(adapter.id) }
                    } label: {
                        HStack(spacing: 6) {
                            AgentLogo(adapter: adapter, size: 16)
                            Text(adapter.name).font(.system(size: 12))
                        }
                        .padding(.leading, 4).padding(.trailing, 10).frame(height: 26)
                        .background(Capsule().fill(agents.contains(adapter.id) ? Theme.brand.opacity(0.14) : Theme.soft))
                        .overlay(Capsule().strokeBorder(agents.contains(adapter.id) ? Theme.brand : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func blocker(_ plan: Plan?, count: Int, reused: Bool) -> String? {
        if let error { return error }
        if found.isEmpty {
            if address.contains("github.com/"), (try? GitHubSource(address)) == nil {
                return L("請輸入 GitHub 倉庫、資料夾或 SKILL.md 的網址。")
            }
            return nil
        }
        if reused { return nil }
        if count == 0 { return L("請至少勾選一個 skill。") }
        if let target, model.project(target) == nil { return L("找不到目標專案，請重新選擇。") }
        if agents.isDisjoint(with: choosableAgents.map(\.id)) { return L("至少選一個 agent。") }
        if model.isWriting { return L("請等候目前的變更完成。") }
        return plan?.blocker
    }

    private func footer(plan: Plan?, request: InstallSelection?, count: Int, reused: Bool) -> some View {
        let blocker = blocker(plan, count: count, reused: reused)
        let needsPreview = found.count > 4 && tab != .preview
        let canFetch = loading == nil && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!address.contains("github.com/") || (try? GitHubSource(address)) != nil)
        let canInstall = plan != nil && blocker == nil && !checkingRisks && loading == nil
        return VStack(alignment: .leading, spacing: 12) {
            if let loading { ProgressLine(title: loading) }
            else if let blocker {
                Label(blocker, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.amber).font(.system(size: 12.5))
                    .lineLimit(4).help(blocker).textSelection(.enabled)
            } else if checkingRisks { ProgressLine(title: L("正在檢查風險…"), completed: checkedCount, total: found.count) }
            else if !found.isEmpty && !reused && plan == nil { ProgressLine(title: L("正在準備安裝預覽…")) }

            HStack(spacing: 8) {
                if !found.isEmpty {
                    PillButton(title: L("上一步")) {
                        requestID = UUID()
                        choices = InstallChoices([])
                        tab = .skills
                        findings = [:]
                        error = nil
                        notes = []
                        checkingRisks = false
                        takingOver = false
                        editingAddress = true
                    }
                }
                Spacer()
                PillButton(title: L("取消")) { close() }.keyboardShortcut(.cancelAction)
                if found.isEmpty {
                    PillButton(title: loading == nil ? L("取得") : L("取得中…"), primary: true, action: fetch)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canFetch).opacity(canFetch ? 1 : 0.38)
                } else if reused {
                    if review.members.contains(where: { model.lock.skills[$0.name]?.remoteURL != nil }) {
                        PillButton(title: L("檢查更新…"), primary: true) {
                            close()
                            DispatchQueue.main.async { model.selection = .updates; model.checkUpdates() }
                        }
                    }
                    PillButton(title: L("完成")) { close() }
                } else {
                    PillButton(title: needsPreview ? L("預覽安裝") : count == 0 ? L("安裝") : L("安裝 \(count) 個"), primary: true) {
                        guard canInstall, request == selection(review), let current = preview.value(for: request),
                              current.blocker == nil, !model.isWriting else { return }
                        if needsPreview { tab = .preview; return }
                        model.run(current)
                        close()
                    }
                    .disabled(!canInstall).opacity(canInstall ? 1 : 0.38)
                }
            }
        }
    }

    private func open(_ name: String) {
        close()
        DispatchQueue.main.async { model.open(skill: name) }
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Theme.hair, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.pillBg))
            .frame(height: 86)
            .overlay {
                VStack(spacing: 6) {
                    PathIcon(d: "M8 2v8M5 7l3 3 3-3M2.5 11v2.5h11V11", box: 16, size: 20, lineWidth: 1.4)
                    HStack(spacing: 4) {
                        Text("將資料夾、.zip 或 skill 清單拖到此處，或")
                        Button("選擇…") { picking = true }.buttonStyle(.plain).foregroundStyle(Theme.brand).fontWeight(.semibold)
                    }
                    .font(.system(size: 12))
                }
                .foregroundStyle(Theme.ink2)
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                load(url)
                return true
            }
    }

    /// Agents Tackroom can install for, at the chosen place.
    private var defaultAgents: Set<String> {
        if target == nil, model.selection == .shared, let shared = model.sharedTarget { return [shared.id] }
        var roots = Set<String>()
        let installed = Set(model.installedAdapters.map(\.id))
        return Set(choosableAgents.compactMap { adapter in
            guard installed.contains(adapter.id) else { return nil }
            if target != nil, let root = adapter.projectWriteDir, !roots.insert(root).inserted { return nil }
            return adapter.id
        })
    }

    private var choosableAgents: [HarnessAdapter] {
        let choices = model.visibleAdapters.filter { target == nil ? $0.writeDir != nil : $0.projectWriteDir != nil }
        return target == nil ? choices + [model.sharedTarget].compactMap { $0 } : choices
    }

    private func fetch() {
        guard !closed, loading == nil, found.isEmpty,
              !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            let github = try GitHubSource(address)
            self.github = github
            start(L("正在從 GitHub 取得技能…")) { try github.fetch() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func load(_ url: URL) {
        guard !closed, loading == nil else { return }
        if !url.isFileURL {
            address = url.absoluteString
            fetch()
            return
        }
        guard model.bindingPack == nil else { return }
        github = nil
        if url.pathExtension.lowercased() == SkillSet.fileExtension { return loadSet(url) }
        start(L("正在讀取技能內容…")) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let folder = url.pathExtension.lowercased() == "zip" ? try SkillFinder.unzip(url) : url
            return (SkillFinder.find(in: folder.path), "local:" + Paths.abbreviate(url.path), nil)
        }
    }

    /// A skill list: download each repo, find each skill, then the usual review.
    private func loadSet(_ url: URL) {
        target = nil
        start(L("正在讀取技能內容…")) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let set = try SkillSet.read(try Data(contentsOf: url))
            let result = set.fetch()
            return (result.found, "", nil, result.origins, result.notes)
        }
    }

    private func start(_ title: String, _ work: @escaping @Sendable () throws -> ([FoundSkill], String, String?)) {
        start(title) { let (f, s, c) = try work(); return (f, s, c, [:], []) }
    }

    private func start(_ title: String, _ work: @escaping @Sendable () throws -> ([FoundSkill], String, String?, [String: SkillOrigin], [String])) {
        let id = UUID()
        requestID = id
        loading = title
        findings = [:]
        error = nil
        choices = InstallChoices([])
        tab = .skills
        origins = [:]
        notes = []
        Task {
            let result = await model.detachedInHome { Result { try work() } }.value
            guard !closed, requestID == id else { return }
            loading = nil
            switch result {
            case .success(let (skills, source, commit, origins, notes)):
                self.origins = origins
                self.notes = notes
                choices = InstallChoices(skills, origins: origins)
                let candidates = choices.skills
                self.source = source
                self.commit = commit
                checkingRisks = !candidates.isEmpty
                checkedCount = 0
                Task {
                    let report: @MainActor @Sendable (Int) -> Void = { count in
                        if !closed, requestID == id { checkedCount = max(checkedCount, count) }
                    }
                    let checked = await model.detachedInHome {
                        Result {
                            var results: [String: [RiskFinding]] = [:]
                            for (index, skill) in candidates.enumerated() {
                                results[skill.id] = try Differ.installRisks(at: skill.path)
                                if (index + 1) % max(1, candidates.count / 100) == 0 {
                                    Task { @MainActor in report(index + 1) }
                                }
                            }
                            return results
                        }
                    }.value
                    guard !closed, requestID == id else { return }
                    checkingRisks = false
                    switch checked {
                    case .success(let report): findings = report
                    case .failure(let problem): error = problem.localizedDescription
                    }
                }
                if skills.isEmpty { error = L("未找到 skill（需包含 SKILL.md 的資料夾）。") }
            case .failure(let e):
                error = e.localizedDescription
            }
        }
    }

    private func close() {
        closed = true
        model.installSource = nil
        model.showingInstall = false
        dismiss()
    }
}

/// 每個安裝名稱只有一個目的地，須由使用者指定要讀取的來源。
struct InstallChoices: Sendable {
    let skills: [FoundSkill]
    let duplicates: Set<String>
    private(set) var chosen: [String: String] = [:]

    private let keys: [String: String]

    init(_ found: [FoundSkill], origins: [String: SkillOrigin] = [:]) {
        var seen = Set<String>()
        skills = found.filter { seen.insert($0.id).inserted }
        let keys = Dictionary(uniqueKeysWithValues: skills.map { ($0.id, (origins[$0.id]?.source ?? "") + "\0" + $0.name) })
        self.keys = keys
        let groups = Dictionary(grouping: skills, by: { keys[$0.id] ?? $0.name })
        duplicates = Set(groups.values.filter { $0.count > 1 }.compactMap { $0.first?.name })
        for skill in skills {
            if let key = keys[skill.id], groups[key]?.count == 1 { chosen[key] = skill.id }
        }
    }

    var selected: [FoundSkill] { skills.filter(contains) }
    func contains(_ skill: FoundSkill) -> Bool { keys[skill.id].flatMap { chosen[$0] } == skill.id }
    mutating func toggle(_ skill: FoundSkill) {
        if let key = keys[skill.id] { chosen[key] = contains(skill) ? nil : skill.id }
    }
}

struct InstallSelection: Equatable, Sendable {
    let skills: [FoundSkill]
    let harnesses: [String]
    let project: Project?
    let source: String
    let commit: String?
    let origins: [String: SkillOrigin]

    let review: InstallReview?
    let excludeFromGit: Bool
    let keepEdits: Bool

    init?(skills: [FoundSkill], harnesses: [String], target: UUID?, project: Project?,
          source: String, commit: String?, origins: [String: SkillOrigin], review: InstallReview? = nil,
          excludeFromGit: Bool = true, keepEdits: Bool = true) {
        guard !skills.isEmpty, !harnesses.isEmpty, target == project?.id,
              origins.isEmpty || target == nil else { return nil }
        self.skills = skills
        self.harnesses = harnesses
        self.project = project
        self.source = source
        self.commit = commit
        self.origins = origins
        self.review = review
        self.excludeFromGit = excludeFromGit
        self.keepEdits = keepEdits
    }

    func plan(with ops: Operations) -> Plan {
        let inventory = review ?? InstallReview(skills, source: source, origins: origins, lock: ops.store.readLock())
        return ops.planReviewedInstall(inventory, choosing: Set(skills.map(\.id)), harnesses: harnesses, commit: commit,
                                       project: project, excludeFromGit: excludeFromGit, keepEdits: keepEdits).made(with: ops)
    }
}
