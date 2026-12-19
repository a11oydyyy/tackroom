import SwiftUI
import TackroomKit

/// Agent proposals: list on the left; on the right, the agent's reason and
/// exactly what approving would change.
struct ProposalsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selected: String?
    @Namespace private var ns

    struct Row: Identifiable {
        let items: [Proposal]
        var first: Proposal { items[0] }
        var pending: Bool { first.status == .pending }
        var id: String { first.batch.map { (pending ? "pending-" : "decided-") + $0 } ?? first.id }
        /// A decided request moves to the other section. Under the same id in both, the
        /// list kept the old row and went on saying 待處理.
        var listID: String { (pending ? "pending-" : "decided-") + id }
    }

    var body: some View {
        let pending = rows(model.pendingProposals)
        let decided = rows(model.proposals.filter { $0.status != .pending })
        let visible = pending + decided
        let previousBatch = selected.flatMap { $0.hasPrefix("pending-") ? String($0.dropFirst("pending-".count)) : nil }
        let current = visible.first { $0.id == selected }
            ?? visible.first { previousBatch != nil && $0.first.batch == previousBatch }
            ?? visible.first { group in selected == nil && group.items.contains { $0.id == model.launchProposalID } }
            ?? visible.first
        HStack(spacing: 0) {
            ListColumn(strong: L("Agent 請求"), rest: pending.isEmpty ? "" : L("\(model.pendingProposals.count) 個待處理。"),
                       hint: L("在「設定」安裝「Agent 命令列工具」，讓 agent 提交請求。"), page: .proposals) {
                if !pending.isEmpty { GroupHeader(title: L("待處理"), n: model.pendingProposals.count) }
                ForEach(pending, id: \.listID) { row($0, selected: $0.id == current?.id) }
                if !decided.isEmpty { GroupHeader(title: L("已處理"), n: decided.reduce(0) { $0 + $1.items.count }) }
                ForEach(decided.prefix(50), id: \.listID) { row($0, selected: $0.id == current?.id) }
            } footer: { EmptyView() }
            DetailPane {
                if let current {
                    if current.first.batch != nil {
                        ProposalBatchReview(items: current.items).id(current.id)
                    } else {
                        // Deciding keeps the page: its buttons sink and the result fades in.
                        ProposalReview(proposal: current.first).id(current.id)
                    }
                } else {
                    EmptyDetail(title: L("沒有 agent 的請求"), hint: L("同意請求後才會執行變更。"))
                }
            }
        }
        .whenChanged(of: current?.id, initial: true) { _, id in
            // Keep a partially completed batch selected even if its original first item was decided.
            if let id, model.proposals.isEmpty == false { selected = id }
        }
    }

    private func rows(_ items: [Proposal]) -> [Row] {
        let batches = Dictionary(grouping: items.filter { $0.batch != nil }, by: \.batch)
        var seen: Set<String> = []
        return items.compactMap { item in
            guard let batch = item.batch else { return Row(items: [item]) }
            guard seen.insert(batch).inserted, let group = batches[batch] else { return nil }
            return Row(items: group)
        }
    }

    private func row(_ group: Row, selected isSelected: Bool) -> some View {
        let p = group.first
        let adapter = model.adapter(p.agent)
        return TileRow(icon: "M2 9.5 3.8 3h8.4L14 9.5V13H2zM2 9.5h3.5l1 1.5h3l1-1.5H14",
                       color: adapter.map { AgentLogo.color($0) } ?? Theme.ink2,
                       isSelected: isSelected, namespace: ns) {
            HStack {
                Text(proposalAgentName(p, model: model)).font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text(When.text(p.createdAt)).font(.system(size: 11)).foregroundStyle(Theme.ink3)
            }
            .frame(height: 19)
            if p.batch != nil {
                Text(L("\(group.items.count) 個請求")).font(.system(size: 12, weight: .semibold))
            }
            Text(group.items.prefix(2).map { model.readable($0.summary) }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(Theme.ink2).lineLimit(1).frame(height: 17)
            SwapText(p.batch != nil && !group.pending ? batchStatus(group.items) : proposalStatusText(p.status))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(group.pending ? Theme.brand : group.items.contains { $0.status == .failed } ? Theme.red : Theme.ink3)
                .frame(height: 16).padding(.top, 3)
        }
        .opacity(group.pending ? 1 : 0.7)
        .onTapGesture {
            model.recordInteraction()
            withAnimation(Theme.selection) { selected = group.id }
        }
    }

    private func batchStatus(_ items: [Proposal]) -> String {
        let counts = Dictionary(grouping: items, by: \.status).mapValues(\.count)
        return [L("同意 \(counts[.approved, default: 0]) 項"),
                L("拒絕 \(counts[.rejected, default: 0]) 項"),
                L("失敗 \(counts[.failed, default: 0]) 項")].joined(separator: " · ")
    }
}

@MainActor
func proposalAgentName(_ proposal: Proposal, model: AppModel) -> String {
    proposal.agent == "agent" ? L("未具名的 agent") : (model.adapter(proposal.agent)?.name ?? proposal.agent)
}

func proposalStatusText(_ status: Proposal.Status) -> String {
    switch status {
    case .pending: return L("待處理")
    case .approved: return L("已同意")
    case .rejected: return L("已拒絕")
    case .failed: return L("沒有完成")
    }
}

struct ProposalReview: View {
    @EnvironmentObject private var model: AppModel
    let proposal: Proposal
    @State private var plan: Plan?
    @State private var appeared = false
    @State private var previewAttempt = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ProposalReviewHeader(proposal: proposal)
                    Text(model.readable(proposal.summary))
                        .font(Typeface.name()).tracking(-0.45)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10)

                    label(L("理由"))
                    ProposalReasonCard(reason: proposal.reason)

                    if case .update(let name, let version) = proposal.kind {
                        PillButton(title: L("在更新頁看差異")) {
                            Task { await model.showUpdate(for: name, version: version) }
                        }
                            .padding(.top, 12)
                    }

                    if proposal.status == .pending {
                        label(L("同意後將執行"))
                        if let plan {
                            if let blocker = plan.blocker {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label(blocker, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.amber)
                                    if plan.retryableBlocker == true {
                                        PillButton(title: L("重新檢查")) {
                                            self.plan = nil
                                            previewAttempt += 1
                                        }
                                    }
                                }
                                .padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
                            } else {
                                PreviewList(lines: plan.preview)
                            }
                        } else {
                            WorkLine(progress: model.progress, place: WorkPlace.proposalPreview, title: L("正在準備請求預覽…"))
                                .frame(maxWidth: 260).padding(.vertical, 12)
                        }
                    } else if let note = proposal.note {
                        VStack(alignment: .leading, spacing: 0) {
                            label(L("結果"))
                            Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                        }
                        .transition(.opacity)
                    }
                    Color.clear.frame(height: 90)
                }
                .padding(EdgeInsets(top: 58, leading: 40, bottom: 0, trailing: 40))
                .arrives(appeared)
            }
            if proposal.status == .pending {
                ActionDock {
                    PillButton(title: L("不同意")) { model.reject(proposal) }
                        .waitsWhile(model.directWriteBlocked) { model.waitReason }
                    PillButton(title: L("同意"), primary: true) {
                        if let plan { model.approve(proposal, plan: plan) }
                    }
                    .disabled(plan == nil || plan?.blocker != nil)
                    .waitsWhile(model.directWriteBlocked) { model.waitReason }
                }
                .transition(Motion.rise(3))
            }
        }
        .task(id: previewAttempt) {
            withAnimation(Theme.arrival) { appeared = true }
            guard proposal.status == .pending else { return }
            plan = await model.preparePlan(for: proposal)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2)
            .padding(.top, 30).padding(.bottom, 10)
    }
}


struct ProposalReviewHeader: View {
    @EnvironmentObject private var model: AppModel
    let proposal: Proposal

    var body: some View {
        let name = proposalAgentName(proposal, model: model)
        let agentName = proposal.agent == "agent" ? name : L("回報為 \(name)")
        HStack(spacing: 8) {
            if let adapter = model.adapter(proposal.agent) { AgentLogo(adapter: adapter, size: 20) }
            Text(L("\(agentName) 的請求 · ") + proposal.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 12)).foregroundStyle(Theme.ink2)
                .hint(L("名稱由 agent 連線時自行提供，Tackroom 無法驗證。請以下方實際變更為準。"))
        }
    }
}

struct ProposalReasonCard: View {
    let reason: String

    var body: some View {
        Text("“" + reason + "”").font(.system(size: 13.5)).lineSpacing(4)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .hint(L("此說明由 agent 撰寫，請以下方實際變更為準。"))
    }
}
