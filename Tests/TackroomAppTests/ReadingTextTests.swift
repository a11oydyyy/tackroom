import AppKit
import Foundation
import Testing
@testable import TackroomApp

@MainActor
struct ReadingTextTests {
    private func view(_ text: String, plain: Bool = false) -> ReadingTextView {
        let view = ReadingTextView.make()
        view.show(ReadingContent(lines: text.components(separatedBy: "\n"), offset: 0, file: "/tmp/skill/SKILL.md", plain: plain))
        _ = view.height(forWidth: 520)
        return view
    }

    @Test func aCopyIsPlainTextWithBoxesAndTabs() {
        let v = view("- [x] Done\n- [ ] Open\n\n| A | B |\n| - | - |\n| 1 | 2 |\n\n```\nmake\ntest\n```")
        let all = v.plain(NSRange(location: 0, length: v.string.utf16.count))
        #expect(all.contains("☑ Done"))
        #expect(all.contains("☐ Open"))
        #expect(all.contains("A\tB\n1\t2"))
        #expect(all.contains("make\ntest"))
        #expect(!all.contains("\u{FFFC}"))
        #expect(!all.contains("\u{2028}"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        v.selectAll(nil)
        #expect(v.writeSelection(to: board, types: [.string]))
        #expect(board.string(forType: .string) == all)
    }

    @Test func everyBlockIsOneRegionWithItsSourceLines() {
        let v = view("# Title\n\nOne\ntwo\n\n> quote\n\n```js\nx\n```")
        #expect(v.regions.map(\.kind) == [.heading, .paragraph, .quote, .code])
        #expect(v.regions.map(\.start) == [0, 2, 5, 7])
        #expect(v.regions[1].end == 3)
        #expect(v.regions[3].language == "js")
        #expect(v.regions[3].code == "x")
    }

    @Test func plainFilesKeepEveryLine() {
        let v = view("import sys\n\n    print(1)", plain: true)
        #expect(v.string == "import sys\n\n    print(1)")
        #expect(v.regions.count == 3)
    }

    @Test func aLongTextLaysOutQuickly() {
        var lines: [String] = []
        for n in 0..<400 {
            lines += ["## Section \(n)", "", "Some **bold** text with `code` and a [link](ref.md) that wraps", "over two lines.", "", "- item", "- item", ""]
        }
        let start = Date()
        let v = view(lines.joined(separator: "\n"))
        let elapsed = Date().timeIntervalSince(start)
        #expect(v.regions.count == 1600)
        #expect(elapsed < 3, "3,200 lines took \(elapsed) s")
    }
}

extension ReadingTextTests {
    @Test func wholeFileCopyUsesTheCompleteOriginalOrNothing() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let file = box.url("SKILL.md")
        let raw = "---\r\nname: demo\r\n---\r\n\r\n# Intro\r\n\r\nBody\r\n"
        try Data(raw.utf8).write(to: file)
        let doc = SkillDocument.load(file.path)
        #expect(doc.original == raw)
        #expect(doc.lines.first == "# Intro")
        #expect(doc.bodyStart == 4)
        try Data(repeating: 65, count: 400_001).write(to: file)
        let clipped = SkillDocument.load(file.path)
        #expect(clipped.original == nil && clipped.state == .tooBig(400_001))
        try Data([0, 1, 2]).write(to: file)
        #expect(SkillDocument.load(file.path).original == nil)
        #expect(SkillDocument.load(box.url("missing").path).original == nil)
    }

    @Test func plainScriptsKeepSourceLineNumbers() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let file = box.url("demo.py")
        try "\nprint(1)\n".write(to: file, atomically: true, encoding: .utf8)
        let doc = SkillDocument.load(file.path)
        #expect(doc.lines == ["", "print(1)", ""])
        #expect(doc.bodyStart == 0 && doc.markdown == nil)
    }

    @Test func foldedCodeCopiesTheWholeBlockAndLinksReachLaterHeadings() throws {
        let code = (0..<75).map { "echo \($0)" }
        let lines = ["[End](#end)", "", "\u{60}\u{60}\u{60}sh"] + code + ["\u{60}\u{60}\u{60}", "", "End", "---"]
        var content = ReadingContent(lines: Array(lines.prefix(60)), offset: 0, file: "/tmp/skill/SKILL.md",
                                     plain: false, markdown: ReadingMarkdown(lines: lines))
        let v = ReadingTextView.make()
        var jump = ""
        v.scrollToAnchor = { jump = $0 }
        var opened = ""
        v.openable = ["/tmp/skill/docs/guide.md"]
        v.open = { opened = $0 }
        var unfolded = false
        v.unfold = { unfolded = true }
        v.show(content)
        let region = try #require(v.regions.last)
        #expect(region.code == code.joined(separator: "\n"))
        #expect(content.source(for: region) == lines[2...78].joined(separator: "\n"))
        v.clicked(onLink: "#end", at: 0)
        #expect(jump == "L80")
        v.clicked(onLink: "docs/guide.md", at: 0)
        #expect(opened == "/tmp/skill/docs/guide.md")
        v.selectAll(nil)
        #expect(unfolded)
        v.unfold = nil
        content.lines = lines
        v.show(content)
        #expect(v.selectedRange().length == v.string.utf16.count)
    }

    @Test func searchReachesMatchesBeyondTwoThousand() {
        let find = ReadingFind()
        let text = String(repeating: "🐎 決議\n", count: 2001)
        find.search(in: text, query: "決議")
        #expect(find.matches.count == 2001)
        #expect(find.matches.last == (text as NSString).range(of: "決議", options: .backwards))
    }

    @Test func aRuleDoesNotSwallowTheNextLineWhenCopied() {
        let v = view("Before\n\n---\n\nAfter")
        #expect(v.plain(NSRange(location: 0, length: v.string.utf16.count)) == "Before\n———\nAfter")
    }
}
