import SwiftUI
import TackroomKit

enum SkillFollowUp: Equatable {
    case adopt(String, then: ToggleChange?)
    case toggle(ToggleChange)
}

enum SkillManagement: Equatable {
    case managed
    case project(ProjectSkillFolder)
    case adopt
    case chooseVersion
    case unavailable(String)
}

extension AppModel {
    /// 只納管詳情頁正在顯示的原件，避免誤選另一個專案的同名技能。
    func projectFolder(for group: SkillGroup) -> ProjectSkillFolder? {
        guard group.hasProjectCopy, let path = shownCopy(of: group)?.entryPath,
              let placement = group.placements.first(where: { $0.scope == .project && $0.copy.entryPath == path }),
              let id = placement.projectID, let project = project(id),
              let folder = ProjectSkillFolder(project: project, placement: placement),
              adapters.contains(where: { $0.projectWriteDir == placement.root.path }) else { return nil }
        return folder
    }

    func management(of group: SkillGroup, in item: SidebarItem) -> SkillManagement {
        if group.managementEntry != nil { return .managed }
        if let folder = projectFolder(for: group) { return .project(folder) }
        if let reason = adoptBlock(group, in: item) { return .unavailable(reason) }
        if let pair = group.differingPair,
           [pair.left, pair.right].allSatisfy({ side in
               group.placements.contains { $0.scope == .global && $0.copy.entryPath == side.copy.entryPath }
           }) { return .chooseVersion }
        return .adopt
    }

    func proposeAdoption(_ group: SkillGroup, then change: ToggleChange? = nil) {
        propose(toggle: change, next: change.map(SkillFollowUp.toggle)) { $0.planAdopt(group) }
    }

    func refreshForSkillAction(_ interaction: UInt64) async -> Bool {
        await refresh()
        while isScanning && interaction == skillActionStamp {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return interaction == skillActionStamp && !Task.isCancelled
    }

    func retryAdoption(_ plan: Plan) {
        guard proposal == plan, let path = plan.adoptionAccessPath, case .adopt(let name, _, _) = plan.op else { return }
        let next = skillFollowUp, request = UUID()
        cancelProposal(plan)
        previewID = request
        let interaction = skillActionStamp
        Task {
            let current = await refreshForSkillAction(interaction)
            guard previewID == request else { return }
            previewID = nil
            guard current, !isWriting, proposal == nil, !showingInstall else { return }
            guard let group = singleGroup(named: name, in: .global) else {
                fail(L("副本已變更，請重新檢視。") + " " + Paths.abbreviate(path))
                return
            }
            propose(next: next) { $0.planAdopt(group) }
        }
    }

    func continueSkillAction(_ next: SkillFollowUp) {
        guard proposal == nil, previewID == nil, !isWriting, updateBatch == nil, !showingInstall else { return }
        switch next {
        case .adopt(let name, let change):
            guard let group = singleGroup(named: name, in: .global) else { return }
            guard management(of: group, in: .global) == .adopt else {
                showToast(L("請再確認剩餘副本，然後納入管理。"), plain: true, on: .skill(name), kind: .note)
                return
            }
            proposeAdoption(group, then: change)
        case .toggle(let change):
            guard let entry = lock.skills[change.name] else { return }
            guard entry.harnesses.contains(change.harness) != change.on else {
                if !change.on, let placement = globalResults.first(where: { $0.adapter.id == change.harness })?
                    .placements.first(where: { $0.copy.name == change.name && $0.state.isActive }) {
                    showToast(L("仍可從 \(Paths.abbreviate(placement.copy.entryPath)) 讀取。"), plain: true, on: .skill(change.name), kind: .note)
                }
                return
            }
            toggle(change.name, harness: change.harness, on: change.on, in: .global)
        }
    }

    func choosePermissions(_ review: AdoptionReview, source: String, for plan: Plan) {
        guard proposal == plan, plan.adoptionReview == review,
              let group = singleGroup(named: review.name, in: .global) else {
            fail(L("副本已變更，請重新檢視。"))
            return
        }
        let next = skillFollowUp
        cancelProposal(plan)
        propose(next: next) { $0.planAdopt(group, reviewing: review, sourcePath: source) }
    }

    func locateTarget(for group: SkillGroup) {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.message = L("選擇含有 \(group.name) 的 SKILL.md 的資料夾。")
        picker.prompt = L("預覽修復")
        guard picker.runModal() == .OK, let target = picker.url else { return }
        propose { $0.planRepairBrokenLinks(group, targetPath: target.path) }
    }
}
