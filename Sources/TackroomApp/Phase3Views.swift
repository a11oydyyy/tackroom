import SwiftUI
import TackroomKit

// MARK: - 對話空間 (agent page)

/// How much of each conversation this agent's turned-on skills take, and
/// which take the most. Shown on an agent's page, above its skills.
struct ContextBudgetCard: View {
    @EnvironmentObject private var model: AppModel
    let agentID: String

    var body: some View {
        let budget = model.contextBudget(for: agentID)
        if budget.total > 0 {
            let top = Array(budget.skills.prefix(3))
            let widest = CGFloat(top.first?.characters ?? 1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 2) {
                    Text(L("上下文用量")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink)
                        .hint(L("每次對話開始時，agent 會將開啟中 skill 的名稱與說明提供給 AI，因而佔用上下文空間。此處以字元數估算，實際用量依各 agent 的計算方式而異；僅限指定的 skill、外掛與內建項目不計入。"))
                    Spacer()
                    Text("大約 \(budget.total.formatted()) 字元").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.ink2)
                }
                VStack(spacing: 5) {
                    ForEach(Array(top.enumerated()), id: \.offset) { _, s in
                        Button {
                            model.recordInteraction()
                            withAnimation(Theme.spring) {
                                model.selectedSkills = []; model.selectedDoc = nil; model.selectedSkill = s.name
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(s.name).font(.system(size: 12)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Capsule().fill(Theme.brand.opacity(0.55))
                                    .frame(width: max(4, 70 * CGFloat(s.characters) / widest), height: 5)
                                    .frame(width: 70, alignment: .leading)
                                Text(s.characters.formatted()).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.ink3)
                                    .frame(width: 44, alignment: .trailing)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .controlHint(L("查看 \(s.name)"))
                    }
                }
            }
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12))
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft.opacity(0.6)))
            .padding(.horizontal, 2).padding(.bottom, 10)
        }
    }
}

// MARK: - 標籤一鍵開關 (tag page)

/// A tag as a set: turn all its skills on or off for one agent at once.
/// Folded to one line until opened, so the list stays in view.
struct TagSwitchCard: View {
    @EnvironmentObject private var model: AppModel
    let tag: String
    @AppStorage("tagSwitchOpen") private var open = false

    var body: some View {
        let agents = model.switchableAgents
        let total = agents.first.map { model.tagState(tag, agent: $0.id).total } ?? 0
        if total > 0 {
            VStack(spacing: 0) {
                header(agents: agents, total: total)
                if open {
                    ForEach(agents) { agent in
                        Theme.line.frame(height: 0.5).padding(.leading, 46)
                        row(agent)
                    }
                    .transition(.opacity)
                }
            }
            .card(12)
            .padding(.horizontal, 2).padding(.bottom, 12)
        }
    }

    private func header(agents: [HarnessAdapter], total: Int) -> some View {
        // Only managed skills have switches; the subtitle says so when some aren't.
        let all = model.groups(for: .tag(tag), search: false).filter { !$0.isHarnessOwned }.count
        let full = agents.filter { model.tagState(tag, agent: $0.id).on == total }
        return FoldHeader(icon: "switch.2", tint: TagStyle.accent("blue"), title: L("整組開關"),
                          subtitle: total < all ? L("只含已管理的 \(total) 個") : nil,
                          info: L("對單一 agent 一次開啟或關閉此標籤中的所有 skill。執行前會先顯示預覽；完成後在紀錄中合併為一筆，可一次復原。尚未納入管理的 skill 將略過。"),
                          open: $open) {
            if !open {
                // Folded: which agents have the whole set on, at a glance.
                HStack(spacing: -4) {
                    ForEach(full.prefix(5)) { a in
                        AgentLogo(adapter: a, size: 16)
                            .overlay(RoundedRectangle(cornerRadius: 16 * 0.28, style: .continuous).strokeBorder(Theme.card, lineWidth: 1.5))
                    }
                }
                .hint(full.isEmpty ? L("尚無 agent 開啟整組") : L("開著整組的 agent：") + full.map(\.name).joined(separator: L("、")))
            }
        }
    }

    private func row(_ agent: HarnessAdapter) -> some View {
        let state = model.tagState(tag, agent: agent.id)
        let all = state.on == state.total
        return HStack(spacing: 12) {
            AgentLogo(adapter: agent, size: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(agent.name).font(.system(size: 12.5)).foregroundStyle(Theme.ink).lineLimit(1)
                HStack(spacing: 6) {
                    SetMeter(on: state.on, total: state.total)
                    // Between partial counts only the digit turns; to and from 全部 the words swap.
                    Swaps(on: all ? 1 : state.on == 0 ? 0 : 2) {
                        if all { Text(L("全部開著")) }
                        else if state.on == 0 { Text(L("全部關著")) }
                        else { Odometer.inline(L("\(state.on)/\(state.total) 開著"), state.on) }
                    }
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.ink3)
                }
            }
            Spacer(minLength: 6)
            OnOffSegments(on: state.on, total: state.total, agent: agent.name) { turnOn in
                model.switchTag(tag, agent: agent.id, on: turnOn)
            }
        }
        .padding(.horizontal, 12).frame(height: 50)
    }
}

/// One small segment per skill, filled when it is on (a bar for large sets).
struct SetMeter: View {
    let on: Int
    let total: Int

    var body: some View {
        if total <= 12 {
            HStack(spacing: 2) {
                ForEach(0..<total, id: \.self) { i in
                    Capsule().fill(i < on ? Theme.brand : Theme.swOff).frame(width: 8, height: 3)
                }
            }
        } else {
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.swOff)
                Capsule().fill(Theme.brand).frame(width: 60 * CGFloat(on) / CGFloat(max(total, 1)))
            }
            .frame(width: 60, height: 3)
        }
    }
}

/// 「開啟｜關閉」 for a whole set: the side matching every skill is marked;
/// with some on and some off, neither is, and the meter beside it tells.
struct OnOffSegments: View {
    let on: Int
    let total: Int
    let agent: String
    let set: (Bool) -> Void

    var body: some View {
        let all = total > 0 && on == total
        let none = on == 0
        HStack(spacing: 2) {
            segment(L("開啟"), selected: all, tint: Theme.brandFill, help: total == 1 ? L("對 \(agent) 開啟") : L("對 \(agent) 開啟整組")) { set(true) }
            segment(L("關閉"), selected: none, tint: nil, help: total == 1 ? L("對 \(agent) 關閉") : L("對 \(agent) 關閉整組")) { set(false) }
        }
        .padding(2)
        .background(Capsule().fill(Theme.pillBg))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(agent)
        .accessibilityValue(total == 1 ? (all ? L("開啟") : L("關閉"))
                            : all ? L("全部開著") : none ? L("全部關著") : L("\(on)/\(total) 開著"))
    }

    /// The marked side: 開啟 in the brand color like a switch that is on, 關閉 plain.
    private func segment(_ title: String, selected: Bool, tint: Color?, help: String, action: @escaping () -> Void) -> some View {
        Button { if !selected { action() } } label: {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(selected ? (tint == nil ? Theme.ink : Color.white) : Theme.ink3)
                .frame(width: 44, height: 22)
                .background {
                    if selected {
                        Capsule().fill(tint ?? Theme.card).shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                    }
                }
                .contentShape(Capsule())
                .hoverWash(Capsule(), color: selected ? .clear : Theme.hover)
        }
        .buttonStyle(.plain)
        .controlHint(selected ? nil : help, wash: false)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A folding card's icon, title with a hover hint, optional status and chevron.
struct FoldHeader<Accessory: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String?
    var subtitleColor: Color = Theme.ink3
    let info: String
    @Binding var open: Bool
    @ViewBuilder var accessory: Accessory
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Button { withAnimation(Theme.spring) { open.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.pillBg))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.ink2)
                            .hint(info, focused: focused)
                        if let subtitle {
                            Text(subtitle).font(.system(size: 11)).foregroundStyle(subtitleColor).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    accessory
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .accessibilityHint(info)
            Button { withAnimation(Theme.spring) { open.toggle() } } label: {
                Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.ink3)
                    .rotationEffect(.degrees(open ? 0 : -90))
                    .frame(width: 20, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 12).padding(.trailing, 8).frame(height: 48)
    }
}

// MARK: - ⌘K

struct PaletteItem: Identifiable {
    enum Kind { case skill, page, action }
    var id: String
    var kind: Kind
    var title: String
    var detail: String
    var icon: String
    var run: @MainActor () -> Void
}

/// 掃描可能在選單開啟時重排結果，游標跟著項目走。換查詢才回到第一筆。
struct PaletteCursor {
    private var id: String?

    func current(in ids: [String]) -> String? {
        if let id, ids.contains(id) { return id }
        return ids.first
    }

    mutating func move(_ step: Int, in ids: [String]) {
        guard !ids.isEmpty else { id = nil; return }
        let index = id.flatMap { ids.firstIndex(of: $0) } ?? 0
        id = ids[min(max(index + step, 0), ids.count - 1)]
    }
}

/// ⌘K: find a skill, go to a page, or start something. Anything that
/// changes files still shows its preview first.
struct CommandPalette: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var cursor = PaletteCursor()
    @FocusState private var focused: Bool

    var body: some View {
        let items = results()
        let ids = items.map(\.id)
        let current = cursor.current(in: ids)
        let preview = previewMatch(in: items)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PathIcon(d: "M7 2.5a4.5 4.5 0 1 0 .01 0M10.5 10.5l3 3", box: 16, size: 15, lineWidth: 1.7).foregroundStyle(Theme.ink3)
                TextField("", text: $query, prompt: Text("搜尋 skill、頁面或動作").foregroundColor(Theme.ink3))
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($focused)
                    .onSubmit { if let match = items.first(where: { $0.id == current }) { choose(match) } }
                    .whenPressed(.downArrow) { cursor.move(1, in: ids); return .handled }
                    .whenPressed(.upArrow) { cursor.move(-1, in: ids); return .handled }
                    .whenPressed(.escape) { close(); return .handled }
                    .whenChanged(of: query) { cursor = PaletteCursor() }
                Text("esc").font(.system(size: 10.5)).foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 6).frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line, lineWidth: 1))
            }
            .padding(.horizontal, 16).frame(height: 52)
            Theme.line.frame(height: 0.5)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if items.isEmpty {
                            Text("沒有符合的項目").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                                .frame(maxWidth: .infinity).padding(.vertical, 28)
                        }
                        ForEach(items) { item in
                            Button { choose(item) } label: { row(item, selected: item.id == current) }
                                .buttonStyle(HoverButtonStyle())
                                .accessibilityAddTraits(item.id == current ? .isSelected : [])
                                .id(item.id)
                        }
                    }
                    .environment(\.skillDifferences, SkillNameDifference.find(in: items.filter { $0.kind == .skill }.map(\.title)))
                    .padding(8)
                }
                .whenChanged(of: current) {
                    if let current { proxy.scrollTo(current) }
                }
            }
            // As tall as the results, up to a limit.
            .frame(height: min(360, CGFloat(max(items.count, 1)) * 38 + 16 + (items.isEmpty ? 50 : 0)))
        }
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card)
            .shadow(color: .black.opacity(0.22), radius: 30, y: 12))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.5))
        .onAppear {
            focused = true
            if Paths.standInHome() != nil,
               let q = UserDefaults.standard.string(forKey: "paletteQuery"), !q.isEmpty { query = q }
        }
        .whenChanged(of: preview?.id, initial: true) {
            if let preview { choose(preview) }
        }
    }

    /// 離屏驗收等掃描和查詢都完成，只能選取已出現在結果中的技能。
    private func previewMatch(in items: [PaletteItem]) -> PaletteItem? {
        guard let name = model.palettePreviewSkill, model.hasScanned, !query.isEmpty else { return nil }
        return items.first { $0.kind == .skill && $0.title == name }
    }

    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon).font(.system(size: 12)).foregroundStyle(selected ? Theme.ink : Theme.ink3)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.pillBg))
            Group {
                if item.kind == .skill { SkillNameLabel(name: item.title) }
                else { Text(item.title) }
            }
            .font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
            .layoutPriority(1)
            .hint(item.title.count > 50 ? item.title : nil)
            Text(item.detail).font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Image(systemName: "return").font(.system(size: 10.5)).foregroundStyle(Theme.ink3)
                .opacity(selected ? 1 : 0).accessibilityHidden(true)
        }
        .padding(.horizontal, 8).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.soft : .clear))
        .animation(Theme.hoverFade, value: selected)
        .contentShape(Rectangle())
    }

    private func close() { model.paletteShown = false }

    private func choose(_ item: PaletteItem) {
        guard model.paletteShown, model.paletteAvailable else { return }
        close()
        item.run()
    }

    /// Pages and actions first when nothing is typed; otherwise everything that matches, best first.
    private func results() -> [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var pages: [PaletteItem] = [
            page("overview", L("Skill 總覽"), "square.grid.2x2", .overview),
            page("updates", L("更新"), "arrow.down.circle", .updates),
            page("proposals", L("Agent 請求"), "tray", .proposals),
            page("activity", L("紀錄"), "clock", .activity),
            page("docs", L("文件"), "doc.text", .docs),
            page("mcp", L("MCP"), "point.3.connected.trianglepath.dotted", .mcp),
        ]
        if model.untaggedPageCount != nil {
            pages.append(page("untagged", TagStyle.untagged.name, "tag", .untagged))
        }
        let actions: [PaletteItem] = [
            PaletteItem(id: "a:install", kind: .action, title: L("安裝 skill…"), detail: "⌘N", icon: "plus") { [model] in
                model.installSource = nil; model.showingInstall = true
            },
            PaletteItem(id: "a:create", kind: .action, title: L("建立新 skill…"), detail: "⇧⌘N", icon: "square.and.pencil") { [model] in
                model.showingCreate = true
            },
            PaletteItem(id: "a:updates", kind: .action, title: L("檢查 Skill 更新"), detail: "⇧⌘U", icon: "arrow.clockwise") { [model] in
                model.checkUpdates()
            },
            PaletteItem(id: "a:rescan", kind: .action, title: L("重新掃描"), detail: "⌘R", icon: "arrow.triangle.2.circlepath") { [model] in
                model.revisitRecovery(); Task { await model.refresh(forceUsage: true) }
            },
            PaletteItem(id: "a:settings", kind: .action, title: L("設定…"), detail: "⌘,", icon: "gearshape") { [model] in
                model.openSettings?()
            },
        ]
        if q.isEmpty { return pages + actions }
        pages += model.installedAdapters.map { page("agent:" + $0.id, $0.name, "person.crop.square", .agent($0.id), detail: L("Agent")) }
        pages += model.projects.map { page("project:" + $0.id.uuidString, $0.name, "folder", .project($0.id), detail: L("專案")) }
        pages += model.tagCounts.map { page("tag:" + $0.name, $0.name, "tag", .tag($0.name), detail: L("標籤")) }
        let skills = model.groups(for: .overview, search: false).filter { !$0.isHarnessOwned }.map { g in
            PaletteItem(id: "s:" + g.name, kind: .skill, title: g.name, detail: g.description, icon: "doc.text") { [model] in
                model.open(skill: g.name)
            }
        }
        func score(_ item: PaletteItem) -> Int? {
            if item.title.compare(q, options: [.caseInsensitive, .anchored]) == .orderedSame
                || item.title.range(of: q, options: [.caseInsensitive, .anchored]) != nil { return 0 }
            if item.title.localizedCaseInsensitiveContains(q) { return 1 }
            if item.detail.localizedCaseInsensitiveContains(q) { return 2 }
            return nil
        }
        let everything: [PaletteItem] = pages + actions + skills
        var scored: [(item: PaletteItem, score: Int)] = []
        for item in everything { if let s = score(item) { scored.append((item, s)) } }
        scored.sort { a, b in a.score != b.score ? a.score < b.score : a.item.title.count < b.item.title.count }
        return scored.prefix(40).map(\.item)
    }

    private func page(_ id: String, _ title: String, _ icon: String, _ target: SidebarItem, detail: String? = nil) -> PaletteItem {
        PaletteItem(id: "p:" + id, kind: .page, title: title, detail: detail ?? L("頁面"), icon: icon) { [model] in
            model.selection = target
        }
    }
}
