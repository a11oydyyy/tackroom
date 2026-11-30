import Foundation
import Testing
@testable import TackroomKit

@Suite struct AgentLookupsTests {
    @Test func skillReaderRejectsEscapesPrivateFilesAndNonText() throws {
        let box = try Sandbox()
        let path = try box.skill("skills", "readable")
        let skill = URL(fileURLWithPath: path)
        let outside = box.root.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outside)
        try Data("inside".utf8).write(to: skill.appendingPathComponent("notes.txt"))
        try Data("private".utf8).write(to: skill.appendingPathComponent(".env.test"))
        try Data([0, 65, 0, 66]).write(to: skill.appendingPathComponent("binary"))
        try Data(repeating: 65, count: 256 * 1024 + 1).write(to: skill.appendingPathComponent("large.txt"))
        try box.link("skills/readable/link-out", to: outside.path)
        try box.link("skills/readable/link-private", to: ".env.test")
        try box.link("skills/readable/link-in", to: "notes.txt")
        func read(_ file: String? = nil) throws -> SkillReader.Contents {
            try SkillReader.read(name: "readable", at: path, scope: .global, managed: false, file: file)
        }
        let contents = try read()
        #expect(contents.text.contains("name: readable"))
        #expect(contents.files.first { $0.path == "notes.txt" }?.size == 6)
        for file in [".env.test", "link-out", "link-private", "link-in"] {
            let entry = try #require(contents.files.first { $0.path == file })
            #expect(entry.withheld == true && entry.size == nil)
        }
        for file in ["../outside.txt", "notes.txt/../SKILL.md", outside.path, "link-out", ".env.test", "link-private", "link-in"] {
            #expect(throws: TackroomError.self) { try read(file) }
        }
        #expect(throws: TackroomError.self) { try read("binary") }
        #expect(throws: TackroomError.self) { try read("large.txt") }
    }

    @Test func flatSkillAndTruncationUseLogicalSkillFile() throws {
        let box = try Sandbox()
        let file = box.root.appendingPathComponent("example.md")
        let text = String(repeating: "a", count: 256 * 1024 - 1) + "時"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let contents = try SkillReader.read(name: "example", at: file.path, scope: .global, managed: true)
        #expect(contents.files.map(\.path) == ["SKILL.md"])
        #expect(contents.files.first?.size == text.utf8.count)
        #expect(contents.text.utf8.count == 256 * 1024 - 1)
        #expect(contents.note != nil)
        #expect(throws: TackroomError.self) {
            try SkillReader.read(name: "example", at: file.path, scope: .global, managed: true, file: "example.md")
        }
    }

    @Test func flatMarkdownMustBeDirectUnlessTheLockfileSuppliesItsSource() throws {
        let box = try Sandbox()
        let outside = box.root.appendingPathComponent("external.txt")
        try "external text".write(to: outside, atomically: true, encoding: .utf8)
        try box.link("skills/one.md", to: outside.path)
        #expect(throws: TackroomError.self) {
            try SkillReader.read(name: "one", at: box.path("skills/one.md"), scope: .global, managed: false)
        }
        try "plain Markdown".write(toFile: box.path("skills/two.md"), atomically: true, encoding: .utf8)
        #expect(try SkillReader.read(name: "two", at: box.path("skills/two.md"), scope: .global, managed: false).text == "plain Markdown")
        #expect(try SkillReader.read(name: "one", at: outside.path, scope: .global, managed: true).text == "external text")
        #expect(throws: TackroomError.self) {
            try SkillReader.read(name: "one", at: box.path("skills/one.md"), scope: .global, managed: true)
        }
    }

    @Test func hardLinkedDocumentsAreWithheldEvenUnderAnOrdinaryName() throws {
        let box = try Sandbox()
        let folder = try box.skill("skills", "one")
        let outside = box.root.appendingPathComponent("private.txt")
        try Data("fixture credential".utf8).write(to: outside)
        try FileManager.default.linkItem(atPath: outside.path, toPath: folder + "/notes.txt")
        func read(_ file: String? = nil) throws -> SkillReader.Contents {
            try SkillReader.read(name: "one", at: folder, scope: .global, managed: false, file: file)
        }
        let notes = try #require(try read().files.first { $0.path == "notes.txt" })
        #expect(notes.withheld == true && notes.size == nil)
        #expect(throws: TackroomError.self) { try read("notes.txt") }
    }

    @Test func retargetedUnmanagedEntranceMustStillIdentifyTheRequestedSkill() throws {
        let box = try Sandbox()
        let good = try box.skill("original", "one")
        let other = try box.skill("outside", "other")
        try "held elsewhere".write(toFile: other + "/notes.txt", atomically: true, encoding: .utf8)
        try box.link("skills/one", to: good)
        func read(_ file: String? = nil) throws -> SkillReader.Contents {
            try SkillReader.read(name: "one", at: box.path("skills/one"), scope: .global, managed: false, file: file)
        }
        #expect(try read().text.contains("name: one"))
        try box.link("original/one/alias", to: other)
        #expect(throws: TackroomError.self) { try read("alias/notes.txt") }
        try FileManager.default.removeItem(atPath: box.path("skills/one"))
        try box.link("skills/one", to: other)
        #expect(throws: TackroomError.self) { try read("notes.txt") }
        try "no name".write(toFile: other + "/SKILL.md", atomically: true, encoding: .utf8)
        #expect(throws: TackroomError.self) { try read() }
        try "no name".write(toFile: good + "/SKILL.md", atomically: true, encoding: .utf8)
        #expect(try SkillReader.read(name: "one", at: good, scope: .global, managed: false).text == "no name")
    }

    @Test func fileListStopsAtThreeHundredEntries() throws {
        let box = try Sandbox()
        let folder = URL(fileURLWithPath: try box.skill("skills", "crowded"))
        for i in 0..<301 { try Data().write(to: folder.appendingPathComponent("\(i).txt")) }
        let contents = try SkillReader.read(name: "crowded", at: folder.path, scope: .global, managed: false)
        #expect(contents.files.count == 300)
    }

    @Test func activityFiltersExactNamesIncludingUndoAndRenameBeforeApplyingLimit() throws {
        let box = try Sandbox()
        let store = Store(root: box.root.appendingPathComponent("store"))
        try store.ensureExists()
        func commit(_ title: String, _ op: JournalOp) throws -> String {
            try store.git.run(["commit", "--allow-empty", "-m", ActivityEntry.message(title: title, actor: "gui", op: op)])
            return try store.git.run(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let rename = try commit("rename", .update(name: "before", renamedTo: "after"))
        let undo = try commit("undo", .undo(of: rename))
        _ = try commit("unrelated", .add(name: "before-extra"))
        let matches = Activity.recent(store: store, skill: "before", limit: 2)
        #expect(matches.map(\.id) == [undo, rename])
        #expect(matches.map(\.skillNames) == [["before", "after"], ["before", "after"]])
        #expect(matches.last?.undone == true)
        #expect(matches.allSatisfy { !$0.canUndo })
        #expect(Activity.recent(store: store, skill: "after", limit: 1).map(\.id) == [undo])
        #expect(Activity.recent(store: store, skill: "Before").isEmpty)
    }
}
