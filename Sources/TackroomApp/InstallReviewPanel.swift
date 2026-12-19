import SwiftUI
import TackroomKit

enum InstallTab: Hashable { case skills, risks, plugins, preview }

struct InstallReviewPanel: View {
    @EnvironmentObject private var model: AppModel
    let review: InstallReview
    @Binding var choices: InstallChoices
    @Binding var agents: Set<String>
    @Binding var tab: InstallTab
    let plan: Plan?
    let findings: [String: [RiskFinding]]
    let checking: Bool
    let notes: [String]
    let open: (String) -> Void

    private enum Filter { case all, selected, conflicts, high }
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var comparison: InstallReview.Member?

    var body: some View {
        let picked = review.members.filter { !$0.reuse && choices.contains($0.skill) }
        let flagged = review.members.filter { !$0.reuse && severity($0) > .none }.sorted { severity($0) > severity($1) }
        let high = flagged.filter { severity($0) == .high }
        let removable = high.filter { !$0.required && choices.contains($0.skill) }
        let matches = model.pluginMatches(picked, agents: agents)
        let collisions = review.members.filter { $0.existing != nil }
        let reuse = collisions.filter(\.reuse).count
        let separate = picked.filter(\.separate).count
        if reuse == review.members.count {
            ScrollView { skills.padding(1) }
                .frame(maxHeight: 310).fixedSize(horizontal: false, vertical: true)
        } else if review.members.count > 4 {
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $tab) {
                    Text(L("技能") + " \(review.members.count)").tag(InstallTab.skills)
                    Text(L("風險") + " \(flagged.count)").tag(InstallTab.risks)
                    Text(L("外掛同名") + " \(matches.count)").tag(InstallTab.plugins)
                    Text(L("變更") + " \(plan?.preview.count ?? 0)").tag(InstallTab.preview)
                }.labelsHidden().pickerStyle(.segmented)
                FlowRow(spacing: 12) {
                    if reuse > 0 {
                        Button(L("同來源沿用 \(reuse) 個")) { showConflicts() }.foregroundStyle(Theme.ink2)
                    }
                    if separate > 0 {
                        Button(L("同名並存 \(separate) 個")) { showConflicts() }.foregroundStyle(Theme.ink2)
                    }
                    if !high.isEmpty {
                        Button {
                            query = ""
                            filter = .high
                            tab = .skills
                        } label: {
                            let count = high.filter { choices.contains($0.skill) }.count
                            Label(L("高風險 \(high.count) 個，已選 \(count) 個"), systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(count > 0 ? Theme.red : Theme.ink2)
                        }
                        if !removable.isEmpty {
                            Button(L("排除 \(removable.count) 個高風險技能")) {
                                choices.exclude(Set(removable.map(\.id)), in: review)
                            }.foregroundStyle(Theme.brand)
                        }
                    }
                    if matches.contains(where: { !$0.hasPluginNamespace }) {
                        Button(L("可能重複載入")) { tab = .plugins }.foregroundStyle(Theme.amber)
                    }
                }
                .buttonStyle(.plain).font(.system(size: 12))
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        switch tab {
                        case .skills: skills
                        case .risks: riskDetails(flagged)
                        case .plugins:
                            if matches.isEmpty { empty(L("沒有同名的外掛技能")) }
                            else { PluginInstallWarning(matches: matches, members: picked, agents: $agents) }
                        case .preview:
                            if let plan, plan.blocker == nil { InstallPreview(lines: plan.preview) }
                            else if let blocker = plan?.blocker { empty(blocker) }
                            else if !picked.isEmpty && !agents.isEmpty { empty(L("正在準備安裝預覽…")) }
                        }
                    }.padding(1)
                }
                .id(tab).frame(height: 300)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    skills
                    if !flagged.isEmpty { riskDetails(flagged) }
                    if !matches.isEmpty { PluginInstallWarning(matches: matches, members: picked, agents: $agents) }
                    if let plan, plan.blocker == nil { InstallPreview(lines: plan.preview) }
                }.padding(1)
            }.frame(maxHeight: 350).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func showConflicts() {
        query = ""
        filter = .conflicts
        tab = .skills
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(Typeface.aux).foregroundStyle(Theme.ink2).frame(maxWidth: .infinity).padding(.vertical, 22)
    }

    private func severity(_ row: InstallReview.Member) -> RiskSeverity {
        findings[row.id]?.map(\.severity).max() ?? .none
    }

    private var skills: some View {
        let rows = review.members.filter { row in
            guard query.isEmpty || [row.skill.name, row.name, row.skill.description, row.skill.pathInSource ?? ""]
                .contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { return false }
            switch filter {
            case .all: return true
            case .selected: return !row.reuse && choices.contains(row.skill)
            case .conflicts: return row.existing != nil
            case .high: return severity(row) == .high
            }
        }
        let selectable = rows.filter { !$0.reuse && !$0.required && !choices.duplicates.contains($0.skill.name) }
        let allChosen = selectable.allSatisfy { choices.contains($0.skill) }
        return VStack(alignment: .leading, spacing: 8) {
            if review.members.count > 4 {
                HStack(spacing: 8) {
                    ReviewSearch(text: $query)
                    if !review.members.allSatisfy(\.reuse) {
                        Picker("", selection: $filter) {
                            Text(L("全部")).tag(Filter.all)
                            Text(L("已選取")).tag(Filter.selected)
                            Text(L("同名技能")).tag(Filter.conflicts)
                            Text(L("有高風險")).tag(Filter.high)
                        }.labelsHidden().fixedSize()
                        Button {
                            for row in selectable where choices.contains(row.skill) == allChosen { choices.toggle(row.skill) }
                        } label: { SwapText(allChosen ? L("取消全選") : L("全選")) }
                        .disabled(checking || selectable.isEmpty)
                    }
                }
            }
            if !choices.duplicates.isEmpty {
                Text(L("同一來源有多份同名技能，請依路徑選擇其中一份。")).foregroundStyle(Theme.amber).font(Typeface.aux)
            }
            if rows.isEmpty { empty(L("沒有符合的項目")) }
            ReviewPages(items: rows, limit: 5) { page in
                VStack(spacing: 0) {
                    ForEach(page) { row in
                        if row.id != page.first?.id { Divider() }
                        memberRow(row)
                    }
                }.card()
            }.id(query + String(describing: filter))
            if !notes.isEmpty {
                ReviewPages(items: notes, limit: 4) { page in
                    ForEach(Array(page.enumerated()), id: \.offset) { _, note in
                        Text(note).font(Typeface.aux).foregroundStyle(Theme.ink2)
                    }
                }
            }
        }
        .sheet(item: $comparison) { row in
            if let existing = row.existing, let entry = model.lock.skills[existing] {
                SkillComparison(old: model.operations.store.location(of: existing, entry: entry),
                                new: row.skill.path, left: existing)
            }
        }
    }

    private func memberRow(_ row: InstallReview.Member) -> some View {
        let skill = row.skill
        let selected = choices.contains(skill)
        let risk = severity(row)
        let tone = checking ? Theme.ink3 : risk == .high ? Theme.red : risk != .none ? Theme.amber : Theme.green
        let subtitle = row.reuse ? L("同來源，沿用已納管版本") + (row.name == skill.name ? "" : " · " + row.name) :
            choices.duplicates.contains(skill.name) ? skill.pathInSource ?? skill.path :
            row.separate ? L("另裝為 \(row.name)，保留原件") : skill.description
        return HStack(spacing: 10) {
            Button {
                if row.reuse { open(row.name) } else { choices.toggle(skill) }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: row.reuse ? "checkmark.seal" : row.required && !choices.duplicates.contains(skill.name) ? "link" : selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16)).foregroundStyle(row.reuse ? Theme.ink2 : selected ? Theme.brand : Theme.ink3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skill.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
                            .lineLimit(1).truncationMode(.middle).hint(subtitle, wash: false)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            .disabled((checking && !row.reuse) || (row.required && !choices.duplicates.contains(skill.name)))
            .accessibilityAddTraits(selected && !row.reuse ? .isSelected : [])
            if let existing = row.existing, model.lock.skills[existing] != nil {
                Button(L("比較差異")) { comparison = row }.buttonStyle(.link)
                Button(L("檢視")) { open(existing) }.buttonStyle(.link)
            }
            if !row.reuse {
                let label = checking ? L("檢查中…") : risk == .high ? L("有高風險") : risk != .none ? L("需留意") : L("沒有發現風險")
                // The result swaps in where 「檢查中…」 stood, its tint with it.
                Swaps(on: label) {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(tone)
                        .padding(.horizontal, 8).frame(height: 20)
                        .background(Capsule().fill(tone.opacity(0.12)))
                }
                    .hint(((findings[row.id] ?? []).map(\.text) + [Words.riskMethod]).joined(separator: "\n"), wash: false)
            }
        }
        .font(Typeface.aux).padding(.horizontal, 12).frame(height: 44)
    }

    @ViewBuilder
    private func riskDetails(_ rows: [InstallReview.Member]) -> some View {
        if rows.isEmpty { empty(checking ? L("檢查中…") : L("沒有發現風險")) }
        else {
            ReviewPages(items: rows, limit: 5) { page in
                ForEach(page) { row in
                    let messages = (findings[row.id] ?? []).sorted { $0.severity > $1.severity }.map(\.text)
                    let unique = uniqueMessages(messages)
                    if review.members.count > 4 {
                        Button {
                            choices.toggle(row.skill)
                        } label: {
                            Label(row.name, systemImage: choices.contains(row.skill) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(choices.contains(row.skill) ? Theme.brand : Theme.ink2)
                        }
                        .buttonStyle(.plain).disabled(row.required || checking)
                        .accessibilityAddTraits(choices.contains(row.skill) ? .isSelected : [])
                    }
                    if rows.count == 1 && unique.count <= 3 {
                        ForEach(unique, id: \.self) { message in riskLine(review.members.count > 4 ? "" : row.name, message) }
                    } else {
                        DisclosureGroup {
                            ReviewPages(items: unique, limit: 5) { items in
                                ForEach(items, id: \.self) { message in riskLine("", message) }
                            }.padding(.vertical, 5)
                        } label: {
                            HStack {
                                if review.members.count <= 4 { Text(row.name).fontWeight(.semibold) }
                                Text(messages.first ?? "").lineLimit(1)
                                Spacer()
                                Text("\(unique.count)").monospacedDigit()
                            }.foregroundStyle(severity(row) == .high ? Theme.red : Theme.ink2)
                        }.font(.system(size: 12)).padding(9).card()
                    }
                }
            }
        }
    }

    private func uniqueMessages(_ messages: [String]) -> [String] {
        var seen = Set<String>()
        return messages.filter { seen.insert($0).inserted }
    }

    private func riskLine(_ name: String, _ finding: String) -> some View {
        let why = Words.riskWhy(finding)
        let title = Text(name.isEmpty ? "" : name + " · ").fontWeight(.semibold)
        return (title + Text(finding) + Text(why.isEmpty ? "" : L("。") + why).foregroundColor(Theme.ink2))
            .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}

/// 僅收合有標記的例行新增。計數來自計畫本身，共用路徑可能只建立一條捷徑。
struct InstallBreakdown {
    var details: [PreviewLine] = []
    var exceptions: [PreviewLine] = []
    var destinations: [String] = []
    var counts: [String: Int] = [:]
    var skills = 0

    init(_ lines: [PreviewLine]) {
        for line in lines {
            guard line.kind == .add, let detail = line.installDetail else {
                exceptions.append(line)
                continue
            }
            details.append(line)
            switch detail {
            case .skill: skills += 1
            case .shortcut(let name):
                if counts[name] == nil { destinations.append(name) }
                counts[name, default: 0] += 1
            }
        }
    }

    var title: String {
        let shortcuts = details.count - skills
        let parts = [skills > 0 ? L("加入 \(skills) 個技能") : nil,
                     shortcuts > 0 ? L("新增 \(shortcuts) 個捷徑") : nil]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

private struct InstallPreview: View {
    let lines: [PreviewLine]

    var body: some View {
        let summary = InstallBreakdown(lines)
        if lines.count <= 8 || summary.details.isEmpty {
            PreviewList(lines: lines)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if !summary.exceptions.isEmpty { PreviewList(lines: summary.exceptions) }
                VStack(alignment: .leading, spacing: 5) {
                    Text(summary.title).font(.system(size: 13, weight: .semibold))
                    if summary.destinations.count > 1 {
                        ReceiptRule(double: true).padding(.vertical, -9)
                        ForEach(summary.destinations, id: \.self) { name in
                            LeaderRow(item: LeaderItem(key: name, value: "\(summary.counts[name, default: 0])"))
                        }
                    }
                    DisclosureGroup {
                        PreviewList(lines: summary.details).padding(.top, 8)
                    } label: {
                        Text(L("查看新增明細")).foregroundStyle(Theme.brand)
                    }
                }
                .font(Typeface.aux)
                .padding(.horizontal, 18).padding(.vertical, 16)
                .background(ReceiptShape().fill(Theme.paper).shadow(color: .black.opacity(0.06), radius: 4, y: 2))
            }.padding(.horizontal, 4).padding(.vertical, 3)
        }
    }
}
