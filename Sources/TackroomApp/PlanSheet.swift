import SwiftUI
import TackroomKit

/// Shows exactly what a plan will change; nothing is written until 確認.
struct PlanSheet: View {
    let plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TwoTone(strong: plan.title, rest: "", size: 17,
                    hint: plan.blocker == nil ? L("確認前不會進行任何變更。") : nil)
            if let blocker = plan.blocker, plan.preview.count > 8 || !plan.preview.contains(PreviewLine(kind: .warning, text: blocker)) {
                Label(blocker, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 13)).foregroundStyle(Theme.amber)
            }
            if plan.blocker == nil || !plan.preview.isEmpty {
                ScrollView(.vertical, showsIndicators: true) { PreviewList(lines: plan.preview).padding(1) }
                    .frame(maxHeight: 320)
                    .fixedSize(horizontal: false, vertical: true)
                // Only when files really go to the Trash (a switch only removes links).
                if plan.steps.contains(where: {
                    switch $0 {
                    case .trash, .trashPath, .trashReviewed: return true
                    default: return false
                    }
                }) {
                    Text("原檔案會移至垃圾桶，並可在「紀錄」中恢復。")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                }
            }
            PlanConfirmationButtons(plan: plan)
        }
        .padding(22)
        .frame(width: 520)
        .planSheetSurface()
    }
}

struct PlanConfirmationButtons: View {
    @EnvironmentObject private var model: AppModel
    let plan: Plan

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            PillButton(title: L("取消")) { model.cancelProposal(plan) }
                .keyboardShortcut(.cancelAction)
            if plan.blocker == nil {
                PillButton(title: plan.confirmTitle ?? L("確認"), primary: true, destructive: plan.confirmTitle != nil) { model.confirmProposal(plan) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isWriting)
            }
        }
    }
}

/// Deleting skills: what each agent loses and where the files go, grouped by skill.
struct DeleteSheet: View {
    let review: DeleteReview

    var body: some View {
        let plan = review.confirmation
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "trash")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.red)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.red.opacity(0.11)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(plan.title).font(.system(size: 17, weight: .semibold)).tracking(-0.2)
                    Text(plan.blocker == nil ? L("確認前不會進行任何變更。檔案將移至垃圾桶，並可復原。") : L("目前無法刪除。"))
                        .font(.system(size: 12)).foregroundStyle(Theme.ink2)
                }
            }
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    ReviewPages(items: review.sections, limit: 4) { sections in
                        ForEach(sections, id: \.name) { section in
                            VStack(alignment: .leading, spacing: 0) {
                                if review.sections.count > 1 {
                                    Text(section.name).font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink2).padding(.leading, 4).padding(.bottom, 6)
                                }
                                PreviewList(lines: section.lines)
                            }
                        }
                    }
                }
                .padding(1)
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            if plan.blocker == nil {
                Text("刪除後可在提示列選擇「復原」，或於「紀錄」中恢復。")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
            }
            PlanConfirmationButtons(plan: plan)
        }
        .padding(22)
        .frame(width: 520)
        .planSheetSurface()
    }
}

extension View {
    func planSheetSurface(_ fill: Color = Theme.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return background(shape.fill(fill)
            .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
            .overlay(shape.strokeBorder(Theme.hair, lineWidth: 0.5)))
    }
}

struct PreviewList: View {
    let lines: [PreviewLine]

    @State private var filter: PreviewLine.Kind?
    @State private var query = ""

    private var kinds: [PreviewLine.Kind] { [.warning, .remove, .change, .add, .keep] }

    var body: some View {
        let long = lines.count > 8
        let selected = long && lines.contains(where: { $0.kind == filter }) ? filter : nil
        let visible = !long ? lines : lines.filter {
            (selected == nil || $0.kind == selected) && (lines.count <= 20 || query.isEmpty || $0.text.localizedCaseInsensitiveContains(query))
        }
        VStack(alignment: .leading, spacing: 9) {
            if long {
                HStack(spacing: 6) {
                    Button(L("全部")) { filter = nil }
                        .foregroundStyle(selected == nil ? Theme.brand : Theme.ink2)
                    ForEach(kinds, id: \.self) { kind in
                        let count = lines.count { $0.kind == kind }
                        if count > 0 {
                            Button { filter = selected == kind ? nil : kind } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: icon(kind))
                                    Text("\(count)").monospacedDigit()
                                }
                                .foregroundStyle(color(kind))
                                .padding(.horizontal, 6).frame(height: 22)
                                .background(selected == kind ? color(kind).opacity(0.14) : Theme.soft, in: Capsule())
                            }
                            .help(label(kind))
                            .accessibilityLabel(label(kind) + " \(count)")
                            .accessibilityAddTraits(selected == kind ? .isSelected : [])
                        }
                    }
                }.buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                if lines.count > 20 { ReviewSearch(text: $query) }
            }
            if visible.isEmpty && !lines.isEmpty { Text(L("沒有符合的項目")).foregroundStyle(Theme.ink2) }
            ReviewPages(items: visible) { page in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(page.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: icon(line.kind)).foregroundStyle(color(line.kind)).frame(width: 14)
                            Text(line.text).font(.callout)
                                .foregroundStyle(line.kind == .keep ? Theme.ink2 : Theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }.id((selected?.rawValue ?? "") + ":" + query)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .whenChanged(of: lines) { filter = nil; query = "" }
    }

    private func label(_ kind: PreviewLine.Kind) -> String {
        switch kind {
        case .add: L("新增")
        case .remove: L("移除")
        case .change: L("修改")
        case .keep: L("保留")
        case .warning: L("注意")
        }
    }

    private func icon(_ kind: PreviewLine.Kind) -> String {
        switch kind {
        case .add: return "plus"
        case .remove: return "minus"
        case .change: return "arrow.triangle.2.circlepath"
        case .keep: return "equal"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }

    private func color(_ kind: PreviewLine.Kind) -> Color {
        switch kind {
        case .add: return Theme.green
        case .remove: return Theme.red
        case .change: return Theme.brand
        case .keep: return Theme.ink3
        case .warning: return Theme.amber
        }
    }
}
