import Foundation
import TackroomKit

extension AppModel {
    // MARK: 對話空間

    /// The opening space one agent's turned-on skills take, largest first.
    func contextBudget(for agentID: String) -> (total: Int, skills: [(name: String, characters: Int)]) {
        guard let result = globalResults.first(where: { $0.adapter.id == agentID }) else { return (0, []) }
        let all = ContextBudget.byAgent(result.placements)[agentID]
        return (all?.total ?? 0, all?.skills ?? [])
    }

    /// What one skill adds to each conversation, for each agent it is on for.
    func contextCharacters(of group: SkillGroup) -> Int? {
        // A skill that only comes with an agent or a plugin still takes room in each conversation.
        let active = group.placements.filter { ($0.state.isActive || $0.state == .runtimeCandidate) && (group.isHarnessOwned || !$0.isHarnessOwned) }
        guard !active.isEmpty else { return nil }
        return active.map { ContextBudget.characters(of: $0.copy, harnessID: $0.harnessID) }.max() ?? 0
    }

    // MARK: 30 天沒用過

    /// Works out which skills look unused, from the overview's groups (every
    /// agent that loads each one). Only names this count looked for, and only
    /// once counts are in, so nothing is called unused for want of reading.
    func recomputeUnused() {
        guard usageCompletedAt != nil, usageCounting else { unusedNames = []; return }
        let overview = groups(for: .overview, search: false)
        unusedNames = Set(overview.filter { g in
            usageCounted.contains(g.name)
                && UnusedSkills.isUnused(g, uses: usage[g.name] ?? 0, lastChanged: latestChange(of: g), readable: usageReadable)
        }.map(\.name))
    }

    /// The newest change among every copy that is on: a copy added yesterday
    /// keeps the name from looking stale because an older one is listed first.
    func latestChange(of group: SkillGroup) -> Date? {
        let files = Set(group.placements.filter { $0.state.isActive || $0.state == .runtimeCandidate }.compactMap(\.copy.skillFile))
        return files.compactMap { file -> Date? in
            if let hit = dateCache[file] { return hit }
            let date = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date
            dateCache[file] = date
            return date
        }.max()
    }

    // MARK: 標籤一鍵開關

    /// Agents Tackroom can switch skills for.
    var switchableAgents: [HarnessAdapter] { installedAdapters.filter { $0.writeDir != nil } }

    /// A tag's skills Tackroom manages globally: the ones its switches act on.
    func switchableNames(in tag: String) -> [String] {
        groups(for: .tag(tag), search: false).filter { !$0.isHarnessOwned && lock.skills[$0.name] != nil }.map(\.name)
    }

    /// How many of a tag's managed skills have this agent's switch on, out of
    /// how many: the switches themselves, as the detail's agent list shows
    /// them, not copies the agent happens to read through another folder.
    func tagState(_ tag: String, agent: String) -> (on: Int, total: Int) {
        let names = switchableNames(in: tag)
        return (names.filter { lock.skills[$0]?.harnesses.contains(agent) == true }.count, names.count)
    }

    /// Turns a whole tag on or off for one agent: one preview, one History entry.
    func switchTag(_ tag: String, agent: String, on: Bool) {
        let names = switchableNames(in: tag)
        let changes = names.map { ToggleChange(name: $0, harness: agent, on: on) }
        let label = adapter(agent)?.shortName ?? agent
        let title = on ? L("對 \(label) 開啟標籤「\(tag)」") : L("對 \(label) 關閉標籤「\(tag)」")
        propose { $0.planToggleMany(changes, title: title) }
    }

    // MARK: ⌘K

    /// Opens a skill from anywhere: the overview, with it selected and
    /// nothing in the way (a search, a filter, the welcome page).
    func open(skill name: String) {
        if welcomeShown { closeWelcome() }
        navigate(to: .overview, skill: name)
    }

    func openAttention() {
        if welcomeShown { closeWelcome() }
        navigate(to: .overview, skill: nil)
        listFilter = .attention
    }

    func navigate(to page: SidebarItem, skill: String?) {
        recordInteraction()
        endSpotlight(immediately: true)
        selection = page
        searchText = ""
        listFilter = .all
        manageFilter = .all
        pickOnly(skill)
        reveal = skill.map { SkillReveal(page: page, name: $0) }
    }

    /// 只在使用者清除搜尋時找回原列，換頁及批次選取仍走各自的定位流程。
    func clearSkillSearch(in page: SidebarItem) {
        guard !searchText.isEmpty, (selection ?? .overview) == page else { return }
        searchText = ""
        guard !isMultiSelecting, selectedDoc == nil, selectedPackID == nil, let name = selectedSkill else { return }
        reveal = SkillReveal(page: page, name: name)
    }

    /// 搜尋欄按 Return 時保留篩選，之後可直接用方向鍵瀏覽。
    func focusResult(in page: SidebarItem, selected: String?, order: [String]) -> Bool {
        guard (selection ?? .overview) == page, !paletteShown, paletteAvailable,
              let name = selected.flatMap({ order.contains($0) ? $0 : nil }) ?? order.first else { return false }
        recordInteraction()
        endSpotlight(immediately: true)
        if welcomeShown { closeWelcome() }
        pickOnly(name)
        reveal = SkillReveal(page: page, name: name)
        return true
    }
}

struct SkillReveal: Equatable {
    let id = UUID()
    let page: SidebarItem
    let name: String
}
