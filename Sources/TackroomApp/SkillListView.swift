import SwiftUI
import UniformTypeIdentifiers
import TackroomKit

/// Skill pages (overview, a project, an agent, a tag): list column + detail.
struct SkillsPage: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem

    var body: some View {
        HStack(spacing: 0) {
            SkillListColumn(item: item)
                .listColumnFrame()
                // Settle on one skill once the list is ready, so the list and the
                // detail agree even when the order changes later (usage counts).
                .task(id: model.firstVisibleSkill(in: item)) {
                    if model.selectedSkill == nil || model.shownSkill(in: item) != model.selectedSkill {
                        model.selectedSkill = model.shownSkill(in: item)
                    }
                }
            DetailPane {
                if model.welcomeShown, item == .overview, model.hasScanned, !model.isMultiSelecting {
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
                    DocEditor(doc: doc).id(path)
                } else if let name = model.shownSkill(in: item) {
                    SkillDetail(name: name, item: item).id(name)
                } else {
                    EmptyDetail(title: L("沒有符合的 skill"), hint: L("清除搜尋或改為顯示全部。"))
                }
            }
        }
        .onAppear { model.refreshDocs() }
    }
}

enum ListFilter: String, CaseIterable {
    case all, attention, manual
}

/// Managed by Tackroom or not: a second, independent filter above the list.
enum ManageFilter: String, CaseIterable {
    case all, managed, unmanaged
}

/// The small mark on rows Tackroom manages (and on the 「已管理」 switch, so the two read together).
struct ManagedMark: View {
    var size: CGFloat = 10.5
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: size))
            .foregroundStyle(Theme.green)
    }
}

struct SkillListColumn: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    @State private var showOwned = false
    @Namespace private var selection

    private var filter: ListFilter { model.listFilter }
    private var manageFilter: ManageFilter { model.manageFilter(for: item) }

    var body: some View {
        let unfiltered = model.groups(for: item)
        let all = unfiltered.filter { model.passes($0, manageFilter) }
        let mine = all.filter { !$0.isHarnessOwned }
        let owned = manageFilter == .all ? all.filter(\.isHarnessOwned) : []
        let attention = mine.filter { model.needsAttention($0, in: item) }
        let shown = model.visibleGroups(in: item).filter { !$0.isHarnessOwned }
        let selected = model.shownSkill(in: item)

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    TwoTone(strong: title, rest: subtitle(total: mine.count, attention: attention.count))
                    if case .project(let id) = item, let path = model.project(id).map({ Paths.abbreviate($0.path) }) {
                        Text(path).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.ink3)
                            .lineLimit(1).truncationMode(.middle).hint(path)
                    }
                }
                HStack(spacing: 8) {
                    SearchField()
                    SortButton(mockOpen: UserDefaults.standard.bool(forKey: "mockSortMenu")
                               && ProcessInfo.processInfo.environment["TACKROOM_HOME"]?.isEmpty == false)
                }
                .zIndex(2)
            }
            .zIndex(2)
            .padding(EdgeInsets(top: 24, leading: 22, bottom: 12, trailing: 22))
            .contentShape(Rectangle())
            .dragsWindow()

            if !model.hasScanned {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let problem = projectProblem {
                unreachable(problem)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            docRows()
                            if filter == .all, model.searchText.isEmpty {
                                if case .agent(let id) = item { ContextBudgetCard(agentID: id) }
                                if case .tag(let name) = item { TagSwitchCard(tag: name) }
                            }
                            // A single ForEach keeps a skill's identity when it changes sections.
                            ForEach(listItems(shown)) { entry in
                                switch entry {
                                case .header(let title, let n, let hint, let warning): groupHeader(title, n, hint: hint, warning: warning)
                                case .row(let g): row(g, selected: selected)
                                }
                            }
                            if filter == .all, !owned.isEmpty {
                                Button { withAnimation(Theme.ease) { showOwned.toggle() } } label: {
                                    groupHeader(showOwned ? L("Plugin 與內建") : L("顯示 Plugin 與內建"), owned.count)
                                }
                                .buttonStyle(.plain)
                                if showOwned { rows(owned, selected: selected) }
                            }
                            if shown.isEmpty { emptyList }
                        }
                        .padding(EdgeInsets(top: 0, leading: 10, bottom: 96, trailing: 10))
                        .animation(Theme.ease, value: filter)
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .onChange(of: model.spotlightID, initial: true) {
                        guard (model.selection ?? .overview) == item else { return }
                        // Bring the first new skill to the middle of the list.
                        guard let first = displayOrder().first(where: model.spotlight.contains) else { return }
                        withAnimation(Theme.reduceMotion ? nil : .smooth(duration: Spot.t(0.75))) {
                            proxy.scrollTo("row:" + first, anchor: .center)
                        }
                    }
                    .onKeyPress(.upArrow) { step(-1, proxy: proxy); return .handled }
                    .onKeyPress(.downArrow) { step(1, proxy: proxy); return .handled }
                    .onKeyPress(.space) {
                        // Only one skill in view: not with a document open or several picked.
                        guard model.selectedDoc == nil, !model.isMultiSelecting,
                              let name = model.shownSkill(in: item) else { return .ignored }
                        model.previewedSkill = (name, item)
                        return .handled
                    }
                }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.86),
                                             .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottom) {
                    Dock(showsUnmanaged: !isProject, attention: attention.count)
                        .padding(.bottom, 18)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.win)
        .task { SpotlightDemo.startIfAsked(model) }
        .onChange(of: filter) { model.selectedSkill = nil }
        .onChange(of: manageFilter) { model.selectedSkill = nil }
        .onChange(of: model.tagBook.skills) {
            guard (model.selection ?? .overview) == item, !model.selectedSkills.isEmpty else { return }
            let order = displayOrder()
            let remaining = model.selectedSkills.intersection(order)
            if remaining.count < 2 {
                model.selectedSkills = []
                model.selectedSkill = remaining.first ?? order.first
            } else {
                model.selectedSkills = remaining
            }
        }
    }

    /// Nothing listed: say why, and offer the way back.
    private var emptyList: some View {
        VStack(spacing: 10) {
            Text(model.searchText.isEmpty ? (filter == .all && manageFilter == .all ? L("沒有 skill")
                    : manageFilter == .managed && filter == .all ? L("尚無由 Tackroom 管理的 skill")
                    : manageFilter == .unmanaged && filter == .all ? L("每個 skill 都已由 Tackroom 管理") : L("沒有符合篩選條件的 skill"))
                 : L("找不到符合「\(model.searchText)」的 skill"))
                .font(.system(size: 12)).foregroundStyle(Theme.ink2)
            if !model.searchText.isEmpty, case .agent = item {
                let elsewhere = model.groups(for: .overview).count
                if elsewhere > 0 {
                    Text("其他 agent 有 \(elsewhere) 筆符合").font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                }
            }
            HStack(spacing: 8) {
                if !model.searchText.isEmpty {
                    PillButton(title: L("清除搜尋")) { withAnimation(Theme.ease) { model.searchText = "" } }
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
        case .project(let id): return model.project(id)?.name ?? L("專案")
        case .agent(let id): return model.adapter(id)?.name ?? id
        case .tag(let name): return name
        case .untagged: return TagStyle.untagged.name
        case .mcp: return "MCP"
        case .docs: return L("文件")
        default: return "Skill"
        }
    }

    private func subtitle(total: Int, attention: Int) -> String {
        switch item {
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
                Text(n.formatted()).fontWeight(.medium).monospacedDigit()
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
        var id: String {
            switch self {
            case .header(let title, _, _, _): return "header:" + title
            case .row(let g): return "row:" + g.name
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
            sections = AppModel.AttentionKind.allCases.map { kind in
                (kind.title, kind == .riskyUpdate ? nil : kind.explanation,
                 kind == .riskyUpdate ? kind.explanation : nil, shown.filter { model.attentionKind($0, in: item) == kind })
            }
        } else {
            sections = [(L("僅限指定"), nil, nil, shown)]
        }
        var items: [ListItem] = []
        for section in sections where !section.groups.isEmpty {
            if let title = section.title { items.append(.header(title, section.groups.count, hint: section.hint, warning: section.warning)) }
            items += section.groups.map(ListItem.row)
        }
        return items
    }

    private func rows(_ groups: [SkillGroup], selected: String?) -> some View {
        // Same scroll id as the rows above, so ↑ ↓ can bring these into view too.
        ForEach(groups) { group in row(group, selected: selected).id("row:" + group.name) }
    }

    @ViewBuilder
    private func row(_ group: SkillGroup, selected: String?) -> some View {
            let multi = model.isMultiSelecting
            let isSelected = multi ? model.selectedSkills.contains(group.name) : (model.selectedDoc == nil && group.name == selected)
            // Right-click and drag act on the whole selection when this row is part of it.
            let targets = multi && model.selectedSkills.contains(group.name)
                ? displayOrder().filter { model.selectedSkills.contains($0) } : [group.name]
            SkillRowView(group: group, item: item, agentPage: agentID, isSelected: isSelected, multi: multi, namespace: selection)
                .modifier(SpotlightRow(lit: model.spotlight.contains(group.name), active: !model.spotlight.isEmpty))
                .contextMenu {
                    if targets.count > 1 { Text("已選取 \(targets.count) 個") }
                    Menu("標籤") { TagMenuItems(names: targets) }
                    let allPinned = targets.allSatisfy(model.isPinned)
                    Button(allPinned ? L("取消釘選") : L("釘選")) {
                        withAnimation(Theme.spring) { targets.forEach { model.setPinned($0, !allPinned) } }
                    }
                    let adoptable = model.adoptableGroups(targets, in: item)
                    if !adoptable.isEmpty {
                        Divider()
                        Button(adoptable.count == 1 ? L("納入 Tackroom 管理…") : L("納入 Tackroom 管理 \(adoptable.count) 個…")) {
                            let groups = adoptable
                            model.propose { adoptable.count == 1 ? $0.planAdopt(groups[0]) : $0.planAdoptMany(groups) }
                        }
                    }
                }
                // While dragging, a small chip follows the pointer instead of the whole row.
                .onDrag {
                    // A .zip for Finder, Mail or a chat app comes first, so apps that
                    // take the first type they know get the file, not the name.
                    let provider = NSItemProvider()
                    if targets.count == 1, let source = model.exportSource(for: group.name, in: item) {
                        let name = group.name
                        provider.suggestedName = name
                        provider.registerFileRepresentation(forTypeIdentifier: UTType.zip.identifier, visibility: .all) { done in
                            do { done(try SkillExport.zip(source.path, name: name, recordedFile: source.recorded).url, false, nil) } catch { done(nil, false, error) }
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
                .onTapGesture { click(group.name, selected: selected) }
    }

    /// The instruction files this agent reads (or this project holds), above its skills.
    @ViewBuilder
    private func docRows() -> some View {
        let docs = model.docs(for: item)
        if !docs.isEmpty && model.searchText.isEmpty && filter == .all {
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
    private func click(_ name: String, selected: String?) {
        model.recordInteraction()
        model.endSpotlight(immediately: true)
        let flags = NSEvent.modifierFlags
        withAnimation(Theme.spring) {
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
                model.selectedSkills = []
                model.selectedDoc = nil
                model.selectedSkill = name
                if model.welcomeShown { model.closeWelcome() }
            }
        }
    }

    /// Skill names in the order the list shows them, for ⇧-click runs.
    private func displayOrder() -> [String] {
        let all = model.groups(for: item)
        let shown = model.visibleGroups(in: item).filter { !$0.isHarnessOwned }
        var order = listItems(shown).compactMap { entry -> String? in
            if case .row(let g) = entry { return g.name }
            return nil
        }
        if filter == .all && showOwned && manageFilter == .all { order += all.filter(\.isHarnessOwned).map(\.name) }
        return order
    }

    /// ↑ ↓ move through the list; the detail follows.
    private func step(_ by: Int, proxy: ScrollViewProxy) {
        let order = displayOrder()
        guard !order.isEmpty else { return }
        let current = model.shownSkill(in: item).flatMap { order.firstIndex(of: $0) }
        let next = current.map { min(max($0 + by, 0), order.count - 1) } ?? 0
        model.recordInteraction()
        model.selectedSkills = []
        model.selectedDoc = nil
        withAnimation(Theme.spring) { model.selectedSkill = order[next] }
        if model.welcomeShown { model.closeWelcome() }
        withAnimation(Theme.ease) { proxy.scrollTo("row:" + order[next]) }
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

/// One 72 pt row: tag tile, name + time, description, then tag · status · agents.
struct SkillRowView: View {
    @Environment(AppModel.self) private var model
    let group: SkillGroup
    let item: SidebarItem
    var agentPage: String?
    let isSelected: Bool
    var multi = false
    let namespace: Namespace.ID
    @State private var hovering = false

    var body: some View {
        let style = model.tagStyle(for: group.name)
        let tags = model.tags(of: group.name)
        let sort = model.listFilter == .attention ? .smart : model.displayedSort
        HStack(spacing: 12) {
            PathIcon(d: style.icon, size: 20, lineWidth: 1.7)
                .foregroundStyle(style.color)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(style.color.opacity(0.13)))
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(group.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(-0.07)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if model.isPinned(group.name) {
                        Image(systemName: "pin.fill").font(.system(size: 9.5)).foregroundStyle(Theme.ink3)
                    }
                    if sort == .installed || sort == .modified {
                        // The date the list is ordered by.
                        Text(When.text(sort == .installed ? model.addedDate(of: group) : model.updatedDate(of: group)))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.ink2)
                    } else if sort == .usage {
                        if let n = model.knownUsage(of: group) {
                            if n == 0 {
                                Text(L("近 30 天未使用")).font(.system(size: 11)).foregroundStyle(Theme.ink3)
                            } else {
                                Text(L("近 30 天 \(n) 次")).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.ink2)
                            }
                        }
                    } else if let n = model.knownUsage(of: group), n > 0 {
                        Text(L("近 30 天 \(n) 次")).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.ink2)
                    } else {
                        Text(When.text(model.updatedDate(of: group)))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.ink3)
                    }
                }
                .frame(height: 19)
                Text(group.description.isEmpty ? L("無說明") : group.description)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
                    .frame(height: 17, alignment: .leading)
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        Circle().fill(style.color).frame(width: 6, height: 6)
                        Text(style.name).lineLimit(1)
                        if tags.count > 1 {
                            Text("+\(tags.count - 1)").foregroundStyle(Theme.ink3)
                                .hint(tags.dropFirst().joined(separator: L("、")))
                        }
                    }
                    .foregroundStyle(tags.isEmpty ? style.color : Theme.ink2)
                    if let status = model.status(of: group, agent: agentPage, in: item) {
                        Text(status.text).fontWeight(.semibold).foregroundStyle(status.color)
                    }
                    Spacer(minLength: 4)
                    if group.managementEntry != nil {
                        ManagedMark()
                            .accessibilityLabel(L("由 Tackroom 管理"))
                            .hint(L("由 Tackroom 管理"))
                            .padding(.trailing, agentPage == nil ? 3 : 0)
                    }
                    if agentPage == nil {
                        HStack(spacing: 3) {
                            ForEach(group.activeHarnessIDs, id: \.self) { id in
                                if let a = model.adapter(id) { AgentLogo(adapter: a, size: 16) }
                            }
                        }
                    }
                }
                .font(.system(size: 11))
                .frame(height: 16)
                .padding(.top, 3)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 72)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.card)
                    .shadow(color: .black.opacity(0.05), radius: 5, y: 2)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(multi ? Theme.brandSoft : Theme.selStroke, lineWidth: 1))
                    .matchedGeometryEffect(id: multi ? "selection-\(group.name)" : "selection", in: namespace)
            } else if hovering {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.hover)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .transition(.opacity.combined(with: .offset(y: 4)))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The one place to filter the list: a single choice among four views.
enum DockFilter: String, CaseIterable {
    case all, attention, unmanaged, manual
}

/// Floating skill filters and install action.
struct Dock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    var showsUnmanaged = true
    let attention: Int
    @Namespace private var thumb

    private var thumbOpacity: Double { colorScheme == .dark ? 0.20 : 0.12 }

    private var filter: DockFilter {
        if model.manageFilter == .unmanaged && showsUnmanaged { return .unmanaged }
        switch model.listFilter {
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

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(options, id: \.self) { option in
                    segment(option)
                }
            }
            .background {
                // One thumb whose color blends from the old tint to the new one as it slides.
                if !Theme.reduceMotion {
                    Capsule().fill(tint(for: filter).opacity(thumbOpacity))
                        .matchedGeometryEffect(id: filter, in: thumb, isSource: false)
                        .allowsHitTesting(false)
                }
            }
            .animation(Theme.spring, value: filter)

            Rectangle().fill(Theme.hair).frame(width: 0.5, height: 16)
                .accessibilityHidden(true)

            Button {
                model.installSource = nil
                model.showingInstall = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.brandFill))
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
    }

    /// Screen check in a stand-in home: `-dockFrames <folder>` steps through the
    /// filters and saves the window every 1/30 s, to see the thumb's transition.
    private func recordFramesIfAsked() {
        guard ProcessInfo.processInfo.environment["TACKROOM_HOME"] != nil,
              let dir = UserDefaults.standard.string(forKey: "dockFrames") else { return }
        let steps: [DockFilter] = [.attention, .unmanaged, .manual, .all]
        var frame = 0
        func shoot() {
            guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }),
                  let view = w.contentView?.superview ?? w.contentView,
                  case let rect = NSRect(x: 240, y: view.isFlipped ? view.bounds.height - 75 : 0, width: 370, height: 75),
                  let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
            view.cacheDisplay(in: rect, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "f%04d.png", frame)))
            frame += 1
        }
        for (i, step) in steps.enumerated() {
            let start = 3.0 + Double(i) * 1.0
            DispatchQueue.main.asyncAfter(deadline: .now() + start) { withAnimation(Theme.spring) { select(step) } }
            for k in 0..<30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + start + Double(k) / 30) { shoot() }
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
        case .attention: L("包含有新版本、版本不一致、外部修改、連結失效或格式有誤的 skill。可在右側選擇「忽略」。")
        case .unmanaged: L("Tackroom 僅顯示，不會修改，也不檢查更新。納入管理後才能為各 agent 開關。")
        case .manual: L("AI 不會自動選用這些 skill，需在對話中指定名稱才會使用（Claude Code 輸入 /名稱，Codex 輸入 $名稱）。")
        }
    }

    private func segment(_ option: DockFilter) -> some View {
        let selected = filter == option
        let label = label(for: option)
        // The dark brand tint needs lighter text to reach 4.5:1 on the thumb.
        let selectedInk = option == .all && colorScheme == .dark ? Color(nsColor: Theme.nsColor(0xF09169))
            : option == .unmanaged ? Theme.ink : tint(for: option)
        return Button {
            withAnimation(Theme.spring) { select(option) }
        } label: {
            HStack(spacing: 4) {
                Text(label).lineLimit(1).minimumScaleFactor(0.82)
                if option == .attention, attention > 0 {
                    Text(attention.formatted())
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.amber)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 4)
                            shape.fill(Theme.card).overlay(shape.fill(Theme.attentionWash))
                        }
                        .fixedSize()
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(selected ? selectedInk : Theme.ink2)
            .contentTransition(.interpolate)
            .padding(.horizontal, 12)
            .frame(minWidth: 54)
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
        .matchedGeometryEffect(id: option, in: thumb)
        .controlHint(hint(for: option), id: "dock." + option.rawValue, wash: false)
        .accessibilityLabel(option == .attention && attention > 0 ? L("需留意 \(attention)") : label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Theme.reduceMotion ? 0.94 : 1)
            .opacity(configuration.isPressed && Theme.reduceMotion ? 0.95 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Search box: soft fill, brand ring when focused, ⌘F.
struct SearchField: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    /// Another page's search text; the skill search when nil.
    var text: Binding<String>? = nil
    var prompt: String? = nil

    var body: some View {
        @Bindable var model = model
        let binding = text ?? $model.searchText
        HStack(spacing: 7) {
            PathIcon(d: "M7 2.5a4.5 4.5 0 1 0 .01 0M10.5 10.5l3 3", box: 16, size: 13, lineWidth: 1.7)
                .foregroundStyle(Theme.ink3)
            TextField("", text: binding, prompt: Text(prompt ?? L("搜尋名稱、說明、標籤或內文")).foregroundStyle(Theme.ink3))
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand { binding.wrappedValue = ""; focused = false }
            Text("⌘F")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.ink3)
                .padding(.horizontal, 4)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hair, lineWidth: 0.5))
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.brandSoft, lineWidth: focused ? 3 : 0))
        .animation(.easeOut(duration: 0.15), value: focused)
        .background { Button("") { focused = true }.keyboardShortcut("f").hidden() }
    }
}

/// Lets the user point a project at its folder again.
struct ReconnectButton: View {
    @Environment(AppModel.self) private var model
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
}
