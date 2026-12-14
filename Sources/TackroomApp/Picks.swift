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

    @Changing var now = Now()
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

    /// Changes several parts and announces them once.
    private func pick(_ change: (inout Picks.Now) -> Void) {
        var next = picks.now
        change(&next)
        picks.now = next
    }
}
