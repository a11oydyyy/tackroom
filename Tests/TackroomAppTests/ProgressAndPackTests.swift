import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor struct ProgressAndPackTests {
    @Test func bulkPagesIncludeEachRowAndClampAfterFiltering() {
        let windows = (0..<12).map { ReviewWindow(count: 60, page: $0, limit: 5) }
        #expect(windows.flatMap(\.range) == Array(0..<60))
        #expect(ReviewWindow(count: 0, page: 4, limit: 5).range.isEmpty)
        #expect(ReviewWindow(count: 3, page: 7, limit: 5).range == 0..<3)
        #expect(ReviewWindow(count: 11, page: 8, limit: 5).range == 10..<11)
    }

    @Test func overlappingWorkRestoresPreviousTaskAndIgnoresLateReports() {
        let progress = OperationProgress()
        let first = progress.begin("first")
        let next = progress.begin("next")
        #expect(progress.current?.id == next)
        let plan = progress.begin("change", priority: .write)
        progress.report(plan, completed: 2, total: 4)
        progress.report(plan, completed: 1, total: 4)
        progress.report(plan, completed: 5, total: 4)
        progress.report(plan, completed: 4, total: 9)
        let last = progress.begin("later")
        #expect(progress.current?.id == plan)
        #expect(progress.current?.completed == 2)
        #expect(progress.current?.total == 4)
        progress.finish(next)
        progress.finish(plan)
        progress.report(plan, completed: 4, total: 4)
        #expect(progress.current?.id == last)
        progress.finish(last)
        #expect(progress.current?.id == first)
        progress.finish(first)
        #expect(progress.current == nil)
    }

    @Test func cancelledAndFailedWorkersReleaseOnlyTheirOwnProgress() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let first = model.progress.begin("existing")
        let task = model.tracked("read", priority: .background) {
            WorkProgress.report(1, of: 2)
            return Paths.home
        }
        task.cancel()
        let isolated = await task.value
        #expect(isolated == box.root)
        let result: Result<Void, Error> = await model.tracked("write", writing: true) {
            .failure(TackroomError.invalid("failed"))
        }.value
        #expect(throws: TackroomError.self) { try result.get() }
        #expect(model.progress.current?.id == first)
        model.progress.finish(first)
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.progress.current == nil)
    }

    @Test func sharedFolderCountsEachSkillOnceAndKeepsAgentSwitchesIndependent() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let agents = [DefaultAdapters.codex, DefaultAdapters.deepseek]
        let model = AppModel(home: box.root, adapters: agents, defaults: nil)
        for name in ["one", "two"] {
            let folder = box.url(".agents/skills/" + name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: Test\n---\nBody.".write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            model.lock.skills[name] = LockEntry(source: "github:acme/tools", contentHash: name,
                                                harnesses: name == "one" ? [SharedSkills.id] : [])
        }
        model.globalResults = Paths.$scopedHome.withValue(box.root) { Inventory.scan(adapters: agents, codexDisabled: []) }
        #expect(model.groups(for: .shared).count == 2)
        #expect(model.sharedCopies["two"]?.count == 1)
        #expect(!model.installedAdapters.contains { $0.id == SharedSkills.id })
        let pack = try #require(model.packs["one"])
        let scope = PackScope(pack, page: .shared, model: model)
        let shared = try #require(scope.agents.first { $0.id == SharedSkills.id })
        #expect(shared.count == "1/2")
        #expect(shared.unclaimed.map(\.name) == ["two"])
        #expect(scope.agents.filter { $0.id != shared.id && $0.viaShared == 2 && $0.enabled == 0 }.count == 2)
        let project = Project(name: "sample", path: box.root.path)
        model.projects = [project]
        #expect(!PackScope(pack, page: .project(project.id), model: model).agents.contains { $0.id == SharedSkills.id })
    }

    @Test func packSelectionDoesNotTargetAnUnrelatedSkillOrLeakBetweenScopes() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let codex = DefaultAdapters.codex
        let model = AppModel(home: box.root, adapters: [codex], defaults: nil)
        model.agentVisibility = [codex.id: true]
        for name in ["one", "two", "other"] {
            let folder = box.url(".codex/skills/" + name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: Test\n---\nBody.".write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            if name == "other" { continue }
            model.lock.skills[name] = LockEntry(source: "github:acme/tools", contentHash: name, harnesses: name == "one" ? [codex.id] : [])
        }
        model.globalResults = Paths.$scopedHome.withValue(box.root) { Inventory.scan(adapters: [codex], codexDisabled: []) }
        let pack = try #require(model.packs["one"])
        model.selectedSkill = "other"
        model.selectedSkills = ["other", "one"]
        model.previewedSkill = ("other", .overview)
        model.selectPack(pack.id)
        #expect(model.shownSkill(in: .overview) == nil)
        #expect(model.selectedSkill == nil)
        #expect(model.selectedSkills.isEmpty)
        #expect(model.previewURL == nil)
        #expect(model.selectedPack(in: .overview)?.members.count == 2)
        model.searchText = "one"
        let filtered = try #require(model.selectedPack(in: .overview))
        #expect(filtered.members.count == 1)
        #expect(filtered.managed?.members.count == 2)
        let global = PackScope(pack, page: .overview, model: model)
        #expect(global.agents.first?.count == "1/2")
        let project = Project(name: "project", path: box.root.path)
        model.projects = [project]
        #expect(PackScope(pack, page: .project(project.id), model: model).agents.first?.count == "0/2")
        #expect(PackScope(pack, page: .project(UUID()), model: model).agents.isEmpty)
        model.selectedSkill = "one"
        #expect(model.selectedPackID == nil)
        model.selectPack(pack.id)
        model.selectedDoc = "guide"
        #expect(model.selectedPackID == nil)
        model.selectPack(pack.id)
        model.selection = .global
        #expect(model.selectedPackID == nil)
    }

    @Test func latestPreviewWinsEvenIfTheOldOneCompletesLast() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let gate = DispatchSemaphore(value: 0)
        let started = AsyncStream<Void>.makeStream()
        model.propose { ops in
            started.continuation.yield()
            _ = gate.wait(timeout: .now() + 5)
            return ops.planToggle("old", harness: "codex", on: true)
        }
        for await _ in started.stream { break }
        model.propose { $0.planToggle("new", harness: "codex", on: true) }
        for _ in 0..<200 where model.proposal == nil { try await Task.sleep(for: .milliseconds(10)) }
        let second = model.proposal
        gate.signal()
        for _ in 0..<200 where model.progress.current != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(second != nil)
        #expect(model.proposal == second)
        #expect(model.progress.current == nil)
        model.proposal = nil
        model.propose { $0.planToggle("other", harness: "codex", on: true) }
        model.selection = .activity
        await Task.yield()
        #expect(model.proposal == nil)
        #expect(model.previewID == nil)
    }

    @Test func projectSaveSerializesAndDoesNotOverwriteAChangedList() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let project = Project(name: "first", path: box.root.path)
        let other = Project(name: "second", path: box.url("other").path)
        model.projects = [project]
        try model.projectList.save([project, other])
        model.removeProject(project.id)
        #expect(model.isWriting)
        model.removeProject(project.id)
        #expect(model.errorMessage != nil)
        model.errorMessage = nil
        for _ in 0..<200 where model.isWriting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isWriting)
        #expect(model.projects == [project, other])
        #expect(model.projectList.load() == [project, other])
        #expect(model.errorMessage != nil)
        #expect(model.progress.current == nil)
    }

    @Test func githubSourceButtonEscapesFileNamesAndNeverOpensOtherHosts() {
        var entry = LockEntry(source: "github:org/repo", path: "skills/a #1?", ref: "main", contentHash: "v1", harnesses: [])
        let url = entry.gitHubPage(folder: entry.path)
        #expect(url?.absoluteString == "https://github.com/org/repo/tree/main/skills/a%20%231%3F")
        entry.source = "git:https://example.com/other/repo.git"
        #expect(entry.gitHubPage(folder: nil) == nil)
    }
}
