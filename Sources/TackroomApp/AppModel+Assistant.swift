import Foundation
import TackroomKit

extension AppModel {
    func refreshAssistants() {
        let installed = Set(SkillAssistant.Tool.allCases.filter { $0.executable(in: home) != nil })
        if installed != installedAssistants {
            installedAssistants = installed
            assistantModels = assistantModels.filter { installed.contains($0.key) }
            if installed.contains(.codex), assistant.tool == .codex, !assistant.model.isEmpty, assistantModels[.codex] == nil {
                assistantModels[.codex] = Paths.$scopedHome.withValue(home) { SkillAssistant.Tool.codex.localModels() }
            }
        }
    }

    func savedAssistant(_ tool: SkillAssistant.Tool) -> SkillAssistant {
        SkillAssistant(tool: tool, model: defaults?.string(forKey: "assistantModel." + tool.rawValue) ?? "",
                       effort: defaults?.string(forKey: "assistantEffort." + tool.rawValue) ?? "")
    }

    func canUse(_ selection: SkillAssistant) -> Bool {
        guard installedAssistants.contains(selection.tool), selection.isValid else { return false }
        if !selection.effort.isEmpty, let option = assistantModels[selection.tool]?.first(where: { $0.matches(selection.model) }) {
            return option.efforts.contains(selection.effort)
        }
        return true
    }

    func loadAssistantModels(_ tool: SkillAssistant.Tool, refresh: Bool) async throws {
        guard installedAssistants.contains(tool), refresh || assistantModels[tool] == nil else { return }
        let result = await tracked(L("正在讀取模型清單…"), priority: refresh ? .userInitiated : .utility,
                                   at: refresh ? WorkPlace.assistantModels : nil) {
            Result { try refresh ? tool.refreshModels() : tool.localModels() }
        }.value
        guard installedAssistants.contains(tool), refresh || assistantModels[tool] == nil else { return }
        assistantModels[tool] = try result.get()
    }
}
