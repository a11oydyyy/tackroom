import Testing
@testable import TackroomKit

struct MarkdownBlocksTests {
    private func kinds(_ text: String) -> [MarkdownBlock] {
        MarkdownBlocks.parse(text.components(separatedBy: "\n"))
    }

    @Test func wrappedLinesJoinIntoOneParagraph() {
        let blocks = kinds("當使用者要求整理會議紀錄，或貼上一段逐字稿\n並要求摘要時使用。\nWorks with English\ntranscripts too.")
        #expect(blocks.count == 1)
        #expect(blocks[0].kind == .paragraph)
        // No space between two Chinese characters; one between Chinese and a word, and between words.
        #expect(blocks[0].text == "當使用者要求整理會議紀錄，或貼上一段逐字稿並要求摘要時使用。 Works with English transcripts too.")
        #expect(blocks[0].start == 0 && blocks[0].end == 3)
    }

    @Test func aBlankLineOrABlockEndsAParagraph() {
        let blocks = kinds("one\ntwo\n\nthree\n## Next\n- item")
        #expect(blocks.map(\.kind) == [.paragraph, .paragraph, .heading(level: 2), .item(depth: 0, marker: .bullet)])
        #expect(blocks[1].afterBlank)
    }

    @Test func hardBreaksStay() {
        #expect(kinds("first  \nsecond")[0].text == "first\nsecond")
        #expect(kinds("first\\\nsecond")[0].text == "first\nsecond")
    }

    @Test func listItemsKeepTheirWrappedLinesAndTasks() {
        let blocks = kinds("1. 每個待辦都要有負責人；\n   如果提到期限，一併寫上。\n2. Next\n- [x] Done\n- [ ] Open\n  - nested")
        #expect(blocks.count == 5)
        #expect(blocks[0].kind == .item(depth: 0, marker: .number("1.")))
        #expect(blocks[0].text == "每個待辦都要有負責人；如果提到期限，一併寫上。")
        #expect(blocks[2].kind == .item(depth: 0, marker: .task(done: true)))
        #expect(blocks[2].text == "Done")
        #expect(blocks[3].kind == .item(depth: 0, marker: .task(done: false)))
        #expect(blocks[4].kind == .item(depth: 1, marker: .bullet))
    }

    @Test func aLaterParagraphOfAnItemStaysUnderIt() {
        let blocks = kinds("- First item\n\n  More about it.\n\nAfter the list.")
        #expect(blocks[1].kind == .item(depth: 0, marker: .none))
        #expect(blocks[2].kind == .paragraph)
    }

    @Test func fencedCodeKeepsItsLinesAndLanguage() {
        let blocks = kinds("```bash\npython3 run.py \\\n  --long\n\n# not a heading\n```\nafter")
        #expect(blocks[0].kind == .code(language: "bash"))
        #expect(blocks[0].text == "python3 run.py \\\n  --long\n\n# not a heading")
        #expect(blocks[0].start == 0 && blocks[0].end == 5)
        #expect(blocks[1].kind == .paragraph)
    }

    @Test func anUnclosedFenceRunsToTheEnd() {
        let blocks = kinds("~~~\nline one\nline two")
        #expect(blocks.count == 1)
        #expect(blocks[0].text == "line one\nline two")
        #expect(blocks[0].end == 2)
    }

    @Test func indentedFencesInListsLoseTheirIndent() {
        let blocks = kinds("- Run:\n\n  ```sh\n  make test\n  ```")
        #expect(blocks[1].kind == .code(language: "sh"))
        #expect(blocks[1].text == "make test")
    }

    @Test func tablesSplitIntoCells() {
        let blocks = kinds("| 欄位 | 說明 | 必填 |\n| --- | :-- | :-: |\n| 決議 | 用 `a|b` 開頭 | 是 |\n| 待辦 | 誰 \\| 何時 |")
        #expect(blocks.count == 1)
        guard case .table(let header, let alignments, let rows) = blocks[0].kind else {
            Issue.record("not a table")
            return
        }
        #expect(header == ["欄位", "說明", "必填"])
        #expect(alignments == [.leading, .leading, .center])
        #expect(rows == [["決議", "用 `a|b` 開頭", "是"], ["待辦", "誰 | 何時", ""]])
        #expect(blocks[0].end == 3)
    }

    @Test func aPipeWithoutADelimiterRowIsText() {
        #expect(kinds("a | b\nc | d")[0].kind == .paragraph)
    }

    @Test func quotesJoinTheirLines() {
        let blocks = kinds("> 注意：不要自行補上決議，\n> 也不要改寫原話。\n\n> second")
        #expect(blocks.count == 2)
        #expect(blocks[0].kind == .quote)
        #expect(blocks[0].text == "注意：不要自行補上決議，也不要改寫原話。")
    }

    @Test func headingsRulesAndSetext() {
        let blocks = kinds("# Title #\n#tag is text\n\n---\n\nUnderlined\n===\n\n* * *")
        #expect(blocks.map(\.kind) == [.heading(level: 1), .paragraph, .rule, .heading(level: 1), .rule])
        #expect(blocks[0].text == "Title")
        #expect(blocks[3].text == "Underlined")
    }

    @Test func slugsMatchGitHubAnchors() {
        #expect(MarkdownBlocks.slug("Output Fields") == "output-fields")
        #expect(MarkdownBlocks.slug("注意事項") == "注意事項")
        #expect(MarkdownBlocks.slug("What's new?") == "whats-new")
    }
}

extension MarkdownBlocksTests {
    @Test func setextAndListBoundaries() {
        let blocks = kinds("Title\n---\n\n> Quote\n- next")
        #expect(blocks.map(\.kind) == [.heading(level: 2), .quote, .item(depth: 0, marker: .bullet)])
    }

    @Test func largeSparseTablesKeepTheSourceWithoutExpandingEveryCell() throws {
        let header = String(repeating: "| H ", count: 12) + "|"
        let rule = String(repeating: "| - ", count: 12) + "|"
        let text = ([header, rule] + Array(repeating: "| x |", count: 250)).joined(separator: "\n")
        let block = try #require(kinds(text).first)
        #expect(block.kind == .code(language: ""))
        #expect(block.text == text)
    }
}
