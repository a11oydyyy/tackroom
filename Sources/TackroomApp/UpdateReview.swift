import SwiftUI
import TackroomKit

struct UpdateReviewDetails: Sendable {
    let candidate: UpdateCandidate
    let changes: [FileChange]
    let mine: [FileChange]
    let merge: MergeResult?
    let explanationSubject: ExplainRequest.Subject?

    init(candidate: UpdateCandidate, checker: UpdateChecker, output: URL) throws {
        self.candidate = candidate
        (merge, mine, changes, explanationSubject) = try candidate.withProjectAccess {
            let merge = if candidate.hasLocalEdits && candidate.canMergeLocalEdits && candidate.basePath != nil && !candidate.refusesProjectRename {
                try checker.buildMerge(candidate, into: output)
            } else { nil as MergeResult? }
            let mine = candidate.hasLocalEdits ? candidate.basePath.map { Differ.compare(old: $0, new: candidate.oldPath) } ?? [] : []
            let changes = Differ.compare(old: candidate.authorChangesFrom, new: candidate.newPath)
            let subject: ExplainRequest.Subject? = candidate.project == nil && candidate.hasCurrentExplanationBaseline()
                ? .init(update: candidate) : nil
            return (merge, mine, changes, subject)
        }
    }

    func matchingMerge(for update: UpdateCandidate) -> MergeResult? {
        guard candidate == update, let merge, merge.matchesLocal(of: update) else { return nil }
        return merge
    }
}

struct UpdateReview: View {
    @EnvironmentObject private var model: AppModel
    let update: UpdateCandidate
    @State private var reviewed: ReviewKey?
    @State private var details: UpdateReviewDetails?
    @State private var reviewError: String?
    @State private var confirming: String?
    @State private var appeared = false
    @State private var showsRiskMethod = false
    @State private var wideRiskReview = false

    private struct MergeRequest {
        let id = UUID()
        let candidate: UpdateCandidate
        let assistant: SkillAssistant
    }
    @State private var requestedMerge: MergeRequest?
    @State private var attemptedAutomatic: UpdateCandidate?

    private struct ReviewKey: Equatable {
        let candidate: UpdateCandidate
        let localScan: Date?
        let requestID: UUID?
        let assistant: SkillAssistant?
    }

    private var reviewKey: ReviewKey {
        let request = requestedMerge?.candidate == update ? requestedMerge : nil
        let choice = request?.assistant ?? model.mergeAssistant
        return ReviewKey(candidate: update, localScan: update.basePath == nil ? model.lastScan : nil,
                         requestID: request?.id, assistant: choice.flatMap { model.canUse($0) ? $0 : nil })
    }

    private var edited: Bool { update.hasLocalEdits }
    private var unknownBase: Bool { update.local == .unknown }
    var offersKeepLocalVersion: Bool { edited || unknownBase }
    private var merge: MergeResult? { details?.matchingMerge(for: update) }
    private var canMerge: Bool { edited && merge?.conflicts.isEmpty == true }
    private var isReady: Bool { reviewed == reviewKey }
    private var changes: [FileChange] { isReady ? details?.changes ?? [] : [] }

    var body: some View {
        Group {
            if let reviewError {
                VStack(spacing: 8) {
                    Label(L("無法核對更新"), systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text(reviewError).foregroundStyle(.secondary)
                }
            } else {
                reviewBody
            }
        }
        .whenChanged(of: update) { requestedMerge = nil; attemptedAutomatic = nil }
        .task(id: reviewKey) {
            guard !Task.isCancelled else { return }
            let key = reviewKey
            reviewed = nil
            details = nil
            reviewError = nil
            confirming = nil
            let u = update
            let checker = UpdateChecker(store: model.operations.store, home: model.home, adapters: model.adapters)
            let out = model.home.appendingPathComponent("Library/Caches/Tackroom/merges/\(UUID().uuidString)")
            // A settings edit invalidates the old preview. Never send another
            // request for the same review while the user is editing defaults.
            let assistant = key.requestID != nil || attemptedAutomatic != u ? key.assistant : nil
            if key.requestID == nil { attemptedAutomatic = u }
            let loaded = await model.tracked(L("正在讀取更新內容…")) {
                Merger.$assistant.withValue(assistant) {
                    Result { try UpdateReviewDetails(candidate: u, checker: checker, output: out) }
                }
            }.value
            guard !Task.isCancelled, key == reviewKey else {
                try? FileManager.default.removeItem(at: out)
                return
            }
            switch loaded {
            case .success(let details):
                self.details = details
                reviewed = key
                withAnimation(Theme.ease) { appeared = true }
            case .failure(let error):
                reviewError = error.localizedDescription
            }
        }
    }

    private var reviewBody: some View {
        let findings = changes.flatMap(\.risks).sorted { $0.severity > $1.severity }
        let high = findings.filter { $0.severity == .high }
        let medium = findings.filter { $0.severity == .medium }
        let entry = model.updateEntry(update)

        return ZStack(alignment: .bottom) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    slip(entry: entry, findings: findings, high: high, medium: medium)
                    if unknownBase || !high.isEmpty {
                        Text(lead(high: high, medium: medium))
                            .font(.system(size: 13.5)).lineSpacing(5).foregroundStyle(Theme.ink2)
                            .frame(maxWidth: 540, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 16)
                    }

                    if let renamed = update.renamedTo {
                        note(L("新版把名稱改成「\(renamed)」"), update.refusesProjectRename
                             ? L("新版更改了 skill 名稱，無法在專案內套用。")
                             : L("套用後，agent 將以新名稱呼叫此 skill，Tackroom 亦以新名稱列出。"))
                    }
                    if !update.canMergeLocalEdits {
                        note(L("無法自動合併"), L("專案內有不同的本機副本，無法自動合併。"))
                    }
                    if update.isRepairingProjectUpdate {
                        note(L("中斷的更新"), L("繼續套用上次確認的版本，補完剩餘的 agent 副本。"))
                    }
                    if let conflicts = merge?.conflicts, edited, !conflicts.isEmpty {
                        note(L("無法自動合併"), L("本機與作者修改了 \(conflicts.joined(separator: L("、"))) 的同一段落。可保留本機版本，或改用新版後再手動補回修改。"))
                    }

                    if let merge, merge.conflicts.contains("SKILL.md") || merge.resolvedBy != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            if let choice = merge.resolvedBy {
                                Text(L("由 \(choice.label) 合併 SKILL.md")).font(.callout)
                            } else if reviewKey.requestID != nil {
                                Text(L("Agent 未能產生有效的 SKILL.md，請手動檢視。")).foregroundStyle(Theme.red)
                            }
                            MergeAssistantControl(previous: merge.resolvedBy ?? requestedMerge?.assistant) { choice in
                                requestedMerge = MergeRequest(candidate: update, assistant: choice)
                            }
                        }
                        .padding(.top, 14)
                    } else if !isReady, reviewKey.requestID != nil {
                        ProgressLine(title: L("正在合併…")).padding(.top, 14)
                    }

                    riskAndExplanation(findings: findings, high: high, medium: medium)

                    sectionLabel(unknownBase ? L("本機版本與新版的差異") : L("作者的變更"),
                                 hint: unknownBase ? L("這些差異可能來自本機修改或作者更新。SKILL.md 的說明文字同樣屬於給 AI 的指令。")
                                     : L("SKILL.md 的說明文字同樣是給 AI 的指令，也需檢視。"))
                    LazyVStack(alignment: .leading, spacing: 26) {
                        ReviewPages(items: changes, limit: 4) { page in
                            ForEach(page) { change in
                                ProseDiff(change: change, left: unknownBase ? L("本機版本") : edited ? L("原本的版本") : L("目前"), right: L("新版"))
                            }
                        }
                    }
                    if edited {
                        sectionLabel(update.local == .edited(whitespaceOnly: true) ? L("本機修改（僅空格或換行）") : L("本機修改"),
                                     hint: L("與安裝時的版本比較。"))
                        LazyVStack(alignment: .leading, spacing: 26) {
                            ReviewPages(items: isReady ? details?.mine ?? [] : [], limit: 4) { page in
                                ForEach(page) { change in
                                    ProseDiff(change: change, left: L("原本的版本"), right: L("本機版本"))
                                }
                            }
                        }
                    }
                    Color.clear.frame(height: 90)
                }
                .padding(EdgeInsets(top: 52, leading: 40, bottom: 0, trailing: 40))
                .arrives(appeared)
            }

            ActionDock {
                if update.isRepairingProjectUpdate {
                    PillButton(title: L("完成中斷更新"), primary: true) { apply() }
                        .disabled(model.isWriting)
                } else if let message = confirming {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12)).foregroundStyle(high.isEmpty ? Theme.ink : Theme.red)
                        .padding(.leading, 12).padding(.trailing, 4)
                    PillButton(title: L("取消")) { withAnimation(Theme.ease) { confirming = nil } }
                    PillButton(title: edited || unknownBase ? L("確定改用新版") : L("仍要套用"), primary: true) { confirming = nil; apply() }
                        .disabled(model.isWriting)
                } else if offersKeepLocalVersion {
                    if update.project != nil { pinButton }
                    PillButton(title: L("保留本機版本")) { let u = update; model.propose { $0.planSkipUpdate(u) } }
                        .controlHint(L("不套用此版本；上游發布其他新版本時會再通知"), wash: false)
                    PillButton(title: L("改用新版…"), primary: !canMerge) {
                        withAnimation(Theme.ease) {
                            confirming = (high.isEmpty ? "" : L("新版含高風險變更。")) + L("本機版本將被取代，可在「紀錄」中退回。")
                        }
                    }
                    .disabled(model.isWriting || update.refusesProjectRename)
                    if canMerge {
                        PillButton(title: high.isEmpty ? L("合併兩邊") : L("合併兩邊…"), primary: true) { mergeNow(high: !high.isEmpty) }
                            .controlHint(L("套用作者的變更，並保留本機修改"), wash: false)
                            .disabled(model.isWriting)
                    }
                } else {
                    if !high.isEmpty {
                        Label("有高風險，套用前會再確認", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11.5)).foregroundStyle(Theme.ink2).padding(.leading, 12).padding(.trailing, 4)
                    }
                    pinButton
                    PillButton(title: L("略過這一版")) { let u = update; model.propose { $0.planSkipUpdate(u) } }
                    PillButton(title: high.isEmpty ? L("套用") : L("套用…"), primary: true) {
                        if high.isEmpty { apply() } else { withAnimation(Theme.ease) { confirming = L("此版本含高風險變更，確定要套用？") } }
                    }
                    .disabled(model.isWriting || update.refusesProjectRename)
                }
            }
            .disabled(!isReady)
        }
    }

    private var pinButton: some View {
        PillButton(title: L("固定目前版本")) {
            let u = update
            model.propose { $0.planPin(u.name, pinned: true, project: u.project) }
        }
    }

    private func riskAndExplanation(findings: [RiskFinding], high: [RiskFinding], medium: [RiskFinding]) -> some View {
        let subject = isReady ? details?.explanationSubject : nil
        let risk = VStack(alignment: .leading, spacing: 10) {
            riskMethodTitle
            riskCard(findings: findings)
        }
        let explanation = VStack(alignment: .leading, spacing: 10) {
            ExplainControls(subject: subject)
            if let request = model.explanation(for: subject, status: .answered) {
                AgentExplanationCard(request: request)
            }
        }

        let layout = wideRiskReview ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
        return layout {
            if !findings.isEmpty { risk.frame(maxWidth: .infinity, alignment: .leading) }
            if update.project == nil {
                explanation.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 585 } action: { wideRiskReview = $0 }
        .padding(.top, 30)
    }

    /// What the check found, most serious first. The counts are on the slip above.
    private func riskCard(findings: [RiskFinding]) -> some View {
        VStack(spacing: 0) {
            ReviewPages(items: findings, limit: 5) { page in
                ForEach(Array(page.enumerated()), id: \.offset) { i, f in
                    HStack(spacing: 12) {
                        Text(f.severity == .high ? L("高") : f.severity == .medium ? L("注意") : L("提醒"))
                            .font(Typeface.data(11)).fontWeight(.semibold)
                            .foregroundStyle(color(f.severity))
                            .frame(width: 36, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.text).font(.system(size: 12.5)).lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                            let why = Words.riskWhy(f.text)
                            if !why.isEmpty {
                                Text(why).font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 4)
                        if let line = f.line {
                            Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink3)
                                .lineLimit(1).truncationMode(.tail)
                                .frame(minWidth: 64, maxWidth: 180, alignment: .trailing)
                                .hint(line)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 42)
                    .overlay(alignment: .top) { if i > 0 { Theme.line.frame(height: 0.5) } }
                }
            }
        }
        .card()
    }

    private func note(_ head: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Theme.amber).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(head).font(.system(size: 12.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12).padding(.horizontal, 16)
        .card()
        .padding(.top, 14)
    }

    private func color(_ s: RiskSeverity) -> Color { s == .high ? Theme.red : s == .medium ? Theme.amber : Theme.ink2 }

    private func headline(high: [RiskFinding], medium: [RiskFinding]) -> String {
        if unknownBase { return L("本機版本與上游不同") }
        if edited { return canMerge ? L("可合併本機修改") : merge == nil ? L("本機與作者皆有修改") : L("本機與作者修改了同一段落") }
        if high.contains(where: { $0.topic == .secrets }) { return L("新版會讀取密碼或金鑰") }
        if high.contains(where: { $0.topic == .addsProgram }) && medium.contains(where: { $0.topic == .network }) {
            return L("新版會連網傳送資料")
        }
        if let first = high.first { return first.text }
        if !medium.isEmpty { return L("新版有需要留意的變更") }
        return changes.allSatisfy({ $0.path.hasSuffix(".md") }) ? L("僅修改說明文字") : L("小幅更新")
    }

    private func lead(high: [RiskFinding], medium: [RiskFinding]) -> String {
        if unknownBase {
            return L("無法判定本機版本對應的上游版本，因此無法區分差異來自本機修改或作者更新。請檢視下方差異後再決定。")
        }
        if edited {
            let risk = high.isEmpty ? "" : L("作者的變更含高風險項目，請先檢視。")
            return (canMerge ? L("作者修改與本機修改沒有重疊，合併後雙方修改皆會保留。") : L("上游有新版本，且此 skill 已在本機修改。")) + risk
        }
        let all = (high + medium).map(\.text)
        if all.isEmpty { return L("未發現風險，檢視變更後即可套用。") }
        return high.isEmpty ? L("有數項需要留意，請檢視後再決定。") : L("建議先檢視下方變更；套用前會再次確認。")
    }

    /// The change slip: a stub with the two versions, old above new, and the
    /// conclusion beside it with the counts on dotted rows.
    private func slip(entry: LockEntry?, findings: [RiskFinding], high: [RiskFinding], medium: [RiskFinding]) -> some View {
        let installed = entry.flatMap { ISO8601DateFormatter().date(from: $0.installedAt) }
            .map { $0.formatted(.dateTime.month().day()) + L("安裝") }
        let note = edited ? L("含本機修改") : unknownBase ? L("無法對應上游版本") : installed
        let subject = Self.slipSubject(name: update.name, project: update.project?.name, agentCount: entry?.harnesses.count ?? 0)
        let stub = VStack(spacing: 3) {
            Text(L("目前")).font(Typeface.data(10.5)).foregroundStyle(Theme.ink3)
            Text(update.fromCommit.map(Words.shortCommit) ?? L("本機版"))
                .font(Typeface.data(15)).foregroundStyle(Theme.ink)
                .hint(update.fromCommit)
            if let note {
                Text(note).font(Typeface.data(10.5)).foregroundStyle(edited || unknownBase ? Theme.amber : Theme.ink3)
            }
            Text("↓").font(Typeface.data(12)).foregroundStyle(Theme.ink3).padding(.vertical, 2).accessibilityHidden(true)
            Text(L("新版本")).font(Typeface.data(10.5)).foregroundStyle(Theme.ink3)
            Text(Words.shortCommit(update.toCommit)).font(Typeface.data(15)).foregroundStyle(Theme.ink)
                .hint(update.toCommit)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .multilineTextAlignment(.center)
        .frame(width: 72)
        .padding(EdgeInsets(top: 22, leading: 24, bottom: 22, trailing: 16))
        let main = VStack(alignment: .leading, spacing: 8) {
            Text(headline(high: high, medium: medium))
                .font(Typeface.name(20)).tracking(-0.2)
                .fixedSize(horizontal: false, vertical: true)
                .hint(unknownBase || !high.isEmpty ? nil : lead(high: high, medium: medium))
            VStack(spacing: 0) {
                LeaderRow(item: LeaderItem(key: subject.key, value: subject.value, keepsValue: true))
                LeaderRow(item: LeaderItem(key: unknownBase ? L("不同的檔案") : L("作者修改的檔案"),
                                           value: "\(changes.count)", keepsValue: true))
                LeaderRow(item: LeaderItem(key: L("高風險 / 需留意"), value: "\(high.count) / \(medium.count)",
                                           tone: !high.isEmpty ? Theme.red : !medium.isEmpty ? Theme.amber : Theme.ink,
                                           keepsValue: true))
            }
            if isReady && findings.isEmpty {
                HStack(spacing: 6) {
                    ManagedMark(size: 13)
                    Text(L("沒有發現風險")).font(.system(size: 12.5)).foregroundStyle(Theme.green)
                    riskMethodTitle
                }
                .padding(.top, 2)
            }
        }
        .padding(EdgeInsets(top: 22, leading: 16, bottom: 22, trailing: 20))
        .frame(maxWidth: .infinity, alignment: .leading)
        return HStack(alignment: .center, spacing: 0) {
            stub
            RuleLine(vertical: true)
                .stroke(Theme.selStroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: 1)
            main
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.paper)
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5)))
    }

    /// The slip's first row: 「sync-clean · 專案 my-blog · 影響 ……… 1 個 agent」.
    static func slipSubject(name: String, project: String?, agentCount: Int) -> (key: String, value: String) {
        let key = ([name] + (project.map { [L("專案 \($0)")] } ?? []) + [L("影響")]).joined(separator: " · ")
        return (key, L("\(agentCount) 個 agent"))
    }

    private var riskMethodTitle: some View {
        Button { showsRiskMethod.toggle() } label: {
            HStack(spacing: 5) {
                Text(L("檢查結果"))
                Image(systemName: "questionmark.circle")
            }
            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("風險判斷方式"))
        .whenPressed(.return) {
            showsRiskMethod.toggle()
            return .handled
        }
        .controlHint(Words.riskMethod, suppressed: showsRiskMethod)
        .popover(isPresented: $showsRiskMethod, arrowEdge: .bottom) {
            Text(Words.riskMethod)
                .font(.system(size: 12)).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 256, alignment: .leading)
                .padding(12)
        }
    }

    private func sectionLabel(_ text: String, hint: String? = nil) -> some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2)
            .hint(hint)
            .padding(.top, 30).padding(.bottom, 10)
    }

    private var requiresVariantReview: Bool {
        guard update.project == nil, let entry = model.lock.skills[update.name] else { return false }
        return entry.readaptations?.isEmpty == false || (entry.variants?.isEmpty == false && model.mergeAssistant != nil)
    }

    private func apply() {
        if requiresVariantReview {
            let candidate = update
            model.propose { $0.planApplyUpdate(candidate) }
            return
        }
        let ops = model.operations
        let u = update
        Task {
            let plan = await model.tracked(L("正在準備變更預覽…")) { ops.planApplyUpdate(u).made(with: ops) }.value
            model.run(plan)
        }
    }

    private func mergeNow(high: Bool) {
        guard isReady, let merge else { return }
        let u = update
        if high || merge.resolvedBy != nil || requiresVariantReview {
            model.propose { original in
                var ops = original
                if let choice = merge.resolvedBy { ops.variantMergeAssistant = choice }
                return Merger.$assistant.withValue(merge.resolvedBy) { ops.planMergeUpdate(u, merge: merge) }
            }
        } else {
            let ops = model.operations
            Task {
                let plan = await model.tracked(L("正在合併…")) { ops.planMergeUpdate(u, merge: merge).made(with: ops) }.value
                model.run(plan)
            }
        }
    }
}

/// One changed file as unified lines with context.
struct DiffCard: View {
    let change: FileChange
    /// Column titles for the left (old) and right (new) side.
    var left: String
    var right: String
    @State private var expanded: Bool

    init(change: FileChange, left: String = L("目前"), right: String = L("新版")) {
        self.change = change
        self.left = left
        self.right = right
        _expanded = State(initialValue: !change.isInIgnoredPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Theme.ease) { expanded.toggle() } } label: {
                HStack(spacing: 8) {
                    Text(change.path).font(.system(size: 12, design: .monospaced))
                    Spacer()
                    if change.isUnanalysed {
                        Text(L("未分析")).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.amber)
                    }
                    Text(Self.kind(change)).font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(change.severity == .high ? Theme.red : Theme.ink2)
                        .padding(.horizontal, 6).frame(height: 19)
                        .background(RoundedRectangle(cornerRadius: 6).fill((change.severity == .high ? Theme.red : Theme.ink2).opacity(0.11)))
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 14).frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverTint(radius: 0))
            if expanded {
                Theme.line.frame(height: 0.5)
                if let lines = change.lines {
                    sideBySide(lines)
                } else {
                    Text(L("二進位檔或檔案過大，無法顯示")).font(.system(size: 11.5)).foregroundStyle(Theme.ink3).padding(14)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .card()
    }

    /// Old on the left, new on the right; changed runs line up row by row.
    private func sideBySide(_ lines: [LineDiff]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(left).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 14)
                Theme.line.frame(width: 0.5)
                Text(right).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 14)
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink2)
            .frame(height: 26)
            Theme.line.frame(height: 0.5)
            ForEach(Array(Self.rows(lines).enumerated()), id: \.offset) { _, row in
                if let row {
                    HStack(alignment: .top, spacing: 0) {
                        cell(row.0, removed: true)
                        Theme.line.frame(width: 0.5)
                        cell(row.1, removed: false)
                    }
                } else {
                    Text("⋯").foregroundStyle(Theme.ink3).frame(maxWidth: .infinity).padding(.vertical, 2)
                }
            }
        }
        .font(.system(size: 11.5, design: .monospaced))
        .textSelection(.enabled)
        .padding(.bottom, 4)
    }

    private func cell(_ line: LineDiff?, removed: Bool) -> some View {
        let changed = line.map { $0.kind != .same } ?? false
        let tint = removed ? Theme.red : Theme.green
        return HStack(alignment: .top, spacing: 8) {
            Text((removed ? line?.oldNumber : line?.newNumber).map(String.init) ?? "")
                .foregroundStyle(Theme.ink3).frame(width: 24, alignment: .trailing)
            Text(line?.text ?? "").fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(changed ? tint.opacity(removed ? 0.08 : 0.09) : (line == nil ? Theme.ink3.opacity(0.04) : .clear))
    }

    /// Pairs lines into (left, right) rows: same lines on both sides, the
    /// removed lines of a changed run next to its added lines.
    static func rows(_ lines: [LineDiff], context: Int = 2) -> [(LineDiff?, LineDiff?)?] {
        var out: [(LineDiff?, LineDiff?)?] = []
        var removed: [LineDiff] = [], added: [LineDiff] = []
        func flush() {
            for i in 0..<max(removed.count, added.count) {
                out.append((i < removed.count ? removed[i] : nil, i < added.count ? added[i] : nil))
            }
            removed = []; added = []
        }
        var next = 0
        for index in lines.indices where lines[index].kind != .same {
            let start = max(index - context, 0)
            if next > 0, start > next { flush(); out.append(nil) }
            next = max(next, start)
            while next < min(index + context + 1, lines.count) {
                let line = lines[next]
                switch line.kind {
                case .removed: removed.append(line)
                case .added: added.append(line)
                case .same: flush(); out.append((line, line))
                }
                next += 1
            }
        }
        flush()
        return out
    }

    static func summary(_ change: FileChange) -> String {
        guard let lines = change.lines else { return kind(change) }
        switch change.kind {
        case .added: return L("新增檔案 · \(lines.count) 行")
        case .removed: return L("刪除檔案 · \(lines.count) 行")
        case .modified: return L("改了 \(ProseDiff.hunks(lines)) 處")
        }
    }

    private static func kind(_ change: FileChange) -> String {
        switch change.kind {
        case .added: return L("新檔案")
        case .removed: return L("刪除")
        case .modified: return L("修改")
        }
    }
}

// MARK: - Changes marked on the text

/// A changed file read as text: unchanged context in the third ink, and the
/// change marked on the sentence itself, deletions struck through in red and
/// insertions underlined on a green wash. Line numbers sit in the margin.
/// 「逐行對照」 opens the side-by-side view for the file.
struct ProseDiff: View {
    let change: FileChange
    var left = L("目前")
    var right = L("新版")
    @State private var sideBySide = false

    /// One printed line: its number and its pieces.
    struct ProseLine: Hashable {
        enum Mark: Hashable { case same, deleted, inserted }
        struct Piece: Hashable {
            var text: String
            var mark: Mark
        }
        var number: Int
        var pieces: [Piece]
        var context: Bool
    }

    var body: some View {
        let reading = ["md", "markdown", "txt", ""].contains((change.path as NSString).pathExtension.lowercased())
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(change.path).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                if change.isUnanalysed {
                    Text(L("未分析")).foregroundStyle(Theme.amber)
                }
                Spacer(minLength: 8)
                Text(DiffCard.summary(change)).foregroundStyle(change.severity == .high ? Theme.red : Theme.ink3)
                if change.lines != nil {
                    Button(sideBySide ? L("收起對照") : L("逐行對照")) { withAnimation(Theme.ease) { sideBySide.toggle() } }
                        .buttonStyle(HoverTint(radius: 12, base: Theme.soft, hPad: 10, height: 24))
                        .font(Typeface.aux).foregroundStyle(Theme.ink)
                }
            }
            .font(Typeface.data())
            .padding(.bottom, 6)
            .overlay(alignment: .bottom) { Theme.selStroke.frame(height: 0.5) }
            .padding(.bottom, 8)

            if sideBySide {
                DiffCard(change: change, left: left, right: right)
                    .transition(Motion.rise(-4))
            } else if change.kind == .modified, let raw = change.lines, !change.isInIgnoredPath {
                let lines = Self.prose(raw)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        if let line {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(line.number)").font(Typeface.data(10.5)).foregroundStyle(Theme.ink3)
                                    .frame(width: 30, alignment: .trailing)
                                Self.text(line, reading: reading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 3)
                        } else {
                            Text("⋯").font(Typeface.data(10.5)).foregroundStyle(Theme.ink3)
                                .frame(width: 30, alignment: .trailing).padding(.vertical, 1)
                        }
                    }
                }
                .textSelection(.enabled)
                .transition(.opacity)
            } else if change.lines == nil {
                Text(L("二進位檔或檔案過大，無法顯示")).font(Typeface.aux).foregroundStyle(Theme.ink3)
            }
        }
    }

    private static func text(_ line: ProseLine, reading: Bool) -> some View {
        var out = AttributedString()
        for piece in line.pieces {
            var a = AttributedString(piece.text)
            switch piece.mark {
            case .same: a.foregroundColor = line.context ? Theme.ink3 : Theme.ink
            case .deleted:
                a.foregroundColor = Theme.red
                a.strikethroughStyle = Text.LineStyle(pattern: .solid, color: Theme.red)
            case .inserted:
                a.foregroundColor = Theme.ink
                a.backgroundColor = Theme.green.opacity(0.13)
                a.underlineStyle = Text.LineStyle(pattern: .solid, color: Theme.green)
            }
            out += a
        }
        return Text(out).font(reading ? Typeface.reading(15) : Typeface.data(12)).lineSpacing(reading ? 6 : 3)
    }

    /// Places where the file changed: each run of removed and added lines.
    static func hunks(_ lines: [LineDiff]) -> Int {
        var n = 0, inRun = false
        for l in lines {
            if l.kind == .same { inRun = false } else if !inRun { n += 1; inRun = true }
        }
        return n
    }

    /// The changed lines with one line of context on each side; nil marks a gap.
    /// A removed line followed by an added one is read as one line edited in
    /// place: only the words that differ are marked.
    static func prose(_ lines: [LineDiff]) -> [ProseLine?] {
        var out: [ProseLine?] = []
        for row in DiffCard.rows(lines, context: 1) {
            guard let (old, new) = row else { out.append(nil); continue }
            let number = new?.newNumber ?? old?.oldNumber ?? 0
            if let old, let new {
                if old.kind == .same {
                    guard !old.text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                    out.append(ProseLine(number: number, pieces: [.init(text: old.text, mark: .same)], context: true))
                } else {
                    out.append(ProseLine(number: number, pieces: words(old.text, new.text), context: false))
                }
            } else if let line = old ?? new {
                let piece = ProseLine.Piece(text: line.text, mark: old == nil ? .inserted : .deleted)
                out.append(ProseLine(number: number, pieces: [piece], context: false))
            }
        }
        return out
    }

    /// The same start and end kept plain, the differing middle marked:
    /// 「check ~~the answer.~~ __the answer against the source.__」.
    static func words(_ old: String, _ new: String) -> [ProseLine.Piece] {
        let a = tokens(old), b = tokens(new)
        var prefix = 0
        while prefix < min(a.count, b.count), a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(a.count, b.count) - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        var out: [ProseLine.Piece] = []
        var head = a[..<prefix].joined(), gone = a[prefix..<(a.count - suffix)].joined()
        var came = b[prefix..<(b.count - suffix)].joined()
        let tail = a[(a.count - suffix)...].joined()
        // A pure addition or deletion keeps its leading space unmarked.
        if gone.isEmpty, came.first?.isWhitespace == true {
            head += came.prefix(while: \.isWhitespace); came = String(came.drop(while: \.isWhitespace))
        } else if came.isEmpty, gone.first?.isWhitespace == true {
            head += gone.prefix(while: \.isWhitespace); gone = String(gone.drop(while: \.isWhitespace))
        }
        if !head.isEmpty { out.append(.init(text: head, mark: .same)) }
        if !gone.isEmpty { out.append(.init(text: gone, mark: .deleted)) }
        // A space between the struck and the new words, except in Chinese.
        if !gone.isEmpty && !came.isEmpty && !(gone + came).unicodeScalars.contains(where: { $0.value >= 0x2E80 }) {
            out.append(.init(text: " ", mark: .same))
        }
        if !came.isEmpty { out.append(.init(text: came, mark: .inserted)) }
        if !tail.isEmpty { out.append(.init(text: tail, mark: .same)) }
        return out
    }

    /// Words, runs of spaces, and single characters of Chinese or punctuation.
    static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var curIsWord = false, curIsSpace = false
        for ch in s {
            let word = ch.isLetter && !ch.unicodeScalars.contains { $0.value >= 0x2E80 } || ch.isNumber || ch == "_"
            let space = ch.isWhitespace
            if (word && curIsWord) || (space && curIsSpace) {
                cur.append(ch)
            } else {
                if !cur.isEmpty { out.append(cur) }
                cur = String(ch); curIsWord = word; curIsSpace = space
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
