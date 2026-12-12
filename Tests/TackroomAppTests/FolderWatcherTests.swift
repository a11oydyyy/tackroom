import CoreServices
import Foundation
import TackroomKit
import Testing
@testable import TackroomApp

struct FolderWatcherTests {
    private actor Counter {
        var value = 0
        func increment() { value += 1 }
    }

    @Test func missingGlobalTargetsUseAnAncestorWithoutMatchingSiblingWrites() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let gemini = root.appendingPathComponent(".gemini")
        let legacy = gemini.appendingPathComponent("antigravity")
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let settings = gemini.appendingPathComponent("settings.json")
        try Data("{}".utf8).write(to: settings)

        let path = try #require(Paths.realpath(gemini.path))
        let locations = FolderWatcher.Locations.resolve([
            settings.path, gemini.appendingPathComponent("skills").path,
            gemini.appendingPathComponent("config").path, legacy.appendingPathComponent("skills").path
        ], projectRoots: [], home: root)
        #expect(locations.anchors == [path, path + "/antigravity"])
        #expect(!locations.targets.contains(path))
        let created = UInt32(kFSEventStreamEventFlagItemCreated)
        let modified = UInt32(kFSEventStreamEventFlagItemModified)
        #expect(locations.matches(path + "/skills", flags: created))
        #expect(locations.matches(path + "/config/plugins/example", flags: created))
        #expect(locations.matches(path + "/settings.json", flags: modified))
        #expect(locations.matches(path + "/antigravity", flags: created))
        #expect(!locations.matches(path, flags: modified))
        #expect(!locations.matches(path + "/cli.log", flags: modified))
        #expect(!locations.matches(path + "/antigravity/brain/session.json", flags: created))
        #expect(!locations.matches(path + "/skills-old", flags: created))
    }

    @Test func symlinksMatchBothReplacementAndDestinationEdits() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let gemini = root.appendingPathComponent(".gemini")
        let external = root.appendingPathComponent("external")
        let skills = external.appendingPathComponent("skills")
        try fm.createDirectory(at: gemini, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: skills, withIntermediateDirectories: true)
        let settings = external.appendingPathComponent("settings.json")
        try Data("{}".utf8).write(to: settings)
        let settingsLink = gemini.appendingPathComponent("settings.json")
        let skillsLink = gemini.appendingPathComponent("skills")
        try fm.createSymbolicLink(at: settingsLink, withDestinationURL: settings)
        try fm.createSymbolicLink(at: skillsLink, withDestinationURL: skills)

        let locations = FolderWatcher.Locations.resolve([settingsLink.path, skillsLink.path], projectRoots: [], home: root)
        let linkParent = try #require(Paths.realpath(gemini.path))
        let targetParent = try #require(Paths.realpath(external.path))
        #expect(locations.anchors == [linkParent, targetParent, targetParent + "/skills"])
        let renamed = UInt32(kFSEventStreamEventFlagItemRenamed)
        let modified = UInt32(kFSEventStreamEventFlagItemModified)
        #expect(locations.matches(linkParent + "/settings.json", flags: renamed))
        #expect(locations.matches(linkParent + "/skills", flags: renamed))
        #expect(locations.matches(targetParent + "/settings.json", flags: modified))
        #expect(locations.matches(targetParent + "/skills/example/SKILL.md", flags: modified))
        #expect(!locations.matches(linkParent + "/cli.log", flags: modified))
    }

    @Test func intermediateSymlinksMatchReplacementAndDestinationEdits() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let gemini = home.appendingPathComponent(".gemini")
        let config = root.appendingPathComponent("external-config")
        let plugin = root.appendingPathComponent("external-plugin")
        let skills = plugin.appendingPathComponent("skills")
        try fm.createDirectory(at: gemini, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: config, withIntermediateDirectories: true)
        try fm.createDirectory(at: skills, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: gemini.appendingPathComponent("config"), withDestinationURL: config)
        try fm.createSymbolicLink(at: config.appendingPathComponent("plugin"), withDestinationURL: plugin)

        let locations = FolderWatcher.Locations.resolve([gemini.appendingPathComponent("config/plugin/skills").path], home: home)
        let geminiPath = try #require(Paths.realpath(gemini.path))
        let configPath = try #require(Paths.realpath(config.path))
        let skillsPath = try #require(Paths.realpath(skills.path))
        #expect(locations.anchors == [geminiPath, configPath, skillsPath])
        let renamed = UInt32(kFSEventStreamEventFlagItemRenamed)
        let modified = UInt32(kFSEventStreamEventFlagItemModified)
        #expect(locations.matches(geminiPath + "/config", flags: renamed))
        #expect(locations.matches(configPath + "/plugin", flags: renamed))
        #expect(locations.matches(skillsPath + "/example/SKILL.md", flags: modified))
        #expect(!locations.matches(configPath + "/worker.log", flags: modified))
    }

    @Test func missingGlobalTargetsRequireAnAncestorStrictlyInsideHome() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let gemini = home.appendingPathComponent(".gemini")
        let neighbor = root.appendingPathComponent("home-neighbor")
        try fm.createDirectory(at: gemini, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: neighbor, withIntermediateDirectories: true)
        let missingSkills = home.appendingPathComponent(".agents/skills").path
        let locations = FolderWatcher.Locations.resolve([
            missingSkills, gemini.appendingPathComponent("skills").path,
            root.appendingPathComponent("outside/skills").path, neighbor.appendingPathComponent("skills").path,
        ], projectRoots: [], home: home)
        let directory = try #require(Paths.realpath(gemini.path))
        #expect(locations.anchors == [directory])
        #expect(locations.targets == [directory + "/skills"])

        // A file right in home would anchor the stream at home itself: left out.
        let dotfile = home.appendingPathComponent(".claude.json")
        try "{}".write(to: dotfile, atomically: true, encoding: .utf8)
        let inHome = FolderWatcher.Locations.resolve([dotfile.path, home.path], projectRoots: [], home: home)
        #expect(inHome.anchors.isEmpty)
        #expect(inHome.targets.isEmpty)

        let project = FolderWatcher.Locations.resolve([], projectRoots: [missingSkills], home: home)
        let homePath = try #require(Paths.realpath(home.path))
        #expect(project.anchors == [homePath])
        #expect(project.targets == [homePath + "/.agents/skills"])
    }

    @Test func pluginPatternsMatchNewInputsWithoutMatchingUnrelatedFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = root.appendingPathComponent(".gemini/config")
        try fm.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let locations = FolderWatcher.Locations.resolve([
            config.appendingPathComponent("plugins/*/mcp_config.json").path,
            config.appendingPathComponent("plugins/*/skills").path,
        ], projectRoots: [], home: root)
        let directory = try #require(Paths.realpath(config.path))
        #expect(locations.anchors == [directory])
        let created = UInt32(kFSEventStreamEventFlagItemCreated)
        let modified = UInt32(kFSEventStreamEventFlagItemModified)
        #expect(locations.matches(directory + "/plugins", flags: created))
        #expect(locations.matches(directory + "/plugins/example", flags: created))
        #expect(locations.matches(directory + "/plugins/example/mcp_config.json", flags: modified))
        #expect(locations.matches(directory + "/plugins/example/skills/one/SKILL.md", flags: modified))
        #expect(!locations.matches(directory + "/plugins/example/worker.log", flags: created))
        #expect(!locations.matches(directory + "/plugins/.hidden/mcp_config.json", flags: modified))
    }

    @Test @MainActor func missingProjectSkillRootIsObservedAcrossCreationAndRemoval() async throws {
        let fm = FileManager.default
        let project = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: project) }
        let skills = project.appendingPathComponent(".agents/skills")
        let events = Counter()
        let watcher = FolderWatcher { Task { await events.increment() } }
        #expect(watcher.watch([], projectRoots: [skills.path], home: project))
        #expect(watcher.needsCatchUp)
        #expect(!watcher.watch([], projectRoots: [skills.path], home: project))
        func received(after prior: Int) async throws -> Bool {
            for _ in 0..<80 {
                if await events.value > prior { return true }
                try await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        try fm.createDirectory(at: skills, withIntermediateDirectories: true)
        #expect(try await received(after: 0))
        #expect(watcher.watch([], projectRoots: [skills.path], home: project))
        let before = await events.value
        try fm.removeItem(at: skills)
        #expect(try await received(after: before))
        #expect(watcher.watch([], projectRoots: [], home: project) == false)
        #expect(!watcher.needsCatchUp)
    }
}
