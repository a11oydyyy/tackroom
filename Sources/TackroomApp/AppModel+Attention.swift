import Foundation
import SwiftUI
import TackroomKit

extension AppModel {
    // MARK: 「不用處理」

    /// Issues not marked 「不用處理」.
    func openIssues(_ group: SkillGroup) -> [SkillIssue] { dismissed.open(group) }

    func setDismissed(_ group: SkillGroup, _ issue: SkillIssue, _ on: Bool) {
        do { try dismissed.set(group, issue, dismissed: on) } catch { errorMessage = error.localizedDescription }
    }

    func restoreAllDismissed() {
        do { try dismissed.removeAll() } catch { errorMessage = error.localizedDescription }
    }

    /// The kinds of notice, most urgent first. The 需注意 list is grouped in this order.
    enum AttentionKind: Int, CaseIterable, Comparable {
        case riskyUpdate, brokenLink, drifted, duplicate, problem, update, versionsDiffer, unused
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        var title: String {
            switch self {
            case .riskyUpdate: return L("新版有高風險")
            case .brokenLink: return L("捷徑失效")
            case .drifted: return L("外部修改")
            case .duplicate: return L("重複載入")
            case .problem: return L("檔案有問題")
            case .update: return L("有新版本")
            case .versionsDiffer: return L("副本不同")
            case .unused: return L("30 天沒用過")
            }
        }

        /// One plain sentence: what the problem is.
        var explanation: String {
            switch self {
            case .riskyUpdate: return L("作者的新版本加入了會執行的程式或可疑指示，套用前請先看過。")
            case .brokenLink: return L("捷徑指向的資料夾不見了，agent 讀不到這個 skill。")
            case .drifted: return L("檔案在 Tackroom 之外被改過，請確認是不是你改的。")
            case .duplicate: return L("同一個 agent 載入了兩份同名 skill，AI 可能收到不一致的說明。")
            case .problem: return L("SKILL.md 的格式有誤，有些 agent 可能會略過它。")
            case .update: return L("作者有新版本，可以看過再決定要不要更新。")
            case .versionsDiffer: return L("不同 agent 用的是內容不一樣的兩份，其中一份可能比較舊。")
            case .unused: return L("開著但最近 30 天都沒用過。每個開著的 skill 都會佔用 agent 每次對話的空間，可以先關掉，隨時能再打開。")
            }
        }
    }

    func update(for group: SkillGroup, in item: SidebarItem) -> UpdateCandidate? {
        let candidates = updates.filter { $0.name == group.name }
        if case .project(let id) = item {
            if group.hasProjectCopy { return candidates.first { $0.project?.id == id } }
            return candidates.first { $0.project == nil }
        }
        let owners = Set(group.placements.compactMap { projectReceipts.owner(of: $0)?.project.id })
        return candidates.filter { candidate in
            candidate.project.map { owners.contains($0.id) } ?? (lock.skills[group.name] != nil)
        }.max { severity(of: $0) < severity(of: $1) }
    }

    /// The most urgent notice of a skill, if any.
    func attentionKind(_ group: SkillGroup, in item: SidebarItem) -> AttentionKind? {
        var kinds: [AttentionKind] = []
        if let u = update(for: group, in: item) { kinds.append(severity(of: u) == .high ? .riskyUpdate : .update) }
        for issue in openIssues(group) {
            switch issue {
            case .brokenLink: kinds.append(.brokenLink)
            case .drifted: kinds.append(.drifted)
            case .duplicate: kinds.append(.duplicate)
            case .problem: kinds.append(.problem)
            case .versionsDiffer: kinds.append(.versionsDiffer)
            case .unused: kinds.append(.unused)
            }
        }
        return kinds.min()
    }

    /// How urgent a skill's notices are, for ordering the 需注意 list.
    func urgency(_ group: SkillGroup, in item: SidebarItem) -> Int { attentionKind(group, in: item)?.rawValue ?? 99 }

    /// The one status word a row shows, most important first.
    func status(of group: SkillGroup, agent: String?, in item: SidebarItem) -> (text: String, color: Color)? {
        if let kind = attentionKind(group, in: item) {
            switch kind {
            case .riskyUpdate, .brokenLink: return (kind.title, Theme.red)
            case .update: return (kind.title, Theme.brand)
            case .unused: return (kind.title, Theme.ink3)
            default: return (kind.title, Theme.amber)
            }
        }
        if group.isOffEverywhere { return (L("全部停用"), Theme.ink3) }
        if isManualOnly(group, agent: agent) { return (L("僅限指定"), Theme.ink3) }
        return nil
    }

    /// The skill shown when nothing is picked yet: the first one in the list.
    func firstVisibleSkill(in item: SidebarItem) -> String? {
        visibleGroups(in: item).first { !$0.isHarnessOwned }?.name
    }

    func manageFilter(for item: SidebarItem) -> ManageFilter {
        if case .project = item { return .all }
        return manageFilter
    }

    func passes(_ group: SkillGroup, _ filter: ManageFilter) -> Bool {
        switch filter {
        case .all: return true
        case .managed: return group.managementEntry != nil
        case .unmanaged: return group.managementEntry == nil && !group.isHarnessOwned
        }
    }

    /// What the list column shows right now (search and filter applied).
    func visibleGroups(in item: SidebarItem) -> [SkillGroup] {
        let management = manageFilter(for: item)
        let all = groups(for: item).filter { passes($0, management) }
        let agent: String? = { if case .agent(let id) = item { return id } else { return nil } }()
        switch listFilter {
        case .all:
            // Pinned first (in pin order), then most used, then by name.
            return all.sorted { a, b in
                let pa = pins.names.firstIndex(of: a.name) ?? Int.max, pb = pins.names.firstIndex(of: b.name) ?? Int.max
                if pa != pb { return pa < pb }
                let ua = usage[a.name] ?? 0, ub = usage[b.name] ?? 0
                if ua != ub { return ua > ub }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        case .attention:
            return all.filter { !$0.isHarnessOwned && needsAttention($0, in: item) }
                .sorted { (urgency($0, in: item), $0.name.lowercased()) < (urgency($1, in: item), $1.name.lowercased()) }
        case .manual: return all.filter { !$0.isHarnessOwned && isManualOnly($0, agent: agent) }
        }
    }

    /// The skill the detail pane shows: the selected one if it is still in the
    /// list, otherwise the first one listed; nil when the list is empty.
    func shownSkill(in item: SidebarItem) -> String? {
        if let s = selectedSkill, visibleGroups(in: item).contains(where: { $0.name == s }) { return s }
        return firstVisibleSkill(in: item)
    }

    /// Things waiting for the user: updates, outside changes not set aside, agent proposals.
    var attentionCount: Int {
        let groups = groups(for: .overview, search: false)
        let driftOpen = drifted.filter { name in groups.first { $0.name == name }.map { openIssues($0).contains(.drifted) } ?? true }
        return updates.count + driftOpen.count + pendingProposals.count
    }

    /// Skills whose files differ from what Tackroom recorded, minus ones set aside.
    var openDrifted: [String] {
        let groups = groups(for: .overview, search: false)
        return drifted.filter { name in groups.first { $0.name == name }.map { openIssues($0).contains(.drifted) } ?? true }.sorted()
    }
}
