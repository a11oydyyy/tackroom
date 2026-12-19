import Testing
import TackroomKit
@testable import TackroomApp

struct ControlFeedbackTests {
    @Test func inactiveControlsIgnorePointerAndPendingPress() {
        for hover in [false, true] {
            for press in [false, true] {
                #expect(ControlFeedback.resolve(enabled: false, hovering: hover, pressed: press) == .idle)
            }
        }
    }

    @Test func releaseFollowsPointerAndKeyboardPressNeedsNoHover() {
        for hover in [false, true] {
            let pressed = ControlFeedback.resolve(enabled: true, hovering: hover, pressed: true)
            let released = ControlFeedback.resolve(enabled: true, hovering: hover, pressed: false)
            #expect(pressed == .pressed)
            #expect(pressed.depth(reduceMotion: false) == 1)
            #expect(pressed.depth(reduceMotion: true) == 0)
            #expect(released == (hover ? .hover : .idle))
            #expect(released.depth(reduceMotion: false) == 0)
        }
    }

    @Test func findingsExplainConsequencesWithoutRepeatingTheTitle() {
        #expect(Words.riskWhy(L("涉及網路連線的指令")).isEmpty)
        #expect(Words.riskWhy(L("涉及專案以外的路徑")).isEmpty)
        #expect(Words.riskWhy(L("說明文字新增強制性指令")).isEmpty)
        #expect(!Words.riskWhy(L("新增可執行檔或指令碼")).isEmpty)
    }
}
