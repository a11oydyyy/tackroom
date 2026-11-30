import Foundation
import SwiftUI
import TackroomKit

extension AppModel {
    // MARK: Projects

    func addProject(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let path = url.standardizedFileURL.path
        if let existing = projects.first(where: { $0.path == path }) {
            selection = .project(existing.id)
            return
        }
        var project = projectReceipts.project(at: path, registered: projects)
        project.bookmark = Project.makeBookmark(for: url)
        projects.append(project)
        projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        save()
        selection = .project(project.id)
        Task { await refresh() }
    }

    func relocateProject(_ id: UUID, to url: URL) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        projects[index].path = url.standardizedFileURL.path
        projects[index].name = url.lastPathComponent
        projects[index].bookmark = Project.makeBookmark(for: url)
        save()
        Task { await refresh() }
    }

    func removeProject(_ id: UUID) {
        projects.removeAll { $0.id == id }
        projectScans[id] = nil
        updates.removeAll { $0.project?.id == id }
        if selection == .project(id) { selection = .overview }
        save()
        if updateTimerStarted { checkUpdates(fetch: false) }
    }

    func save() {
        do { try projectList.save(projects) } catch { errorMessage = L("無法儲存專案清單：\(error.localizedDescription)") }
    }
}
