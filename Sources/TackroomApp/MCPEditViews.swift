import SwiftUI
import TackroomKit

enum MCPWritable {
    static func reasonNotWritable(_ name: String) -> String {
        L("目前僅能修改 Claude Code 與 Codex。\(name) 的設定僅顯示，不會更改。")
    }
}

// MARK: - Agent card on the detail page

struct MCPAgentCard: View {
    @EnvironmentObject private var model: AppModel
    let group: MCPGroup
    @Binding var wishes: [String: MCPWish]
    let preview: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.mcpAdapters.enumerated()), id: \.element.id) { i, adapter in
                row(adapter, servers: group.servers.filter { $0.harnessID == adapter.id })
                    .overlay(alignment: .top) { if i > 0 { Theme.line.frame(height: 0.5) } }
            }
            if !wishes.isEmpty {
                HStack(spacing: 10) {
                    Circle().fill(Theme.brand).frame(width: 6, height: 6)
                    Text(L("\(wishes.count) 項變更未套用")).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                    Spacer()
                    Button(L("復原")) { withAnimation(Theme.spring) { wishes = [:] } }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.ink3)
                        .hint(L("放棄這些選擇，設定檔不會被修改"), wash: false)
                    PillButton(title: L("預覽變更…"), primary: true, action: preview)
                        .waitsWhile(model.directWriteBlocked) { model.waitReason }
                }
                .padding(.horizontal, 14).frame(height: 52)
                .background(Theme.brand.opacity(0.05))
                .overlay(alignment: .top) { Theme.line.frame(height: 0.5) }
                .transition(Motion.rise(12))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .card()
        .animation(Theme.spring, value: wishes)
    }

    private func row(_ adapter: HarnessAdapter, servers: [MCPServer]) -> some View {
        let agent = MCPWriteAgent(rawValue: adapter.id)
        let active = servers.first { $0.scope == .global && $0.plugin == nil }
        let on = active?.enabled ?? false
        let wish = wishes[adapter.id]
        let blocked = agent.flatMap { agent in
            active.flatMap { model.operations.mcpBlocker(agent: agent, name: group.name, switching: $0) }
        }
        return HStack(spacing: 12) {
            AgentLogo(adapter: adapter, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(adapter.name).font(.system(size: 13))
                Text((active ?? servers.first).map { Paths.abbreviate($0.file) }
                     ?? (wish == .add ? L("將寫入 \(Paths.abbreviate(adapter.mcpFiles.first.map(Paths.expand) ?? ""))") : L("沒有設定")))
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Theme.ink3)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 6)
            if wish != nil { Circle().fill(Theme.brand).frame(width: 6, height: 6).transition(Motion.pop(0.4)) }
            if let agent {
                if active != nil {
                    if let blocked { readOnly(servers, reason: blocked) }
                    else {
                        if agent == .claude && !on {
                            Text(L("關著")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink3)
                        }
                        OnOffSegments(on: (wish.map { $0 == .on } ?? on) ? 1 : 0, total: 1, agent: adapter.name) { want in
                            withAnimation(Theme.spring) { wishes[adapter.id] = want == on ? nil : (want ? .on : .off) }
                        }
                    }
                } else if !servers.isEmpty {
                    readOnly(servers, reason: servers.allSatisfy { $0.plugin != nil }
                             ? L("隨外掛附帶的 MCP 由外掛管理。") : L("目前僅能修改全域的 MCP 設定。"))
                } else if let reason = addBlocker(agent) {
                    readOnly([], reason: reason)
                } else { addChip(adapter) }
            } else { readOnly(servers, reason: MCPWritable.reasonNotWritable(adapter.name)) }
        }
        .padding(.horizontal, 14).frame(height: 52)
        .background(wish != nil ? Theme.brand.opacity(0.035) : .clear)
        .opacity(agent == nil && servers.isEmpty ? 0.6 : 1)
    }

    private func readOnly(_ servers: [MCPServer], reason: String) -> some View {
        HStack(spacing: 6) {
            if servers.isEmpty {
                Text("—").foregroundStyle(Theme.ink3)
            } else {
                let on = servers.contains(where: \.enabled)
                SwapText(on ? L("開著") : L("關著")).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(on ? Theme.green : Theme.ink3)
            }
            Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 6).frame(height: 24)
        .controlHint(reason, wash: false)
    }

    @ViewBuilder
    private func addChip(_ adapter: HarnessAdapter) -> some View {
        let picked = wishes[adapter.id] == .add
        Button {
            withAnimation(Theme.spring) { wishes[adapter.id] = picked ? nil : .add }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: picked ? "checkmark" : "plus").font(.system(size: 9.5, weight: .semibold))
                SwapText(picked ? L("將加入") : L("加入")).font(.system(size: 11.5))
            }
            .foregroundStyle(picked ? Color.white : Theme.brand)
            .padding(.horizontal, 11).frame(height: 24)
            .background(Capsule().fill(picked ? Theme.brandFill : Theme.brand.opacity(0.10)))
            .contentShape(Capsule())
            .hoverWash(Capsule(), color: picked ? .white.opacity(0.14) : Theme.hover)
        }
        .buttonStyle(PressScale())
        .controlHint(picked ? L("再按一次取消") : L("將同一份設定加入 \(adapter.name)"), wash: false)
    }

    private func addBlocker(_ agent: MCPWriteAgent) -> String? {
        guard let source = group.servers.first(where: {
            $0.scope == .global && $0.plugin == nil && MCPWriteAgent(rawValue: $0.harnessID) != nil
        }) else {
            return group.isPluginOnly ? L("隨外掛附帶的 MCP 由外掛管理。") : L("目前僅能修改全域的 MCP 設定。")
        }
        return model.operations.mcpBlocker(agent: agent, name: group.name, source: source)
    }
}

// MARK: - Change preview

struct MCPPreviewSheet: View {
    @EnvironmentObject private var model: AppModel
    let plan: Plan
    private var secrets: [String] { plan.mcpKeyNames ?? [] }
    private var launches: [MCPKeychainPreview] { plan.mcpKeychainPreviews ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TwoTone(strong: plan.title, rest: "", size: 17,
                    hint: L("確認前不會進行任何變更。套用後可在「紀錄」中復原。"))
            if let blocker = plan.blocker {
                Label(blocker, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(Theme.amber)
            }
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.mcpFiles ?? []) { fileCard($0) }
                    ForEach(Array(plan.preview.filter { $0.kind == .warning }.enumerated()), id: \.offset) { _, line in
                        Label(line.text, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13)).foregroundStyle(Theme.amber)
                    }
                    if !secrets.isEmpty || !launches.isEmpty { keychainCard }
                }
                .padding(1)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            PlanConfirmationButtons(plan: plan)
        }
        .padding(22)
        .frame(width: 600)
        .planSheetSurface()
    }

    private func fileCard(_ change: MCPFilePreview) -> some View {
        let added = change.lines.filter { $0.kind == .add }.count
        let removed = change.lines.filter { $0.kind == .remove }.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let a = model.adapter(change.agent.rawValue) { AgentLogo(adapter: a, size: 16) }
                Text(Paths.abbreviate(change.file)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink2)
                Spacer()
                if added > 0 { Text("+\(added)").foregroundStyle(Theme.green) }
                if removed > 0 { Text("−\(removed)").foregroundStyle(Theme.red) }
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 12).frame(height: 34)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in
                    HStack(spacing: 0) {
                        Text(line.kind == .add ? "+" : line.kind == .remove ? "−" : " ")
                            .frame(width: 18).foregroundStyle(color(line.kind))
                        Text(line.text).foregroundStyle(line.kind == .keep ? Theme.ink3 : Theme.ink)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: 19)
                    .background(wash(line.kind))
                }
            }
            .padding(.vertical, 6)
            .background(Theme.soft.opacity(0.6))
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.5))
    }

    private var keychainCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "key.fill").font(.system(size: 12))
                .foregroundStyle(Theme.green)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.green.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("金鑰存入鑰匙圈")).font(.system(size: 12.5, weight: .semibold))
                    .hint(plan.mcpHasParkedEnvironment
                          ? L("停放期間，金鑰會留在鑰匙圈；放回時會還原 Claude Code 原本的環境變數。")
                          : L("設定檔僅寫入 Tackroom 的啟動指令，不寫入金鑰本身；agent 啟動此 MCP 時，Tackroom 才從鑰匙圈取出金鑰提供給它。"))
                if launches.isEmpty {
                    keychainLine(secrets.joined(separator: L("、")))
                } else {
                    ForEach(Array(launches.enumerated()), id: \.offset) { _, launch in
                        keychainLine(([launch.command] + launch.args).joined(separator: " "))
                        keychainLine(launch.names.joined(separator: L("、")))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.green.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.green.opacity(0.18), lineWidth: 0.5))
    }

    private func keychainLine(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.ink2)
            .lineLimit(1).truncationMode(.middle).hint(text, wash: false)
    }

    private func color(_ kind: PreviewLine.Kind) -> Color {
        switch kind { case .add: Theme.green; case .remove: Theme.red; default: Theme.ink3 }
    }

    private func wash(_ kind: PreviewLine.Kind) -> Color {
        switch kind { case .add: Theme.green.opacity(0.08); case .remove: Theme.red.opacity(0.08); default: .clear }
    }
}

// MARK: - New MCP sheet

struct MCPAddSheet: View {
    @EnvironmentObject private var model: AppModel
    let close: () -> Void
    @State private var pasted = ""
    @State private var name = ""
    @State private var draft: MCPDraft?
    @State private var parseProblem: String?
    @State private var agents: Set<String> = Set(MCPWriteAgent.allCases.map(\.rawValue))

    private var eligible: [String] {
        agents.sorted().filter { id in
            guard model.agentVisibility[id] != false, let draft, let agent = MCPWriteAgent(rawValue: id) else { return false }
            return model.operations.mcpBlocker(agent: agent, name: name, draft: draft) == nil
        }
    }

    private func parse() {
        do {
            let parsed = try MCPDraft.parse(pasted)
            draft = parsed
            name = parsed.name ?? ""
            parseProblem = nil
        } catch {
            draft = nil
            name = ""
            parseProblem = pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : error.localizedDescription
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TwoTone(strong: L("新增 MCP"), rest: "", size: 20)
            VStack(alignment: .leading, spacing: 6) {
                Text(L("設定內容")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink2)
                    .hint(L("貼上 MCP 說明頁中的設定（支援 JSON 或 Codex 的 TOML）。"))
                TextEditor(text: $pasted)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(height: 150)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.soft))
            }
            if let draft { parsedCard(draft) }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L("加到")).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                FlowRow(spacing: 6) {
                    ForEach(model.mcpAdapters) { adapter in agentChip(adapter) }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                PillButton(title: L("取消"), action: close).keyboardShortcut(.cancelAction)
                PillButton(title: L("預覽變更…"), primary: true) {
                    guard let draft else { return }
                    model.previewMCP(name: name, wishes: Dictionary(uniqueKeysWithValues: eligible.map { ($0, .add) }), draft: draft)
                    pasted = ""
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(eligible.isEmpty)
                .waitsWhile(model.directWriteBlocked) { model.waitReason }
                .controlHint(parseProblem ?? (draft == nil ? L("貼上 MCP 說明頁中的設定（支援 JSON 或 Codex 的 TOML）。") : nil), wash: false)
            }
        }
        .padding(24)
        .frame(width: 620)
        .planSheetSurface(Theme.win)
        .whenChanged(of: pasted) { parse() }
    }

    private func parsedCard(_ draft: MCPDraft) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(L("名稱")).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 72, alignment: .leading)
                TextField(L("名稱"), text: $name).labelsHidden().font(.system(size: 11, design: .monospaced)).frame(maxWidth: 240)
                Spacer()
            }
            .frame(height: 32)
            .overlay(alignment: .bottom) { Theme.line.frame(height: 0.5) }
            ruled(L("方式"), draft.transport == .stdio ? L("在本機啟動程式") :
                    draft.transport == .sse ? L("連到網路服務（SSE）") : L("連到網路服務"))
            if let command = draft.command { ruled(L("啟動指令"), command, mono: true) }
            if let address = draft.address { ruled(L("位置"), address, mono: true) }
            if !draft.secretKeys.isEmpty {
                HStack(spacing: 0) {
                    Text(L("金鑰")).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 72, alignment: .leading)
                    Text(draft.secretKeys.map { $0 + " = •••" }.joined(separator: L("、"))).font(.system(size: 11, design: .monospaced))
                    Spacer(minLength: 8)
                    HStack(spacing: 4) {
                        Image(systemName: "key.fill").font(.system(size: 9))
                        Text(L("存入鑰匙圈")).font(.system(size: 11))
                    }
                    .foregroundStyle(Theme.green)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(Theme.green.opacity(0.12)))
                    .hint(L("設定檔僅寫入 Tackroom 的啟動指令，不寫入金鑰本身。"), wash: false)
                }
                .frame(height: 32)
                .overlay(alignment: .bottom) { Theme.line.frame(height: 0.5) }
            }
            if draft.floatingPackage != nil {
                HStack(spacing: 0) {
                    Text(L("提醒")).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 72, alignment: .leading)
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
                        Text(L("未固定版本")).font(.system(size: 11))
                    }
                    .foregroundStyle(Theme.amber)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(Theme.attentionWash))
                    .hint(L("作者發布新版後，下次啟動會直接使用，不會經過審閱。"), wash: false)
                    Spacer(minLength: 0)
                }
                .frame(height: 32)
            }
        }
        .padding(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 14))
        .card()
    }

    private func ruled(_ key: String, _ value: String, mono: Bool = false) -> some View {
        HStack(spacing: 0) {
            Text(key).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 72, alignment: .leading)
            Text(value).font(mono ? .system(size: 11, design: .monospaced) : .system(size: 12))
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .frame(height: 32)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 0.5) }
    }

    private func agentChip(_ adapter: HarnessAdapter) -> some View {
        let blocked: String?
        if let agent = MCPWriteAgent(rawValue: adapter.id) {
            blocked = draft.map { model.operations.mcpBlocker(agent: agent, name: name, draft: $0) } ?? parseProblem
                ?? (draft == nil ? L("貼上 MCP 說明頁中的設定（支援 JSON 或 Codex 的 TOML）。") : nil)
        } else { blocked = MCPWritable.reasonNotWritable(adapter.name) }
        let writable = blocked == nil
        let on = writable && agents.contains(adapter.id)
        return Button {
            if on { agents.remove(adapter.id) } else { agents.insert(adapter.id) }
        } label: {
            HStack(spacing: 6) {
                AgentLogo(adapter: adapter, size: 16).opacity(on ? 1 : 0.45)
                Text(adapter.shortName).font(.system(size: 12))
                    .foregroundStyle(on ? Theme.ink : Theme.ink3)
                Image(systemName: writable ? (on ? "checkmark" : "plus") : "lock").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(on ? Theme.brand : Theme.ink3)
            }
            .fixedSize()
            .padding(.leading, 5).padding(.trailing, 10).frame(height: 26)
            .background(Capsule().fill(on ? Theme.brand.opacity(0.12) : Theme.pillBg))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!writable)
        .opacity(writable ? 1 : 0.6)
        .controlHint(blocked, wash: false)
    }
}
