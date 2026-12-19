import SwiftUI
import TackroomKit

/// Shows exactly what a plan will change; nothing is written until 確認.
struct PlanSheet: View {
    @EnvironmentObject private var model: AppModel
    let plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TwoTone(strong: plan.title, rest: "", size: 17,
                    hint: plan.blocker == nil ? L("確認前不會進行任何變更。") : nil)
            if let review = plan.adoptionReview {
                AdoptionChoices(plan: plan, review: review)
            } else if let blocker = plan.blocker, plan.preview.count > 8 || !plan.preview.contains(PreviewLine(kind: .warning, text: blocker)) {
                Label(blocker, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 13)).foregroundStyle(Theme.amber)
            }
            if let path = plan.adoptionAccessPath {
                Text(L("請在 Finder 的「取得資訊」確認存取權限，再重試。"))
                    .font(Typeface.body).foregroundStyle(Theme.ink2)
                HStack {
                    PillButton(title: L("在 Finder 顯示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }
                    PillButton(title: L("重試"), primary: true) { model.retryAdoption(plan) }
                }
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
                    Text("原檔案會移至垃圾桶，並可在「紀錄」中復原。")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                }
            }
            if let next = model.skillFollowUp, plan.blocker == nil {
                switch next {
                case .adopt:
                    Text(L("確認後會預覽納管步驟。")).font(Typeface.body)
                case .toggle(let change):
                    let agent = model.adapter(change.harness)?.shortName ?? change.harness
                    Text(change.on ? L("納管後將檢查是否需要為 \(agent) 啟用。") : L("納管後將檢查是否需要為 \(agent) 停用。"))
                        .font(Typeface.body)
                }
            }
            PlanConfirmationButtons(plan: plan)
        }
        .padding(22)
        .frame(width: 520)
        .planSheetSurface()
    }
}

private struct AdoptionChoices: View {
    @EnvironmentObject private var model: AppModel
    let plan: Plan
    let review: AdoptionReview

    private func explanation(_ mode: String) -> String? {
        switch mode {
        case "600": L("僅擁有者可讀寫")
        case "644": L("擁有者可讀寫，其他人可讀")
        case "700": L("僅擁有者可讀寫與執行")
        case "755": L("擁有者可讀寫與執行，其他人可讀與執行")
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(review.canChooseSource ? L("內容相同，檔案權限不同。選擇要沿用的權限。")
                  : L("副本還有其他差異。請先檢查下列檔案，原件會保留。"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(Theme.amber)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(review.paths.enumerated()), id: \.offset) { index, path in
                        HStack {
                            Text(Paths.abbreviate(path)).fontWeight(.semibold).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            if review.canChooseSource {
                                PillButton(title: L("預覽沿用此份…")) {
                                    model.choosePermissions(review, source: path, for: plan)
                                }
                            } else {
                                Button(L("在 Finder 顯示")) {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                }
                            }
                        }
                        ForEach(Array(review.differences.enumerated()), id: \.offset) { _, diff in
                            HStack {
                                Text(diff.relativePath == "." ? L("技能資料夾") : diff.relativePath)
                                    .textSelection(.enabled)
                                Spacer()
                                if diff.contentDiffers { Text(L("內容不同")).foregroundStyle(Theme.amber) }
                                if let mode = diff.modes[index], let hint = explanation(mode) {
                                    Text(hint).foregroundStyle(Theme.ink2).multilineTextAlignment(.trailing)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text(diff.modes[index] ?? L("缺少")).monospacedDigit().fontWeight(.semibold)
                            }
                            .font(Typeface.body)
                        }
                        if index + 1 < review.paths.count { Divider() }
                    }
                }
            }
            .frame(maxHeight: 295)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PlanConfirmationButtons: View {
    @EnvironmentObject private var model: AppModel
    let plan: Plan

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            PillButton(title: plan.adoptionReview == nil ? L("取消") : L("保留原狀")) { model.cancelProposal(plan) }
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
                Text("刪除後可立即復原，也可在「紀錄」中復原。")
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
                        .fontWeight(selected == nil ? .semibold : .regular)
                        .foregroundStyle(selected == nil ? Theme.ink : Theme.ink2)
                    ForEach(kinds, id: \.self) { kind in
                        let count = lines.count { $0.kind == kind }
                        if count > 0 {
                            Button { filter = selected == kind ? nil : kind } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: icon(kind)).foregroundStyle(color(kind))
                                    Text("\(count)").monospacedDigit().fontWeight(selected == kind ? .semibold : .regular)
                                        .foregroundStyle(Theme.ink)
                                }
                                .padding(.horizontal, 6).frame(height: 22)
                                .background(Theme.soft, in: Capsule())
                                .overlay(Capsule().strokeBorder(selected == kind ? Theme.selStroke : .clear))
                            }
                            .controlHint(label(kind), wash: false)
                            .accessibilityLabel(label(kind) + " \(count)")
                            .accessibilityAddTraits(selected == kind ? .isSelected : [])
                        }
                    }
                }.buttonStyle(.plain).font(.system(size: 12))
                if lines.count > 20 { ReviewSearch(text: $query) }
            }
            if visible.isEmpty && !lines.isEmpty { Text(L("沒有符合的項目")).foregroundStyle(Theme.ink2) }
            ReviewPages(items: visible) { page in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(page.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: icon(line.kind)).foregroundStyle(color(line.kind)).frame(width: 14)
                            Text(line.text).font(Typeface.body)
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
