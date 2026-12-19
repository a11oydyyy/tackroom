import SwiftUI
import TackroomKit

/// 錯誤獨立於六秒的成功提示。關閉舊訊息不能清除較新的失敗。
struct InlineFailure: Identifiable, Equatable {
    let id = UUID()
    let subject: ResultSubject
    let title: String
    let reason: String
    let page: ResultPage
    let reviewedUpdate: UpdateCandidate?
}

extension AppModel {
    func retainedUpdate(for subject: ResultSubject?) -> AppliedUpdate? {
        guard case .update(let id) = subject else { return nil }
        let rows = updateRows
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return AppliedUpdate(candidate: rows[index], index: index)
    }

    func reportFailure(_ reason: String, on subject: ResultSubject?, title: String,
                       update: UpdateCandidate? = nil, canRetry: Bool = false, origin: ResultPage? = nil) {
        guard let subject else { errorMessage = reason; return }
        let page: ResultPage = switch subject {
        case .page(let page): page
        case .update: .updates
        case .skill: .skills
        case .document: origin ?? resultPage
        }
        if feedback.result?.subject == subject { dismissToast() }
        feedback.failures[subject] = InlineFailure(subject: subject, title: title, reason: reason,
            page: page, reviewedUpdate: canRetry ? update : nil)
    }

    func resolveFailure(on subject: ResultSubject?) {
        if let subject, feedback.failures[subject] != nil { feedback.failures[subject] = nil }
    }

    /// 僅對同一份無本機修改的更新重新產生預覽。合併、略過、固定與恢復各走原有流程。
    func retryCandidate(for issue: InlineFailure) -> UpdateCandidate? {
        guard let candidate = issue.reviewedUpdate, feedback.failures[issue.subject]?.id == issue.id,
              selection == .updates, interrupted == nil, retainedUpdate(for: issue.subject)?.candidate == candidate,
              candidate.local == .none, !candidate.isRepairingProjectUpdate else { return nil }
        return candidate
    }

    func retryUpdate(_ issue: InlineFailure) {
        guard let candidate = retryCandidate(for: issue),
              !isWriting, proposal == nil, updateBatch == nil, previewID == nil, packConflictReview == nil else { return }
        selectUpdate(candidate)
        propose(at: WorkPlace.retry(candidate.id)) { $0.planRetryUpdate(candidate) }
    }

    func pageFailures(_ page: ResultPage) -> [InlineFailure] {
        feedback.failures.values.filter { issue in
            guard issue.page == page else { return false }
            switch issue.subject {
            case .update(let id): return !updateRows.contains { $0.id == id }
            case .document: return !feedback.isHosted(issue.subject)
            case .skill, .page: return true
            }
        }.sorted { $0.title < $1.title }
    }
}

struct FailureLine: View {
    @EnvironmentObject private var model: AppModel
    let issue: InlineFailure
    var inRow = false
    @State private var details = false

    var body: some View {
        HStack(spacing: 6) {
            Button { details = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text(inRow ? L("更新失敗") : issue.title).fontWeight(.semibold)
                    if inRow { Text(issue.reason).truncationMode(.tail) }
                    Image(systemName: "chevron.right").imageScale(.small)
                }
                .lineLimit(1).foregroundStyle(Theme.red)
            }
            .buttonStyle(.plain)
            .controlHint(L("查看原因"), wash: false)
            .popover(isPresented: $details) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(issue.title).font(Typeface.heading)
                    ScrollView {
                        Text(issue.reason).font(Typeface.body).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 240).fixedSize(horizontal: false, vertical: true)
                }.padding(16).frame(width: 340)
            }
            Spacer(minLength: 0)
            if inRow, let id = model.retryCandidate(for: issue)?.id {
                Button { model.retryUpdate(issue) } label: {
                    WorkLabel(.place(model.progress, WorkPlace.retry(id))) { Text(L("重試")).fontWeight(.semibold) }
                }.buttonStyle(.plain).foregroundStyle(Theme.brand)
                    .waitsWhile(model.directWriteBlocked || model.previewID != nil) { model.waitReason }
                    .fixedSize().controlHint(L("先顯示變更預覽，確認後才執行"))
            }
            Button {
                if model.feedback.failures[issue.subject]?.id == issue.id { model.resolveFailure(on: issue.subject) }
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    .frame(width: 16, height: 16).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Theme.ink2).accessibilityLabel(L("關閉提示"))
        }
        .font(.system(size: inRow ? 11 : 12))
    }
}

extension JournalOp {
    var isUpdateWrite: Bool {
        switch self {
        case .update, .projectUpdate: true
        default: false
        }
    }
}
