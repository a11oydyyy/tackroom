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
    @Environment(AppModel.self) private var model
    let update: UpdateCandidate
    @State private var reviewed: ReviewKey?
    @State private var details: UpdateReviewDetails?
    @State private var reviewError: String?
    @State private var confirming: String?
    @State private var appeared = false
    @State private var showsRiskMethod = false
    @State private var wideRiskReview = false

    private struct ReviewKey: Equatable {
        let candidate: UpdateCandidate
        let localScan: Date?
    }

    private var reviewKey: ReviewKey {
        ReviewKey(candidate: update, localScan: update.basePath == nil ? model.lastScan : nil)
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
                ContentUnavailableView {
                    Label(L("無法核對更新"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(reviewError)
                }
            } else {
                reviewBody
            }
        }
        .task(id: reviewKey) {
            guard !Task.isCancelled else { return }
            let key = reviewKey
            reviewed = nil
            details = nil
            reviewError = nil
            confirming = nil
            let u = update
            let checker = UpdateChecker(store: model.operations.store)
            let out = Paths.home.appendingPathComponent("Library/Caches/Tackroom/merges/\(UUID().uuidString)")
            let loaded = await Task.detached {
                Result { try UpdateReviewDetails(candidate: u, checker: checker, output: out) }
            }.value
            guard !Task.isCancelled else {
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
                    ticket(entry: entry, level: high.isEmpty ? (medium.isEmpty ? L("低") : L("中")) : L("高"),
                           levelColor: high.isEmpty ? (medium.isEmpty ? Theme.green : Theme.amber) : Theme.red)
                    Text(headline(high: high, medium: medium))
                        .font(.system(size: 30, weight: .bold, design: .serif)).tracking(-0.54)
                        .hint(unknownBase || !high.isEmpty ? nil : lead(high: high, medium: medium))
                        .padding(.top, 26)
                    if unknownBase || !high.isEmpty {
                        Text(lead(high: high, medium: medium))
                            .font(.system(size: 13.5)).lineSpacing(5).foregroundStyle(Theme.ink2)
                            .frame(maxWidth: 540, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 10)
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

                    riskAndExplanation(findings: findings, high: high, medium: medium)

                    sectionLabel(unknownBase ? L("本機版本與新版的差異") : L("作者的變更"),
                                 hint: unknownBase ? L("這些差異可能來自本機修改或作者更新。SKILL.md 的說明文字同樣屬於給 AI 的指令。")
                                     : L("SKILL.md 的說明文字同樣是給 AI 的指令，也需檢視。"))
                    LazyVStack(spacing: 10) {
                        ForEach(changes) { change in
                            DiffCard(change: change, left: unknownBase ? L("本機版本") : edited ? L("原本的版本") : L("目前"), right: L("新版"))
                        }
                    }
                    if edited {
                        sectionLabel(update.local == .edited(whitespaceOnly: true) ? L("本機修改（僅空格或換行）") : L("本機修改"),
                                     hint: L("與安裝時的版本比較。"))
                        LazyVStack(spacing: 10) {
                            ForEach(isReady ? details?.mine ?? [] : []) { change in
                                DiffCard(change: change, left: L("原本的版本"), right: L("本機版本"))
                            }
                        }
                    }
                    Color.clear.frame(height: 90)
                }
                .padding(EdgeInsets(top: 58, leading: 40, bottom: 0, trailing: 40))
                .opacity(appeared ? 1 : 0).offset(y: appeared ? 0 : 6)
            }
            .defaultScrollAnchor(.top)

            ActionDock {
                if update.isRepairingProjectUpdate {
                    PillButton(title: L("完成中斷更新"), primary: true) { apply() }
                        .disabled(model.isWriting)
                } else if let message = confirming {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(high.isEmpty ? Theme.ink : Theme.red)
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
            riskCard(findings: findings, high: high, medium: medium)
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
            risk.frame(maxWidth: .infinity, alignment: .leading)
            if update.project == nil {
                explanation.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 585 } action: { wideRiskReview = $0 }
        .padding(.top, 30)
    }

    private func riskCard(findings: [RiskFinding], high: [RiskFinding], medium: [RiskFinding]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                stat("\(changes.count)", unknownBase ? L("不同的檔案") : L("作者修改的檔案"), Theme.ink)
                Theme.line.frame(width: 0.5)
                stat("\(high.count)", L("高風險"), high.isEmpty ? Theme.ink : Theme.red)
                Theme.line.frame(width: 0.5)
                stat("\(medium.count)", L("需留意"), medium.isEmpty ? Theme.ink : Theme.amber)
            }
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
            if isReady && findings.isEmpty {
                Text(L("沒有發現風險")).font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).frame(height: 42)
            }
            ForEach(Array(findings.enumerated()), id: \.offset) { i, f in
                HStack(spacing: 12) {
                    Text(f.severity == .high ? L("高") : f.severity == .medium ? L("注意") : L("提醒"))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color(f.severity))
                        .frame(width: 36, height: 19)
                        .background(RoundedRectangle(cornerRadius: 6).fill(color(f.severity).opacity(0.12)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.text).font(.system(size: 12.5)).lineLimit(1)
                        let why = Words.riskWhy(f.text)
                        if !why.isEmpty {
                            Text(why).font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                    if let line = f.line {
                        Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink3)
                            .lineLimit(1).truncationMode(.tail).frame(maxWidth: 180, alignment: .trailing)
                            .hint(line)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 42)
                .overlay(alignment: .top) { if i > 0 { Theme.line.frame(height: 0.5) } }
            }
        }
        .card()
    }

    private func note(_ head: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Theme.amber).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(head).font(.system(size: 12.5, weight: .semibold))
                Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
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

    /// Header: what is updating and how risky, then the two versions side by side.
    private func ticket(entry: LockEntry?, level: String, levelColor: Color) -> some View {
        let installed = entry.flatMap { ISO8601DateFormatter().date(from: $0.installedAt) }
            .map { $0.formatted(.dateTime.month().day()) + L("安裝") }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 10, weight: .semibold))
                    Text("更新").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 7).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pillBg))
                Text(Self.ticketSummary(name: update.name, project: update.project?.name, agentCount: entry?.harnesses.count ?? 0))
                    .font(.system(size: 12)).foregroundStyle(Theme.ink2)
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Circle().fill(levelColor).frame(width: 6, height: 6)
                    Text(L("\(level)風險")).font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(levelColor)
                .padding(.horizontal, 9).frame(height: 22)
                .background(Capsule().fill(levelColor.opacity(0.12)))
            }
            HStack(alignment: .top, spacing: 0) {
                version(L("目前版本"), update.fromCommit ?? L("本機版"),
                        edited ? L("含本機修改") : unknownBase ? L("無法對應上游版本") : installed, color: Theme.ink2)
                Image(systemName: "arrow.right").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink3)
                    .frame(width: 44).padding(.top, 21)
                version(L("新版本"), update.toCommit, nil, color: Theme.ink)
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }

    static func ticketSummary(name: String, project: String?, agentCount: Int) -> String {
        if let project { return L("\(name) · 專案 \(project) · 影響 \(agentCount) 個 agent") }
        return L("\(name) · 影響 \(agentCount) 個 agent")
    }

    private func version(_ cap: String, _ value: String, _ sub: String?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(cap).font(.system(size: 11)).foregroundStyle(Theme.ink3)
            Text(value).font(.system(size: 17, weight: .semibold, design: .monospaced)).foregroundStyle(color)
            if let sub { Text(sub).font(.system(size: 11)).foregroundStyle(Theme.ink3) }
        }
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
        .onKeyPress(.return) {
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

    private func stat(_ v: String, _ k: String, _ c: Color) -> some View {
        VStack(spacing: 3) {
            Text(v).font(.system(size: 21, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(c)
            Text(k).font(.system(size: 11)).foregroundStyle(Theme.ink3)
        }
        .frame(maxWidth: .infinity)
    }

    private func apply() {
        let ops = model.operations
        let u = update
        Task {
            let plan = await Task.detached { ops.planApplyUpdate(u).made(with: ops) }.value
            model.run(plan)
        }
    }

    private func mergeNow(high: Bool) {
        guard let merge else { return }
        let u = update
        if high {
            model.propose { $0.planMergeUpdate(u, merge: merge) }
        } else {
            let ops = model.operations
            Task {
                let plan = await Task.detached { ops.planMergeUpdate(u, merge: merge).made(with: ops) }.value
                model.run(plan)
            }
        }
    }
}

struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return p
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
                    Text(kind).font(.system(size: 10.5, weight: .semibold))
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
            ForEach(Array(Self.rows(visible(lines)).enumerated()), id: \.offset) { _, row in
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
            Text(line.map { "\((removed ? $0.oldNumber : $0.newNumber) ?? 0)" } ?? "")
                .foregroundStyle(Theme.ink3).frame(width: 24, alignment: .trailing)
            Text(line?.text ?? "").fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(changed ? tint.opacity(removed ? 0.08 : 0.09) : (line == nil ? Theme.ink3.opacity(0.04) : .clear))
    }

    /// Pairs lines into (left, right) rows: same lines on both sides, a run
    /// of removed lines next to the run of added lines that follows it.
    static func rows(_ items: [LineDiff?]) -> [(LineDiff?, LineDiff?)?] {
        var out: [(LineDiff?, LineDiff?)?] = []
        var removed: [LineDiff] = [], added: [LineDiff] = []
        func flush() {
            for i in 0..<max(removed.count, added.count) {
                out.append((i < removed.count ? removed[i] : nil, i < added.count ? added[i] : nil))
            }
            removed = []; added = []
        }
        for item in items {
            guard let line = item else { flush(); out.append(nil); continue }
            switch line.kind {
            case .removed: if !added.isEmpty { flush() }; removed.append(line)
            case .added: added.append(line)
            case .same: flush(); out.append((line, line))
            }
        }
        flush()
        return out
    }

    private var kind: String {
        switch change.kind {
        case .added: return L("新檔案")
        case .removed: return L("刪除")
        case .modified: return L("修改")
        }
    }

    /// Changed lines with two lines of context; nil marks a gap.
    private func visible(_ lines: [LineDiff]) -> [LineDiff?] {
        let changed = Set(lines.indices.filter { lines[$0].kind != .same })
        var keep = Set<Int>()
        for c in changed { for d in -2...2 where lines.indices.contains(c + d) { keep.insert(c + d) } }
        var out: [LineDiff?] = []
        var last = -1
        for i in lines.indices where keep.contains(i) {
            if last >= 0 && i > last + 1 { out.append(nil) }
            out.append(lines[i]); last = i
        }
        return out
    }
}
