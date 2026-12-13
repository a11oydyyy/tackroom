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
        let flagged = picked.filter { severity($0) > .none }.sorted { severity($0) > severity($1) }
        let high = flagged.filter { severity($0) == .high }.count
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
                        Button(L("同名並存 \(separate) 個")) { showConflicts() }.foregroundStyle(Theme.brand)
                    }
                    if high > 0 {
                        Button { tab = .risks } label: {
                            Label(L("高風險 \(high) 個"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.red)
                        }
                    }
                    if matches.contains(where: { !$0.hasPluginNamespace }) {
                        Button(L("可能重複載入")) { tab = .plugins }.foregroundStyle(Theme.amber)
                    }
                }
                .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        switch tab {
                        case .skills: skills
                        case .risks: riskDetails(flagged)
                        case .plugins:
                            if matches.isEmpty { empty(L("沒有同名的外掛技能")) }
                            else { PluginInstallWarning(matches: matches, members: picked, agents: $agents) }
                        case .preview:
                            if let plan, plan.blocker == nil { PreviewList(lines: plan.preview) }
                            else if picked.isEmpty { empty(L("請至少勾選一個 skill。")) }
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
                    if let plan, plan.blocker == nil { PreviewList(lines: plan.preview) }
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
                        Button(allChosen ? L("取消全選") : L("全選")) {
                            for row in selectable where choices.contains(row.skill) == allChosen { choices.toggle(row.skill) }
                        }.disabled(selectable.isEmpty)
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
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(row.separate ? Theme.brand : Theme.ink2)
                            .lineLimit(1).truncationMode(.middle).help(subtitle)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(row.required && !choices.duplicates.contains(skill.name))
            if let existing = row.existing, model.lock.skills[existing] != nil {
                Button(L("比較差異")) { comparison = row }.buttonStyle(.link)
                Button(L("檢視")) { open(existing) }.buttonStyle(.link)
            }
            if !row.reuse {
                Text(checking ? L("檢查中…") : risk == .high ? L("有高風險") : risk != .none ? L("需留意") : L("沒有發現風險"))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(tone)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(tone.opacity(0.12)))
                    .help(((findings[row.id] ?? []).map(\.text) + [Words.riskMethod]).joined(separator: "\n"))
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
                    if rows.count == 1 && unique.count <= 3 {
                        ForEach(unique, id: \.self) { message in riskLine(row.name, message) }
                    } else {
                        DisclosureGroup {
                            ReviewPages(items: unique, limit: 5) { items in
                                ForEach(items, id: \.self) { message in riskLine("", message) }
                            }.padding(.vertical, 5)
                        } label: {
                            HStack {
                                Text(row.name).fontWeight(.semibold)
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
