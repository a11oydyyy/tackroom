import SwiftUI
import TackroomKit

/// 入口決定初選。共用目錄是獨立選項，不列入「已安裝的 agent」。
struct InstallTargets {
    let choices: [HarnessAdapter]
    let installed: Set<String>
    let initial: Set<String>
    let current: HarnessAdapter?

    init(choices: [HarnessAdapter], installedIDs: Set<String>, page: SidebarItem, inProject: Bool) {
        self.choices = choices
        var roots = Set<String>()
        let available = choices.filter { $0.id != SharedSkills.id && installedIDs.contains($0.id) }
        installed = Set(available.compactMap { adapter in
            if inProject, let root = adapter.projectWriteDir, !roots.insert(root).inserted { return nil }
            return adapter.id
        })
        let preferred: String?
        switch page {
        case .agent(let id): preferred = id
        case .shared where !inProject: preferred = SharedSkills.id
        default: preferred = nil
        }
        current = choices.first { $0.id == preferred }
        if let current { initial = [current.id] }
        else if preferred == nil && available.count == 1 { initial = installed }
        else { initial = [] }
    }

    func summary(_ selected: Set<String>) -> String {
        let ids = Set(choices.map(\.id)).intersection(selected)
        let count = ids.subtracting([SharedSkills.id]).count
        if ids.contains(SharedSkills.id) {
            return count == 0 ? L("共用目錄") : L("\(count) 個 agent 與共用目錄")
        }
        return count == 1 ? L("1 個 agent") : L("\(count) 個 agent")
    }
}

extension AppModel {
    func installTargets(inProject: Bool) -> InstallTargets {
        var choices = visibleAdapters.filter { inProject ? $0.projectWriteDir != nil : $0.writeDir != nil }
        if !inProject, let sharedTarget { choices.append(sharedTarget) }
        return InstallTargets(choices: choices, installedIDs: Set(installedAdapters.map(\.id)),
                              page: selection ?? .overview, inProject: inProject)
    }
}

struct InstallTargetPicker<Label: View>: View {
    let options: InstallTargets
    @Binding var agents: Set<String>
    @ViewBuilder let label: () -> Label

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                label()
                Spacer()
                HStack(spacing: 10) {
                    if let current = options.current, agents != [current.id] {
                        Button(L("只選 \(current.name)")) { agents = [current.id] }
                    }
                    if !options.installed.isEmpty {
                        let all = agents == options.installed
                        Button { agents = all ? [] : options.installed } label: {
                            SwapText(all ? L("取消全選") : L("選取已安裝的 agent"))
                        }
                    }
                }
                .buttonStyle(.plain).font(Typeface.aux).foregroundStyle(Theme.brand)
            }
            FlowRow(spacing: 8) {
                ForEach(options.choices) { adapter in
                    let chosen = agents.contains(adapter.id)
                    Button {
                        if chosen { agents.remove(adapter.id) } else { agents.insert(adapter.id) }
                    } label: {
                        HStack(spacing: 5) {
                            AgentLogo(adapter: adapter, size: 16)
                            Text(adapter.name).font(.system(size: 12))
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.brand).opacity(chosen ? 1 : 0).accessibilityHidden(true)
                        }
                        .padding(.leading, 6).padding(.trailing, 9).frame(height: 27)
                    }
                    .buttonStyle(CapsuleButtonStyle(selected: chosen))
                    .accessibilityLabel(adapter.name)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }
}
