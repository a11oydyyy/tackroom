import Testing
@testable import TackroomApp

struct GlobalSkillSwitchTests {
    @Test func restoringRequiresAnEnabledStoredSkillMissingFromACompletedScan() {
        #expect(GlobalSkillSwitch(configured: true, stored: true, foundInGlobalScan: false) == .missingEntrance)
        #expect(GlobalSkillSwitch(configured: true, stored: true, foundInGlobalScan: nil) == .on)
        #expect(GlobalSkillSwitch(configured: true, stored: false, foundInGlobalScan: false) == .on)
        #expect(GlobalSkillSwitch(configured: true, stored: true, foundInGlobalScan: true) == .on)
        #expect(GlobalSkillSwitch(configured: false, stored: true, foundInGlobalScan: true) == .off)
    }
}
