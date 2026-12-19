import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TackroomKit

// MARK: - Skill list files

enum SkillSetFile {
    static var type: UTType { UTType(filenameExtension: SkillSet.fileExtension, conformingTo: .json) ?? .json }
}

extension AppModel {
    /// Saves a small list of skills (where each comes from, not their files)
    /// for a friend to open in Tackroom. Your own or local skills can't be
    /// fetched by someone else, so they are left out and named.
    /// `groups`: as the page shows them, so each shares the record of the
    /// copy in view (a project's own, or the global one).
    func exportSet(_ groups: [SkillGroup], suggestedName: String) {
        let (set, left) = SkillSet.make(name: suggestedName, entries: groups.filter { !$0.isHarnessOwned }.map { ($0.name, $0.managementEntry) })
        guard !set.skills.isEmpty else {
            fail(L("這些 skill 皆非從 GitHub 安裝，他人無法下載。可將 skill 拖至 Finder 打包為 .zip 後分享。"))
            return
        }
        guard set.skills.count <= SkillSet.limit else {
            fail(L("一份清單最多 \(SkillSet.limit) 個 skill，請分成幾份匯出。"))
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName + "." + SkillSet.fileExtension
        panel.allowedContentTypes = [SkillSetFile.type]
        panel.message = L("清單僅記錄各 skill 的來源與版本，不含檔案內容。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try set.encoded().write(to: url, options: .atomic)
            showToast(left.isEmpty ? L("已匯出 \(set.skills.count) 個 skill 的清單")
                      : L("已匯出 \(set.skills.count) 個；\(left.joined(separator: L("、"))) 不是從 GitHub 安裝的，沒有放進去"),
                      plain: true, on: .page(.skills))
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Global instruction files that could take part in keeping them alike:
    /// the ones whose agent folder exists on this Mac.
    var syncCandidates: [String] {
        AgentDocs.globalFiles.filter { FileManager.default.fileExists(atPath: (Paths.expand($0) as NSString).deletingLastPathComponent) }
    }

    func setDocSync(_ sync: DocSync?) {
        do {
            try DocSync.save(sync)
            withAnimation(Theme.ease) { docSync = sync }
        } catch {
            fail(error.localizedDescription)
        }
    }
}

// MARK: - 建立新 skill

/// What the new-skill form held when its preview opened.
struct CreateDraft: Equatable {
    let name: String
    let purpose: String
    let instructions: String
    let edited: Bool
    let agents: Set<String>

    var document: String { NewSkill.document(name: name, description: purpose, body: instructions) }
}

/// 缺欄位時只提示下一步。已填的內容有誤時，原因跟著欄位顯示。
struct CreateReadiness {
    let nameIssue: String?
    let purposeIssue: String?
    let next: String?
    let harnesses: [String]
    var ready: Bool { nameIssue == nil && purposeIssue == nil && next == nil }

    init(name: String, purpose: String, taken: Set<String>, agents: Set<String>, targets: InstallTargets) {
        harnesses = targets.choices.map(\.id).filter(agents.contains)
        let needsName = name.isEmpty
        let needsPurpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        nameIssue = needsName ? nil : NewSkill.nameProblem(name, taken: taken)
        purposeIssue = needsPurpose ? nil : NewSkill.descriptionProblem(purpose)
        if nameIssue != nil || purposeIssue != nil { next = nil }
        else if needsName { next = L("請輸入名稱。") }
        else if needsPurpose { next = L("請填寫用途。") }
        else if harnesses.isEmpty { next = L("請選擇套用位置。") }
        else { next = nil }
    }
}

enum CreateDraftHandoff {
    case none
    case preview(Plan, CreateDraft)
    case returned(CreateDraft)

    mutating func returnToForm(from plan: Plan) -> Bool {
        guard case .preview(let owner, let draft) = self, owner == plan else { return false }
        self = .returned(draft)
        return true
    }

    mutating func keepPreview(for plan: Plan?) {
        if case .preview(let owner, _) = self, owner != plan { self = .none }
    }

    mutating func takeReturned() -> CreateDraft? {
        guard case .returned(let draft) = self else { return nil }
        self = .none
        return draft
    }
}

/// Write a new skill: a name, what it is for, and its instructions. Saved into
/// Tackroom (managed) and turned on for the agents picked.
struct CreateSkillSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var purpose = ""
    @State private var instructions = ""
    @State private var bodyEdited = false
    @State private var agents: Set<String> = []
    @State private var error: String?
    @State private var saving = false
    @State private var closed = false

    private var targets: InstallTargets { model.installTargets(inProject: false) }

    private var readiness: CreateReadiness {
        let taken = Set(model.groups(for: .overview, search: false).map(\.name)).union(model.lock.skills.keys)
        return CreateReadiness(name: name, purpose: purpose, taken: taken, agents: agents, targets: targets)
    }

    var body: some View {
        let state = readiness
        let enabled = state.ready && !saving
        VStack(alignment: .leading, spacing: 14) {
            TwoTone(strong: L("建立新 skill"), rest: "", size: 20)

            field(L("名稱"), note: state.nameIssue, hint: L("用小寫英文字母和數字，單字間可加連字號。最多 64 個字元。")) {
                TextField("", text: $name, prompt: Text(L("例如 meeting-notes")).foregroundColor(Theme.ink3))
                    .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                    .accessibilityLabel(L("名稱"))
                    .whenChanged(of: name) { error = nil; refreshBody() }
            }
            .disabled(saving)
            field(L("用途"), note: state.purposeIssue, hint: L("寫出這個 skill 要做什麼、何時使用。")) {
                TextField("", text: $purpose, prompt: Text(L("例如整理會議決議與待辦")).foregroundColor(Theme.ink3), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...4)
                    .accessibilityLabel(L("用途"))
                    .whenChanged(of: purpose) { error = nil; refreshBody() }
            }
            .disabled(saving)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("SKILL.md 內容").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink2)
                    Spacer()
                    if bodyEdited {
                        Button("以範本重設") { error = nil; bodyEdited = false; refreshBody() }
                            .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                    }
                }
                TextEditor(text: Binding(get: { instructions }, set: { instructions = $0; bodyEdited = true; error = nil }))
                    .font(.system(size: 12.5, design: .monospaced))
                    .accessibilityLabel(L("SKILL.md 內容"))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 200)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
            }
            .disabled(saving)
            InstallTargetPicker(options: targets, agents: $agents) {
                Text(model.selection?.isProject == true ? L("套用於全域") : L("套用於"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink2)
            }
            .disabled(saving)
            .whenChanged(of: agents) { error = nil }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(Theme.amber) }
            HStack(spacing: 8) {
                if let next = state.next, error == nil {
                    Text(next).font(Typeface.aux).foregroundStyle(Theme.ink2)
                }
                Spacer()
                PillButton(title: L("取消")) {
                    closed = true
                    model.createDraft = .none
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                PillButton(title: L("預覽變更…"), primary: true) { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!enabled)
                    .waitsWhile(model.directWriteBlocked) { model.waitReason }
                    .animation(Theme.reduceMotion ? nil : Theme.hoverFade, value: enabled)
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(Theme.win)
        .onDisappear {
            if !closed { model.createDraft = .none }
            closed = true
        }
        .onAppear {
            if let d = model.createDraft.takeReturned() {
                name = d.name; purpose = d.purpose; agents = d.agents
                bodyEdited = d.edited; instructions = d.instructions
                return
            }
            agents = targets.initial
            refreshBody()
        }
    }

    private func field(_ title: String, note: String?, hint: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink2)
                    .fixedSize().hint(hint)
                if let note {
                    Text(note).font(.system(size: 11.5)).foregroundStyle(Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
        }
    }

    /// Until edited by hand, the instructions follow the name and purpose.
    private func refreshBody() {
        guard !bodyEdited else { return }
        instructions = NewSkill.starterBody(name: name, description: purpose)
    }

    private func create() {
        let state = readiness
        guard state.ready, !saving, !closed, let request = model.claimPreview(creating: true) else { return }
        let draft = CreateDraft(name: name, purpose: purpose, instructions: instructions, edited: bodyEdited, agents: Set(state.harnesses))
        let ops = model.operations
        let document = draft.document
        let harnesses = state.harnesses
        let skillName = draft.name
        saving = true
        error = nil
        let place = model.progress.takePressed()
        Task {
            let result: Result<Plan, Error> = await model.tracked(L("正在準備變更預覽…"), at: place, quiet: true) {
                Result {
                    let found = try NewSkill.stage(name: skillName, document: document)
                    return ops.planAdd([found], harnesses: harnesses, source: NewSkill.source).made(with: ops)
                }
            }.value
            saving = false
            if let place { model.progress.endWithoutCheck(at: place) }
            guard model.finishPreview(request, creating: true), !closed else { return }
            switch result {
            case .success(let plan):
                if let blocker = plan.blocker { error = blocker; return }
                closed = true
                model.createDraft = .preview(plan, draft)
                model.proposal = plan
                dismiss()
            case .failure(let e):
                error = e.localizedDescription
            }
        }
    }
}

// MARK: - 指令文件保持一致

/// One global instruction file leads; the ones chosen follow it. Off until a
/// main file is picked; following always goes through a preview.
struct DocSyncCard: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("docSyncOpen") private var open = false

    var body: some View {
        let candidates = model.syncCandidates
        if candidates.count >= 2 {
            let sync = model.docSync
            let compared = sync?.outOfStep()
            let behind = compared ?? []
            let unknown = sync != nil && compared == nil
            VStack(spacing: 0) {
                FoldHeader(icon: "arrow.triangle.branch", tint: TagStyle.accent("teal"), title: L("保持一致"),
                           subtitle: unknown ? L("無法比較：有文件不存在或無法讀取") : sync.map { s in
                               behind.isEmpty ? L("以 \(Paths.abbreviate(s.primary)) 為主，其他都一致")
                                   : L("以 \(Paths.abbreviate(s.primary)) 為主，\(behind.count) 份不同")
                           } ?? L("未開啟"),
                           subtitleColor: behind.isEmpty && !unknown ? Theme.ink3 : Theme.amber,
                           info: L("選定一份為「主要」，其他設為「跟隨」。主要文件變更後，可在此同步其他文件：不會自動改寫，每次皆先預覽，每份皆可在紀錄中復原。"),
                           open: $open) { EmptyView() }
                if open {
                    ForEach(candidates, id: \.self) { path in
                        Theme.line.frame(height: 0.5).padding(.leading, 12)
                        row(path, sync: sync, behind: behind, unknown: unknown)
                    }
                    if let sync, !behind.isEmpty {
                        Theme.line.frame(height: 0.5)
                        HStack {
                            Spacer()
                            PillButton(title: L("讓 \(behind.count) 份跟上…"), primary: true) {
                                model.propose { $0.planSyncDocs(sync) }
                            }
                        }
                        .padding(EdgeInsets(top: 9, leading: 12, bottom: 10, trailing: 12))
                    }
                }
            }
            .card(12)
            .padding(.bottom, 12)
        }
    }

    /// `unknown`: the files couldn't be compared, so no follower is called alike.
    private func row(_ path: String, sync: DocSync?, behind: [String], unknown: Bool) -> some View {
        let role: Int = sync?.primary == path ? 0 : sync?.followers.contains(path) == true ? 1 : 2
        let exists = FileManager.default.fileExists(atPath: Paths.expand(path))
        let differs = role == 1 && (unknown || behind.contains(path))
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Paths.abbreviate(Paths.expand(path))).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(!exists ? L("檔案尚未建立") : role == 1 && unknown ? L("無法比較")
                     : differs ? L("和主要文件不同")
                     : role == 1 ? L("和主要文件一致") : AgentDocs.readers(Paths.expand(path)).compactMap { id in model.adapter(id)?.name }.joined(separator: L("、")))
                    .font(.system(size: 10.5)).foregroundStyle(differs ? Theme.amber : Theme.ink3).lineLimit(1)
            }
            Spacer(minLength: 6)
            // A file that isn't there can't lead; following needs a main file first.
            Segments(options: [L("主要"), L("跟隨"), L("不動")], selected: role,
                     disabled: Set((sync == nil ? [1] : []) + (exists ? [] : [0]))) { choice in
                set(path, to: choice, sync: sync)
            }
        }
        .padding(.horizontal, 12).frame(height: 48)
    }

    private func set(_ path: String, to choice: Int, sync: DocSync?) {
        let others = model.syncCandidates.filter { $0 != path }
        switch choice {
        case 0:
            // A new main file: the old main and earlier followers keep following.
            let followers = (sync.map { [$0.primary] + $0.followers } ?? others).filter { $0 != path && others.contains($0) }
            model.setDocSync(DocSync(primary: path, followers: followers))
        case 1:
            guard let sync, sync.primary != path, !sync.followers.contains(path) else { return }
            model.setDocSync(DocSync(primary: sync.primary, followers: sync.followers + [path]))
        default:
            guard let sync else { return }
            // Leaving the main file turns it off.
            model.setDocSync(sync.primary == path ? nil : DocSync(primary: sync.primary, followers: sync.followers.filter { $0 != path }))
        }
    }
}

/// A small segmented choice in the app's style: the chosen part lifted.
struct Segments: View {
    let options: [String]
    let selected: Int
    var disabled: Set<Int> = []
    let choose: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, title in
                let on = i == selected
                Button { if !on { choose(i) } } label: {
                    Text(title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(on ? (i == 0 ? Color.white : Theme.ink) : disabled.contains(i) ? Theme.ink3.opacity(0.5) : Theme.ink3)
                        .frame(width: 40, height: 22)
                        .background {
                            if on { Capsule().fill(i == 0 ? Theme.brandFill : Theme.card).shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5) }
                        }
                        .contentShape(Capsule())
                        .hoverWash(Capsule(), color: on ? .clear : Theme.hover)
                }
                .buttonStyle(.plain)
                .disabled(disabled.contains(i))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.pillBg))
    }
}
