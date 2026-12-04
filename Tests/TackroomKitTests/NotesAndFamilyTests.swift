import Foundation
import Testing
@testable import TackroomKit

struct NotesTests {
    private func book() -> (SkillNotes, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-notes-\(UUID().uuidString)/notes.json")
        return (SkillNotes(url: url), url)
    }

    @Test func writesTrimsAndSurvivesReload() throws {
        var (b, url) = book()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        try b.set("  配 figma 一起用\n\n\n\n比較快  ", for: "a", now: day)
        #expect(b.note(of: "a")?.text == "配 figma 一起用\n\n比較快")
        let again = SkillNotes(url: url)
        #expect(again == b)
        #expect(again.note(of: "a")?.date == day)
    }

    @Test func emptyTextRubsOutAndRewritingTheSameKeepsTheDate() throws {
        var (b, url) = book()
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        try b.set("x", for: "a", now: first)
        try b.set("x ", for: "a", now: first.addingTimeInterval(60))
        #expect(b.note(of: "a")?.date == first)
        try b.set("   ", for: "a")
        #expect(b.note(of: "a") == nil)
        #expect(SkillNotes(url: url).notes.isEmpty)
        // Rubbing out a note that isn't there writes nothing.
        let (empty, emptyURL) = book()
        var e = empty
        try e.set("", for: "nobody")
        #expect(!FileManager.default.fileExists(atPath: emptyURL.path))
    }

    @Test func longNotesAreCutAndFollowARename() throws {
        var (b, _) = book()
        try b.set(String(repeating: "字", count: 400), for: "old")
        #expect(b.note(of: "old")?.text.count == SkillNotes.maxLength)
        try b.renameSkill("old", to: "new")
        #expect(b.note(of: "old") == nil)
        #expect(b.note(of: "new") != nil)
    }
}

extension NotesTests {
    @Test func twoCopiesNeverWriteEachOtherBack() throws {
        var (a, url) = book()
        var b = SkillNotes(url: url)
        try a.set("from a", for: "x")
        try b.set("from b", for: "y")      // b never saw x
        try a.renameSkill("x", to: "x2")
        try b.set("again", for: "z")       // b's copy still has no x2
        let disk = SkillNotes(url: url)
        #expect(disk.note(of: "x2")?.text == "from a")
        #expect(disk.note(of: "x") == nil)
        #expect(disk.note(of: "y")?.text == "from b")
        #expect(disk.note(of: "z")?.text == "again")
    }

    @Test func anUnreadableFileIsKept() throws {
        var (b, url) = book()
        try b.set("keep me", for: "a")
        let broken = Data(#"{"a":{"text":"keep me","date":"yesterday"}}"#.utf8)
        try broken.write(to: url)
        var again = SkillNotes(url: url)
        #expect(again.notes.isEmpty)
        #expect(throws: NotesError.self) { try again.set("new", for: "b") }
        try again.renameSkill("a", to: "c")   // a rename goes on, the file stays
        #expect(try Data(contentsOf: url) == broken)
    }

    @Test func renamingOntoAnOldNoteKeepsBoth() throws {
        var (b, url) = book()
        try b.set("left behind", for: "new", now: Date(timeIntervalSince1970: 1_000))
        try b.set("moving", for: "old", now: Date(timeIntervalSince1970: 2_000))
        try b.renameSkill("old", to: "new")
        #expect(SkillNotes(url: url).note(of: "new")?.text == "left behind\n\nmoving")
        #expect(b.note(of: "old") == nil)
    }
}

extension NotesTests {
    @Test func aJoinedNoteSurvivesBeingSavedAsItIs() throws {
        var (b, url) = book()
        let first = String(repeating: "甲", count: 200), second = String(repeating: "乙", count: 200)
        try b.set(first, for: "new", now: Date(timeIntervalSince1970: 1_000))
        try b.set(second, for: "old", now: Date(timeIntervalSince1970: 2_000))
        try b.renameSkill("old", to: "new")
        let joined = try #require(b.note(of: "new")?.text)
        #expect(joined.count == 402)
        try b.set(joined + "!", for: "new")   // a small edit keeps the whole note
        #expect(SkillNotes(url: url).note(of: "new")?.text.count == 402)
        // Rubbed out elsewhere while it was open: saving still keeps all of it.
        var other = SkillNotes(url: url)
        try other.set("", for: "new")
        try b.set(joined + "?", for: "new", expecting: .some(joined))
        #expect(SkillNotes(url: url).note(of: "new")?.text == joined)
    }

    @Test func anOldDraftNeverOverwritesANewerNote() throws {
        var (a, url) = book()
        try a.set("first", for: "s")
        var other = SkillNotes(url: url)
        try other.set("newer", for: "s")
        try a.set("my edit", for: "s", expecting: .some("first"))
        #expect(SkillNotes(url: url).note(of: "s")?.text == "newer\n\nmy edit")
        // Rubbed out elsewhere meanwhile: what was written now is simply the note.
        try other.set("", for: "s")
        try a.set("again", for: "s", expecting: .some("newer\n\nmy edit"))
        #expect(SkillNotes(url: url).note(of: "s")?.text == "again")
    }
}

struct SkillFamilyTests {
    @Test func oneRepositoryHoweverItIsWritten() {
        let forms = ["github:Anthropics/Skills", "github:anthropics/skills", "https://github.com/anthropics/skills.git",
                     "git:https://github.com/anthropics/skills", "git:git@github.com:anthropics/skills.git",
                     "github:https://github.com/anthropics/skills/tree/main/pdf"]
        #expect(Set(forms.map { SkillFamily.key(source: $0) }) == ["github:anthropics/skills"])
    }

    @Test func otherRemotesKeepHostAndPath() {
        #expect(SkillFamily.key(source: "git:https://gitlab.com/team/tools.git") == "git:gitlab.com/team/tools")
        #expect(SkillFamily.key(source: "git:ssh://git@gitlab.com/team/tools") == "git:gitlab.com/team/tools")
        #expect(SkillFamily.key(source: "github:owner/my.repo") == "github:owner/my.repo")
    }

    @Test func madeHereHasNoFamily() {
        #expect(SkillFamily.key(source: nil) == nil)
        #expect(SkillFamily.key(source: "local:/Users/x/skills/a") == nil)
        #expect(SkillFamily.key(source: "adopted") == nil)
        #expect(SkillFamily.key(source: "github:solo") == nil)
    }

    @Test func skillsShThenPlugins() {
        #expect(SkillFamily.key(source: nil, installedBy: "github:vercel-labs/agent-skills") == "github:vercel-labs/agent-skills")
        let path = "/Users/x/.claude/plugins/cache/knowledge-work/engineering/1.2.0/skills/debug"
        #expect(SkillFamily.key(source: nil, paths: [path]) == "plugin:knowledge-work/engineering")
        #expect(SkillFamily.key(source: nil, paths: ["/Users/x/.claude/plugins/cache"]) == nil)
        // A recorded source wins over the folder it sits in.
        #expect(SkillFamily.key(source: "github:a/b", paths: [path]) == "github:a/b")
    }
}
