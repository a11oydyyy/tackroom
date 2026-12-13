import Combine
import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor struct ToggleRefreshTests {
    @Test func globalSwitchRefreshesPlacementsWithoutCheckingForUpdates() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, defaults: nil)
        defer { model.changeTask?.cancel(); model.watcher = nil; model.usageTimer?.cancel() }
        let name = "switch-test"
        let source = box.url(name)
        let harness = DefaultAdapters.codex.id
        let link = box.url(".codex/skills/" + name)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: Test\n---\nBody."
            .write(to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let ops = model.operations
        try Paths.$scopedHome.withValue(box.root) {
            try ops.execute(ops.planAdd(SkillFinder.find(in: source.path), harnesses: [harness], source: "local:"))
        }
        let project = Project(name: "Demo", path: source.path)
        try model.projectList.save([project])
        model.projects = [project]
        model.updateTimerStarted = true
        var readInitialMCP = false
        let initial = model.$mcpServers.dropFirst().sink { _ in readInitialMCP = true }
        await model.refresh()
        func visible(in results: [HarnessResult]) -> Bool {
            results.first { $0.id == harness }?.placements.contains { $0.copy.name == name } == true
        }
        let ready = ContinuousClock.now + .seconds(10)
        while (!readInitialMCP || model.watcher == nil || model.updateCheckInFlight) && ContinuousClock.now < ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(750))
        await model.changeTask?.value
        while model.updateCheckInFlight && ContinuousClock.now < ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        initial.cancel()
        try #require(readInitialMCP && model.watcher != nil && !model.isScanning && !model.updateCheckInFlight)
        try #require(visible(in: model.globalResults))
        try #require(visible(in: model.projectScans[project.id]?.results ?? []))
        let generation = model.checkGeneration
        var fullScans = 0
        var mcpReads = 0
        var placements = 0
        let scans = model.$lastScan.dropFirst().sink { _ in fullScans += 1 }
        let mcp = model.$mcpServers.dropFirst().sink { _ in mcpReads += 1 }
        let results = model.$globalResults.dropFirst().sink { _ in placements += 1 }
        defer { scans.cancel(); mcp.cancel(); results.cancel() }

        model.toggle(name, harness: harness, on: false, in: .global)
        for _ in 0..<300 where model.proposal == nil { try await Task.sleep(for: .milliseconds(20)) }
        let plan = try #require(model.proposal)
        #expect(FileManager.default.fileExists(atPath: link.path))
        #expect(ops.store.readLock().skills[name]?.harnesses == [harness])
        try #require(plan.blocker == nil)
        model.confirmProposal(plan)
        let deadline = ContinuousClock.now + .seconds(10)
        while (model.isWriting || visible(in: model.globalResults)) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .seconds(2))
        #expect(model.errorMessage == nil)
        #expect(!model.isWriting)
        #expect(ops.store.readLock().skills[name]?.harnesses == [])
        #expect(model.lock.skills[name]?.harnesses == [])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(!visible(in: model.globalResults))
        #expect(!visible(in: model.projectScans[project.id]?.results ?? []))
        #expect(model.activity.first?.title == plan.title)
        print("SWITCH full=\(fullScans) mcp=\(mcpReads) check=\(model.checkGeneration - generation) placements=\(placements)")
        #expect(fullScans == 0)
        #expect(mcpReads == 0)
        #expect(model.checkGeneration == generation)
        #expect(placements == 1)
    }

    @Test func switchPreviewsSupersedeEachOtherAndNavigationCancelsPreparation() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, defaults: nil)
        let harness = DefaultAdapters.codex.id
        model.toggle("first", harness: harness, on: true, in: .global)
        model.toggle("second", harness: harness, on: false, in: .global)
        #expect(model.pendingToggle == ToggleChange(name: "second", harness: harness, on: false))
        for _ in 0..<200 where model.proposal == nil { try await Task.sleep(for: .milliseconds(10)) }
        let plan = try #require(model.proposal)
        #expect(plan.op == .toggle(name: "second", harness: harness, on: false))
        #expect(model.pendingToggle == nil)
        model.cancelProposal(plan)
        model.toggle("third", harness: harness, on: true, in: .global)
        model.selection = .activity
        #expect(model.pendingToggle == nil)
        await Task.yield()
        #expect(model.proposal == nil)
        #expect(!model.isWriting)
    }

    @Test func sharedSwitchReresolvesShadowedProjectCopies() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let project = Project(name: "Demo", path: box.url("work").path)
        let agents = [DefaultAdapters.claudeCode, DefaultAdapters.opencode, DefaultAdapters.codex]
        try Paths.$scopedHome.withValue(box.root) {
            for root in [".claude/skills", "work/.claude/skills"] {
                let folder = box.url(root + "/example")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try "---\nname: example\ndescription: Test\n---\nBody."
                    .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            }
            let before = Inventory.scan(project: project, adapters: agents).1
            let local = try #require(before.first?.placements.first { $0.scope == .project })
            #expect(!local.state.isActive)
            try FileManager.default.removeItem(at: box.url(".claude/skills/example"))
            let refresh = GlobalSwitchRefresh(harnesses: [DefaultAdapters.claudeCode.id], adapters: agents, previous: before)
            let updated = refresh.applying(to: before, in: project)
            #expect(updated == Inventory.scan(project: project, adapters: agents).1)
            #expect(updated.first?.placements.first { $0.scope == .project }?.state.isActive == true)
        }
    }

    @Test func externalEditsDuringAWriteStillTriggerAFullRefresh() async throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, defaults: nil)
        defer { model.changeTask?.cancel(); model.watcher = nil; model.usageTimer?.cancel() }
        let source = box.url("external")
        let target = box.url(".codex/skills")
        for dir in [source, target] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "---\nname: external\ndescription: Test\n---\nBody."
            .write(to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        model.updateTimerStarted = true
        await model.refresh()
        for _ in 0..<200 where model.watcher == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.watcher != nil)
        model.isWriting = true
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/bin/cp")
        copy.arguments = ["-R", source.path, target.path]
        try copy.run()
        copy.waitUntilExit()
        try #require(copy.terminationStatus == 0)
        for _ in 0..<200 where model.changeTask == nil { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.changeTask != nil)
        model.isWriting = false
        let deadline = ContinuousClock.now + .seconds(10)
        while model.singleGroup(named: "external", in: .global) == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.singleGroup(named: "external", in: .global) != nil)
    }

    @Test func switchesRefreshDependentLinksInOtherAgentsAndProjects() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let project = Project(name: "Demo", path: box.url("work").path)
        let agents = [DefaultAdapters.claudeCode, DefaultAdapters.codex]
        try Paths.$scopedHome.withValue(box.root) {
            let fm = FileManager.default
            let source = box.url("source")
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            try "---\nname: sample\ndescription: Test\n---\nBody."
                .write(to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            let switched = box.url(".claude/skills/sample")
            for root in [".claude/skills", ".codex/skills", "work/.claude/skills"] {
                let folder = box.url(root)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let path = folder.appendingPathComponent("sample")
                try fm.createSymbolicLink(at: path, withDestinationURL: path == switched ? source : switched)
            }
            for enabled in [false, true] {
                let global = Inventory.scan(adapters: agents)
                let local = Inventory.scan(project: project, adapters: agents).1
                if enabled { try fm.createSymbolicLink(at: switched, withDestinationURL: source) }
                else { try fm.removeItem(at: switched) }
                let refresh = GlobalSwitchRefresh(harnesses: [DefaultAdapters.claudeCode.id], adapters: agents, previous: global)
                #expect(refresh.applying(to: global) == Inventory.scan(adapters: agents))
                #expect(refresh.applying(to: local, in: project) == Inventory.scan(project: project, adapters: agents).1)
            }
        }
    }
}
