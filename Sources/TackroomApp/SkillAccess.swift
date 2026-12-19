import Foundation
import TackroomKit

/// 以清單採用的載入結果計數。開關代表設定意圖，同一個 agent 也可能讀取多個入口。
struct SkillAccess {
    let available: Set<String>
    let indirect: Set<String>
    let candidates: Set<String>

    init(group: SkillGroup, adapters: [HarnessAdapter], inProject: Bool) {
        let available = Set(group.activeHarnessIDs).subtracting([SharedSkills.id])
        let active = group.placements.filter { $0.state.isActive }
        let candidates = available.subtracting(active.map(\.harnessID))
        let direct = active.filter { entry in
            if inProject && entry.scope == .global { return false }
            if entry.isHarnessOwned { return true }
            let folder = entry.root.path
            if entry.scope == .project,
               let deployment = group.managementEntry?.projectDeployments?.first(where: { $0.matches(entry) }) {
                return deployment.harness == entry.harnessID
            }
            let owners = adapters.filter {
                (entry.scope == .global ? ($0.writeDir ?? $0.ownDir) : $0.projectWriteDir) == folder
            }
            if !owners.isEmpty { return owners.contains { $0.id == entry.harnessID } }
            return folder != SharedSkills.folder && folder != ".agents/skills"
        }
        self.available = available
        self.candidates = candidates
        self.indirect = available.subtracting(candidates).subtracting(direct.map(\.harnessID))
    }

    /// 讀給 VoiceOver：圖示列沒有文字。
    var headline: String {
        if available.count == 1 { return L("1 個 agent 可用") }
        return L("\(available.count) 個 agent 可用")
    }

}

extension AppModel {
    /// 兩個捷徑即使指向同一份檔案，也有各自的讀取者。外掛可與個人技能同名但分列。
    func readers(of entry: Placement, in item: SidebarItem) -> [String] {
        let placements = detailGroup(named: entry.copy.name, in: item)?.placements ?? [entry]
        let ids = Set(placements.filter {
            $0.copy.entryPath == entry.copy.entryPath && $0.state.isActive
        }.map(\.harnessID))
        return visibleAdapters.filter { ids.contains($0.id) }.map(\.name)
    }
}
