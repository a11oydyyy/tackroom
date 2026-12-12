import Combine
import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor
struct ReviewLoaderTests {
    @Test func activityOnlyShortensUpdateVersions() {
        let title = "更新 abcde12345 0123456789 → 9876543210"
        var entry = ActivityEntry(id: "123", date: Date(), actor: "gui", title: title, op: .update(name: "abcde12345"), undone: false)
        #expect(entry.displayTitle == "更新 abcde12345 0123456 → 9876543")
        #expect(entry.title == title)
        entry.op = nil
        #expect(entry.displayTitle == title)
    }

    @Test func previewPublishesLoadedAndClearedValues() async {
        let loader = ReviewLoader<String, String>()
        var changes = 0
        let subscription = loader.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        await loader.load("skill") { $0 }
        #expect(changes > 0)
        #expect(loader.value(for: "skill") == "skill")
        let loaded = changes
        await loader.load(nil) { $0 }
        #expect(changes > loaded)
        #expect(loader.value(for: "skill") == nil)
    }

    @Test func slowerPreviewCannotReplaceNewSelection() async {
        let loader = ReviewLoader<String, String>()
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let first = Task {
            await loader.load("first") { value in
                continuation.yield()
                _ = release.wait(timeout: .now() + 5)
                return value
            }
        }
        for await _ in started { break }
        await loader.load("second") { $0 }
        #expect(loader.value(for: "first") == nil)
        release.signal()
        await first.value
        #expect(loader.value(for: "second") == "second")
        #expect(loader.value(for: "third") == nil)
        await loader.load(nil) { $0 }
        #expect(loader.value(for: "second") == nil)
    }

    @Test func sameNameRequiresChoosingOneSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["a/demo", "b/demo", "other"] {
            let dir = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("body".utf8).write(to: dir.appendingPathComponent("SKILL.md"))
        }
        let skills = SkillFinder.find(in: root.path)
        try #require(skills.count == 3)
        var choices = InstallChoices(skills + skills)
        #expect(choices.skills == skills)
        #expect(choices.selected == [skills[2]])
        choices.toggle(skills[0])
        #expect(choices.selected == [skills[0], skills[2]])
        choices.toggle(skills[1])
        #expect(choices.selected == [skills[1], skills[2]])
        choices.toggle(skills[1])
        #expect(choices.selected == [skills[2]])
    }

    @Test func missingProjectDoesNotTurnIntoGlobalInstall() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("---\nname: demo\ndescription: Test\n---\n".utf8).write(to: dir.appendingPathComponent("SKILL.md"))
        let skills = SkillFinder.find(in: dir.path)
        let project = Project(name: "example", path: dir.path)
        func request(_ id: UUID?, _ target: Project?) -> InstallSelection? {
            InstallSelection(skills: skills, harnesses: ["codex"], target: id, project: target,
                             source: "local:demo", commit: nil, origins: [:])
        }
        #expect(request(nil, nil) != nil)
        #expect(request(project.id, project) != nil)
        #expect(request(project.id, nil) == nil)
        #expect(request(UUID(), project) == nil)
    }

    @Test func bothViewsPairEditsAndSeparateDistantContext() throws {
        let lines = try #require(Differ.diffLines("old\n1\n2\n3\n4\n5\nend", "new\nextra\n1\n2\n3\n4\n5\nlast"))
        let rows = DiffCard.rows(lines)
        try #require(rows.count == 8)
        #expect(rows[0]?.0?.text == "old" && rows[0]?.1?.text == "new")
        #expect(rows[1]?.0 == nil && rows[1]?.1?.text == "extra")
        #expect(rows[4] == nil)
        #expect(rows[7]?.0?.text == "end" && rows[7]?.1?.text == "last")
        #expect(ProseDiff.prose(lines).map { $0?.number } == [1, 2, 3, nil, 7, 8])
        #expect(DiffCard.rows(try #require(Differ.diffLines("abc", "abc"))).isEmpty)
    }
}
