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
        guard !isWriting, proposal == nil, updateBatch == nil, candidates.count >= 2 else { return false }
        recordInteraction()
        let review = UpdateBatchReview()
        previewID = nil
        packPreviewID = nil
        updateBatch = review
        let ops = operations
        Task {
            let items = await tracked(L("正在準備更新預覽…")) { ops.prepareUpdateBatch(candidates) }.value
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
        if current == nil { showToast(L("這個更新已不在待審清單。"), plain: true) }
    }

    func runUpdateBatch(from reviewID: UUID) {
        guard updateBatch?.id == reviewID else { return }
        let selected = selectedUpdateBatchItems
        guard !selected.isEmpty else { return }
        updateBatch = nil
        guard beginWrite(selected.map(\.plan)) else { return }
        let ops = operations
        Task {
            let result = await tracked(L("正在套用更新…"), writing: true) { ops.executeUpdateBatch(selected) }.value
            await refresh()
            isWriting = false
            let successes = result.completed
            let failures = result.failures.count
            let summary = failures == 0 ? L("已更新 \(successes) 個") : L("已更新 \(successes) 個，\(failures) 個未完成")
            if failures > 0 {
                errorMessage = result.failures.map { L("\($0.key.label)：\($0.reason)") }.joined(separator: "\n")
            }
            if successes > 0 && interrupted == nil {
                showToast(summary, undo: { self.proposeUndoBatch(result.batch) }, undoReviews: true)
            } else {
                showToast(summary, plain: true)
            }
            if Paths.isIsolatedStandInHome(home), UserDefaults.standard.string(forKey: "afterUpdateBatch") == "activity" {
                selection = .activity
            }
        }
    }
}
