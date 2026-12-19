import SwiftUI
import TackroomKit

struct ProposalBatchReview: View {
    @EnvironmentObject private var model: AppModel
    let items: [Proposal]
    @State private var plans: [String: Plan] = [:]
    @State private var selection = ProposalBatchSelection()
    @State private var expanded: Set<String> = []
    @State private var previewAttempt = 0
    @State private var preparedFor: ReviewAttempt?

    private var reviewAttempt: ReviewAttempt { ReviewAttempt(items: items, attempt: previewAttempt) }

    private var pending: Bool { items.first?.status == .pending }
    private var checked: [Proposal] {
        items.filter { selection.isChecked($0.id, plan: plans[$0.id]) }
    }

    var body: some View {
        if let first = items.first {
            let agent = proposalAgentName(first, model: model)
            ZStack(alignment: .bottom) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        ProposalReviewHeader(proposal: first)
                        Text(L("\(agent) 的 \(items.count) 個請求"))
                            .font(Typeface.name()).tracking(-0.45)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L("理由")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.ink2)
                            .padding(.top, 16)
                        ProposalReasonCard(reason: first.reason)
                        if pending && plans.count < items.count {
                            ProgressLine(title: L("正在準備請求預覽…"), completed: plans.count, total: items.count)
                                .hostsWork(model.progress, WorkPlace.proposalPreview)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            ReviewPages(items: items, limit: 5) { page in
                                ForEach(page) { item in itemCard(item) }
                            }
                        }
                        .padding(.top, 10)
                    }
                    .padding(EdgeInsets(top: 58, leading: 40, bottom: 90, trailing: 40))
                }
                if pending {
                    ActionDock {
                        PillButton(title: L("全部不同意")) { model.rejectBatch(items) }
                            .disabled(items.contains { $0.approvalToken != nil })
                            .waitsWhile(model.directWriteBlocked) { model.waitReason }
                        PillButton(title: L("同意所選（\(checked.count)）"), primary: true) {
                            let selected = selection.selectedPlans(plans), place = model.progress.takePressed()
                            Task {
                                await model.approveBatch(items, selected: selected, at: place)
                                previewAttempt += 1
                            }
                        }
                        .waitsWhile(model.directWriteBlocked) { model.waitReason }
                        .disabled(preparedFor != reviewAttempt || checked.isEmpty || checked.contains { plans[$0.id] == nil }
                                  || items.contains { $0.approvalToken != nil })
                    }
                }
            }
            .task(id: reviewAttempt) {
                guard pending else { return }
                await prepare()
            }
        }
    }

    private struct ReviewAttempt: Equatable {
        let items: [Proposal]
        let attempt: Int
    }

    private func prepare() async {
        plans = [:]
        selection.keepItems(items)
        preparedFor = reviewAttempt
        await withTaskGroup(of: (String, Plan).self) { group in
            var remaining = items.makeIterator()
            for _ in 0..<3 {
                guard let item = remaining.next() else { break }
                group.addTask { (item.id, await model.preparePlan(for: item)) }
            }
            for await (id, plan) in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                plans[id] = plan
                if let next = remaining.next() {
                    group.addTask { (next.id, await model.preparePlan(for: next)) }
                }
            }
        }
    }

    private func itemCard(_ item: Proposal) -> some View {
        let plan = plans[item.id]
        let isExpanded = expanded.contains(item.id)
        let summary = model.readable(item.summary)
        let isUpdate = if case .update = item.kind { true } else { false }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if pending {
                    Toggle(isOn: Binding(get: { selection.isChecked(item.id, plan: plan) },
                                         set: { selection.setChecked($0, for: item.id) })) {
                        Text(summary).fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox).tint(Theme.brand)
                    .disabled(model.isWriting || plan?.blocker != nil)
                } else {
                    Text(summary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if pending {
                    // A row still being prepared shows nothing: the line above counts it.
                    if plan != nil && (plan?.blocker == nil || isUpdate) {
                        Button {
                            if isExpanded { expanded.remove(item.id) } else { expanded.insert(item.id) }
                        } label: {
                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink2)
                                .frame(width: 22, height: 20)
                        }
                        .buttonStyle(.plain)
                        .controlHint(isExpanded ? L("收起預覽") : L("展開預覽"))
                        .accessibilityLabel(isExpanded ? L("收起預覽") : L("展開預覽"))
                    }
                } else {
                    Text(proposalStatusText(item.status)).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(item.status == .failed ? Theme.red : Theme.ink3)
                }
            }
            .font(.system(size: 13.5, weight: .semibold))
            if let reason = item.itemReason {
                Text(reason).font(.system(size: 12)).foregroundStyle(Theme.ink2)
            }
            if let blocker = plan?.blocker {
                Label(blocker, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Theme.amber)
                if plan?.retryableBlocker == true {
                    PillButton(title: L("重新檢查")) { previewAttempt += 1 }
                        .waitsWhile(model.directWriteBlocked) { model.waitReason }
                }
            }
            if pending && isExpanded, let plan {
                if plan.blocker == nil { PreviewList(lines: plan.preview) }
                if case .update(let name, let version) = item.kind {
                    PillButton(title: L("在更新頁看差異")) {
                        Task { await model.showUpdate(for: name, version: version) }
                    }
                }
            } else if !pending, let note = item.note {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.ink2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

struct ProposalBatchSelection {
    private var excluded: Set<String> = []

    mutating func keepItems(_ items: [Proposal]) {
        excluded.formIntersection(items.map(\.id))
    }

    mutating func setChecked(_ checked: Bool, for id: String) {
        if checked { excluded.remove(id) } else { excluded.insert(id) }
    }

    func isChecked(_ id: String, plan: Plan?) -> Bool {
        !excluded.contains(id) && plan?.blocker == nil
    }

    func selectedPlans(_ plans: [String: Plan]) -> [String: Plan] {
        plans.filter { isChecked($0.key, plan: $0.value) }
    }
}
