import Foundation
import SwiftUI
import TackroomKit

extension AppModel {
    // MARK: Projects

    func addProject(_ url: URL) {
        let path = url.standardizedFileURL.path
        if let existing = projects.first(where: { $0.path == path }) {
            selection = .project(existing.id)
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        var project = projectReceipts.project(at: path, registered: projects)
        project.bookmark = Project.makeBookmark(for: url)
        let next = (projects + [project]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let page = selection
        saveProjects(next, scopedURL: scoped ? url : nil) {
            if self.selection == page { self.selection = .project(project.id) }
            Task { await self.refresh() }
        }
    }

    func relocateProject(_ id: UUID, to url: URL) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        var next = projects
        next[index].path = url.standardizedFileURL.path
        next[index].name = url.lastPathComponent
        next[index].bookmark = Project.makeBookmark(for: url)
        saveProjects(next, scopedURL: scoped ? url : nil) {
            Task { await self.refresh() }
        }
    }

    func removeProject(_ id: UUID) {
        saveProjects(projects.filter { $0.id != id }) {
            self.projectScans[id] = nil
            self.updates.removeAll { $0.project?.id == id }
            if self.selection == .project(id) { self.selection = .overview }
            if self.updateTimerStarted { self.checkUpdates(fetch: false) }
        }
    }

    private func saveProjects(_ next: [Project], scopedURL: URL? = nil, then publish: @escaping @MainActor () -> Void) {
        guard !isWriting else {
            scopedURL?.stopAccessingSecurityScopedResource()
            fail(L("請等候目前的變更完成。"))
            return
        }
        let ops = operations, prior = projects, list = projectList, place = progress.takePressed()
        isWriting = true
        Task {
            defer { scopedURL?.stopAccessingSecurityScopedResource() }
            let failure = await tracked(L("正在儲存專案清單…"), writing: true, at: place) { () -> ([Project], String)? in
                do { try ops.saveProjects(next, replacing: prior); return nil }
                catch { return (list.load(), error.localizedDescription) }
            }.value
            isWriting = false
            if let (disk, reason) = failure {
                projects = disk
                fail(L("無法儲存專案清單：\(reason)"))
            } else {
                projects = next
                publish()
            }
        }
    }
}
