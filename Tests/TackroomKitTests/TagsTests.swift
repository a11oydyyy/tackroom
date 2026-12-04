import Foundation
import Darwin
import Testing
@testable import TackroomKit

struct TagsTests {
    private func book() -> (TagBook, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-tags-\(UUID().uuidString)/tags.json")
        return (TagBook(url: url), url)
    }

    @Test func startsWithTheFourStarters() {
        let (b, _) = book()
        #expect(b.tags.map(\.name) == ["自動化", "寫作與文件", "前端與設計", "開發工具"])
        #expect(b.skills.isEmpty)
    }

    @Test func manySkillsManyTagsAndItSurvivesReload() throws {
        var (b, url) = book()
        let mine = try b.create("  客戶專案 ")
        #expect(mine == "客戶專案")
        #expect(b.tag(named: "客戶專案")?.color == "red")  // first palette color not yet used
        try b.set("客戶專案", on: true, for: ["a", "b"])
        try b.set("自動化", on: true, for: ["a"])
        #expect(b.tags(of: "a") == ["客戶專案", "自動化"])
        #expect(b.count(of: "客戶專案") == 2)

        let again = TagBook(url: url)
        #expect(again == b)
    }

    @Test func theMainTagCanBeChosen() throws {
        var (b, _) = book()
        try b.set("自動化", on: true, for: ["a"])
        try b.set("開發工具", on: true, for: ["a"])
        try b.makePrimary("開發工具", for: "a")
        #expect(b.tags(of: "a") == ["開發工具", "自動化"])
    }

    @Test func removingTheLastTagForgetsTheSkill() throws {
        var (b, _) = book()
        try b.set("自動化", on: true, for: ["a"])
        try b.set("自動化", on: false, for: ["a"])
        #expect(b.skills["a"] == nil)
    }

    @Test func renameRecolorDelete() throws {
        var (b, _) = book()
        try b.set("自動化", on: true, for: ["a", "b"])
        try b.rename("自動化", to: "腳本")
        #expect(b.tags(of: "a") == ["腳本"])
        #expect(throws: TagError.exists("開發工具")) { try b.rename("腳本", to: "開發工具") }
        #expect(throws: TagError.emptyName) { try b.create("   ") }
        try b.recolor("腳本", to: "teal")
        #expect(b.tag(named: "腳本")?.color == "teal")
        try b.delete("腳本")
        #expect(b.tag(named: "腳本") == nil)
        #expect(b.skills.isEmpty)
    }

    @Test func everyEditReloadsOtherWritersBeforeSaving() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("tags.json")
        let stale = TagBook(url: url)
        var fresh = stale
        try fresh.create("custom")
        try fresh.set("custom", on: true, for: ["old"])
        try fresh.set("自動化", on: true, for: ["old"])
        try fresh.create("unrelated")
        let edits: [(inout TagBook) throws -> Void] = [
            { try $0.create("created") },
            { try $0.rename("custom", to: "renamed") },
            { try $0.recolor("renamed", to: "teal") },
            { try $0.makePrimary("自動化", for: "old") },
            { try $0.renameSkill("old", to: "new") },
            { try $0.set("renamed", on: true, for: ["second"]) },
            { try $0.adoptLegacy(["legacy": ["legacy tag"]]) },
            { try $0.delete("開發工具") },
        ]
        for edit in edits {
            var writer = stale
            try edit(&writer)
            #expect(writer.tag(named: "unrelated") != nil)
            #expect(writer == TagBook(url: url))
        }
        let saved = TagBook(url: url)
        #expect(saved.tag(named: "created") != nil)
        #expect(saved.tag(named: "renamed")?.color == "teal")
        #expect(saved.tag(named: "開發工具") == nil)
        #expect(saved.tags(of: "old").isEmpty)
        #expect(saved.tags(of: "new") == ["自動化", "renamed"])
        #expect(saved.tags(of: "second") == ["renamed"])
        #expect(saved.tags(of: "legacy") == ["legacy tag"])
    }

    @Test func directEditWaitsForTheSameLockUsedByTagApproval() async throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "one")
        let ops = t.ops
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent("proposals"))
        let proposal = try queue.submit(Proposal(agent: "qa", kind: .tag(name: "one", tag: "requested", on: true), reason: "review"),
                                        operations: ops)
        let snapshot = ops.readTagBook()
        let lockURL = snapshot.url.appendingPathExtension("lock")
        try FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let ordinary = Task.detached {
            var book = snapshot
            try book.create("independent")
        }
        let approval = Task.detached { try queue.approveTag(proposal, operations: ops) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(ops.readTagBook() == snapshot)
        #expect(queue.get(proposal.id)?.approvalToken == nil)
        try #require(flock(fd, LOCK_UN) == 0)
        try await ordinary.value
        let approved = try await approval.value
        #expect(approved.tags(of: "one") == ["requested"])
        let saved = ops.readTagBook()
        #expect(saved.tag(named: "independent") != nil)
        #expect(saved.tags(of: "one") == ["requested"])
    }

    @Test func batchAppliesOnlyToStillUntaggedSkillsAndUsesAvailableColors() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("tags.json")
        var batch = TagBook(url: url)
        let suggestions = AutoTagger.suggest(for: [
            .init(name: "photo-skip", description: ""), .init(name: "photo-keep", description: ""),
            .init(name: "figma-keep", description: ""), .init(name: "wiki-skip", description: ""),
        ], tags: batch.tags, skills: batch.skills)

        var other = TagBook(url: url)
        try other.create("occupied", color: "pink", assigningTo: ["photo-skip", "wiki-skip"])
        let receipt = try batch.apply(suggestions)
        #expect(receipt.assignments.map(\.skill) == ["figma-keep", "photo-keep"])
        #expect(receipt.createdTags == ["圖像與影音"])
        #expect(batch.tags(of: "photo-skip") == ["occupied"])
        #expect(batch.tags(of: "wiki-skip") == ["occupied"])
        #expect(batch.tag(named: "圖像與影音")?.color == "red")
        #expect(batch.tag(named: "研究與知識") == nil)
        #expect(batch == TagBook(url: url))
    }

    @Test func batchUndoPreservesOtherAssignmentsAndKeepsNewTagsInUse() throws {
        let box = try Sandbox()
        let url = box.root.appendingPathComponent("tags.json")
        var batch = TagBook(url: url)
        let suggestions = AutoTagger.suggest(for: [
            .init(name: "photo-one", description: ""), .init(name: "wiki-one", description: ""),
            .init(name: "figma-one", description: ""),
        ], tags: batch.tags, skills: batch.skills)
        let receipt = try batch.apply(suggestions)
        #expect(batch.tag(named: "圖像與影音")?.color == "pink")
        #expect(batch.tag(named: "研究與知識")?.color == "teal")

        var other = TagBook(url: url)
        try other.create("new", assigningTo: ["photo-one", "independent"])
        try other.set("圖像與影音", on: true, for: ["photo-two"])
        try other.recolor("圖像與影音", to: "gray")
        try other.set("前端與設計", on: false, for: ["figma-one"])
        try batch.undo(receipt)
        #expect(batch.tags(of: "photo-one") == ["new"])
        #expect(batch.tags(of: "photo-two") == ["圖像與影音"])
        #expect(batch.tags(of: "independent") == ["new"])
        #expect(batch.tags(of: "wiki-one").isEmpty)
        #expect(batch.tag(named: "圖像與影音")?.color == "gray")
        #expect(batch.tag(named: "研究與知識") == nil)
        #expect(batch.tag(named: "前端與設計") != nil)
        #expect(batch == TagBook(url: url))
    }

    @Test func lockfileTagsMoveOverOnce() throws {
        var (b, _) = book()
        try b.adoptLegacy(["a": ["寫作與文件"], "b": ["舊的"]])
        #expect(b.tags(of: "a") == ["寫作與文件"])
        #expect(b.tag(named: "舊的") != nil)
        try b.set("寫作與文件", on: false, for: ["a"])
        try b.adoptLegacy(["a": ["寫作與文件"]])  // done once: a removal sticks
        #expect(b.tags(of: "a").isEmpty)
    }
}
