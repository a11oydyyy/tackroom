import SwiftUI
import TackroomKit

struct UpdateBatchSheet: View {
    @EnvironmentObject private var model: AppModel
    let review: UpdateBatchReview
    private let rowLabelInset: CGFloat = 20 // Native checkbox and its label spacing.

    var body: some View {
        let visibleItems = model.visibleUpdateBatchItems
        let selectedCount = model.selectedUpdateBatchItems.count
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.brand)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.brand.opacity(0.11)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("全部更新")).font(.system(size: 17, weight: .semibold)).tracking(-0.2)
                    Text(L("確認前不會進行任何變更。")).font(.system(size: 12)).foregroundStyle(Theme.ink2)
                }
            }
            if review.items == nil {
                WorkLine(progress: model.progress, place: WorkPlace.updateBatchPreview, title: L("正在準備更新預覽…"))
                    .frame(maxWidth: 260).frame(maxWidth: .infinity, minHeight: 72)
            } else if visibleItems.isEmpty {
                // The pending list changed after this review was prepared.
                Text(L("待審的更新已改變，請重新開啟「全部更新…」。")).font(.system(size: 12)).foregroundStyle(Theme.ink2)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(UpdateBatch.Group.allCases, id: \.self) { group in
                            let rows = visibleItems.filter { $0.group == group }
                            if !rows.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(title(group))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink2)
                                        .padding(.leading, rowLabelInset)
                                    ReviewPages(items: rows, limit: 6) { page in
                                        ForEach(page) { row($0) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(1)
                }
                .frame(maxHeight: 340)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                PillButton(title: L("取消")) { model.cancelUpdateBatch(review.id) }
                    .keyboardShortcut(.cancelAction)
                PillButton(title: L("更新 \(selectedCount) 個"), primary: true) {
                    model.runUpdateBatch(from: review.id)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isWriting || selectedCount == 0)
            }
        }
        .padding(24)
        .frame(width: 520)
        .planSheetSurface()
    }

    private func title(_ group: UpdateBatch.Group) -> String {
        switch group {
        case .direct: return L("可直接更新")
        case .caution: return L("需留意")
        case .individual: return L("需逐一審閱")
        }
    }

    private func row(_ item: UpdateBatch.Item) -> some View {
        let update = item.update
        let isExpanded = review.expanded.contains(item.id)
        let from = update.fromCommit.map(Words.shortCommit) ?? L("本機版")
        let to = Words.shortCommit(update.toCommit)
        let findings = Dictionary(item.findings.filter { $0.severity >= .medium }.map { ($0.text, $0.severity) },
                                  uniquingKeysWith: max)
        let blocker = item.plan.blocker
            ?? (update.hasLocalEdits ? L("本機已修改") : nil)
            ?? (update.local == .unknown ? L("無法比對") : nil)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if item.group == .individual {
                    Button {
                        model.openIndividualUpdate(update, from: review.id)
                    } label: {
                        HStack(spacing: 6) {
                            Text(update.key.label).fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.ink2)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .controlHint(L("開啟單項更新審閱"))
                    .padding(.leading, rowLabelInset)
                } else {
                    Toggle(isOn: Binding(get: { model.updateBatch?.excluded.contains(item.id) == false }, set: { checked in
                        model.setUpdateBatchItem(item.id, checked: checked, from: review.id)
                    })) {
                        Text(update.key.label).fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                    .tint(Theme.brand)
                }
                Spacer(minLength: 8)
                Text(verbatim: "\(from) → \(to)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize()
                if !item.plan.preview.isEmpty {
                    Button {
                        model.toggleUpdateBatchPreview(item.id, from: review.id)
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.ink2)
                            .frame(width: 22, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .controlHint(isExpanded ? L("收起預覽") : L("展開預覽"))
                    .accessibilityLabel(isExpanded ? L("收起預覽") : L("展開預覽"))
                }
            }
            .font(.system(size: 13.5, weight: .semibold))
            if let blocker {
                Text(blocker).font(.system(size: 12)).foregroundStyle(Theme.amber)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, rowLabelInset)
            }
            ReviewPages(items: findings.keys.sorted { (findings[$0] ?? .none) > (findings[$1] ?? .none) || (findings[$0] == findings[$1] && $0 < $1) }, limit: 4) { page in
                ForEach(page, id: \.self) { reason in
                    Text(reason).font(.system(size: 12)).foregroundStyle(findings[reason] == .high ? Theme.red : Theme.amber)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, rowLabelInset)
                }
            }
            if isExpanded {
                PreviewList(lines: item.plan.preview)
                    .padding(.top, 4)
                    .padding(.leading, rowLabelInset)
            }
        }
        .padding(.vertical, 3)
    }
}
