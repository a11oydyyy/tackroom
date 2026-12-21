import SwiftUI
import UniformTypeIdentifiers
import TackroomKit

/// Skill pages (overview, a project, an agent, a tag): list column + detail.
struct SkillsPage: View {
    @EnvironmentObject private var query: SkillQuery
    @EnvironmentObject private var model: AppModel
    let item: SidebarItem

    // 選取由 Picks 單獨發布。切換列時不必重新掃過整份清單、篩選和排序。
    var body: some View {
        let groups = model.groups(for: item)
        let management = model.manageFilter(for: item)
        let attention = groups.count {
            !$0.isHarnessOwned && model.passes($0, management) && model.needsAttention($0, in: item)
        }
        SkillBrowser(visible: model.visibleGroups(in: item, from: groups), attention: attention, item: item)
    }
}

private struct SkillBrowser: View {
    @EnvironmentObject private var query: SkillQuery
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var picks: Picks
    let visible: [SkillGroup]
    let attention: Int
    let item: SidebarItem

    var body: some View {
        let pack = model.selectedPack(in: item, from: visible)
        HStack(spacing: 0) {
            SkillListColumn(item: item, visible: visible, attention: attention)
                .listColumnFrame()
                // Settle on one skill once the list is ready, so the list and the
                // detail agree even when the order changes later (usage counts).
                .task(id: model.firstVisibleSkill(in: item, from: visible)) {
                    guard !Task.isCancelled, (model.selection ?? .overview) == item else { return }
                    let shown = model.shownSkill(in: item, from: visible)
                    if model.selectedSkill != shown { model.selectedSkill = shown }
                }
            DetailPane {
                if !model.hasScanned {
                    Color.clear
                } else if item == .untagged, let draft = model.autoTagDraft {
                    AutoTagPanel(draft: draft).transition(.opacity)
                } else if model.welcomeShown, item == .overview, query.text.isEmpty,
                          query.listFilter == .all, query.manageFilter == .all, !model.isMultiSelecting {
                    WelcomePanel().transition(.opacity)
                } else if model.isMultiSelecting {
                    BatchPanel(names: model.selectedSkills.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, item: item)
                        .transition(.opacity)
                        // Esc lets go of the selection.
                        .background {
                            Button("") { model.clearMultiSelection() }
                                .keyboardShortcut(.cancelAction)
                                .opacity(0)
                        }
                } else if let path = model.selectedDoc, let doc = model.docs(for: item).first(where: { $0.path == path }) {
                    DocEditor(doc: doc).id(path).transition(.identity)
                } else if let pack {
                    NextFrame { PackDetail(row: pack, page: item) }.id(pack.id)
                } else if let name = model.shownSkill(in: item, from: visible) {
                    // The old detail goes at once and the new one rises in on its
                    // own, so two skills never show through each other.
                    NextFrame(delay: picks.detailDelay) { SkillDetail(name: name, item: item) }.id(name).transition(.identity)
                } else if !visible.isEmpty {
                    EmptyDetail()
                } else if query.text.isEmpty, query.listFilter == .all, model.manageFilter(for: item) == .all {
                    EmptyDetail(title: L("沒有 skill"))
                } else {
                    EmptyDetail(title: L("沒有符合的 skill"), hint: L("清除搜尋或改為顯示全部。"))
                }
            }
        }
        .onAppear { model.refreshDocs() }
        .whenChanged(of: pack?.id, initial: true) {
            if (model.selection ?? .overview) == item, pack == nil { model.selectedPackID = nil }
        }
        // Screen check only: `-mockRowMenu <skill> -mockMenuAt x,y` draws that row's menu over the page.
        .overlay(alignment: .topLeading) {
            if Paths.standInHome() != nil,
               let name = UserDefaults.standard.string(forKey: "mockRowMenu"), let group = model.detailGroup(named: name, in: item) {
                let at = (UserDefaults.standard.string(forKey: "mockMenuAt") ?? "60,330").split(separator: ",").compactMap { Double($0) }
                MockRowMenu(agents: model.removalChoices(group, in: item).map(\.label))
                    .fixedSize().offset(x: at.first ?? 60, y: at.last ?? 330)
            }
        }
    }
}

enum ListFilter: String, CaseIterable {
    case all, attention, manual
}

/// Managed by Tackroom or not: a second, independent filter above the list.
enum ManageFilter: String, CaseIterable {
    case all, managed, unmanaged
}

/// The small mark on rows Tackroom manages (and beside 「已管理」 on a skill's
/// page, so the two read together). A green disc with a white tick; each time
/// `replay` changes, the disc settles from a little smaller and the tick is
/// drawn again, once.
struct ManagedMark: View {
    var size: CGFloat = 10.5
    var replay = 0
    @State private var drawn: CGFloat = 1
    @State private var scale: CGFloat = 1

    var body: some View {
        ZStack {
            Circle().fill(Theme.greenFill)
            TickShape().trim(from: 0, to: drawn)
                .stroke(Color.white, style: StrokeStyle(lineWidth: max(1.2, size * 0.12), lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .scaleEffect(scale)
        .whenChanged(of: replay) {
            guard !Theme.reduceMotion else { return }
            drawn = 0
            scale = 0.86
            withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)) { scale = 1 }
            withAnimation(.easeOut(duration: 0.38).delay(0.06)) { drawn = 1 }
        }
        .accessibilityHidden(true)
    }
}

/// The tick inside the managed mark, drawn left to right.
struct TickShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + rect.width * x / 19, y: rect.minY + rect.height * y / 19) }
        var path = Path()
        path.move(to: p(5.5, 9.8))
        path.addLine(to: p(8.2, 12.5))
        path.addLine(to: p(13.5, 7))
        return path
    }
}

/// 選取只改變反白、操作對象和詳情。技能包分組與相似名稱比對留在上層。
private struct WithListSelection<Content: View>: View {
    @EnvironmentObject private var picks: Picks
    @ViewBuilder let content: (Picks.Now) -> Content

    var body: some View { content(picks.now) }
}

struct SkillListColumn: View {
    @EnvironmentObject private var query: SkillQuery
    @EnvironmentObject private var model: AppModel
    let item: SidebarItem
    let visible: [SkillGroup]
    let attention: Int
    @FocusState private var resultsFocused: Bool
    @State private var showOwned = false
    @State private var foldingPack: String?
    @State private var expandedPacks: Set<String> = []
    @State private var collapsedMatches: Set<String> = []
    @State private var newPackMembers: [SkillGroup] = []
    @State private var newPackName = ""
    @Namespace private var selection

    private var showingOwned: Bool { showOwned || !query.text.isEmpty }

    private func isExpanded(_ pack: PackRow) -> Bool {
        if foldingPack == pack.id { return false }
        if !query.text.isEmpty { return !collapsedMatches.contains(pack.id) }
        return expandedPacks.contains(pack.id) || pack.members.contains { model.spotlight.contains($0.name) }
    }

    private var filter: ListFilter { query.listFilter }
    private var manageFilter: ManageFilter { model.manageFilter(for: item) }

    var body: some View {
        let shown = visible.filter { !$0.isHarnessOwned }
        let owned = visible.filter(\.isHarnessOwned)
        let entries = listItems(shown)
        let extras = filter == .all && showingOwned ? packItems(owned) : []
        let order = entries.compactMap(\.skillName) + extras.compactMap(\.skillName)
        let differences = SkillNameDifference.find(in: order)
        WithListSelection { selection in
            column(shown: shown, owned: owned, entries: entries, extras: extras, order: order,
                   targets: selection.skills.count > 1 ? order.filter(selection.skills.contains) : [])
        }
        .environment(\.skillDifferences, differences)
        .whenChanged(of: entries.map(\.id), initial: true) {
            guard model.selection == item else { return }
            model.deleteMotion.page = item
            model.deleteMotion.order = entries.compactMap { entry in
                switch entry {
                case .row(let group): Picks.Now(skill: group.name)
                case .pack(let pack): Picks.Now(pack: pack.id)
                case .header: nil
                }
            }
        }
        .onReceive(model.deleteMotion.$folding) { id in
            guard foldingPack != id else { return }
            withAnimation(Motion.packToggle(opening: false)) { foldingPack = id }
        }
    }

    private func column(shown: [SkillGroup], owned: [SkillGroup], entries: [ListItem], extras: [ListItem],
                        order: [String], targets: [String]) -> some View {
        let selected = model.shownSkill(in: item, from: visible)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    PageTitle(strong: title, rest: subtitle(total: showingOwned ? visible.count : shown.count), page: .skills)
                    if case .project(let id) = item, let path = model.project(id).map({ Paths.abbreviate($0.path) }) {
                        Text(path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink3)
                            .lineLimit(1).truncationMode(.middle).hint(path)
                    }
                }
                HStack(spacing: 8) {
                    SearchField(onClear: { model.clearSkillSearch(in: item) }, onSubmit: {
                        if model.focusResult(in: item, selected: selected, order: order) { resultsFocused = true }
                    })
                    SortButton(mockOpen: UserDefaults.standard.bool(forKey: "mockSortMenu")
                               && ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false)
                    if item.offersAutoTag, model.untaggedCount > 0 { AutoTagButton() }
                }
                .zIndex(2)
            }
            .zIndex(2)
            .padding(EdgeInsets(top: 24, leading: 22, bottom: 12, trailing: 22))
            .contentShape(Rectangle())
            .dragsWindow()

            if !model.hasScanned {
                WorkLine(progress: model.progress, place: WorkPlace.scan, title: L("正在掃描技能與專案…"))
                    .frame(maxWidth: 240).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let problem = projectProblem {
                unreachable(problem)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            docRows()
                            if filter == .all, query.text.isEmpty {
                                if case .agent(let id) = item { ContextBudgetCard(agentID: id) }
                                if case .tag(let name) = item { TagSwitchCard(tag: name) }
                            }
                            rows(entries, selected: selected, targets: targets)
                            if filter == .all, !owned.isEmpty {
                                if query.text.isEmpty {
                                    Button {
                                        withAnimation(Theme.ease) {
                                            if showOwned, model.selectedPackID?.hasPrefix("plugin:") == true { model.selectedPackID = nil }
                                            if showOwned, let selected, owned.contains(where: { $0.name == selected }) {
                                                model.selectedSkill = shown.first?.name
                                            }
                                            showOwned.toggle()
                                        }
                                    } label: {
                                        groupHeader(showOwned ? L("外掛與內建") : L("顯示外掛與內建"), owned.count)
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    groupHeader(L("外掛與內建"), owned.count)
                                }
                                if showingOwned { rows(extras, selected: selected, targets: targets) }
                            }
                            if shown.isEmpty && (filter != .all || owned.isEmpty) { emptyList }
                        }
                        .padding(EdgeInsets(top: 0, leading: 10, bottom: 10, trailing: 10))
                        .animation(Theme.ease, value: filter)
                    }
                    .focusable()
                    .focused($resultsFocused)
                    .hideFocusEffect()
                    .whenChanged(of: model.spotlightID, initial: true) {
                        guard (model.selection ?? .overview) == item else { return }
                        // Bring the first new skill to the middle of the list.
                        guard let first = order.first(where: model.spotlight.contains) else { return }
                        withAnimation(Theme.reduceMotion ? nil : .tackroomSmooth(duration: Spot.t(0.75))) {
                            proxy.scrollTo("row:" + first, anchor: .center)
                        }
                    }
                    // 等技能包展開、目標列進入清單。捲動只讀取選取，不會覆蓋後來的點選。
                    .task(id: model.reveal.flatMap { $0.page == item && order.contains($0.name) ? $0.id : nil }) {
                        guard let target = model.reveal, target.page == item, order.contains(target.name) else { return }
                        await Task.yield()
                        guard !Task.isCancelled, model.reveal == target, model.selectedSkill == target.name,
                              model.revealName == target.name else { return }
                        proxy.scrollTo("row:" + target.name, anchor: .center)
                    }
                    .whenPressed(.upArrow) { step(-1, order: order, proxy: proxy); return .handled }
                    .whenPressed(.downArrow) { step(1, order: order, proxy: proxy); return .handled }
                    // ⌫ or ⌘⌫ deletes what is selected, after the usual preview.
                    .whenPressed(.delete) {
                        let names = model.isMultiSelecting ? targets
                            : model.selectedDoc == nil ? [model.shownSkill(in: item)].compactMap { $0 } : []
                        guard !model.directWriteBlocked, (model.isMultiSelecting || names.allSatisfy(order.contains)), !model.deletableGroups(names, in: item).isEmpty else { return .ignored }
                        model.proposeDelete(names, in: item)
                        return .handled
                    }
                    .whenPressed(.space) {
                        // Only one skill in view: not with a document open or several picked.
                        guard model.selectedDoc == nil, !model.isMultiSelecting,
                              let name = model.shownSkill(in: item), order.contains(name) else { return .ignored }
                        model.previewedSkill = (name, item)
                        return .handled
                    }
                }
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 10)
                    }
                }
                .whenChanged(of: model.isMultiSelecting ? order : nil, initial: true) {
                    guard (model.selection ?? .overview) == item else { return }
                    model.retainVisibleSelection(in: order)
                }
                DockFit { Dock(showsUnmanaged: !isProject, attention: attention) }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .padding(.bottom, 18)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.win)
        .task { SpotlightDemo.startIfAsked(model); MotionTour.startIfAsked(model) }
        .onReceive(NotificationCenter.default.publisher(for: MotionTour.togglePack)) { _ in
            for case .pack(let pack) in packItems(shown) { togglePack(pack); break }
        }
        .alert(L("合併為技能包…"), isPresented: Binding(get: { !newPackMembers.isEmpty }, set: { if !$0 { newPackMembers = [] } })) {
            TextField(L("技能包名稱"), text: $newPackName)
            Button(L("取消"), role: .cancel) {}
            Button(L("確認")) {
                let members = newPackMembers, alias = newPackName
                model.propose { $0.planLocalPack(members, alias: alias) }
            }.disabled(newPackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .whenChanged(of: model.selectedSkill, initial: true) {
            guard let name = model.selectedSkill, let group = model.singleGroup(named: name, in: item) else { return }
            if group.isHarnessOwned { showOwned = true }
            if let id = model.packID(for: group) {
                if !expandedPacks.contains(id) { expandedPacks.insert(id) }
                if collapsedMatches.contains(id) { collapsedMatches.remove(id) }
            }
        }
        .whenChanged(of: model.selectedPackID, initial: true) {
            if model.selectedPackID?.hasPrefix("plugin:") == true { showOwned = true }
        }
        .whenChanged(of: query.text) { collapsedMatches.removeAll() }
        .whenChanged(of: filter) { resetFilteredSelection() }
        .whenChanged(of: manageFilter) { resetFilteredSelection() }
    }

    private func resetFilteredSelection() {
        guard (model.selection ?? .overview) == item, !model.isMultiSelecting, model.revealName == nil else { return }
        model.selectedSkill = nil
    }

    /// Nothing listed: say why, and offer the way back.
    private var emptyList: some View {
        VStack(spacing: 10) {
            Text(query.text.isEmpty ? (filter == .all && manageFilter == .all ? L("沒有 skill")
                    : manageFilter == .managed && filter == .all ? L("尚無由 Tackroom 管理的 skill")
                    : manageFilter == .unmanaged && filter == .all ? L("每個 skill 都已由 Tackroom 管理") : L("沒有符合篩選條件的 skill"))
                 : L("找不到符合「\(model.searchText)」的 skill"))
                .font(.system(size: 12)).foregroundStyle(Theme.ink2)
            if !query.text.isEmpty, case .agent = item {
                let elsewhere = model.groups(for: .overview).count
                if elsewhere > 0 {
                    Text("其他 agent 有 \(elsewhere) 筆符合").font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                }
            }
            HStack(spacing: 8) {
                if !query.text.isEmpty {
                    PillButton(title: L("清除搜尋")) { withAnimation(Theme.ease) { model.clearSkillSearch(in: item) } }
                }
                if filter != .all || manageFilter != .all {
                    PillButton(title: L("顯示全部")) {
                        withAnimation(Theme.spring) {
                            model.listFilter = .all
                            if manageFilter != .all { model.manageFilter = .all }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 40)
    }

    private var agentID: String? { if case .agent(let id) = item { return id } else { return nil } }
    private var isProject: Bool { if case .project = item { return true } else { return false } }

    private var title: String {
        switch item {
        case .overview: return L("Skill 總覽")
        case .shared: return L("共用目錄")
        case .project(let id): return model.project(id)?.name ?? L("專案")
        case .agent(let id): return model.adapter(id)?.name ?? id
        case .tag(let name): return name
        case .untagged: return TagStyle.untagged.name
        case .mcp: return "MCP"
        case .docs: return L("文件")
        default: return "Skill"
        }
    }

    private func subtitle(total: Int) -> String {
        switch item {
        case .shared where query.text.isEmpty && filter == .all && manageFilter == .all:
            return SharedSkills.folder
        default:
            return L("\(total) 個 skill。")
        }
    }

    private var projectProblem: String? {
        guard case .project(let id) = item, let scan = model.projectScans[id] else { return nil }
        return Words.access(scan.access)
    }


    @ViewBuilder
    private func groupHeader(_ title: String, _ n: Int, hint: String? = nil, warning: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                // Mock-up only (`-mockListIcons YES`): the list headers with icons, for comparison.
                if UserDefaults.standard.bool(forKey: "mockListIcons"), let icon = [L("釘選"): "pin", L("常用"): "flame", L("其他"): "square.stack",
                                                                               L("指令文件"): "doc.text"][title] {
                    Image(systemName: icon).font(.system(size: 10)).foregroundStyle(Theme.ink3)
                }
                Text(title).fontWeight(.semibold).hint(hint)
                Text(n.formatted()).monospacedDigit()
                Spacer()
            }
            .foregroundStyle(Theme.ink3)
            if let warning {
                Text(warning).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 11))
        .padding(EdgeInsets(top: warning == nil ? 0 : 14, leading: 12, bottom: 8, trailing: 12))
        .frame(minHeight: 34, alignment: .bottom)
    }

    private enum ListItem: Identifiable {
        case header(String, Int, hint: String?, warning: String?)
        case row(SkillGroup)
        case pack(PackRow)
        var skillName: String? {
            if case .row(let group) = self { return group.name }
            return nil
        }
        var id: String {
            switch self {
            case .header(let title, _, _, _): return "header:" + title
            case .row(let g): return "row:" + g.name
            case .pack(let pack): return "pack:" + pack.id
            }
        }
    }

    /// The list for the current page and filter: section headers and rows, in order.
    private func listItems(_ shown: [SkillGroup]) -> [ListItem] {
        var sections: [(title: String?, hint: String?, warning: String?, groups: [SkillGroup])] = []
        if isProject && filter != .attention {
            sections = [(L("專案內"), nil, nil, shown.filter(\.hasProjectCopy)), (L("全域"), nil, nil, shown.filter { !$0.hasProjectCopy })]
        } else if filter != .attention && model.displayedSort != .smart {
            // A chosen order reads as one list; only pins keep their own heading.
            let pinned = shown.filter { model.isPinned($0.name) }
            sections = pinned.isEmpty ? [(nil, nil, nil, shown)]
                : [(L("釘選"), nil, nil, pinned), (L("其他"), nil, nil, shown.filter { !model.isPinned($0.name) })]
        } else if filter == .all {
            let pinned = shown.filter { model.isPinned($0.name) }
            let used = shown.filter { !model.isPinned($0.name) && (model.knownUsage(of: $0) ?? 0) > 0 }
            if pinned.isEmpty && used.isEmpty {
                sections = [(nil, nil, nil, shown)]
            } else {
                sections = [(L("釘選"), nil, nil, pinned), (L("常用"), nil, nil, used),
                            (L("其他"), nil, nil, shown.filter { !model.isPinned($0.name) && (model.knownUsage(of: $0) ?? 0) == 0 })]
            }
        } else if filter == .attention {
            // Put the high-risk warning in view and explain the other headings on hover.
            let notices = Dictionary(grouping: shown) { model.attentionKind($0, in: item) }
            sections = AppModel.AttentionKind.allCases.map { kind in
                (kind.title, kind == .riskyUpdate ? nil : kind.explanation,
                 kind == .riskyUpdate ? kind.explanation : nil, notices[kind] ?? [])
            }
        } else {
            sections = [(L("僅限指定"), nil, nil, shown)]
        }
        var items: [ListItem] = []
        if filter == .all {
            let packed = packItems(shown)
            let bundles = packed.compactMap { entry -> PackRow? in
                if case .pack(let bundle) = entry { return bundle }
                return nil
            }
            if !bundles.isEmpty {
                let members = Set(bundles.flatMap { $0.members.map(\.name) })
                items = packed.filter { entry in
                    if case .row(let group) = entry { return members.contains(group.name) }
                    return true
                }
                for i in sections.indices { sections[i].groups.removeAll { members.contains($0.name) } }
            }
        }
        for section in sections where !section.groups.isEmpty {
            if let title = section.title { items.append(.header(title, section.groups.count, hint: section.hint, warning: section.warning)) }
            items += section.groups.map(ListItem.row)
        }
        return items
    }

    private func packItems(_ groups: [SkillGroup]) -> [ListItem] {
        let ids = groups.map(model.packID)
        var indexed: [String: [SkillGroup]] = [:]
        for (group, id) in zip(groups, ids) {
            if let id { indexed[id, default: []].append(group) }
        }
        var result: [ListItem] = []
        for (group, id) in zip(groups, ids) {
            guard let id, let members = indexed[id] else { result.append(.row(group)); continue }
            guard group.name == members.first?.name else { continue }
            guard let pack = model.packRow(id: id, members: members) else {
                result.append(.row(group))
                continue
            }
            result.append(.pack(pack))
            if isExpanded(pack) {
                result += members.map(ListItem.row)
            }
        }
        return result
    }

    /// Each opened pack's members follow its header; this says which rows they are.
    private func packParts(_ items: [ListItem]) -> [String: PackPart] {
        var parts: [String: PackPart] = [:]
        for entry in items {
            guard case .pack(let pack) = entry, isExpanded(pack) else { continue }
            for (i, member) in pack.members.enumerated() {
                parts["row:" + member.name] = .member(index: i, count: pack.members.count)
            }
        }
        return parts
    }

    private func rows(_ items: [ListItem], selected: String?, targets: [String]) -> some View {
        let parts = packParts(items)
        return ForEach(items) { entry in
            switch entry {
            case .header(let title, let n, let hint, let warning): groupHeader(title, n, hint: hint, warning: warning)
            case .row(let group):
                let part = parts[entry.id]
                row(group, selected: selected, part: part, targets: targets)
                    .transition(packTransition(part))
            case .pack(let pack):
                PackHeader(row: pack, page: item, expanded: isExpanded(pack), selected: model.selectedPackID == pack.id,
                           namespace: selection) { togglePack(pack) }
                    .equatable()
            }
        }
    }

    private func packTransition(_ part: PackPart?) -> AnyTransition {
        if case .member(let i, let n) = part { return Motion.packMember(index: i, count: n) }
        return Motion.fold
    }

    private func togglePack(_ pack: PackRow) {
        let closing = isExpanded(pack)
        withAnimation(Motion.packToggle(opening: !closing)) {
            if !query.text.isEmpty {
                if closing { collapsedMatches.insert(pack.id) } else { collapsedMatches.remove(pack.id) }
            } else if closing {
                model.endSpotlight()
                expandedPacks.remove(pack.id)
            } else { expandedPacks.insert(pack.id) }
            if closing, let name = model.selectedSkill, pack.members.contains(where: { $0.name == name }) {
                model.selectPack(pack.id)
            }
        }
    }

    private func row(_ group: SkillGroup, selected: String?, part: PackPart?, targets: [String]) -> some View {
        let multi = model.isMultiSelecting, picked = multi && model.selectedSkills.contains(group.name)
        return ListRow(group: group, item: item, agentPage: agentID,
                       isSelected: multi ? picked : (model.selectedDoc == nil && group.name == selected), multi: multi,
                       // Right-click and drag act on the whole selection when this row is part of it.
                       targets: picked ? targets : [group.name],
                       lit: model.spotlight.contains(group.name), dimming: !model.spotlight.isEmpty, part: part, namespace: selection,
                       select: { click(group.name) },
                       makePack: { members in
                           newPackName = ""
                           newPackMembers = members
                       })
            .equatable()
    }

    /// The instruction files this agent reads (or this project holds), above its skills.
    @ViewBuilder
    private func docRows() -> some View {
        let docs = model.docs(for: item)
        if !docs.isEmpty && query.text.isEmpty && filter == .all {
            groupHeader(L("指令文件"), docs.count)
            ForEach(docs) { doc in
                TileRow(icon: "M4 1.8h5.5L12.5 5v9.2H4zM9.5 1.8V5h3M6 8h4.5M6 10.5h4.5",
                        color: doc.readBy != nil ? Theme.brand : Theme.ink2,
                        isSelected: model.selectedDoc == doc.path && !model.isMultiSelecting, namespace: selection) {
                    HStack {
                        Text(doc.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                        Spacer()
                        if model.docDrafts[doc.path] != nil {
                            Text("未儲存").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.amber)
                        }
                    }
                    .frame(height: 19)
                    Text(doc.projectID.flatMap { model.project($0)?.name } ?? L("全域"))
                        .font(.system(size: 12)).foregroundStyle(Theme.ink2).lineLimit(1).frame(height: 17)
                    Text(doc.readBy ?? L("參考文件"))
                        .font(.system(size: 11)).foregroundStyle(doc.readBy != nil ? Theme.ink2 : Theme.ink3)
                        .frame(height: 16).padding(.top, 3)
                }
                .onTapGesture {
                    model.recordInteraction()
                    model.endSpotlight(immediately: true)
                    withAnimation(Theme.spring) { model.selectedSkills = []; model.selectedDoc = doc.path }
                }
            }
        }
    }

    /// Plain click picks one; ⌘-click adds or removes; ⇧-click picks a run.
    /// Reads the selection when clicked, not when the row was drawn: rows whose
    /// own look didn't change are not redrawn when another one is picked.
    private func click(_ name: String) {
        let flags = NSEvent.modifierFlags
        // Worked out only for ⌘ and ⇧, which build on what is shown now.
        let selected = flags.isDisjoint(with: [.command, .shift]) ? nil : model.shownSkill(in: item)
        model.recordInteraction()
        model.endSpotlight(immediately: true)
        withAnimation(Theme.selection) {
            if flags.contains(.command) {
                var set = model.selectedSkills.isEmpty ? Set([selected].compactMap { $0 }) : model.selectedSkills
                if set.contains(name) { set.remove(name) } else { set.insert(name) }
                model.selectedSkills = set
                if set.count == 1 { model.selectedSkill = set.first; model.selectedSkills = [] }
                else if set.contains(name) { model.selectedSkill = name }
            } else if flags.contains(.shift), let anchor = model.selectedSkill ?? selected {
                let order = displayOrder()
                if let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: name) {
                    model.selectedSkills = Set(order[min(a, b)...max(a, b)])
                    if model.selectedSkills.count < 2 { model.selectedSkills = [] }
                }
            } else {
                model.pickOnly(name)
                if model.welcomeShown { model.closeWelcome() }
            }
        }
    }

    /// Skill names in the order the list shows them, for ⇧-click runs.
    private func displayOrder() -> [String] {
        let shown = visible.filter { !$0.isHarnessOwned }
        var order = listItems(shown).compactMap(\.skillName)
        if filter == .all, showingOwned { order += packItems(visible.filter(\.isHarnessOwned)).compactMap(\.skillName) }
        return order
    }

    /// ↑ ↓ move through the list; the detail follows.
    private func step(_ by: Int, order: [String], proxy: ScrollViewProxy) {
        guard !order.isEmpty else { return }
        let current = model.shownSkill(in: item, from: visible).flatMap { order.firstIndex(of: $0) }
        let next = current.map { min(max($0 + by, 0), order.count - 1) } ?? 0
        model.recordInteraction()
        withAnimation(Theme.selection) { model.pickOnly(order[next]) }
        if model.welcomeShown { model.closeWelcome() }
        withAnimation(Theme.reduceMotion ? nil : Theme.selection) { proxy.scrollTo("row:" + order[next]) }
    }

    @ViewBuilder
    private func unreachable(_ message: String) -> some View {
        if case .project(let id) = item {
            VStack(spacing: 12) {
                Text("無法檢查").font(.system(size: 15, weight: .semibold))
                Text(message).font(.system(size: 12)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                ReconnectButton(projectID: id)
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A row with everything around it: its menu, its drag, its place in a pack.
/// The whole of it stands still unless what it shows or acts on changes, so
/// picking a skill redraws two rows and not the list.
struct ListRow: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let item: SidebarItem
    let agentPage: String?
    let isSelected: Bool
    let multi: Bool
    /// The skills its menu and its drag act on.
    let targets: [String]
    let lit: Bool
    let dimming: Bool
    let part: PackPart?
    let namespace: Namespace.ID
    let select: () -> Void
    let makePack: ([SkillGroup]) -> Void

    var body: some View {
        SkillRowView(group: group, item: item, agentPage: agentPage, isSelected: isSelected, multi: multi, namespace: namespace,
                     select: select)
            .equatable()
            .modifier(SpotlightRow(lit: lit, active: dimming))
            .contextMenu {
                SkillRowMenu(group: group, item: item, targets: targets, makePack: makePack)
            }
            // While dragging, a small chip follows the pointer instead of the whole row.
            .onDrag {
                // A .zip for Finder, Mail or a chat app comes first, so apps that
                // take the first type they know get the file, not the name.
                let provider = NSItemProvider()
                if targets.count == 1, let source = model.exportSource(for: group.name, in: item) {
                    let name = group.name, model = self.model, place = WorkPlace.row(group.name, item)
                    provider.suggestedName = name
                    provider.registerFileRepresentation(forTypeIdentifier: UTType.zip.identifier, visibility: .all) { done in
                        Task { @MainActor in
                            let result = await model.tracked(L("正在匯出技能…"), writing: true, at: place) {
                                Result { try SkillExport.zip(source.path, name: name, recordedFile: source.recorded).url }
                            }.value
                            do { done(try result.get(), false, nil) }
                            catch { done(nil, false, error) }
                        }
                        return nil
                    }
                }
                // Names, one per line, only for tags in this app's sidebar.
                let names = Data(targets.joined(separator: "\n").utf8)
                provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .ownProcess) { done in
                    done(names, nil); return nil
                }
                // Marks the drag as coming from this list, so dropping it back
                // on the window does not start an install.
                provider.registerDataRepresentation(forTypeIdentifier: SkillRowDrag.type, visibility: .ownProcess) { done in
                    done(Data(), nil); return nil
                }
                return provider
            } preview: {
                DragChip(title: targets.count == 1 ? group.name : L("\(targets.count) 個 skill"),
                         style: model.tagStyle(for: group.name), stacked: targets.count > 1)
            }
            .onTapGesture(perform: select)
            .modifier(PackPanel(part: part))
    }
}

/// 把納管與刪除資格的判斷留在選單裡，捲動建立新列時不用準備每個操作。
private struct SkillRowMenu: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let item: SidebarItem
    let targets: [String]
    let makePack: ([SkillGroup]) -> Void

    var body: some View {
        if targets.count > 1 {
            Text("已選取 \(targets.count) 個")
            if !item.isProject, !group.isHarnessOwned, targets.allSatisfy({ model.packs[$0] == nil }) {
                Button(L("合併為技能包…")) {
                    makePack(targets.compactMap { model.singleGroup(named: $0, in: item) })
                }
            }
        }
        Menu("標籤") { TagMenuItems(names: targets) }
        let allPinned = targets.allSatisfy(model.isPinned)
        Button(allPinned ? L("取消釘選") : L("釘選")) {
            withAnimation(Theme.spring) { targets.forEach { model.setPinned($0, !allPinned) } }
        }
        if targets.count == 1 {
            Button(model.note(of: group.name) == nil ? L("寫備註") : L("改寫備註")) { model.writeNote(for: group.name) }
        }
        let adoptable = model.adoptableGroups(targets, in: item)
        if targets.count == 1, case .project(let folder) = model.management(of: group, in: item) {
            Divider()
            ProjectManagementItems(folder: folder)
        } else if targets.count == 1, let owner = group.projectOwner, owner.entry.managedInPlace {
            Divider()
            StopProjectManagement(name: group.name, owner: owner)
        } else if adoptable.count == 1, let candidate = adoptable.first, model.management(of: candidate, in: item) == .chooseVersion {
            Divider()
            Button(L("比較並納管…")) {
                model.selectedSkills = []
                model.selectedSkill = candidate.name
                model.requestedComparison = candidate.name
            }
        } else if !adoptable.isEmpty {
            Divider()
            Button(adoptable.count == 1 ? L("納入 Tackroom 管理…") : L("納入 Tackroom 管理 \(adoptable.count) 個…")) {
                if adoptable.count == 1 {
                    model.progress.pressing(WorkPlace.row(adoptable[0].name, item)) { model.proposeAdoption(adoptable[0]) }
                }
                else { model.propose { $0.planAdoptMany(adoptable) } }
            }
        }
        let deletable = model.deletableGroups(targets, in: item)
        if !deletable.isEmpty {
            Divider()
            if deletable.count == 1 { RemoveFromAgentMenu(group: deletable[0], item: item) }
            Button(role: .destructive) { model.proposeDelete(deletable.map(\.name), in: item) } label: {
                Text(deletable.count == 1 ? L("刪除…") : L("刪除 \(deletable.count) 個…"))
            }
        }
    }
}

/// `select` and `makePack` read the selection when they run, so older copies
/// of them are as good as new ones.
extension ListRow: Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.isSelected == b.isSelected && a.multi == b.multi && a.lit == b.lit && a.dimming == b.dimming && a.part == b.part
            && a.targets == b.targets && a.agentPage == b.agentPage && a.item == b.item && a.group == b.group
            && a.namespace == b.namespace
    }
}

/// A row of at least 72 pt: tag tile, name (with the managed mark) and age, the
/// description, then tag · status · agents. Only states that need the
/// user carry color; ages and tags sit in the third ink.
struct SkillRowView: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let item: SidebarItem
    var agentPage: String?
    let isSelected: Bool
    var multi = false
    let namespace: Namespace.ID
    /// What a click on the row does (also a ⌘ or ⇧ click on its agent icons).
    var select: () -> Void = {}
    @State private var hovering = false

    var body: some View {
        SkillRowText(group: group, item: item, agentPage: agentPage, hovering: hovering, select: select)
            .equatable()
            .standsStill()
            .modifier(DeleteFade(motion: model.deleteMotion, skill: group.name))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minHeight: 72)
            .overlay(alignment: .leading) {
                if multi && isSelected {
                    BrandKey()
                        .overlay(TickShape().stroke(.white, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)))
                        .frame(width: 17, height: 17)
                        .offset(x: 40, y: 16)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(Theme.reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .background {
                RowSurface(selected: isSelected, hovering: hovering || Self.mockHover == group.name,
                           id: multi ? "selection-\(group.name)" : "selection", namespace: namespace)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(Theme.hoverFade, value: hovering)
            .transition(.asymmetric(insertion: Motion.rise(), removal: Motion.leave))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityActions {
                if agentPage == nil {
                    ForEach(group.activeHarnessIDs, id: \.self) { id in
                        if let a = model.adapter(id) {
                            Button(L("打開 \(a.name)")) { RowAgentStack.open(id, skill: group.name, model: model) }
                        }
                    }
                }
            }
    }

    /// Screen check in a stand-in home only: `-mockRowHover <skill>` draws that row as under the pointer.
    static let mockHover: String? = ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
        ? UserDefaults.standard.string(forKey: "mockRowHover") : nil
}

/// A row redraws when what it shows changes, not each time the list does (a
/// new selection elsewhere). `select` reads the selection when it runs, so an
/// older copy of it is as good as a new one.
extension SkillRowView: Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.group == b.group && a.item == b.item && a.agentPage == b.agentPage && a.isSelected == b.isSelected
            && a.multi == b.multi && a.namespace == b.namespace
    }
}

/// What a row says, apart from what it stands on: picking a row only moves the
/// surface under it, so its words are not worked out again.
private struct SkillRowText: View {
    @EnvironmentObject private var query: SkillQuery
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let item: SidebarItem
    let agentPage: String?
    let hovering: Bool
    let select: () -> Void
    /// Goes up when this skill comes under management, so the mark draws itself once then.
    @State private var adopted = 0

    var body: some View {
        let style = model.tagStyle(for: group.name)
        let tags = model.tags(of: group.name)
        let projects = item.isProject ? [] : model.projectNames(for: group)
        let hit = model.searchHit(for: group, in: item)
        let sort = query.listFilter == .attention ? .smart : model.displayedSort
        HStack(spacing: 12) {
            WorkLabel(.place(model.progress, WorkPlace.row(group.name, item))) {
                PathIcon(d: style.icon, size: 20, lineWidth: 1.7)
            }
                .foregroundStyle(style.color)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.rowTile))
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    SkillNameLabel(name: group.name, match: hit)
                        .font(Typeface.heading)
                        .tracking(-0.07)
                        .fixedSize(horizontal: false, vertical: true)
                    if group.managementEntry != nil {
                        ManagedMark(size: 13, replay: adopted)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                            .accessibilityLabel(L("由 Tackroom 管理"))
                            .hint(L("由 Tackroom 管理"), wash: false)
                    }
                    Spacer(minLength: 4)
                    if hit?.source != .note, let note = model.note(of: group.name) {
                        NotePencil(note: note, skill: group.name)
                    }
                    if model.isPinned(group.name) {
                        Image(systemName: "pin.fill").font(.system(size: 9.5)).foregroundStyle(Theme.ink3)
                            .popsInPlace()
                    }
                    Group {
                        if sort == .installed || sort == .modified {
                            // The date the list is ordered by.
                            Text(When.short(sort == .installed ? model.addedDate(of: group) : model.updatedDate(of: group)))
                        } else if sort == .usage, model.knownUsage(of: group) == 0 {
                            Text(L("近 30 天未使用"))
                        } else if let n = model.knownUsage(of: group), n > 0 {
                            Text(L("近 30 天 \(n) 次"))
                        } else if sort != .usage {
                            Text(When.short(model.updatedDate(of: group)))
                        }
                    }
                    .font(Typeface.data(11))
                    .foregroundStyle(Theme.ink3)
                    .fixedSize()
                }
                .frame(minHeight: 20)
                context(hit, projects: projects, tags: tags)
                    .font(Typeface.body)
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .frame(height: 18, alignment: .leading)
                HStack(spacing: 10) {
                    if let first = projects.first {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                            matchedLabel(first, hit: hit, source: .project).lineLimit(1).truncationMode(.middle)
                            if projects.count > 1 { Text("+\(projects.count - 1)").fixedSize() }
                        }
                        .foregroundStyle(Theme.ink2)
                        .hint(model.scopeLabels(for: group).joined(separator: L("、")))
                    }
                    if projects.isEmpty || !tags.isEmpty {
                        HStack(spacing: 5) {
                            // 未分類 stays neutral so only the status beside it carries color.
                            Circle().fill(tags.isEmpty ? Theme.ink3.opacity(0.6) : style.color).frame(width: 6, height: 6)
                            matchedLabel(style.name, hit: hit, source: .tag).lineLimit(1)
                            if tags.count > 1 {
                                Text("+\(tags.count - 1)")
                                    .hint(tags.dropFirst().joined(separator: L("、")))
                            }
                        }
                        .foregroundStyle(Theme.ink3)
                    }
                    if let status = model.status(of: group, agent: agentPage, in: item) {
                        let urgent = model.attentionKind(group, in: item) != nil
                        Text(status.text).fontWeight(urgent ? .semibold : .regular).foregroundStyle(status.color)
                            .lineLimit(1).fixedSize().layoutPriority(1)
                    }
                    Spacer(minLength: 4)
                    if agentPage == nil {
                        RowAgentStack(skill: group.name, ids: group.activeHarnessIDs, rowHovering: hovering, select: select)
                    }
                }
                .font(Typeface.aux)
                .frame(height: 17)
                .padding(.top, 2)
            }
        }
        .whenChanged(of: group.managementEntry != nil) { was, now in
            if now && !was && model.parting?.adopting != group.name { adopted += 1 }
        }
    }

    private func matchedLabel(_ text: String, hit: SkillSearchHit?, source: SkillSearchHit.Source) -> Text {
        guard let hit, hit.source == source, text == hit.text else { return Text(verbatim: text) }
        return Text(hit.marked())
    }

    @ViewBuilder
    private func context(_ hit: SkillSearchHit?, projects: [String], tags: [String]) -> some View {
        if let hit, hit.source != .name,
           !(hit.source == .tag && hit.text == tags.first),
           !(hit.source == .project && hit.text == projects.first) {
            HStack(spacing: 4) {
                if hit.source == .note, let note = model.note(of: group.name) {
                    NotePencil(note: note, skill: group.name)
                } else if hit.source != .description {
                    Image(systemName: hit.symbol)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)
                        .accessibilityHidden(true)
                }
                ViewThatFits(in: .horizontal) {
                    Text(hit.marked(context: 96)).fixedSize(horizontal: true, vertical: false)
                    Text(hit.marked(context: 8))
                }
                .font(hit.source == .note ? MarginNote.face : Typeface.body)
            }
        } else {
            Text(group.description.isEmpty ? L("無說明") : group.description)
        }
    }
}

extension SkillRowText: Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.hovering == b.hovering && a.agentPage == b.agentPage && a.item == b.item && a.group == b.group
    }
}

private struct NotePencil: View {
    let note: SkillNotes.Note
    let skill: String
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "pencil.line")
            .font(.system(size: 9.5))
            .foregroundStyle(hovering ? Theme.brand : Theme.ink3)
            .rotationEffect(.degrees(hovering && !reduceMotion ? -9 : 0), anchor: .bottomLeading)
            .padding(3)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(Theme.hoverFade, value: hovering)
            .accessibilityLabel(L("有備註"))
            .noteHint(note.text, date: note.date, id: "note." + skill)
            .padding(-3)
    }
}

/// 同一行最多四個圖示。超過時留一格給可直接跳轉的選單。
struct RowAgentStack: View {
    @Environment(\.compactSkillList) private var compact
    @EnvironmentObject private var model: AppModel
    let skill: String
    let ids: [String]
    let rowHovering: Bool
    var select: () -> Void = {}

    static func visibleCount(_ count: Int, compact: Bool) -> Int {
        let capacity = compact ? 3 : 4
        return count <= capacity ? count : capacity - 1
    }

    var body: some View {
        let count = Self.visibleCount(ids.count, compact: compact)
        let more = ids.dropFirst(count)
        HStack(spacing: 5) {
            RowAgentIcons(skill: skill, ids: ids.prefix(count), rowHovering: rowHovering,
                          hasMenu: !more.isEmpty, select: select)
            if !more.isEmpty {
                Menu {
                    ForEach(more, id: \.self) { id in
                        if let agent = model.adapter(id) {
                            Button(agent.name) { Self.open(id, skill: skill, model: model) }
                        }
                    }
                } label: {
                    Text("+\(more.count)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 5)
                        .frame(height: 17)
                        .background(Capsule().fill(Theme.rowTile))
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(MenuButton())
                .menuIndicator(.hidden)
                .hoverWash(Capsule())
                .accessibilityLabel(L("另外 \(more.count) 個 agent"))
            }
        }
        .fixedSize()
    }

    /// Opens the agent's page, keeping this skill selected when it is listed there.
    static func open(_ id: String, skill: String, model: AppModel) {
        let page = SidebarItem.agent(id)
        // 專案專屬的 skill 不在 agent 的全域清單。
        let listed = model.groups(for: page, search: false).contains { $0.name == skill }
        model.navigate(to: page, skill: listed ? skill : nil)
    }
}

private struct RowAgentIcons: View {
    @EnvironmentObject private var model: AppModel
    let skill: String
    let ids: ArraySlice<String>
    let rowHovering: Bool
    let hasMenu: Bool
    let select: () -> Void
    @State private var spread = false
    @State private var lit: String?
    /// The icon under the pointer, while there is one.
    @State private var over: String?
    @State private var settling: Task<Void, Never>?
    @State private var aiming: Task<Void, Never>?
    @State private var leaving: Task<Void, Never>?
    /// The pointer's last place and time near the icons, to tell a pass from a stop.
    @State private var lastPoint: CGPoint?
    @State private var lastTime: TimeInterval = 0
    @State private var spreadAfter = ContinuousClock.now

    /// How long the pointer stays slow near the icons before they spread, and
    /// on one icon before it lights. Quicker or shorter visits change nothing.
    static let spreadDelay = Duration.milliseconds(130)
    static let lightDelay = Duration.milliseconds(380)
    /// Faster than this (points a second) is passing by, not arriving.
    static let passingSpeed: CGFloat = 320
    /// How far around the icons counts as near.
    static let reach = CGSize(width: 14, height: 7)
    static let icon: CGFloat = 17

    /// A soft spring, a little later for each icon further from the row's edge.
    static func fan(_ step: Int) -> Animation? {
        Theme.reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84).delay(Double(step) * 0.03)
    }

    /// The icon under a point of the hover area, once the icons are apart.
    private func icon(at point: CGPoint) -> String? {
        let step = Self.icon + spreadSpacing
        let x = point.x - Self.reach.width, y = point.y - Self.reach.height
        guard y >= -2, y <= Self.icon + 2, x >= 0 else { return nil }
        let index = Int(x / step)
        // The gap between two icons belongs to neither.
        guard index < ids.count, x - CGFloat(index) * step <= Self.icon else { return nil }
        return ids[index]
    }

    @ObservedObject private var demoState = RowAgentDemo.shared

    var body: some View {
        let demo = demoState.row == skill
        let isSpread = spread || demo
        let shown = lit ?? (demo ? demoState.agent : nil)
        // Laid out as at rest; spreading slides each icon left by offset, so every
        // icon can move on its own spring and the row around them never reflows.
        let extra = isSpread ? spreadExtra : 0
        // 右側有選單時，圖示的感應區不可蓋住 +N。
        let trailing = hasMenu ? 0 : Self.reach.width
        HStack(spacing: Self.restSpacing) {
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                if let a = model.adapter(id) {
                    let dim = shown != nil && shown != id
                    AgentLogo(adapter: a, size: Self.icon, hinted: false)
                        .saturation(dim ? 0 : 1)
                        .opacity(dim ? 0.35 : 1)
                        .modifier(DeleteFade(motion: model.deleteMotion, skill: skill, agent: id, index: index))
                        .overlay(alignment: .bottomTrailing) {
                            if model.remainingReaders[skill]?.contains(id) == true {
                                Image(systemName: "lock.fill").font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(Theme.amber).padding(1).background(Theme.win, in: Circle())
                                    .offset(x: 2, y: 2).transition(.opacity)
                            }
                        }
                        .scaleEffect(shown == id && !Theme.reduceMotion ? 1.12 : 1)
                        // Each icon follows a moment after its neighbour nearer the edge,
                        // so the stack fans out instead of jumping apart at once.
                        .offset(x: isSpread ? -CGFloat(ids.count - 1 - index) * (spreadSpacing - Self.restSpacing) : 0)
                        .animation(Self.fan(ids.count - 1 - index), value: isSpread)
                        .zIndex(shown == id ? 1 : 0)
                }
            }
        }
        // The lit icon's agent, said once it is lit. A hint on each icon, ready
        // to follow the pointer, cost every opening a frame or two.
        .momentHint(lit.flatMap { model.adapter($0)?.name }.map { L("\($0)：點一下查看它的全部 skill") })
        // The area that counts as near: a little around the icons, taking no room.
        // One hover and one click for the whole stack (not one per icon), so a
        // row in a scrolling list carries few pointer regions.
        .padding(.leading, Self.reach.width + extra).padding(.trailing, trailing)
        .padding(.vertical, Self.reach.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                approach(point)
                aim(at: spread ? icon(at: point) : nil)
            case .ended:
                aim(at: nil)
                depart()
            }
        }
        // Until the icons spread, a click still selects the row.
        .gesture(SpatialTapGesture().onEnded { tap in
            // ⌘ and ⇧ clicks pick rows, as anywhere else on the row.
            if let id = icon(at: tap.location), NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) {
                RowAgentStack.open(id, skill: skill, model: model)
            } else {
                select()
            }
        }, including: isSpread ? .all : .none)
        .padding(.leading, -(Self.reach.width + extra)).padding(.trailing, -trailing)
        .padding(.vertical, -Self.reach.height)
        .animation(Theme.hoverFade, value: shown)
        .whenChanged(of: ids) { reset() }
        .whenChanged(of: rowHovering) { _, now in if !now { reset() } }
        .onDisappear { reset() }
    }

    static let restSpacing: CGFloat = 3
    private let spreadSpacing: CGFloat = 6

    /// How much further left the first icon sits once they are apart.
    private var spreadExtra: CGFloat {
        CGFloat(max(ids.count - 1, 0)) * (spreadSpacing - Self.restSpacing)
    }

    /// The pointer moved near the icons. Each quick move starts the wait over,
    /// so the icons spread only once it has slowed down here.
    private func approach(_ point: CGPoint) {
        if let leaving { leaving.cancel(); self.leaving = nil }
        guard !spread else { return }
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastPoint = point; lastTime = now }
        if let last = lastPoint, now > lastTime {
            let speed = hypot(point.x - last.x, point.y - last.y) / CGFloat(now - lastTime)
            if speed > Self.passingSpeed || settling == nil { wait() }
        } else {
            wait()
        }
    }

    private func wait() {
        // 快速經過時只推遲展開時間，讓同一個工作等到游標停下。
        spreadAfter = .now + Self.spreadDelay
        guard settling == nil else { return }
        settling = Task { @MainActor in
            while ContinuousClock.now < spreadAfter {
                do { try await Task.sleep(until: spreadAfter, clock: .continuous) } catch { return }
            }
            guard !Task.isCancelled, lastPoint != nil else { return }
            spread = true
            // The pointer may already rest on an icon: no move will tell us.
            if var point = lastPoint {
                point.x += spreadExtra
                aim(at: icon(at: point))
            }
        }
    }

    /// Gone from near the icons: they close again after a moment, so brushing
    /// the edge of the area doesn't make them flicker.
    private func depart() {
        settling?.cancel(); settling = nil
        lastPoint = nil
        guard spread else { return }
        leaving?.cancel()
        leaving = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            reset()
        }
    }

    private func reset() {
        settling?.cancel(); aiming?.cancel(); leaving?.cancel()
        settling = nil; aiming = nil; leaving = nil
        lastPoint = nil
        if spread { spread = false }
        if lit != nil { lit = nil }
        over = nil
    }

    private func aim(at id: String?) {
        guard id != over else { return }
        over = id
        aiming?.cancel()
        if let id {
            // Once one icon is lit, moving to its neighbour lights that one at once.
            if lit != nil { lit = id; return }
            aiming = Task { @MainActor in
                do { try await Task.sleep(for: Self.lightDelay) } catch { return }
                if over == id && spread { lit = id }
            }
        } else if lit != nil {
            // A short grace, so crossing the gap between two icons doesn't flicker.
            aiming = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                if over == nil { lit = nil }
            }
        }
    }
}

/// Screen check in a stand-in home only: `-mockAgentHover <skill>[:<agent>]`
/// draws that row's icons spread (and one lit), as if the pointer rested there.
@MainActor final class RowAgentDemo: ObservableObject {
    static let shared = RowAgentDemo()
    @Published var row: String?
    @Published var agent: String?

    private init() {
        guard ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false,
              let value = UserDefaults.standard.string(forKey: "mockAgentHover") else { return }
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        row = parts.first
        agent = parts.count > 1 ? parts[1] : nil
    }
}

/// The one place to filter the list: a single choice among four views.
enum DockFilter: String, CaseIterable {
    case all, attention, unmanaged, manual
}

/// 空間充足時沿用膠囊的自然寬度，避免分隔線每動一點就重選一次按鈕樣式。
private struct DockFit: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let dock = subviews.first else { return .zero }
        let ideal = dock.sizeThatFits(.unspecified)
        guard let width = proposal.width, width < ideal.width else { return ideal }
        return dock.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Floating skill filters and install action.
struct Dock: View {
    @EnvironmentObject private var query: SkillQuery
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    var showsUnmanaged = true
    let attention: Int
    @Namespace private var filterSpace
    @State private var segmentFrames: [DockFilter: CGRect] = [:]
    @State private var dragX: CGFloat?
    @State private var dragCancelled = false
    @State private var escapeMonitor: Any?
    @GestureState private var trackingDrag = false

    private var thumbOpacity: Double { colorScheme == .dark ? 0.20 : 0.12 }

    private var filter: DockFilter {
        if query.manageFilter == .unmanaged && showsUnmanaged { return .unmanaged }
        switch query.listFilter {
        case .all: return .all
        case .attention: return .attention
        case .manual: return .manual
        }
    }

    private func select(_ option: DockFilter) {
        model.manageFilter = option == .unmanaged ? .unmanaged : .all
        switch option {
        case .all, .unmanaged: model.listFilter = .all
        case .attention: model.listFilter = .attention
        case .manual: model.listFilter = .manual
        }
    }

    private var options: [DockFilter] { DockFilter.allCases.filter { $0 != .unmanaged || showsUnmanaged } }

    private var measuredSegments: [(option: DockFilter, frame: CGRect)] {
        options.compactMap { option in segmentFrames[option].map { (option, $0) } }
    }

    private func nearestOption(to x: CGFloat) -> DockFilter? {
        measuredSegments.min { abs($0.frame.midX - x) < abs($1.frame.midX - x) }?.option
    }

    private var highlighted: DockFilter { dragX.flatMap(nearestOption) ?? filter }

    private var thumbFrame: CGRect? {
        guard let x = dragX else { return segmentFrames[filter] }
        let segments = measuredSegments
        guard let first = segments.first?.frame, let last = segments.last?.frame else { return nil }
        if x <= first.midX { return first }
        if x >= last.midX { return last }
        for (left, right) in zip(segments, segments.dropFirst()) where x <= right.frame.midX {
            let progress = (x - left.frame.midX) / (right.frame.midX - left.frame.midX)
            let width = left.frame.width + (right.frame.width - left.frame.width) * progress
            return CGRect(x: x - width / 2, y: left.frame.minY, width: width, height: left.frame.height)
        }
        return last
    }

    private func segments(compact: Bool, short: Bool = false) -> some View {
        let filterSpace = filterSpace
        return HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                segment(option, compact: compact, short: short)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(filterSpace))
                    } action: { segmentFrames[option] = $0 }
            }
        }
    }

    var body: some View {
        let filterSpace = filterSpace
        HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                segments(compact: false).fixedSize()
                segments(compact: true).fixedSize()
                segments(compact: true, short: true)
            }
            .background {
                if !Theme.reduceMotion, let frame = thumbFrame {
                    Capsule().fill(tint(for: highlighted).opacity(thumbOpacity))
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(dragGesture)
            .coordinateSpace(name: filterSpace)
            .animation(Theme.reduceMotion ? nil : Theme.spring, value: filter)

            Rectangle().fill(Theme.hair).frame(width: 0.5, height: 16)
                .accessibilityHidden(true)

            Button {
                model.installSource = nil
                model.showingInstall = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.18), radius: 0, y: -0.5)
                    .frame(width: 30, height: 30)
                    .background(BrandKey())
                    .hoverWash(Circle(), color: .white.opacity(0.14))
                    .contentShape(Circle())
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(L("安裝"))
            .controlHint(L("安裝 skill（亦可將檔案拖入視窗）"), id: "dock.install", wash: false)
        }
        .padding(3)
        .background(Capsule().fill(Theme.card).shadow(color: .black.opacity(0.10), radius: 14, y: 8)
            .overlay(Capsule().strokeBorder(Theme.hair, lineWidth: 0.5)))
        .onAppear(perform: recordFramesIfAsked)
        .task { await runDragDemo() }
        .whenChanged(of: trackingDrag) { _, tracking in
            if tracking {
                installEscapeMonitor()
            } else {
                settleDrag(to: nil)
                dragCancelled = false
                removeEscapeMonitor()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if trackingDrag { cancelDrag() }
        }
        .onDisappear(perform: removeEscapeMonitor)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(filterSpace))
            .updating($trackingDrag) { _, tracking, _ in tracking = true }
            .onChanged { value in
                guard !dragCancelled, dragX != nil || abs(value.translation.width) >= 3 else { return }
                withAnimation(nil) { dragX = value.location.x }
            }
            .onEnded { value in
                guard !dragCancelled, dragX != nil else { return }
                settleDrag(to: nearestOption(to: value.location.x))
            }
    }

    private func settleDrag(to option: DockFilter?) {
        guard dragX != nil || option != nil else { return }
        withAnimation(Theme.reduceMotion ? nil : Theme.spring) {
            dragX = nil
            if let option { select(option) }
        }
    }

    private func cancelDrag() {
        dragCancelled = true
        settleDrag(to: nil)
    }

    private func installEscapeMonitor() {
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            cancelDrag()
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    private var shouldDemoDrag: Bool {
        ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false
            && UserDefaults.standard.bool(forKey: "dockDragDemo")
    }

    private func runDragDemo() async {
        guard shouldDemoDrag else { return }
        select(.all)
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        guard let start = segmentFrames[.all]?.midX, let end = segmentFrames[.manual]?.midX else { return }
        for step in 0...30 {
            guard !trackingDrag else { return }
            dragX = start + (end - start) * CGFloat(step) / 30
            do { try await Task.sleep(for: .milliseconds(33)) } catch {
                settleDrag(to: nil)
                return
            }
        }
        settleDrag(to: .manual)
    }

    /// Screen check in a stand-in home: `-dockFrames <folder>` steps through the
    /// filters and saves the window every 1/30 s, to see the thumb's transition.
    private func recordFramesIfAsked() {
        guard ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false,
              let dir = UserDefaults.standard.string(forKey: "dockFrames") else { return }
        let steps: [DockFilter] = [.attention, .unmanaged, .manual, .all]
        var frame = 0
        func shoot() {
            let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
                ?? NSApp.windows.first { $0.identifier == AppDelegate.offscreenSnapshotID }
            guard let w = window, let view = w.contentView?.superview ?? w.contentView,
                  case let rect = NSRect(x: 225, y: view.isFlipped ? view.bounds.height - 75 : 0, width: 400, height: 75),
                  let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
            view.cacheDisplay(in: rect, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "f%04d.png", frame)))
            frame += 1
        }
        if shouldDemoDrag {
            for k in 0..<60 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.9 + Double(k) / 30) { shoot() }
            }
        } else {
            for (i, step) in steps.enumerated() {
                let start = 3.0 + Double(i)
                DispatchQueue.main.asyncAfter(deadline: .now() + start) {
                    guard options.contains(step) else { return }
                    withAnimation(Theme.spring) { select(step) }
                }
                for k in 0..<30 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + start + Double(k) / 30) { shoot() }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7.5) { exit(0) }
    }

    private func tint(for option: DockFilter) -> Color {
        switch option {
        case .all: Theme.brand
        case .attention: Theme.amber
        case .unmanaged: Theme.ink2
        case .manual: TagStyle.accent("teal")
        }
    }

    private func label(for option: DockFilter) -> String {
        switch option {
        case .all: L("全部")
        case .attention: L("需留意")
        case .unmanaged: L("未管理")
        case .manual: L("僅限指定")
        }
    }

    private func hint(for option: DockFilter) -> String? {
        switch option {
        case .all: nil
        case .attention: L("包含有新版本、版本不一致、外部修改、捷徑失效或格式有誤的 skill。可在右側選擇「忽略」。")
        case .unmanaged: L("只顯示尚未由 Tackroom 管理的技能。")
        case .manual: L("AI 不會自動選用這些 skill，需在對話中指定名稱才會使用（Claude Code 輸入 /名稱，Codex 輸入 $名稱）。")
        }
    }

    private func segment(_ option: DockFilter, compact: Bool, short: Bool) -> some View {
        let selected = highlighted == option
        let label = label(for: option)
        let title = short && option == .attention ? L("注意") : short && option == .manual ? L("手動") : label
        // The dark brand tint needs lighter text to reach 4.5:1 on the thumb.
        let selectedInk = option == .all && colorScheme == .dark ? Color(nsColor: Theme.nsColor(0xF09169))
            : option == .unmanaged ? Theme.ink : tint(for: option)
        return Button {
            withAnimation(Theme.spring) { select(option) }
        } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).minimumScaleFactor(0.82)
                if option == .attention, attention > 0 {
                    // 預留兩位數，跨過 9 ↔ 10 時篩選按鈕和選取底色都留在原位。
                    Odometer(attention)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.amber)
                        .padding(.horizontal, 4)
                        .frame(width: attention < 100 ? 22 : nil, height: 16)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 4)
                            shape.fill(Theme.card).overlay(shape.fill(Theme.attentionWash))
                        }
                        .fixedSize()
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(selected ? selectedInk : Theme.ink2)
            .contentTransition(.interpolate)
            .padding(.horizontal, compact ? 5 : 10)
            .frame(minWidth: compact ? 32 : 50)
            .frame(height: 28)
            .background {
                if Theme.reduceMotion {
                    Capsule().fill(tint(for: option)).opacity(selected ? thumbOpacity : 0)
                }
            }
            .hoverWash(Capsule(), color: selected ? .clear : Theme.hover)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .controlHint(dragX == nil ? hint(for: option) : nil, id: "dock." + option.rawValue, wash: false)
        .accessibilityLabel(option == .attention && attention > 0 ? L("需留意 \(attention)") : label)
        .accessibilityAddTraits(filter == option ? .isSelected : [])
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Theme.reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed && Theme.reduceMotion ? 0.95 : 1)
            .animation(Theme.press, value: configuration.isPressed)
    }
}

/// Search box: soft fill, brand ring when focused, ⌘F.
struct SearchField: View {
    @EnvironmentObject private var query: SkillQuery
    @EnvironmentObject private var model: AppModel
    @FocusState private var focused: Bool
    /// Another page's search text; the skill search when nil.
    var text: Binding<String>? = nil
    var prompt: String? = nil
    var onClear: (() -> Void)?
    var onSubmit: (() -> Void)?

    var body: some View {
        let binding = text ?? Binding(get: { query.text }, set: { value in
            if value.isEmpty, let onClear { onClear() } else { model.searchText = value }
        })
        let title = prompt ?? L("搜尋 skill")
        let clear = onClear ?? { binding.wrappedValue = "" }
        HStack(spacing: 7) {
            PathIcon(d: "M7 2.5a4.5 4.5 0 1 0 .01 0M10.5 10.5l3 3", box: 16, size: 13, lineWidth: 1.7)
                .foregroundStyle(Theme.ink3)
            TextField(title, text: binding, prompt: Text(title).foregroundColor(Theme.ink3))
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { onSubmit?() }
                .onExitCommand { clear(); focused = false }
            if binding.wrappedValue.isEmpty {
                Text("⌘F")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 4)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hair, lineWidth: 0.5))
                    .accessibilityHidden(true)
            } else {
                Button {
                    clear()
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3)
                        .frame(width: 20, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("清除搜尋"))
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.brandSoft, lineWidth: focused ? 3 : 0))
        .animation(.easeOut(duration: 0.15), value: focused)
        .background {
            Button("") { focused = true }
                .keyboardShortcut("f").opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Lets the user point a project at its folder again.
struct ReconnectButton: View {
    @EnvironmentObject private var model: AppModel
    let projectID: UUID
    @State private var picking = false

    var body: some View {
        Button("重新連接資料夾…") { picking = true }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { model.relocateProject(projectID, to: url) }
            }
    }
}

enum SkillRowDrag {
    static let type = "local.tackroom.skill-row"

    /// Takes back the .zip promised by the last row dragged. The promise stays
    /// on the drag pasteboard after the drag, and on quitting macOS has every
    /// promise kept while the main thread waits, which the export needs: the
    /// app never finished quitting.
    static func withdraw(from pasteboard: NSPasteboard = NSPasteboard(name: .drag)) {
        guard pasteboard.types?.contains(NSPasteboard.PasteboardType(type)) == true else { return }
        pasteboard.clearContents()
    }
}
