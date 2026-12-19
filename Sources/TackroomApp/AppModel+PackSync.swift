import Foundation
import TackroomKit

struct PackConflictReview: Identifiable, Sendable {
    let id = UUID()
    let check: PackCheck
    let conflicts: [PackNameConflict]
    let generation: Int
}

private enum PackPreview: Sendable {
    case choose(PackConflictReview)
    case confirm(Plan)
}

extension AppModel {
    /// 確認成功就撤下已處理的清單，不等所有來源重新比對完畢。
    func finishPackReview(_ plan: Plan) {
        guard let check = packChecks.first(where: { $0.wasReviewed(in: plan) }) else { return }
        packChecks.removeAll { $0.id == check.id }
        packIssues[check.id] = nil
        if updateCheckInFlight {
            // 舊的線上檢查原本可先發佈再離線重查。寫入後不再接受這份舊結果。
            checkGeneration += 1
            if pendingUpdateFetch == nil { pendingUpdateFetch = false }
        }
    }

    func currentPackChecks(_ checks: [PackCheck]) -> [PackCheck] {
        checks.filter { $0.matches(lock, packs: packs) }
    }

    func discardStalePackReviews() {
        guard !packChecks.isEmpty else { return }
        let current = currentPackChecks(packChecks)
        guard current.count != packChecks.count else { return }
        let ids = Set(current.map(\.id))
        packChecks = current
        packIssues = packIssues.filter { ids.contains($0.key) }
    }

    var canReviewPack: Bool {
        !isWriting && interrupted == nil && proposal == nil && updateBatch == nil && !showingInstall && !showingCreate
            && adaptation == nil && bindingPack == nil && updateRequest == nil && packPreviewID == nil && previewID == nil
            && packConflictReview == nil
    }

    func reviewChoices(_ choices: [PackNameConflict: PackMemberChoice], for review: PackConflictReview) {
        guard packConflictReview?.id == review.id, review.generation == checkGeneration,
              Set(choices.keys) == Set(review.conflicts) else { return }
        packConflictReview = nil
        previewSync(review.check, choices: choices)
    }

    func previewSync(_ check: PackCheck, choices: [PackNameConflict: PackMemberChoice] = [:]) {
        guard canReviewPack, check.matches(lock, packs: packs),
              packChecks.contains(where: { $0.id == check.id }) else { return }
        let id = UUID(), tool = mergeAssistant, ops = operations
        let generation = checkGeneration, page = selection
        packPreviewID = id
        Task {
            let result = await tracked(L("正在準備技能包更新…"), at: WorkPlace.pack(check.id)) { () -> PackPreview in
                let (plan, conflicts) = Merger.$assistant.withValue(tool) {
                    ops.previewPackSync(check, choices: choices)
                }
                if !conflicts.isEmpty {
                    return .choose(PackConflictReview(check: check, conflicts: conflicts, generation: generation))
                }
                return .confirm(plan.made(with: ops))
            }.value
            progress.endWithoutCheck(at: WorkPlace.pack(check.id))
            guard packPreviewID == id else { return }
            packPreviewID = nil
            guard generation == checkGeneration, page == selection, canReviewPack, check.matches(lock, packs: packs),
                  tool == mergeAssistant else { return }
            switch result {
            case .choose(let review): packConflictReview = review
            case .confirm(let plan):
                if !planUsesOldFolders(plan) { proposal = plan }
            }
        }
    }

    /// Only an online check can trigger background writes. A user review or
    /// a more recent check takes precedence before starting each transaction.
    func processPackChecks(_ checks: [PackCheck], generation: Int) async {
        let requested = requestedPackID
        requestedPackID = nil
        for check in checks where !check.needsReview { packIssues[check.id] = nil }
        if let requested {
            guard canReviewPack, selection == .updates else { return }
            guard let check = checks.first(where: { $0.id == requested }) else {
                fail(L("無法核對完整的技能包，請檢視更新檢查結果。"))
                return
            }
            if check.needsReview { previewSync(check) }
            else { showToast(L("技能包已是最新版本。"), on: .page(.updates), kind: .note) }
            return
        }
        var wrote = false
        for check in checks where check.needsReview {
            guard generation == checkGeneration, canReviewPack else { break }
            guard check.pack.settings.policy == .automatic || check.hasExpired else { continue }
            let ops = operations
            let tool = mergeAssistant
            let plan = await tracked(L("正在準備技能包更新…"), priority: .utility, at: WorkPlace.pack(check.id)) {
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
            let result = await tracked(plan.title, priority: .utility, writing: true, at: WorkPlace.pack(check.id)) { Result { try ops.execute(plan) } }.value
            isWriting = false
            wrote = true
            if case .failure(let error) = result {
                packIssues[check.id] = error.localizedDescription
                break
            }
            packIssues[check.id] = nil
        }
        if wrote { await refresh() }
    }
}
