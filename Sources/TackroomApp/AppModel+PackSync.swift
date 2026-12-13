import Foundation
import TackroomKit

extension AppModel {
    var canReviewPack: Bool {
        !isWriting && interrupted == nil && proposal == nil && updateBatch == nil && !showingInstall && !showingCreate
            && adaptation == nil && bindingPack == nil && updateRequest == nil && packPreviewID == nil && previewID == nil
    }

    func previewSync(_ check: PackCheck) {
        guard canReviewPack else { return }
        let id = UUID(), tool = mergeAssistant, ops = operations
        let generation = checkGeneration, page = selection
        packPreviewID = id
        Task {
            let plan = await tracked(L("正在準備技能包更新…")) {
                Merger.$assistant.withValue(tool) { ops.planSyncPack(check).made(with: ops) }
            }.value
            guard packPreviewID == id else { return }
            packPreviewID = nil
            guard generation == checkGeneration, page == selection, canReviewPack,
                  tool == mergeAssistant, !planUsesOldFolders(plan) else { return }
            proposal = plan
        }
    }

    /// Only an online check can trigger background writes. A user review or
    /// a more recent check takes precedence before starting each transaction.
    func processPackChecks(_ checks: [PackCheck], generation: Int) async {
        let requested = requestedPackID
        requestedPackID = nil
        packIssues = [:]
        if let requested {
            guard canReviewPack, selection == .updates else { return }
            guard let check = checks.first(where: { $0.id == requested }) else {
                errorMessage = L("無法核對完整的技能包，請檢視更新檢查結果。")
                return
            }
            if check.needsReview { previewSync(check) }
            else { showToast(L("技能包已是最新版本。")) }
            return
        }
        var wrote = false
        for check in checks where check.needsReview {
            guard generation == checkGeneration, canReviewPack else { break }
            guard check.pack.settings.policy == .automatic || check.hasExpired else { continue }
            let ops = operations
            let tool = mergeAssistant
            let plan = await tracked(L("正在準備技能包更新…"), priority: .utility) {
                Merger.$assistant.withValue(tool) { ops.planSyncPack(check, automatic: true).made(with: ops) }
            }.value
            guard generation == checkGeneration else { break }
            if let reason = plan.blocker {
                packIssues[check.id] = reason
                continue
            }
            guard generation == checkGeneration, canReviewPack, !planUsesOldFolders(plan),
                  tool == mergeAssistant else { break }
            isWriting = true
            let result = await tracked(plan.title, priority: .utility, writing: true) { Result { try ops.execute(plan) } }.value
            isWriting = false
            wrote = true
            if case .failure(let error) = result {
                packIssues[check.id] = error.localizedDescription
                break
            }
        }
        if wrote { await refresh() }
    }
}
