import SwiftUI

/// What is picked in the list. Kept apart from the model: it changes with every
/// click, and most of the window (the sidebar, the rows' contents, the menus)
/// looks the same whatever is picked. Views that show the selection observe
/// this; set it through the model (`model.selectedSkill` and so on), which
/// keeps the rules between its parts.
@MainActor
final class Picks: ObservableObject {
    struct Now: Equatable {
        var skill: String?
        /// Several skills picked with ⌘/⇧-click; empty or one means normal single selection.
        var skills: Set<String> = []
        var pack: String?
        var doc: String?
    }

    /// 快速連選時，先讓清單回應。略過的列不啟動文件、健檢與版本比較。
    private var lastPick: ContinuousClock.Instant?
    private(set) var detailDelay: Duration = .milliseconds(8)
    @Changing var now = Now() {
        didSet {
            guard now.skill != oldValue.skill else { return }
            let instant = ContinuousClock.now
            let rapid = lastPick.map { instant - $0 < .milliseconds(75) } ?? false
            detailDelay = .milliseconds(rapid ? 36 : 8)
            lastPick = now.skill == nil ? nil : instant
        }
    }
}

extension AppModel {
    var selectedPackID: String? {
        get { picks.now.pack }
        set { picks.now.pack = newValue }
    }

    // Picking a skill, several or a document lets go of the pack.
    var selectedSkill: String? {
        get { picks.now.skill }
        set { pick { $0.skill = newValue; if newValue != nil { $0.pack = nil } } }
    }

    var selectedSkills: Set<String> {
        get { picks.now.skills }
        set { pick { $0.skills = newValue; if !newValue.isEmpty { $0.pack = nil } } }
    }

    var selectedDoc: String? {
        get { picks.now.doc }
        set { pick { $0.doc = newValue; if newValue != nil { $0.pack = nil } } }
    }

    var isMultiSelecting: Bool { selectedSkills.count > 1 }

    /// Only this skill, as a plain click on its row leaves it; announced once.
    func pickOnly(_ name: String?) { picks.now = Picks.Now(skill: name) }

    /// 搜尋、篩選或收起技能包後，批次操作和下一次 ⇧ 點選都只依照仍在清單中的列。
    func retainVisibleSelection(in order: [String]) {
        guard isMultiSelecting else { return }
        let remaining = order.filter(selectedSkills.contains)
        guard remaining.count > 1 else {
            pickOnly(remaining.first ?? order.first)
            return
        }
        let names = Set(remaining)
        let anchor = selectedSkill.flatMap { names.contains($0) ? $0 : nil } ?? remaining.first
        picks.now = Picks.Now(skill: anchor, skills: names)
    }

    /// Changes several parts and announces them once.
    private func pick(_ change: (inout Picks.Now) -> Void) {
        var next = picks.now
        change(&next)
        picks.now = next
    }
}
