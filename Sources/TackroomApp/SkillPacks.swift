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

struct PackRow: Identifiable {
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
        selectedSkills = []
        selectedDoc = nil
        selectedSkill = nil
        previewedSkill = nil
        selectedPackID = id
    }

    func packRow(id: String, members: [SkillGroup]) -> PackRow? {
        guard let group = members.first,
              members.count > 1 || group.plugin != nil || packs[group.name] != nil else { return nil }
        let title = packTitle(for: group) ?? id.split(separator: ":").last.map(String.init) ?? id
        return PackRow(id: id, title: title, members: members,
                       managed: group.plugin == nil ? packs[group.name] : nil, plugin: group.plugin)
    }

    func selectedPack(in page: SidebarItem) -> PackRow? {
        guard let id = selectedPackID, listFilter == .all else { return nil }
        return packRow(id: id, members: visibleGroups(in: page).filter { packID(for: $0) == id })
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
                try pluginAliases.set(title, for: plugin.id)
                progress.saved()
            } catch { errorMessage = error.localizedDescription }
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

struct PackHeader: View {
    @EnvironmentObject private var model: AppModel
    let row: PackRow
    let page: SidebarItem
    let expanded: Bool
    let toggle: () -> Void
    @State private var editing = false

    var body: some View {
        let selected = model.selectedPackID == row.id
        HStack(spacing: 6) {
            Button(action: toggle) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? L("收合技能包") : L("展開技能包"))
            Button { model.selectPack(row.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: row.icon).foregroundStyle(Theme.brand)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(row.subtitle(model, page: page)).font(.system(size: 11)).foregroundStyle(Theme.ink2).lineLimit(1)
                    }
                    Spacer()
                    Text("\(row.members.count)").monospacedDigit().foregroundStyle(Theme.ink3)
                }.frame(height: 52).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            Menu {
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
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(model.isWriting).accessibilityLabel(L("技能包選項"))
        }
        .padding(.leading, 7).padding(.trailing, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(selected ? Theme.card : Theme.soft))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Theme.selStroke : .clear))
        .modifier(PackNameDialog(row: row, editing: $editing))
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
                    Label(L("外掛管理原件。選擇成員後可建立獨立副本，再自行修改。"), systemImage: "lock")
                        .font(.system(size: 12)).foregroundStyle(Theme.ink2)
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
            Image(systemName: row.icon).font(.system(size: 24, weight: .medium))
                .foregroundStyle(Theme.brand).frame(width: 48, height: 48)
                .background(Theme.brand.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(.system(size: 22, weight: .bold)).lineLimit(2).textSelection(.enabled)
                Text(row.subtitle(model, page: page)).font(.system(size: 12)).foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 4)
            if row.plugin != nil || row.managed != nil {
                Button { editing = true } label: { Image(systemName: "pencil").frame(width: 28, height: 28) }
                    .buttonStyle(.plain).help(row.editLabel).accessibilityLabel(row.editLabel)
                    .disabled(model.isWriting)
            }
        }
    }

    @ViewBuilder private func settings(_ pack: SkillPack) -> some View {
        let scope = PackScope(pack, page: page, model: model)
        VStack(alignment: .leading, spacing: 9) {
            Text(L("整包設定")).font(.system(size: 14, weight: .semibold))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(scope.agents) { agent in
                    HStack(spacing: 9) {
                        AgentLogo(adapter: agent.adapter, size: 19)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(agent.adapter.name).lineLimit(1)
                                Text(agent.count).monospacedDigit().foregroundStyle(Theme.ink2)
                            }
                            if agent.id == SharedSkills.id {
                                Text(SharedSkills.folder).font(.caption).foregroundStyle(Theme.ink2)
                            } else if agent.viaShared > 0 {
                                Text(L("從共用目錄載入 \(agent.viaShared) 個")).font(.caption).foregroundStyle(Theme.ink2)
                            }
                        }
                        Spacer(minLength: 4)
                        if !agent.unclaimed.isEmpty {
                            Button(L("納管現有副本…")) {
                                let copies = agent.unclaimed
                                model.propose { $0.planAdoptSharedCopies(copies, pack: pack) }
                            }.controlSize(.small)
                            if agent.enabled > 0 {
                                Button(L("整包關閉")) { model.switchPack(pack, agent: agent.id, project: nil, on: false) }
                                    .controlSize(.small)
                            }
                        } else if agent.enabled > 0 && agent.enabled < agent.total {
                            PackSwitchButtons(pack: pack, agent: agent, project: scope.project).controlSize(.small)
                        } else {
                            Toggle(agent.adapter.name, isOn: Binding(get: { agent.enabled > 0 }, set: { on in
                                model.switchPack(pack, agent: agent.id, project: scope.project, on: on)
                            }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.brand)
                            .disabled(agent.total == 0)
                            .help(agent.enabled == 0 ? L("整包開啟") : L("整包關閉"))
                        }
                    }
                    .padding(.vertical, 10)
                    Divider()
                }
                if scope.agents.isEmpty { Text(L("此範圍沒有可用的 agent。")).padding(.vertical, 12) }
                if let remote = pack.remote {
                    HStack {
                        Picker(L("更新方式"), selection: Binding(get: { pack.settings.policy }, set: { policy in
                            if policy != pack.settings.policy { model.propose { $0.planPackSettings(pack, policy: policy) } }
                        })) { ForEach(PackPolicy.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .fixedSize()
                        Spacer()
                        Button(L("檢查整包更新")) { model.reviewPack(pack) }
                            .disabled(pack.settings.policy == .pinned || model.isCheckingUpdates)
                    }.padding(.top, 12)
                    Group {
                        if let name = pack.members.first,
                           let page = model.lock.skills[name]?.gitHubPage(folder: pack.settings.sourceFolder) {
                            Link(destination: page) {
                                Label(page.absoluteString, systemImage: "arrow.up.right.square")
                            }.help(page.absoluteString)
                        } else {
                            Text(remote).foregroundStyle(Theme.ink2).textSelection(.enabled)
                        }
                    }.lineLimit(1).truncationMode(.middle).padding(.vertical, 10)
                } else if pack.id.hasPrefix("local:") {
                    Button(L("綁定上游倉庫…")) { model.bindUpstream(pack) }.padding(.vertical, 12)
                }
            }.font(.system(size: 12)).padding(.horizontal, 14).card()
            if row.members.count < pack.members.count {
                Text(L("整包設定會套用至全部成員，包含目前未顯示的技能。"))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
            }
        }
    }

    private var members: some View {
        let visible = row.members.filter { member in
            row.members.count <= 8 || memberSearch.isEmpty || member.name.localizedCaseInsensitiveContains(memberSearch)
                || member.description.localizedCaseInsensitiveContains(memberSearch)
        }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L("技能包成員")).font(.system(size: 14, weight: .semibold))
                Text("\(row.members.count)").monospacedDigit().foregroundStyle(Theme.ink2)
            }
            if row.members.count > 8 { ReviewSearch(text: $memberSearch) }
            if visible.isEmpty { Text(L("沒有符合的項目")).foregroundStyle(Theme.ink2) }
            LazyVStack(spacing: 0) {
                ReviewPages(items: visible, limit: 8) { page in
                    ForEach(page, id: \.name) { member in
                        Button {
                            model.recordInteraction()
                            model.selectedSkill = member.name
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "doc.text").foregroundStyle(Theme.ink3)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(member.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    if !member.description.isEmpty {
                                        Text(member.description).font(.system(size: 12)).foregroundStyle(Theme.ink2).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                            }.padding(.vertical, 11).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if member.name != page.last?.name { Divider() }
                    }
                }
            }.id(memberSearch).padding(.horizontal, 14).padding(.vertical, 8).card()
        }.whenChanged(of: row.id) {
            memberSearch = ""
        }
    }
}
