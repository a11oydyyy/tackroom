import Foundation
import SwiftUI
import Testing
import TackroomKit
@testable import TackroomApp

@MainActor struct SkillSearchTests {
    @Test func excerptKeepsTheOriginalSpellingAndStaysOnOneLine() throws {
        let text = "上一行\n交稿前請再次核對色票和尺寸🖨️ BeTa 核准\n下一行"
        let hit = try #require(SkillSearchHit(.note, text, query: "beta"))
        let excerpt = hit.marked(context: 8)
        #expect(String(excerpt.characters) == "…對色票和尺寸🖨️ BeTa 核准")
        #expect(String(hit.marked().characters) == text)
        let file = try #require(SkillSearchHit(.document, "Title\nFollow alpha steps.\nFooter", query: "steps"))
        #expect(String(file.marked(context: 96).characters) == "Follow alpha steps.")
        #expect(String(file.marked(context: 8).characters) == "…alpha steps.")
        let range = try #require(excerpt.range(of: "BeTa"))
        #expect(excerpt[range].backgroundColor != nil)
        #expect(SkillSearchHit(.note, text, query: "") == nil)
    }

    @Test func searchOnlyQuotesTheCopyOnThisPage() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let folder = box.url("proof")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: proof\ndescription: Check pages\n---\nUse Beta."
            .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let copy = try #require(TackroomKit.Scanner.readEntry(folder.path, name: "proof", acceptFlatMarkdown: false))
        let file = try #require(copy.skillFile)
        let group = SkillGroup(name: copy.name, description: copy.description, placements: [], issues: [], stored: copy)
        model.skillText = [file: "Use Beta.", "/other/proof/SKILL.md": "Confidential"]
        model.searchText = "confidential"
        #expect(model.searchHit(for: group, in: .overview) == nil)
        model.searchText = "beta"
        #expect(model.searchHit(for: group, in: .overview)?.source == .document)
        model.skillText[file] = "Use Gamma."
        #expect(model.searchHit(for: group, in: .overview) == nil)
        model.skillText[file] = "Now use BeTa."
        #expect(model.searchHit(for: group, in: .overview)?.text == "Now use BeTa.")
        try model.notes.set("Beta proof", for: copy.name)
        #expect(model.searchHit(for: group, in: .overview)?.source == .note)
        model.searchText = "proof"
        #expect(model.searchHit(for: group, in: .overview)?.source == .name)
    }

    @Test func clearingSearchFollowsTheChosenSkillUntilTheNextQuery() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.listFilter = .attention
        model.searchText = "115"
        model.selectedSkill = "library-115"
        model.clearSkillSearch(in: .overview)
        #expect(model.searchText.isEmpty && model.listFilter == .attention)
        #expect(model.reveal?.name == "library-115")
        model.searchText = "paper"
        #expect(model.reveal == nil)
        model.selectedSkills = ["library-115", "library-116"]
        model.clearSkillSearch(in: .overview)
        #expect(model.reveal == nil)
    }
}
