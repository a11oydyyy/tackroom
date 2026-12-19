import SwiftUI
import TackroomKit

/// Everything that changed, newest first: by you, by an agent, or from an
/// unknown source. Entries that can be undone offer 恢復.
struct ActivityView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selected: String?
    @Namespace private var ns

    enum Item: Identifiable {
        case commit(ActivityEntry)
        case external(ExternalLog.Entry)
        var id: String {
            switch self {
            case .commit(let e): return e.id
            case .external(let e): return "ext-" + e.name + e.date.description
            }
        }
        var batch: String? {
            if case .commit(let entry) = self { return entry.batch }
            return nil
        }
        var date: Date {
            switch self {
            case .commit(let e): return e.date
            case .external(let e): return e.date
            }
        }
    }

    private struct Section: Identifiable {
        var items: [Item]
        var id: String { items[0].id }
        var date: Date { items[0].date }
    }

    var body: some View {
        let all = (model.activity.map(Item.commit) + model.externalLog.map(Item.external)).sorted { $0.date > $1.date }
        let query = model.activitySearch.trimmingCharacters(in: .whitespaces)
        let skill = model.activitySkill
        let includes: (Item) -> Bool = { item in
            (skill.map { isAbout(item, $0) } ?? true) && (query.isEmpty || matches(item, query))
        }
        let items = all.filter(includes)
        let current = items.first { $0.id == selected } ?? items.first
        let groups = sections(all).filter { $0.items.contains(where: includes) }
        let periods = Dictionary(grouping: groups) { Self.period(of: $0.date) }
        HStack(spacing: 0) {
            ListColumn(strong: L("紀錄"),
                       rest: items.isEmpty ? "" : query.isEmpty && skill == nil ? L("\(all.count) 筆紀錄。") : L("\(items.count) 筆符合。"),
                       page: .activity,
                       accessory: all.isEmpty ? nil : AnyView(VStack(alignment: .leading, spacing: 10) {
                           SearchField(text: Binding(get: { model.activitySearch }, set: {
                               model.recordInteraction()
                               model.activitySearch = $0
                           }), prompt: L("搜尋 skill 名稱或操作"))
                           if let skill {
                               // Opened from a skill: only its own entries, until cleared.
                               Button {
                                   model.recordInteraction()
                                   withAnimation(Theme.ease) { model.activitySkill = nil }
                               } label: {
                                   HStack(spacing: 6) {
                                       Text("只看 \(skill)").font(.system(size: 12))
                                       Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                   }
                                   .foregroundStyle(Theme.ink)
                                   .padding(.horizontal, 10).frame(height: 26)
                                   .background(Capsule().fill(Theme.soft))
                               }
                               .buttonStyle(.plain)
                               .controlHint(L("顯示全部紀錄"), wash: false)
                           }
                       })) {
                ForEach(periods.keys.sorted(by: >), id: \.self) { start in
                    let list = periods[start]!
                    GroupHeader(title: Self.periodTitle(start), n: list.reduce(0) { $0 + $1.items.filter(includes).count })
                    ForEach(list) { group in
                        if case .commit(let entry) = group.items[0], let batch = entry.batch {
                            batchHeader(count: group.items.count, agent: actorInfo(entry.actor).name, batch: batch,
                                        canUndo: model.undoableActivityBatches.contains(batch))
                            ForEach(group.items.filter(includes)) { item in
                                row(item, isSelected: item.id == current?.id).padding(.leading, 10)
                            }
                        } else {
                            row(group.items[0], isSelected: group.id == current?.id)
                        }
                    }
                }
            } footer: { EmptyView() }
            DetailPane {
                if let current {
                    ActivityDetail(item: current).id(current.id)
                } else if all.isEmpty {
                    EmptyDetail(title: L("尚無紀錄"))
                } else {
                    EmptyDetail(title: query.isEmpty ? L("沒有符合的紀錄") : L("找不到符合「\(query)」的紀錄"),
                                action: (L("顯示全部"), {
                                    model.recordInteraction()
                                    model.activitySearch = ""
                                    model.activitySkill = nil
                                }))
                }
            }
        }
    }

    private func sections(_ items: [Item]) -> [Section] {
        var groups: [Section] = []
        for item in items {
            if let batch = item.batch, groups.last?.items.first?.batch == batch {
                groups[groups.count - 1].items.append(item)
            } else {
                groups.append(Section(items: [item]))
            }
        }
        return groups
    }

    private func batchHeader(count: Int, agent: String, batch: String, canUndo: Bool) -> some View {
        HStack(spacing: 6) {
            Text(L("一次同意的 \(count) 項 · \(agent)"))
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2)
            Spacer(minLength: 4)
            if canUndo {
                PillButton(title: L("全部復原")) { model.proposeUndoBatch(batch) }
                    .controlHint(L("復原前會先顯示各項變更和警告。"), wash: false)
                    .waitsWhile(model.directWriteBlocked) { model.waitReason }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 5)
    }

    /// Entries about exactly this skill (and undos of them).
    private func isAbout(_ item: Item, _ skill: String) -> Bool {
        switch item {
        case .commit(let e): return e.isAbout(skill)
        case .external(let x):
            return x.name == skill
        }
    }

    private func matches(_ item: Item, _ query: String) -> Bool {
        switch item {
        case .commit(let e):
            return e.title.localizedCaseInsensitiveContains(query) || actorInfo(e.actor).name.localizedCaseInsensitiveContains(query)
                // Names the entry is about, a new name after an update included.
                || e.skillNames.contains { $0.localizedCaseInsensitiveContains(query) }
        case .external(let x):
            // What the row says, so searching its words finds it.
            return x.name.localizedCaseInsensitiveContains(query)
                || L("\(x.name) 在外部被修改").localizedCaseInsensitiveContains(query)
                || L("來源未知").localizedCaseInsensitiveContains(query)
        }
    }

    /// Today, yesterday, earlier this week, then one group per month.
    static func period(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> Date {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if day >= calendar.date(byAdding: .day, value: -1, to: today)! { return day }
        if let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start, day >= week { return week }
        return calendar.dateInterval(of: .month, for: date)?.start ?? day
    }

    static func periodTitle(_ start: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(start, inSameDayAs: now) { return L("今天") }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(start, inSameDayAs: y) { return L("昨天") }
        if calendar.dateInterval(of: .weekOfYear, for: now)?.start == start { return L("本週稍早") }
        if calendar.isDate(start, equalTo: now, toGranularity: .year) {
            return start.formatted(.dateTime.month(.wide).locale(AppLanguage.locale))
        }
        return start.formatted(.dateTime.year().month(.wide).locale(AppLanguage.locale))
    }

    @ViewBuilder
    private func row(_ item: Item, isSelected: Bool) -> some View {
        switch item {
        case .commit(let e):
            let who = actorInfo(e.actor)
            TileRow(icon: icon(for: e.op), color: who.color, isSelected: isSelected, namespace: ns) {
                HStack {
                    Text(e.displayTitle).font(.system(size: 13, weight: .semibold)).strikethrough(e.undone).lineLimit(1)
                    Spacer()
                    Text(e.date.formatted(date: .omitted, time: .shortened)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.ink3)
                }
                .frame(height: 19)
                SwapText(who.name + (e.undone ? L(" · 已復原") : e.canUndo ? L(" · 可以復原") : ""))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(who.color).frame(height: 16).padding(.top, 2)
            }
            .opacity(e.undone ? 0.6 : 1)
            .onTapGesture {
                model.recordInteraction()
                withAnimation(Theme.selection) { selected = item.id }
            }
        case .external(let x):
            TileRow(icon: "M8 2 14.5 13.5h-13zM8 6.5v3M8 11.5v.2", color: Theme.amber, isSelected: isSelected, namespace: ns) {
                HStack {
                    Text("\(x.name) 在外部被修改").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text(x.date.formatted(date: .omitted, time: .shortened)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.ink3)
                }
                .frame(height: 19)
                Text("來源未知").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.amber).frame(height: 16).padding(.top, 2)
            }
            .onTapGesture {
                model.recordInteraction()
                withAnimation(Theme.selection) { selected = item.id }
            }
        }
    }

    private func icon(for op: JournalOp?) -> String {
        switch op {
        case .toggle: return "M3 8h10M9 4l4 4-4 4"
        case .remove, .projectRemove: return "M3 5h10M6 5V3.5h4V5M4.5 5l.8 8.5h5.4l.8-8.5"
        case .update, .projectUpdate: return "M8 2a6 6 0 1 0 .01 0M8 5v6M5.5 8.5 8 11l2.5-2.5"
        case .undo, .mcpUndo: return "M4 6h6a3 3 0 0 1 0 6H6M4 6l2.5-2.5M4 6l2.5 2.5"
        default: return "M8 3v10M3 8h10"
        }
    }

    func actorInfo(_ actor: String) -> (name: String, color: Color) {
        if actor == "gui" { return (L("你"), Theme.brand) }
        if actor.hasPrefix("cli:") {
            let id = String(actor.dropFirst(4))
            if let a = model.adapter(id) { return (a.name, AgentLogo.color(a)) }
            return (id, Theme.ink2)
        }
        return (L("來源未知"), Theme.amber)
    }
}

struct ActivityDetail: View {
    @EnvironmentObject private var model: AppModel
    let item: ActivityView.Item
    @State private var appeared = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    switch item {
                    case .commit(let e):
                        Text(who(e.actor) + " · " + e.date.formatted(date: .long, time: .shortened))
                            .font(.system(size: 12)).foregroundStyle(Theme.ink2)
                        Text(e.displayTitle).font(Typeface.name()).tracking(-0.45)
                            .fixedSize(horizontal: false, vertical: true)
                            .hint(e.displayTitle == e.title ? nil : e.title)
                        if e.undone || !e.canUndo {
                            SwapText(e.undone ? L("此紀錄已復原。") : L("此紀錄無法復原。"))
                                .font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
                        }
                        Text(L("紀錄編號 ") + String(e.id.prefix(7))).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink3)
                            .padding(.top, 20)
                    case .external(let x):
                        Text(L("來源未知 · ") + x.date.formatted(date: .long, time: .shortened)).font(.system(size: 12)).foregroundStyle(Theme.amber)
                        Text(L("\(x.name) 在 Tackroom 外部被修改")).font(Typeface.name()).tracking(-0.45)
                            .hint(L("可在該 skill 頁面復原，或保留目前內容。"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(EdgeInsets(top: 58, leading: 40, bottom: 90, trailing: 40))
                .frame(maxWidth: .infinity, alignment: .leading)
                .arrives(appeared)
            }
            switch item {
            case .commit(let e) where e.canUndo:
                ActionDock {
                    PillButton(title: L("復原…"), primary: true) { model.propose { $0.planUndo(e) } }
                        .controlHint(L("復原前會先列出受影響的檔案，確認後才執行。"), wash: false)
                }
            case .external(let x):
                ActionDock {
                    PillButton(title: L("查看 skill")) { model.open(skill: x.name) }
                }
            default:
                EmptyView()
            }
        }
        .onAppear { withAnimation(Theme.arrival) { appeared = true } }
    }

    private func who(_ actor: String) -> String {
        if actor == "gui" { return L("你") }
        if actor.hasPrefix("cli:") { return model.adapter(String(actor.dropFirst(4)))?.name ?? String(actor.dropFirst(4)) }
        return L("來源未知")
    }
}

extension ActivityEntry {
    /// 只簡寫更新標題末尾的兩個版本，保留原文供搜尋與檢視。
    var displayTitle: String {
        switch op {
        case .update, .projectUpdate:
            var parts = title.components(separatedBy: " ")
            let end = parts.count
            guard end >= 3, parts[end - 2] == "→" else { return title }
            parts[end - 3] = Words.shortCommit(parts[end - 3])
            parts[end - 1] = Words.shortCommit(parts[end - 1])
            return parts.joined(separator: " ")
        default: return title
        }
    }
}
