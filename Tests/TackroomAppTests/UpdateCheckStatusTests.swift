import Testing
import TackroomKit
@testable import TackroomApp

struct UpdateCheckStatusTests {
    private let one = UpdateScopeKey(name: "one")
    private let two = UpdateScopeKey(name: "two")

    @Test func cachedComparisonCannotClearAnUnreachableSource() {
        var check = UpdateCheckStatus()
        check.recordCheck(status: [one: .failed("offline")], fetched: true)
        check.recordCheck(status: [one: .current], fetched: false)
        #expect(check.problem == "offline")
        #expect(check.statusBySkill[one] == .failed("offline"))
        check.recordCheck(status: [one: .current], fetched: true)
        #expect(check.problem == nil)
        #expect(check.failures.isEmpty)
    }

    @Test func partialFailureKeepsOtherResultsAndDropsRemovedSources() {
        var check = UpdateCheckStatus()
        check.recordCheck(status: [one: .failed("offline"), two: .update], fetched: true)
        #expect(check.problem == nil)
        #expect(check.failures == [one: "offline"])
        #expect(check.statusBySkill[two] == .update)
        check.recordCheck(status: [two: .current], fetched: false)
        #expect(check.failures.isEmpty)
        #expect(check.statusBySkill == [two: .current])
    }
    @Test func unavailableProjectDoesNotMaskGlobalSkillWithSameName() {
        let project = Project(name: "Site", path: "/unused")
        let projectSkill = UpdateScopeKey(name: "one", project: project)
        let access = UpdateScopeKey(name: nil, project: project)
        var check = UpdateCheckStatus()
        check.recordCheck(status: [one: .update, projectSkill: .failed("offline")], fetched: true)
        #expect(check.failures == [projectSkill: "offline"])
        #expect(check.statusBySkill[one] == .update)
        check.recordCheck(status: [access: .failed("could not open")], fetched: true)
        #expect(check.problem == nil)
        #expect(check.failures[access] == "could not open")
    }
}
