import Foundation
import Testing
@testable import TackroomKit
@testable import TackroomApp

struct ProposalUpdateReviewTests {
    @Test func openingProposalOnlySelectsItsExactVersionAndChecksCacheWhenAbsent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func candidate(_ hash: String) -> UpdateCandidate {
            UpdateCandidate(name: "one", fromCommit: "a", toCommit: hash, newPath: root.path, oldPath: root.path,
                            newHash: hash, upstreamReceiptHash: "same",
                            localHash: "local", reviewedLocal: "reviewed", local: .none)
        }
        let a = candidate("requested"), b = candidate("newer")
        #expect(a.versionKey == b.versionKey)
        let request = ProposalUpdateReview(name: "one", version: a.newHash)
        let alreadyThere = await request.load(from: [b, a]) {
            Issue.record("A matching in-memory update should not trigger a recheck")
            return UpdateCheckResult()
        }
        #expect(alreadyThere == .found(a))
        let foundInCache = await request.load(from: [b]) {
            #expect(!Thread.isMainThread)
            var result = UpdateCheckResult()
            result.updates = [a]
            return result
        }
        #expect(foundInCache == .found(a))
        let gone = await request.load(from: [b]) {
            var result = UpdateCheckResult()
            result.updates = [b]
            return result
        }
        #expect(gone == .blocked(L("請求中的更新版本已過期，請重新送出請求。")))
    }
}
