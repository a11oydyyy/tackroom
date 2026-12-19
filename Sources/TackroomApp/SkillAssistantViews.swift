import SwiftUI
import TackroomKit

struct SkillAssistantSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SkillAssistantPicker(selection: $model.assistant)
        Toggle(L("合併衝突時交由所選 CLI 處理 SKILL.md"), isOn: $model.assistMerge)
            .disabled(!model.assistMerge && !model.canUse(model.assistant))
            .controlHint(L("工具會收到基準、本機與上游文件。無法合併時交由你檢視。"))
    }
}

struct MergeAssistantControl: View {
    @EnvironmentObject private var model: AppModel
    let previous: SkillAssistant?
    let submit: (SkillAssistant) -> Void
    @State private var shown = false
    @State private var selection = SkillAssistant.codex

    var body: some View {
        Button(L("使用 Agent 輔助合併…")) {
            selection = previous ?? model.assistant
            shown = true
        }
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L("僅套用於這次合併")).font(Typeface.heading)
                SkillAssistantPicker(selection: $selection)
                Text(L("所選工具會收到有衝突的 SKILL.md 基準、本機與上游版本，包含適配版。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(L("取消")) { shown = false }
                    Button(L("產生合併預覽")) {
                        shown = false
                        submit(selection)
                    }
                    .disabled(!model.canUse(selection))
                }
            }
            .padding(16).frame(width: 390)
        }
    }
}

struct AdaptationRequest: Identifiable {
    let id = UUID()
    let name: String
    let agent: HarnessAdapter
}

struct VariantAssistantButton: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let agent: HarnessAdapter

    var body: some View {
        Button(L("使用 CLI 適配…")) { model.adaptation = AdaptationRequest(name: name, agent: agent) }
    }
}

struct AdaptationSheet: View {
    @EnvironmentObject private var model: AppModel
    let request: AdaptationRequest
    @State private var selection = SkillAssistant.codex
    @State private var instructions = ""
    @State private var automatically = false
    @State private var canClear = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.name + " · " + request.agent.name).font(Typeface.heading)
            SkillAssistantPicker(selection: $selection).disabled(working)
            Text(L("將 SKILL.md 與適配說明交給 \(selection.label)，檢視差異後再套用。"))
                .font(Typeface.body).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("適配說明")).font(.subheadline.weight(.semibold))
                TextEditor(text: $instructions)
                    .font(.body).scrollContentBackground(.hidden).padding(6)
                    .frame(height: 108).disabled(working)
                    .background(.background, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(.quaternary))
            }
            Toggle(L("上游更新後自動重新適配"), isOn: $automatically)
                .disabled(working)
            if let problem { Text(problem).foregroundStyle(Theme.red) }
            HStack {
                if canClear && !working {
                    Button(L("停用並清除說明")) {
                        let name = request.name, id = request.agent.id
                        model.adaptation = nil
                        model.propose { $0.planClearAdaptation(name, harness: id) }
                    }
                }
                Spacer()
                Button(L("取消")) { model.adaptation = nil }.keyboardShortcut(.cancelAction)
                Button { generate() } label: { WorkLabel(.place(model.progress, WorkPlace.adaptation)) { Text(L("產生適配版")) } }
                    .disabled(!model.canUse(selection) || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .marksWork(.place(model.progress, WorkPlace.adaptation))
            }
        }
        .padding(24).frame(width: 460)
        .onAppear {
            let id = request.agent.id
            let entry = model.lock.skills[request.name]
            do { instructions = try model.operations.store.adaptationInstructions(request.name, harness: id) ?? "" }
            catch { problem = error.localizedDescription }
            let approved = entry?.approvedAssistant(request.name, harness: id, instructions: instructions)
            selection = approved ?? model.assistant
            automatically = approved != nil
            let hasRule = entry?.readaptations?[id] != nil
            if hasRule && approved == nil {
                problem = L("無法讀取先前的授權，請重新確認工具、模型和思考程度。")
            }
            canClear = hasRule || !instructions.isEmpty
        }
    }

    private func generate() {
        let ops = model.operations, agent = selection, name = request.name
        let id = request.agent.id, prompt = instructions, repeatOnUpdate = automatically
        guard !working else { return }
        problem = nil
        working = true
        Task {
            let result = await model.tracked(L("正在產生適配版…"), at: WorkPlace.adaptation) {
                Result {
                    try ops.planAdapt(name, harness: id, instructions: prompt, assistant: agent,
                                      automatically: repeatOnUpdate).made(with: ops)
                }
            }.value
            working = false
            model.progress.endWithoutCheck(at: WorkPlace.adaptation)
            model.refreshAssistants()
            guard model.adaptation?.id == request.id else { return }
            do {
                let plan = try result.get()
                if let reason = plan.blocker { problem = reason; return }
                model.adaptation = nil
                model.proposal = plan
            } catch { problem = error.localizedDescription }
        }
    }
}
