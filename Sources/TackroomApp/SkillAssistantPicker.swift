import SwiftUI
import TackroomKit

/// Settings edits per-tool defaults. A review or adaptation owns a local copy
/// of the same choices until the user requests a preview.
struct SkillAssistantPicker: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: SkillAssistant
    @State private var refreshing = false
    @State private var refreshError: String?
    @State private var custom = false
    @State private var draft = ""

    private var tool: SkillAssistant.Tool { selection.tool }
    private var installed: Bool { model.installedAssistants.contains(tool) }
    private var models: [AssistantModel] { model.assistantModels[tool] ?? [] }
    private var current: AssistantModel? { models.first { $0.matches(selection.model) } }
    private var modelTitle: String { current?.title ?? (selection.model.isEmpty ? L("CLI 預設值") : selection.model) }
    private var effort: String { tool.boundEffort(selection.model) ?? selection.effort }
    private var levels: [String] {
        if let current { return current.efforts }
        if let bound = tool.boundEffort(selection.model) { return [bound] }
        return tool.efforts
    }

    var body: some View {
        HStack {
            Text(L("適配與合併工具"))
            Spacer()
            Menu {
                ForEach(SkillAssistant.Tool.allCases, id: \.self) { item in
                    let available = model.installedAssistants.contains(item)
                    Button {
                        model.refreshAssistants()
                        guard model.installedAssistants.contains(item), tool != item else { return }
                        selection = model.savedAssistant(item)
                    } label: {
                        if !available { Text(L("\(item.label)（未安裝 CLI）")) }
                        else if tool == item { Label(item.label, systemImage: "checkmark") }
                        else { Text(item.label) }
                    }
                    .disabled(!available)
                }
            } label: {
                Text(installed ? tool.label : L("\(tool.label)（未安裝 CLI）"))
                    .foregroundStyle(installed ? Color.primary : Color.secondary)
            }
            .fixedSize()
            .disabled(model.installedAssistants.isEmpty || refreshing)
        }
        .onAppear { model.refreshAssistants() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAssistants()
        }
        .task(id: installed ? tool : nil) {
            refreshError = nil
            if installed { try? await model.loadAssistantModels(tool, refresh: false) }
        }

        HStack {
            Text(L("模型"))
            Spacer()
            HStack(spacing: 6) {
                Menu {
                    Button(L("CLI 預設值")) { selection = SkillAssistant(tool: tool) }
                    ForEach(models) { item in
                        Button(item.title) { selection = item.selecting(tool, effort: effort) }
                    }
                    Divider()
                    Button(L("輸入模型 ID…")) {
                        draft = selection.model
                        custom = true
                    }
                } label: {
                    Text(modelTitle).lineLimit(1).truncationMode(.middle)
                }
                .disabled(refreshing)
                .frame(maxWidth: 260, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
                .controlHint(selection.model.isEmpty ? modelTitle : selection.model, wash: false)
                .popover(isPresented: $custom) { customModel }
                if tool != .claude {
                    Button { refresh() } label: {
                        WorkLabel(.place(model.progress, WorkPlace.assistantModels), spins: true) { phase in
                            RefreshGlyph(phase: phase).frame(width: 14, height: 14)
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L("重新取得模型清單"))
                    .controlHint(L("透過 CLI 取得模型清單，可能需要連線。"), wash: false)
                }
            }
        }
        .disabled(!installed)

        HStack {
            Text(L("思考程度"))
            Spacer()
            Menu {
                if !(current?.requiresEffort ?? (tool.boundEffort(selection.model) != nil)) {
                    Button(L("CLI 預設值")) { setEffort("") }
                }
                ForEach(levels, id: \.self) { level in
                    Button(effortLabel(level)) { setEffort(level) }
                }
            } label: {
                Text(effort.isEmpty ? L("CLI 預設值") : effortLabel(effort))
            }
            .fixedSize()
        }
        .disabled(!installed || refreshing || (levels.isEmpty && effort.isEmpty))

        if !installed {
            Text(L("找不到命令列工具。請安裝後重新掃描，或選擇其他工具。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if !model.canUse(selection) {
            Text(L("請檢查模型和思考程度。")).font(.caption).foregroundStyle(Theme.red)
        } else if let refreshError {
            Text(refreshError).font(.caption).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var customModel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("模型 ID")).font(Typeface.heading)
            TextField("model-id", text: $draft).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(L("取消")) { custom = false }
                Button(L("套用")) {
                    selection = SkillAssistant(tool: tool, model: draft, effort: tool.boundEffort(draft) ?? "")
                    custom = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!installed || !SkillAssistant.validModel(draft))
            }
        }
        .frame(width: 275).padding()
    }

    private func effortLabel(_ level: String) -> String {
        switch level {
        case "none": L("關閉（None）")
        case "minimal": L("最低（Minimal）")
        case "low": L("低（Low）")
        case "medium": L("中（Medium）")
        case "high": L("高（High）")
        case "xhigh": L("極高（XHigh）")
        case "max": L("最大（Max）")
        case "ultra": L("超高（Ultra）")
        case "persistent": L("持續（Persistent）")
        default: level
        }
    }

    private func setEffort(_ level: String) {
        selection = current?.selecting(tool, effort: level) ?? SkillAssistant(tool: tool, model: selection.model, effort: level)
    }

    private func refresh() {
        let requested = tool
        guard !refreshing else { return }
        refreshing = true
        refreshError = nil
        Task {
            defer { refreshing = false }
            do { try await model.loadAssistantModels(requested, refresh: true) }
            catch {
                model.refreshAssistants()
                if requested == tool { refreshError = error.localizedDescription }
            }
        }
    }
}
