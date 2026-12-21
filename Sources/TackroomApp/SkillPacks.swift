import SwiftUI
import TackroomKit

extension LockEntry {
    func gitHubPage(folder: String?) -> URL? {
        guard let remoteURL, remoteURL.hasPrefix("https://github.com/"),
              let repo = try? GitHubSource(remoteURL),
              var page = URL(string: "https://github.com/" + repo.repository) else { return nil }
        if ref != nil || folder != nil {
            page.append(component: "tree")
            page.append(component: ref ?? "HEAD")
            for part in folder?.split(separator: "/") ?? [] {
                guard part != ".", part != ".." else { return nil }
                page.append(component: String(part))
            }
        }
        return page
    }
}

struct PackRow: Identifiable, Equatable {
    let id: String
    let title: String
    let members: [SkillGroup]
    let managed: SkillPack?
    let plugin: SkillPlugin?
}

extension AppModel {
    func reviewPack(_ pack: SkillPack) {
        updateRequest = nil
        requestedPackID = pack.id
        selection = .updates
        checkUpdates()
    }

    func packTitle(for group: SkillGroup) -> String? {
        if let plugin = group.plugin { return pluginAliases.note(of: plugin.id)?.text ?? plugin.name }
        guard group.managementEntry != nil, group.projectOwner == nil else { return nil }
        return packs[group.name]?.title
    }

    func packID(for group: SkillGroup) -> String? {
        if let plugin = group.plugin { return plugin.id }
        guard !group.isHarnessOwned, group.projectOwner == nil else { return nil }
        if group.managementEntry != nil { return packs[group.name]?.id }
        guard !group.hasProjectCopy else { return nil }
        if let key = family(of: group) { return "suggested:" + key }
        if let source = provenance(of: group)?.url, let key = SkillFamily.key(source: source.absoluteString) {
            return "suggested:" + key
        }
        return nil
    }

    func switchPack(_ pack: SkillPack, agent: String, project: Project?, on: Bool) {
        propose { $0.planPackToggle(pack, harness: agent, on: on, project: project) }
    }
}

extension AppModel {
    func selectPack(_ id: String) {
        recordInteraction()
        endSpotlight(immediately: true)
        if welcomeShown { closeWelcome() }
        if previewedSkill != nil { previewedSkill = nil }
        picks.now = Picks.Now(pack: id)
    }

    func packRow(id: String, members: [SkillGroup]) -> PackRow? {
        guard let group = members.first,
              members.count > 1 || group.plugin != nil || packs[group.name] != nil else { return nil }
        let title = packTitle(for: group) ?? id.split(separator: ":").last.map(String.init) ?? id
        return PackRow(id: id, title: title, members: members,
                       managed: group.plugin == nil ? packs[group.name] : nil, plugin: group.plugin)
    }

    func selectedPack(in page: SidebarItem, from visible: [SkillGroup]? = nil) -> PackRow? {
        guard let id = selectedPackID, listFilter == .all else { return nil }
        return packRow(id: id, members: (visible ?? visibleGroups(in: page)).filter { packID(for: $0) == id })
    }

    func bindUpstream(_ pack: SkillPack) {
        installSource = nil
        bindingPack = pack
        showingInstall = true
    }

    func renamePack(_ row: PackRow, to title: String) {
        if let pack = row.managed {
            propose { $0.planPackSettings(pack, alias: title) }
        } else if let plugin = row.plugin {
            do {
                // The title swapping in place confirms it.
                try withAnimation(Theme.ease) { try pluginAliases.set(title, for: plugin.id) }
            } catch { fail(error.localizedDescription) }
        } else {
            let groups = row.members
            propose { $0.planLocalPack(groups, alias: title) }
        }
    }
}

extension PackRow {
    var icon: String { plugin == nil ? "shippingbox" : "puzzlepiece.extension" }
    var editLabel: String { plugin == nil && managed == nil ? L("合併為技能包…") : L("修改別名…") }

    @MainActor func subtitle(_ model: AppModel, page: SidebarItem) -> String {
        if let plugin {
            return [model.adapter(plugin.harnessID)?.name, plugin.marketplace, plugin.version]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if let pack = managed {
            let scope: String
            if case .project(let id) = page { scope = model.project(id)?.name ?? L("專案") }
            else { scope = L("全域") }
            return scope + " · " + (pack.id.hasPrefix("local:") ? L("本機技能包") : pack.settings.policy.label)
        }
        return L("同一來源，可合併為技能包")
    }
}

/// The header and inspector both act on the complete subscription, including
/// members that don't match the current search.
struct PackScope {
    struct Agent: Identifiable {
        let adapter: HarnessAdapter
        let enabled: Int
        let total: Int
        let viaShared: Int
        let unclaimed: [SkillCopy]
        var id: String { adapter.id }
        var count: String { "\(enabled)/\(total)" }
    }

    let project: Project?
    let agents: [Agent]

    @MainActor init(_ pack: SkillPack, page: SidebarItem, model: AppModel) {
        let target: Project?
        if case .project(let id) = page { target = model.project(id) }
        else { target = nil }
        project = target
        guard !page.isProject || target != nil else { agents = []; return }
        let entries = pack.members.compactMap { model.lock.skills[$0] }.filter { $0.removedUpstreamAt == nil }
        let targets = model.installedAdapters + (target == nil ? [model.sharedTarget].compactMap { $0 } : [])
        agents = targets.compactMap { adapter in
            guard target != nil ? adapter.projectWriteDir != nil : adapter.writeDir != nil else { return nil }
            let enabled = entries.filter { entry in
                if let target {
                    return entry.projectDeployments?.contains { $0.harness == adapter.id && $0.projectID == target.id } == true
                }
                return entry.harnesses.contains(adapter.id)
            }.count
            let via = target == nil ? model.sharedLoads[adapter.id]?.intersection(pack.members).count ?? 0 : 0
            let unclaimed = adapter.id == SharedSkills.id ? model.unclaimedSharedCopies(pack.members) : []
            return Agent(adapter: adapter, enabled: enabled, total: entries.count, viaShared: via, unclaimed: unclaimed)
        }
    }
}

private struct PackNameDialog: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let row: PackRow
    @Binding var editing: Bool
    @State private var draft = ""

    func body(content: Content) -> some View {
        content
            .whenChanged(of: editing) { if editing { draft = row.title } }
            .alert(L("技能包名稱"), isPresented: $editing) {
                TextField(L("顯示名稱"), text: $draft)
                Button(L("取消"), role: .cancel) {}
                Button(L("確認")) { model.renamePack(row, to: draft) }
                    .disabled(row.managed == nil && row.plugin == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
    }
}

/// Where a list item sits in an opened pack: the header and its members share
/// one quiet panel, drawn a piece per item so a long pack stays lazy.
enum PackPart: Equatable {
    /// The header of a closed pack.
    case closed
    /// The header of an open one.
    case head
    /// A member: its place in the pack, and whether the panel ends with it.
    case member(index: Int, count: Int)
}

struct PackPanel: ViewModifier {
    let part: PackPart?
    /// Half the list's gap between items, so the pieces meet.
    private static let join: CGFloat = 2
    /// How far the panel reaches past the rows; a highlighted row stays inside it.
    private static let rim: CGFloat = 4
    static let radius: CGFloat = 16

    private var starts: Bool { part == .closed || part == .head }
    private var ends: Bool {
        switch part {
        case .closed: true
        case .member(let i, let n): i == n - 1
        default: false
        }
    }
    private var isMember: Bool { if case .member = part { true } else { false } }

    func body(content: Content) -> some View {
        let top = starts ? Self.radius : 0, bottom = ends ? Self.radius : 0
        content
            .padding(.leading, isMember ? 10 : 0)
            .background {
                if part != nil {
                    UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                           bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
                        .fill(Theme.packPanel)
                        .padding(.horizontal, -Self.rim)
                        .padding(.top, starts ? -Self.rim : -Self.join)
                        .padding(.bottom, ends ? -Self.rim : -Self.join)
                }
            }
            .padding(.top, part != nil && starts ? Self.rim + 2 : 0)
            .padding(.bottom, part != nil && ends ? Self.rim + 2 : 0)
    }
}

extension Motion {
    /// A pack opening, then closing in about half the time.
    static func packToggle(opening: Bool) -> Animation {
        if Theme.reduceMotion { return .easeInOut(duration: 0.15) }
        return opening ? .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.24) : .easeOut(duration: 0.13)
    }

    /// A member arriving just under the one before it, all within 0.3 s. A big
    /// pack arrives as one.
    static func packMember(index: Int, count: Int) -> AnyTransition {
        guard !Theme.reduceMotion else { return .opacity }
        let delay = (count > 12 ? 0 : Double(min(index, 5)) * 0.012)
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -3)).animation(.easeOut(duration: 0.2).delay(delay)),
            removal: .opacity.animation(.easeOut(duration: 0.08)))
    }
}

/// A pack in the list. Closed, it looks like a small pile and says what is
/// inside: the agents that use it, how many skills, and how many need a look.
/// A click shows the pack; the arrow (or a click on the pack already shown)
/// opens and closes it.
struct PackHeader: View {
    @Environment(\.compactSkillList) private var compact
    @EnvironmentObject private var model: AppModel
    let row: PackRow
    let page: SidebarItem
    let expanded: Bool
    let selected: Bool
    let namespace: Namespace.ID
    let toggle: () -> Void
    @State private var editing = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button { if selected { toggle() } else { model.selectPack(row.id) } } label: {
                HStack(spacing: 12) {
                    PackPile(icon: row.icon, open: expanded)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).font(Typeface.heading).tracking(-0.07).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        Text(row.subtitle(model, page: page)).font(Typeface.aux).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .frame(height: 60).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])

            Menu { options } label: { Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(Theme.ink2) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .frame(width: 24, height: 40)
                // There when the pointer is; a right-click gives the same menu.
                .opacity(hovering || selected ? 1 : 0)
                .disabled(model.isWriting).accessibilityLabel(L("技能包選項"))

            Button(action: toggle) {
                HStack(spacing: 8) {
                    if !expanded {
                        HStack(spacing: 10) {
                            attention
                            // A narrow list keeps the room for the name.
                            if !compact { agents }
                        }
                        .padding(.trailing, 2)
                        .transition(.opacity)
                    }
                    Text("\(row.members.count)").font(Typeface.data(11)).foregroundStyle(Theme.ink3)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink2)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 12, height: 12)
                }
                // Its numbers always show; a long name gives way instead.
                .fixedSize()
                .padding(.leading, 4).padding(.trailing, 12)
                .frame(height: 60).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? L("收合技能包") : L("展開技能包"))
        }
        .padding(.leading, 12)
        .standsStill()
        .background {
            RowSurface(selected: selected, hovering: hovering, namespace: namespace)
        }
        .onHover { hovering = $0 }
        .animation(Theme.hoverFade, value: hovering)
        .contextMenu { options }
        .modifier(PackNameDialog(row: row, editing: $editing))
        .modifier(PackPanel(part: expanded ? .head : .closed))
    }

    /// How many members need a look; which ones, and why, is in the hint.
    @ViewBuilder
    private var attention: some View {
        let open = row.members.compactMap { group in model.attentionKind(group, in: page).map { (group.name, $0.title) } }
        if !open.isEmpty {
            HStack(spacing: 4) {
                Circle().fill(Theme.amber).frame(width: 6, height: 6)
                Text("\(open.count)").font(Typeface.data(11)).foregroundStyle(Theme.amber)
            }
            .frame(height: 20)
            .hint((open.prefix(6).map { $0.0 + L("：") + $0.1 } + (open.count > 6 ? ["…"] : [])).joined(separator: "\n"), wash: false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("\(open.count) 個需留意"))
        }
    }

    /// The first three agents that use any member, overlapping.
    @ViewBuilder
    private var agents: some View {
        let used = Set(row.members.flatMap(\.activeHarnessIDs))
        let all = model.installedAdapters.filter { used.contains($0.id) }
        if !all.isEmpty {
            HStack(spacing: -5) {
                ForEach(all.prefix(3)) { agent in
                    AgentLogo(adapter: agent, size: 16, hinted: false)
                        .padding(1.5)
                        .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(Theme.win))
                }
            }
            .hint(L("使用的 agent") + L("：") + all.map(\.name).joined(separator: L("、")), wash: false)
        }
    }

    @ViewBuilder
    private var options: some View {
        if let pack = row.managed {
            let scope = PackScope(pack, page: page, model: model)
            Text(pack.id)
            ForEach(scope.agents) { agent in
                Menu(agent.adapter.name + " · " + agent.count) {
                    PackSwitchButtons(pack: pack, agent: agent, project: scope.project)
                }
            }
            Divider()
            if pack.remote != nil {
                Menu(L("更新方式")) {
                    ForEach(PackPolicy.allCases, id: \.self) { policy in
                        Button(policy.label) { model.propose { $0.planPackSettings(pack, policy: policy) } }
                    }
                }
                Button(L("檢查整包更新")) { model.reviewPack(pack) }.disabled(pack.settings.policy == .pinned)
            } else if pack.id.hasPrefix("local:") {
                Button(L("綁定上游倉庫…")) { model.bindUpstream(pack) }
            }
        }
        Button(row.editLabel) { editing = true }
        if let pack = row.managed, row.plugin == nil, !page.isProject {
            Divider()
            Button(role: .destructive) { model.proposeDelete(pack.members, in: page, pack: pack) } label: {
                Label(L("刪除整包…"), systemImage: "trash")
            }
        }
    }
}

/// Stands still while other rows are picked; `toggle` reads what is open when it runs.
extension PackHeader: Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.expanded == b.expanded && a.selected == b.selected && a.page == b.page && a.row == b.row && a.namespace == b.namespace
    }
}

/// The pack's icon on a tile the size of a skill's. Closed, two more edges show
/// behind it, like a pile; they slip in behind the tile as the pack opens.
private struct PackPile: View {
    let icon: String
    let open: Bool

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .bottom) {
            ForEach([2, 1], id: \.self) { layer in
                tile.fill(Theme.win).overlay(tile.strokeBorder(Theme.selStroke, lineWidth: 1))
                    .frame(width: 40 - CGFloat(layer) * 6, height: 34)
                    .offset(y: open && !Theme.reduceMotion ? 0 : -CGFloat(layer) * 3)
                    .opacity(open ? 0 : 1)
            }
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Theme.ink2)
                .frame(width: 40, height: 34)
                .background(tile.fill(Theme.win).overlay(tile.strokeBorder(Theme.selStroke, lineWidth: 0.8)))
        }
        .frame(width: 40, height: 40, alignment: open ? .center : .bottom)
        .accessibilityHidden(true)
    }
}

private struct PackSwitchButtons: View {
    @EnvironmentObject private var model: AppModel
    let pack: SkillPack
    let agent: PackScope.Agent
    let project: Project?

    var body: some View {
        if !agent.unclaimed.isEmpty {
            Button(L("納管現有副本…")) {
                let copies = agent.unclaimed
                model.propose { $0.planAdoptSharedCopies(copies, pack: pack) }
            }
        }
        Button(L("整包開啟")) { model.switchPack(pack, agent: agent.id, project: project, on: true) }
            .disabled(agent.enabled == agent.total || !agent.unclaimed.isEmpty)
        Button(L("整包關閉")) { model.switchPack(pack, agent: agent.id, project: project, on: false) }
            .disabled(agent.enabled == 0)
    }
}

struct PackDetail: View {
    @EnvironmentObject private var model: AppModel
    let row: PackRow
    let page: SidebarItem
    @State private var editing = false
    @State private var memberSearch = ""

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                heading
                if let pack = row.managed {
                    settings(pack).disabled(model.isWriting || model.proposal != nil)
                } else if row.plugin != nil {
                    Label(L("唯讀"), systemImage: "lock").font(Typeface.aux).foregroundStyle(Theme.ink2)
                        .hint(L("外掛管理原件。選擇成員後可建立獨立副本，再自行修改。"))
                } else {
                    PillButton(title: row.editLabel, primary: true) { editing = true }
                }
                members
            }
            .padding(.horizontal, 28).padding(.top, 42).padding(.bottom, 88)
            .frame(maxWidth: 660, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .modifier(PackNameDialog(row: row, editing: $editing))
    }

    private var heading: some View {
        HStack(spacing: 13) {
            WorkLabel(.place(model.progress, WorkPlace.pack(row.managed?.id ?? row.id))) {
                Image(systemName: row.icon).font(.system(size: 24))
            }
                .foregroundStyle(Theme.ink2).frame(width: 48, height: 48)
                .background(Theme.soft, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(Typeface.name(24)).lineLimit(2).textSelection(.enabled)
                Text(row.subtitle(model, page: page)).font(.system(size: 12)).foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 4)
            if row.plugin != nil || row.managed != nil {
                Button { editing = true } label: { Image(systemName: "pencil").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).controlHint(row.editLabel).accessibilityLabel(row.editLabel)
                    .waitsWhile(model.isWriting) { model.waitReason }
            }
            if let pack = row.managed, row.plugin == nil, !page.isProject {
                PaneToolbarButton(systemImage: "trash", help: L("刪除整包…")) {
                    model.proposeDelete(pack.members, in: page, pack: pack)
                }
                .waitsWhile(model.isWriting) { model.waitReason }
            }
        }
    }

    @ViewBuilder private func settings(_ pack: SkillPack) -> some View {
        let scope = PackScope(pack, page: page, model: model)
        VStack(alignment: .leading, spacing: 9) {
            Text(L("整包設定")).font(Typeface.heading)
                .hint(row.members.count < pack.members.count ? L("整包設定會套用至全部成員，包含目前未顯示的技能。") : nil)
            if scope.agents.isEmpty {
                Text(L("此範圍沒有可用的 agent。")).font(Typeface.aux).foregroundStyle(Theme.ink2)
            } else {
                AgentStrip(subject: pack.id, marks: scope.agents.map(mark), busy: model.isWriting || model.proposal != nil,
                           menu: { mark in
                               AnyView(scope.agents.first { $0.id == mark.id }.map {
                                   PackSwitchButtons(pack: pack, agent: $0, project: scope.project)
                               })
                           }) { mark in
                    scope.agents.first { $0.id == mark.id }.flatMap { tap(pack, $0, project: scope.project) }
                }
            }
            if let remote = pack.remote {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(L("更新方式"))
                        PolicyMenu(policy: pack.settings.policy) { policy in
                            model.propose { $0.planPackSettings(pack, policy: policy) }
                        }
                        Spacer()
                        PillButton(title: L("檢查整包更新")) { model.reviewPack(pack) }
                            .disabled(pack.settings.policy == .pinned || model.isCheckingUpdates)
                    }.padding(.top, 12)
                    if let skipped = pack.settings.skippedMembers, !skipped.isEmpty {
                        Menu(L("重新檢查已略過的成員")) {
                            ForEach(skipped.keys.sorted(), id: \.self) { name in
                                Button(name) { model.propose { $0.planPackSettings(pack, reconsider: name) } }
                            }
                        }.fixedSize().padding(.top, 8)
                    }
                    Group {
                        if let name = pack.members.first,
                           let page = model.lock.skills[name]?.gitHubPage(folder: pack.settings.sourceFolder) {
                            Link(destination: page) {
                                Label(page.absoluteString, systemImage: "arrow.up.right.square")
                            }.controlHint(page.absoluteString, wash: false)
                        } else {
                            Text(remote).foregroundStyle(Theme.ink2).textSelection(.enabled)
                        }
                    }.lineLimit(1).truncationMode(.middle).padding(.vertical, 10)
                }.font(.system(size: 12)).padding(.horizontal, 14).card()
            } else if pack.id.hasPrefix("local:") {
                PillButton(title: L("綁定上游倉庫…")) { model.bindUpstream(pack) }
            }
        }
    }

    /// Full colour when the whole pack is on, half-lit when part of it is (or
    /// it is read from the shared folder); the hint has the counts.
    private func mark(_ agent: PackScope.Agent) -> AgentMark {
        let all = agent.total > 0 && agent.enabled == agent.total
        let action = !agent.unclaimed.isEmpty ? L("納管現有副本…") : all ? L("點一下整包關閉") : L("點一下整包開啟")
        let hint = [agent.adapter.name + L("：") + agent.count + (agent.total == 0 ? "" : L("，") + action),
                    agent.id == SharedSkills.id ? SharedSkills.folder
                        : agent.viaShared > 0 ? L("從共用目錄載入 \(agent.viaShared) 個") : nil,
                    agent.enabled > 0 && !all ? L("按右鍵可整包關閉") : nil].compactMap { $0 }.joined(separator: "\n")
        return AgentMark(adapter: agent.adapter, isOn: all, half: !all && (agent.enabled > 0 || agent.viaShared > 0),
                         warning: !agent.unclaimed.isEmpty, fixed: agent.total == 0, hint: hint)
    }

    private func tap(_ pack: SkillPack, _ agent: PackScope.Agent, project: Project?) -> String? {
        if !agent.unclaimed.isEmpty {
            let copies = agent.unclaimed
            model.propose { $0.planAdoptSharedCopies(copies, pack: pack) }
        } else if agent.total > 0 {
            model.switchPack(pack, agent: agent.id, project: project, on: agent.enabled < agent.total)
        } else {
            return L("沒有可開關的成員")
        }
        return nil
    }

    private var members: some View {
        let visible = row.members.filter { member in
            row.members.count <= 8 || memberSearch.isEmpty || member.name.localizedCaseInsensitiveContains(memberSearch)
                || member.description.localizedCaseInsensitiveContains(memberSearch)
        }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L("技能包成員")).font(Typeface.heading)
                Text("\(row.members.count)").monospacedDigit().foregroundStyle(Theme.ink2)
            }
            if row.members.count > 8 { ReviewSearch(text: $memberSearch) }
            if visible.isEmpty { Text(L("沒有符合的項目")).foregroundStyle(Theme.ink2) }
            LazyVStack(spacing: 0) {
                ReviewPages(items: visible, limit: 8) { page in
                    PackMemberRows(members: Array(page)) { name in
                        model.recordInteraction()
                        model.selectedSkill = name
                    }
                }
            }.id(memberSearch).padding(.horizontal, 14).padding(.vertical, PackMemberRows.inset).card()
        }.whenChanged(of: row.id) {
            memberSearch = ""
        }
    }
}

/// A pack's members on its page. They answer the pointer like the rows of the
/// list: nothing at rest, a light grey under it, a deeper one while pressed.
private struct PackMemberRows: View {
    /// How far the grey stays from the card's edge, the same on every side.
    static let inset: CGFloat = 6
    let members: [SkillGroup]
    let open: (String) -> Void
    @State private var hovered = SkillRowView.mockHover

    var body: some View {
        ForEach(Array(members.enumerated()), id: \.element.name) { i, member in
            Button { open(member.name) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "doc.text").foregroundStyle(Theme.ink3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(member.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if !member.description.isEmpty {
                            Text(member.description).font(.system(size: 12)).foregroundStyle(Theme.ink2).lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11))
                        .foregroundStyle(hovered == member.name ? Theme.ink2 : Theme.ink3)
                }
                .standsStill()
                .padding(.vertical, 11)
            }
            .buttonStyle(Surface(hovering: hovered == member.name))
            .onHover { inside in
                if inside { hovered = member.name } else if hovered == member.name { hovered = nil }
            }
            .animation(Theme.hoverFade, value: hovered)
            if i < members.count - 1 {
                // The lines beside the lit row give way to it.
                Divider().opacity(hovered == member.name || hovered == members[i + 1].name ? 0 : 1)
                    .animation(Theme.hoverFade, value: hovered)
            }
        }
    }

    private struct Surface: ButtonStyle {
        let hovering: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .background {
                    shape.fill(configuration.isPressed ? Theme.rowSel : hovering ? Theme.rowHover : .clear)
                        .padding(.horizontal, PackMemberRows.inset - 14)
                }
                .contentShape(Rectangle())
                .animation(Theme.press, value: configuration.isPressed)
        }
    }
}

/// How a pack updates. Choosing only opens the preview, so the button keeps
/// saying how it is now until that is confirmed; the system's own menu button
/// stayed lit after its menu had closed.
private struct PolicyMenu: View {
    let policy: PackPolicy
    let choose: (PackPolicy) -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Menu {
            // A tick beside the present one, as in any menu of choices.
            Picker(L("更新方式"), selection: Binding(get: { policy }, set: { if $0 != policy { choose($0) } })) {
                ForEach(PackPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(policy.label).font(.system(size: 13)).foregroundStyle(Theme.ink)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink2)
            }
            .padding(.leading, 11).padding(.trailing, 9)
            .frame(height: 24)
            .background(shape.fill(Theme.sel))
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(MenuButton())
        .menuIndicator(.hidden)
        .fixedSize()
        .overlay(shape.fill(hovering ? Theme.tint : .clear).allowsHitTesting(false))
        .onContinuousHover { phase in
            if case .active = phase { hovering = true } else { hovering = false }
        }
        // While a menu is open its button isn't told that the pointer left.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in hovering = false }
        .animation(Theme.hoverFade, value: hovering)
        .accessibilityLabel(L("更新方式"))
        .accessibilityValue(policy.label)
    }
}
