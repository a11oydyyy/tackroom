import SwiftUI
import TackroomKit

/// 「使用範圍與版本」 in a skill's 「⋯」 menu. Applies to a skill in the store,
/// including its linked project entrances.
struct VariantMenu: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let inProject: Bool
    @Binding var comparing: HarnessAdapter?

    var body: some View {
        let shared = model.lock.skills[group.name]?.variants?[SharedSkills.id] == nil ? nil : model.sharedTarget
        let agents = model.installedAdapters.filter { $0.writeDir != nil || $0.projectWriteDir != nil }
            + [shared].compactMap { $0 }
        if let entry = model.lock.skills[group.name], entry.removedUpstreamAt == nil,
           group.managementEntry != nil, group.projectOwner == nil, !group.isHarnessOwned,
           model.storedCopies[group.name]?.isFlatFile != true, !agents.isEmpty || entry.readaptations?.isEmpty == false {
            Menu {
                let versions = Set((entry.variants?.keys.sorted() ?? []).map {
                    model.operations.store.variantDir(group.name, harness: $0).path
                })
                if !inProject, let hash = model.storedCopies[group.name]?.contentHash,
                   group.placements.contains(where: {
                       $0.scope == .global && !$0.isHarnessOwned && $0.copy.contentHash == hash
                           && !versions.contains($0.copy.resolvedPath ?? "")
                           && $0.copy.resolvedPath != model.storedCopies[group.name]?.resolvedPath
                   }) {
                    Button(L("統一相同副本…")) {
                        let selected = group
                        model.propose { $0.planConsolidateCopies(selected) }
                    }
                    Divider()
                }
                ForEach(agents) { agent in
                    Menu {
                        actions(for: agent, entry: entry)
                    } label: {
                        if entry.variants?[agent.id] != nil { Label(agent.name, systemImage: "checkmark") } else { Text(agent.name) }
                    }
                }
                // A hidden or uninstalled agent must not strand an active permission.
                if let rules = entry.readaptations, !rules.isEmpty {
                    Divider()
                    Menu(L("停用自動適配")) {
                        ForEach(rules.keys.sorted(), id: \.self) { id in
                            Button(model.adapter(id)?.name ?? id) {
                                let name = group.name
                                model.propose { $0.planClearAdaptation(name, harness: id, keepingInstructions: true) }
                            }
                        }
                    }
                }
            } label: {
                Label(L("使用範圍與版本"), systemImage: "point.3.connected.trianglepath.dotted")
            }
            .disabled(model.isWriting)
        }
    }

    @ViewBuilder
    private func actions(for agent: HarnessAdapter, entry: LockEntry) -> some View {
        let name = group.name
        let independent = entry.independentBases?[agent.id] != nil
        if !inProject, agent.id != SharedSkills.id, agent.writeDir != nil {
            Button(L("僅供 \(agent.shortName) 使用…")) {
                model.propose { $0.planOnly(name, harness: agent.id) }
            }
            Divider()
        }
        if entry.variants?[agent.id] != nil {
            Button(independent ? L("打開獨立版資料夾") : L("打開適配版資料夾")) {
                NSWorkspace.shared.open(model.operations.store.variantDir(name, harness: agent.id))
            }
            Button(independent ? L("與共用版比較") : L("與通用版比較")) { comparing = agent }
            if independent && !inProject && entry.linkedPath == nil {
                Button(L("合併修改至共用版…")) {
                    model.propose { $0.planMergeIndependentVersion(name, harness: agent.id) }
                }
            }
            Button(independent ? L("恢復使用共用版…") : L("重設為通用版"), role: .destructive) {
                model.propose { $0.planResetVariant(name, harness: agent.id) }
            }
        } else {
            if !inProject, agent.id != SharedSkills.id, entry.harnesses.contains(agent.id) {
                Button(L("建立獨立版…")) {
                    model.propose { $0.planIndependentVersion(name, harness: agent.id) }
                }
            }
            Button(L("從通用版建立適配版")) {
                model.propose { $0.planVariant(name, harness: agent.id) }
            }
        }
        if !independent && agent.id != SharedSkills.id { VariantAssistantButton(name: name, agent: agent) }
    }
}

/// The comparison the menu opens, kept on the page since a menu can't hold it.
struct VariantSheet: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let name: String
    @Binding var comparing: HarnessAdapter?

    func body(content: Content) -> some View {
        content.sheet(item: $comparing) { adapter in
            if let entry = model.lock.skills[name] {
                let store = model.operations.store
                VariantComparison(base: store.location(of: name, entry: entry),
                                  variant: store.variantDir(name, harness: adapter.id).path,
                                  label: adapter.name, independent: entry.independentBases?[adapter.id] != nil)
            }
        }
    }
}

private struct VariantComparison: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let base: String
    let variant: String
    let label: String
    let independent: Bool
    @State private var changes: [FileChange]?

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(independent ? L("共用版與 \(label) 獨立版") : L("通用版與 \(label) 適配版")).font(Typeface.heading)
                Spacer()
                Button(L("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let changes {
                if changes.isEmpty {
                    Text(L("內容相同")).frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ReviewPages(items: changes, limit: 4) { page in
                                ForEach(page) { DiffCard(change: $0, left: independent ? L("共用版") : L("通用版"), right: label) }
                            }
                        }
                    }
                }
            } else {
                ProgressLine(title: L("正在比較檔案…")).frame(maxHeight: .infinity)
                    .hostsWork(model.progress, WorkPlace.compare)
            }
        }
        .padding(20)
        .frame(width: 700, height: 500)
        .task {
            let old = base, new = variant
            changes = await model.tracked(L("正在比較檔案…"), at: WorkPlace.compare) { Differ.compare(old: old, new: new) }.value
        }
    }
}
