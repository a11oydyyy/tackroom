import Foundation
import Testing
@testable import TackroomKit

struct SkillOrderTests {
    private let early = Date(timeIntervalSince1970: 10)
    private let late = Date(timeIntervalSince1970: 20)

    private func skill(_ name: String, pin: Int? = nil, usage: Int? = 0,
                       added: Date? = nil, modified: Date? = nil) -> SkillOrder {
        SkillOrder(name: name, pinIndex: pin, usageCount: usage, addedDate: added, modifiedDate: modified)
    }

    private func order(_ skills: [SkillOrder], by sort: SkillSort, reversed: Bool = false) -> [String] {
        skills.sorted { $0.precedes($1, sort: sort, reversed: reversed) }.map(\.name)
    }

    @Test func defaultSortUsesUsageAndIgnoresDirection() {
        let rows = [skill("skill10", usage: 2), skill("skill2", usage: 2), skill("skill1")]
        #expect(order(rows, by: .smart) == ["skill2", "skill10", "skill1"])
        #expect(order(rows, by: .smart, reversed: true) == ["skill2", "skill10", "skill1"])
    }

    @Test func nameSortUsesNaturalOrderInBothDirections() {
        let rows = [skill("skill10", usage: 2), skill("skill2", usage: 1)]
        #expect(order(rows, by: .name) == ["skill2", "skill10"])
        #expect(order(rows, by: .name, reversed: true) == ["skill10", "skill2"])
        #expect(!rows[0].precedes(rows[0], sort: .name, reversed: true))
    }

    @Test func usageSortKeepsNameTiesAscendingInBothDirections() {
        let rows = [skill("skill10", usage: 2), skill("skill2", usage: 2), skill("skill1")]
        #expect(order(rows, by: .usage) == ["skill2", "skill10", "skill1"])
        #expect(order(rows, by: .usage, reversed: true) == ["skill1", "skill2", "skill10"])
    }

    @Test func unknownUsageFollowsRealCountsInEitherDirection() {
        let rows = [skill("missing10", usage: nil), skill("missing2", usage: nil),
                    skill("zero"), skill("used", usage: 3)]
        #expect(order(rows, by: .usage) == ["used", "zero", "missing2", "missing10"])
        #expect(order(rows, by: .usage, reversed: true) == ["zero", "used", "missing2", "missing10"])
    }

    @Test func datesUseTheChosenFieldWithStableNameTiesAndMissingDates() {
        let rows = [
            skill("skill10", added: late, modified: early),
            skill("skill2", added: late, modified: early),
            skill("skill1", added: early, modified: late),
            skill("missing10"), skill("missing2"),
        ]
        #expect(order(rows, by: .installed) == ["skill2", "skill10", "skill1", "missing2", "missing10"])
        #expect(order(rows, by: .installed, reversed: true) == ["missing2", "missing10", "skill1", "skill2", "skill10"])
        #expect(order(rows, by: .modified) == ["skill1", "skill2", "skill10", "missing2", "missing10"])
        #expect(order(rows, by: .modified, reversed: true) == ["missing2", "missing10", "skill2", "skill10", "skill1"])
    }

    @Test(arguments: SkillSort.allCases, [false, true])
    func pinsAlwaysUsePinOrder(sort: SkillSort, reversed: Bool) {
        let rows = [skill("b", pin: 1, usage: 1, added: early, modified: early),
                    skill("a", usage: 2, added: late, modified: late), skill("z", pin: 0)]
        #expect(order(rows, by: sort, reversed: reversed) == ["z", "b", "a"])
    }
}
