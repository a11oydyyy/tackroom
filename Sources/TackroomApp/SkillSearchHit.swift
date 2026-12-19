import SwiftUI
import TackroomKit

/// 清單與篩選共用同一個命中位置。只在繪製結果列時摘取上下文。
struct SkillSearchHit {
    enum Source { case name, description, pack, tag, project, note, document }

    let source: Source
    let text: String
    let range: Range<String.Index>

    var symbol: String {
        switch source {
        case .name, .description, .document: "doc.text"
        case .note: "pencil.line"
        case .pack: "shippingbox"
        case .tag: "tag"
        case .project: "folder"
        }
    }

    init?(_ source: Source, _ text: String?, query: String) {
        guard !query.isEmpty, let text,
              let range = text.range(of: query, options: .caseInsensitive, locale: .current) else { return nil }
        self.source = source
        self.text = text
        self.range = range
    }

    /// 把搜尋的字留在行首附近。只讀命中行，避免把相鄰段落或其他備註帶進來。
    func marked(context: Int? = nil) -> AttributedString {
        var left = text[..<range.lowerBound]
        var right = text[range.upperBound...]
        var leading = "", trailing = ""
        if let context {
            left = left.suffix(context + 1)
            if let end = left.lastIndex(where: \.isNewline) {
                left = left[left.index(after: end)...]
            } else if left.count > context {
                let previous = left.removeFirst()
                if previous.isASCII, previous.isLetter, let first = left.first, first.isASCII, first.isLetter,
                   let space = left.firstIndex(where: \.isWhitespace) {
                    left = left[left.index(after: space)...]
                }
                leading = "…"
            }
            right = right.prefix(96).prefix(while: { !$0.isNewline })
            if right.endIndex < text.endIndex, !text[right.endIndex].isNewline { trailing = "…" }
        }
        var word = AttributedString(String(text[range]))
        word.foregroundColor = Theme.ink
        word.backgroundColor = Theme.brand.opacity(0.16)
        return AttributedString(leading + String(left)) + word + AttributedString(String(right) + trailing)
    }
}

extension AppModel {
    private func documentHit(_ file: String) -> SkillSearchHit? {
        if let cached = documentHits[file] { return cached }
        let hit = SkillSearchHit(.document, skillText[file], query: searchText)
        documentHits[file] = .some(hit)
        return hit
    }

    func searchHit(for group: SkillGroup, in item: SidebarItem) -> SkillSearchHit? {
        let query = searchText
        guard !query.isEmpty else { return nil }
        if let hit = SkillSearchHit(.name, group.name, query: query) { return hit }
        if let hit = SkillSearchHit(.description, group.description, query: query) { return hit }
        if let hit = SkillSearchHit(.pack, packTitle(for: group), query: query) { return hit }
        for tag in tags(of: group.name) {
            if let hit = SkillSearchHit(.tag, tag, query: query) { return hit }
        }
        if !item.isProject {
            for project in projectNames(for: group) {
                if let hit = SkillSearchHit(.project, project, query: query) { return hit }
            }
        }
        if let hit = SkillSearchHit(.note, note(of: group.name)?.text, query: query) { return hit }
        for placement in group.placements {
            if let file = placement.copy.skillFile,
               let hit = documentHit(file) { return hit }
        }
        guard let file = group.stored?.skillFile else { return nil }
        return documentHit(file)
    }
}
