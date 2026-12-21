import Foundation
import TackroomKit

struct UpdateBatchReview: Identifiable {
    let id = UUID()
    var items: [UpdateBatch.Item]?
    var excluded: Set<String> = []
    var expanded: Set<String> = []
}

extension AppModel {
    var visibleUpdateBatchItems: [UpdateBatch.Item] {
        let pending = Set(updateRows)
        return (updateBatch?.items ?? []).filter { pending.contains($0.update) }
    }

    var selectedUpdateBatchItems: [UpdateBatch.Item] {
        guard let review = updateBatch else { return [] }
        return visibleUpdateBatchItems.filter { $0.group != .individual && !review.excluded.contains($0.id) }
    }

    @discardableResult
    func proposeUpdateBatch() -> Bool {
        let candidates = updateRows
        guard !isWriting, proposal == nil, updateBatch == nil, packConflictReview == nil,
              candidates.count >= 2 else { return false }
        recordInteraction()
        let review = UpdateBatchReview()
        previewID = nil
        packPreviewID = nil
        updateBatch = review
        let ops = operations
        Task {
            let items = await tracked(L("正在準備更新預覽…"), at: WorkPlace.updateBatchPreview) { ops.prepareUpdateBatch(candidates) }.value
            guard updateBatch?.id == review.id else { return }
            updateBatch?.items = items

            let defaults = UserDefaults.standard
            guard Paths.isIsolatedStandInHome(home), defaults.bool(forKey: "showUpdateBatch"),
                  let value = defaults.string(forKey: "autoConfirmUpdateBatch"),
                  let delay = Double(value), delay.isFinite, delay >= 0 else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard Paths.isIsolatedStandInHome(home) else { return }
            runUpdateBatch(from: review.id)
        }
        return true
    }

    func cancelUpdateBatch(_ reviewID: UUID) {
        guard updateBatch?.id == reviewID else { return }
        updateBatch = nil
    }

    func setUpdateBatchItem(_ id: String, checked: Bool, from reviewID: UUID) {
        guard updateBatch?.id == reviewID else { return }
        if checked { updateBatch?.excluded.remove(id) } else { updateBatch?.excluded.insert(id) }
    }

    func toggleUpdateBatchPreview(_ id: String, from reviewID: UUID) {
        guard updateBatch?.id == reviewID else { return }
        if updateBatch?.expanded.remove(id) == nil { updateBatch?.expanded.insert(id) }
    }

    func openIndividualUpdate(_ update: UpdateCandidate, from reviewID: UUID) {
        guard updateBatch?.id == reviewID else { return }
        updateBatch = nil
        selection = .updates
        let current = updateRows.first { $0.key == update.key }
        selectUpdate(current ?? update, pinned: true)
        if current == nil { showToast(L("這個更新已不在待審清單。"), plain: true, on: .page(.updates), kind: .note) }
    }

    func runUpdateBatch(from reviewID: UUID) {
        guard updateBatch?.id == reviewID else { return }
        let selected = selectedUpdateBatchItems
        guard !selected.isEmpty else { return }
        let place = progress.takePressed()
        guard beginWrite(selected.map(\.plan), confirmingBatch: reviewID) else { return }
        let ops = operations
        Task {
            let result = await tracked(L("正在套用更新…"), writing: true, at: place) { ops.executeUpdateBatch(selected) }.value
            animateNextScan = result.completed > 0
            if !result.failures.isEmpty { interrupted = await detachedInHome { ops.pendingPlan() }.value }
            isWriting = false
            let successes = result.completed
            let failures = result.failures.count
            let summary = failures == 0 ? L("已更新 \(successes) 個") : L("已更新 \(successes) 個，\(failures) 個未完成")
            for item in selected {
                let candidate = item.update
                let subject = ResultSubject.update(candidate.id)
                if let failure = result.failures.first(where: { $0.key == candidate.key }) {
                    reportFailure(failure.reason, on: subject, title: candidate.key.label, update: candidate,
                                  canRetry: item.plan.op.isUpdateWrite)
                } else if interrupted == nil {
                    resolveFailure(on: subject)
                }
            }
            let kind: ShownResult.Kind = failures > 0 || interrupted != nil ? .incomplete : .success
            if successes > 0 && interrupted == nil {
                showToast(summary, undo: { self.proposeUndoBatch(result.batch) }, undoReviews: true,
                          on: .page(.updates), kind: kind, undoName: L("復原這批更新"))
            } else {
                showToast(summary, plain: true, on: .page(.updates), kind: kind)
            }
            await refresh()
            if Paths.isIsolatedStandInHome(home), UserDefaults.standard.string(forKey: "afterUpdateBatch") == "activity" {
                selection = .activity
            }
        }
    }
}
