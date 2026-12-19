import SwiftUI
import Foundation
import TackroomKit

extension AppModel {
    var visibleAdapters: [HarnessAdapter] { adapters.filter { agentVisibility[$0.id] != false } }

    func showsStoredSkill(_ name: String) -> Bool {
        guard let entry = lock.skills[name] else { return true }
        let agents = entry.harnesses + (entry.projectDeployments ?? []).map(\.harness)
        return agents.isEmpty || agents.contains { agentVisibility[$0] != false }
    }

    func setVisibility(_ value: Bool?, for id: String) {
        var next = agentVisibility
        next[id] = value
        let state = home.appendingPathComponent(".tackroom")
        do {
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: state.appendingPathComponent("agent-visibility.json"), options: .atomic)
            withAnimation(Theme.ease) { agentVisibility = next }
            if selection == .agent(id), !installedAdapters.contains(where: { $0.id == id }) {
                selection = .overview
            }
            selectedSkills.removeAll()
            recomputeUnused()
        } catch {
            fail(error.localizedDescription)
        }
    }
}
