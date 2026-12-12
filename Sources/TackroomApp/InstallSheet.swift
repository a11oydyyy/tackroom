import SwiftUI
import UniformTypeIdentifiers
import TackroomKit

/// Install from a GitHub repo, a folder or a .zip: pick skills and agents, see
/// what will change, then install.
struct InstallSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var loading = false
    @State private var choices = InstallChoices([])
    @State private var agents: Set<String> = []
    @State private var source = ""
    @State private var commit: String?
    @State private var error: String?
    @State private var picking = false
    @StateObject private var preview = ReviewLoader<InstallSelection, Plan>()
    /// nil = global; otherwise a registered project.
    @State private var target: UUID?
    @State private var findings: [String: [RiskFinding]] = [:]
    /// A skill list from a friend: where each skill comes from, and notes.
    @State private var origins: [String: SkillOrigin] = [:]
    @State private var notes: [String] = []
    @FocusState private var focusedSkill: String?

    private var selection: InstallSelection? {
        InstallSelection(skills: choices.selected,
                         harnesses: model.adapters.map(\.id).filter { agents.contains($0) },
                         target: target, project: target.flatMap(model.project), source: source, commit: commit, origins: origins)
    }

    var body: some View {
        let found = choices.skills
        let chosen = choices.chosen
        let request = selection
        let plan = preview.value(for: request)
        let canInstall = plan != nil && plan?.blocker == nil
        VStack(alignment: .leading, spacing: 16) {
            TwoTone(strong: chosen.isEmpty ? L("安裝 skill") : L("安裝 \(chosen.count) 個"),
                    rest: "", size: 20,
                    hint: found.isEmpty ? L("貼上 GitHub 網址，或拖入資料夾、.zip 檔。") : L("請先檢視內容與風險，按「安裝」後才會安裝。"))

            if found.isEmpty {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "link").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                        TextField("", text: $address, prompt: Text("GitHub 網址或 owner/repo").foregroundColor(Theme.ink3))
                            .textFieldStyle(.plain).onSubmit(fetch)
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
                    PillButton(title: L("取得"), action: fetch).disabled(address.isEmpty || loading)
                }
                dropZone
                HStack(spacing: 4) {
                    Text("自行建立 skill").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                    Button("建立新 skill…") { close(); DispatchQueue.main.async { model.showingCreate = true } }
                        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.brand)
                }
            }

            // A long list (a friend's skill list can hold many) scrolls; the buttons stay put.
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    if loading { ProgressView().frame(maxWidth: .infinity) }
                    if let error { Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(Theme.amber) }
                    ForEach(notes, id: \.self) { note in
                        Text(note).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                    }

                    if !found.isEmpty {
                        if !choices.duplicates.isEmpty {
                            Text(L("同名的 skill 只能安裝一份，請依來源選擇。"))
                                .font(.system(size: 12)).foregroundStyle(Theme.amber)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(found.enumerated()), id: \.element.id) { i, skill in
                                let risks = findings[skill.id] ?? []
                                let risk = risks.map(\.severity).max() ?? .none
                                let hint = (risks.map(\.text) + [Words.riskMethod]).joined(separator: "\n\n")
                                Button {
                                    choices.toggle(skill)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: choices.contains(skill) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 16)).foregroundStyle(choices.contains(skill) ? Theme.brand : Theme.ink3)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(label(for: skill)).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                                            Text(skill.description).font(.system(size: 11.5)).foregroundStyle(Theme.ink2).lineLimit(1)
                                        }
                                        Spacer(minLength: 6)
                                        Text(risk == .high ? L("有高風險") : risk != .none ? L("需留意") : L("沒有發現風險"))
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(risk == .high ? Theme.red : risk != .none ? Theme.amber : Theme.green)
                                            .padding(.horizontal, 8).frame(height: 20)
                                            .background(Capsule().fill((risk == .high ? Theme.red : risk != .none ? Theme.amber : Theme.green).opacity(0.12)))
                                            .hint(hint, focused: focusedSkill == skill.id)
                                    }
                                    .padding(.horizontal, 14).frame(height: 50)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .focused($focusedSkill, equals: skill.id)
                                .accessibilityHint(hint)
                                .overlay(alignment: .top) { if i > 0 { Theme.line.frame(height: 0.5) } }
                            }
                        }
                        .card()

                        let flagged = found.filter { findings[$0.id]?.isEmpty == false }
                        if !flagged.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(flagged, id: \.id) { skill in
                                    ForEach(Set(findings[skill.id]?.map(\.text) ?? []).sorted().prefix(3), id: \.self) { t in
                                        riskLine(skill: label(for: skill), finding: t)
                                    }
                                }
                            }
                            .padding(.horizontal, 4)
                        }

                        HStack(spacing: 10) {
                            Text("安裝至").font(.system(size: 12)).foregroundStyle(Theme.ink2)
                            Picker("", selection: $target) {
                                // A list from a friend installs globally.
                                Text("全域").tag(UUID?.none)
                                ForEach(model.projects) { project in
                                    Text("專案：\(project.name)").tag(UUID?.some(project.id))
                                }
                            }
                            .labelsHidden().fixedSize()
                            .disabled(!origins.isEmpty)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            Text("套用於").font(.system(size: 12)).foregroundStyle(Theme.ink2).frame(height: 26)
                            FlowRow(spacing: 8) {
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
                        if target != nil, target.flatMap(model.project) == nil {
                            Label(L("無法讀取要安裝 skill 的專案。"), systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12.5)).foregroundStyle(Theme.amber)
                        }
                        if let plan, plan.blocker == nil { PreviewList(lines: plan.preview) }
                        if let blocker = plan?.blocker {
                            Label(blocker, systemImage: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(Theme.amber)
                        }
                    }
                }
                .padding(1)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer()
                PillButton(title: L("取消")) { close() }.keyboardShortcut(.cancelAction)
                PillButton(title: chosen.isEmpty ? L("安裝") : L("安裝 \(chosen.count) 個"), primary: true) {
                    if let current = preview.value(for: selection), current.blocker == nil { model.run(current); close() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canInstall)
                .opacity(canInstall ? 1 : 0.45)
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(Theme.win)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .zip, SkillSetFile.type]) { result in
            if case .success(let url) = result { load(url) }
        }
        .onAppear {
            if case .project(let id) = model.selection { target = id }
            agents = Set(choosableAgents.map(\.id))
            if let url = model.installSource { load(url) }
        }
        .whenChanged(of: target) {
            agents = Set(choosableAgents.map(\.id))
        }
        .task(id: request) {
            let ops = model.operations
            await preview.load(request) { $0.plan(with: ops) }
        }
    }

    private func label(for skill: FoundSkill) -> String {
        guard choices.duplicates.contains(skill.name) else { return skill.name }
        let path = skill.pathInSource ?? skill.name
        return origins[skill.id].map { $0.source + "/" + path } ?? path
    }

    private func riskLine(skill: String, finding: String) -> some View {
        let why = Words.riskWhy(finding)
        let name = Text(skill + L("：")).fontWeight(.semibold)
        let explanation = Text(why.isEmpty ? "" : L("。") + why).foregroundColor(Theme.ink2)
        return (name + Text(finding) + explanation)
            .font(.system(size: 11.5))
            .fixedSize(horizontal: false, vertical: true)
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
    private var choosableAgents: [HarnessAdapter] {
        model.adapters.filter { target == nil ? $0.writeDir != nil : $0.projectWriteDir != nil }
    }

    private func fetch() {
        let spec = address
        start {
            let (folder, source, commit) = try SkillFinder.fetchGitHub(spec)
            return (SkillFinder.find(in: folder.path), source, commit)
        }
    }

    private func load(_ url: URL) {
        guard !loading else { return }
        if url.pathExtension.lowercased() == SkillSet.fileExtension { return loadSet(url) }
        start {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let folder = url.pathExtension.lowercased() == "zip" ? try SkillFinder.unzip(url) : url
            return (SkillFinder.find(in: folder.path), "local:" + Paths.abbreviate(url.path), nil)
        }
    }

    /// A skill list: download each repo, find each skill, then the usual review.
    private func loadSet(_ url: URL) {
        target = nil
        start {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let set = try SkillSet.read(try Data(contentsOf: url))
            let result = set.fetch()
            return (result.found, "", nil, result.origins, result.notes)
        }
    }

    private func start(_ work: @escaping @Sendable () throws -> ([FoundSkill], String, String?)) {
        start { let (f, s, c) = try work(); return (f, s, c, [:], []) }
    }

    private func start(_ work: @escaping @Sendable () throws -> ([FoundSkill], String, String?, [String: SkillOrigin], [String])) {
        guard !loading else { return }
        loading = true
        error = nil
        Task {
            let result = await Task.detached {
                Result {
                    let (skills, source, commit, origins, notes) = try work()
                    let choices = InstallChoices(skills)
                    let findings = try choices.skills.reduce(into: [String: [RiskFinding]]()) { results, skill in
                        results[skill.id] = try Differ.installRisks(at: skill.path)
                    }
                    return (choices, source, commit, origins, notes, findings)
                }
            }.value
            loading = false
            switch result {
            case .success(let (choices, source, commit, origins, notes, findings)):
                self.origins = origins
                self.notes = notes
                self.findings = findings
                self.choices = choices
                self.source = source
                self.commit = commit
                if choices.skills.isEmpty { error = L("未找到 skill（需包含 SKILL.md 的資料夾）。") }
            case .failure(let e):
                error = e.localizedDescription
            }
        }
    }

    private func close() {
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

    init(_ found: [FoundSkill]) {
        var seen = Set<String>()
        skills = found.filter { seen.insert($0.id).inserted }
        let groups = Dictionary(grouping: skills, by: \.name)
        duplicates = Set(groups.compactMap { $1.count > 1 ? $0 : nil })
        for skill in skills where !duplicates.contains(skill.name) { chosen[skill.name] = skill.id }
    }

    var selected: [FoundSkill] { skills.filter(contains) }
    func contains(_ skill: FoundSkill) -> Bool { chosen[skill.name] == skill.id }
    mutating func toggle(_ skill: FoundSkill) {
        chosen[skill.name] = contains(skill) ? nil : skill.id
    }
}

struct InstallSelection: Equatable, Sendable {
    let skills: [FoundSkill]
    let harnesses: [String]
    let project: Project?
    let source: String
    let commit: String?
    let origins: [String: SkillOrigin]

    init?(skills: [FoundSkill], harnesses: [String], target: UUID?, project: Project?,
          source: String, commit: String?, origins: [String: SkillOrigin]) {
        guard !skills.isEmpty, !harnesses.isEmpty, target == project?.id,
              origins.isEmpty || target == nil else { return nil }
        self.skills = skills
        self.harnesses = harnesses
        self.project = project
        self.source = source
        self.commit = commit
        self.origins = origins
    }

    func plan(with ops: Operations) -> Plan {
        if let project {
            return project.withAccess { path, _ in
                var current = project
                current.path = path
                return ops.planProjectAdd(skills, project: current, harnesses: harnesses, source: source, commit: commit)
            }.made(with: ops)
        }
        return ops.planAdd(skills, harnesses: harnesses, source: source, commit: commit, origins: origins).made(with: ops)
    }
}
