import Foundation

public enum AutoTagger {
    /// Include both candidates and their tagged peers from the current inventory.
    public struct Skill: Sendable {
        public let name: String
        public let description: String
        public let source: String?

        public init(name: String, description: String, source: String? = nil) {
            self.name = name
            self.description = description
            self.source = source
        }
    }

    public enum Reason: Equatable, Sendable {
        case sameFamily(peers: [String])
        case sameSource(peers: [String])
        case keywords([String])
        case familyConsensus(peers: [String])
    }

    public struct Suggestion: Equatable, Sendable {
        public let skill: String
        public let tag: String
        public let createsTag: Bool
        public let reason: Reason
        public let preferredColor: String?
        /// A keyword pick whose category words appear in the skill's own name.
        let namedByTitle: Bool

        init(skill: String, tag: String, createsTag: Bool, reason: Reason, preferredColor: String?, namedByTitle: Bool = false) {
            self.skill = skill
            self.tag = tag
            self.createsTag = createsTag
            self.reason = reason
            self.preferredColor = preferredColor
            self.namedByTitle = namedByTitle
        }
    }

    public static func suggest(for inventory: [Skill], tags: [TagBook.Tag], skills: [String: [String]]) -> [Suggestion] {
        let tagNames = Set(tags.map(\.name))
        let families = Dictionary(grouping: inventory, by: { family(of: $0.name) })
        let taggedBySource = Dictionary(grouping: inventory.filter { !(skills[$0.name] ?? []).isEmpty }, by: \.source)
        var result: [Suggestion] = []
        var byKeywords: [String: Suggestion] = [:]
        var unresolved: [Skill] = []

        for skill in inventory where (skills[skill.name] ?? []).isEmpty {
            if let source = skill.source, !source.isEmpty,
               let (tag, peers) = majority(in: taggedBySource[source] ?? [], votes: { skills[$0.name] ?? [] }, valid: tagNames) {
                result.append(Suggestion(skill: skill.name, tag: tag, createsTag: false, reason: .sameSource(peers: peers), preferredColor: nil))
            } else if let family = family(of: skill.name), let members = families[family], members.count >= 2,
                      let (tag, peers) = majority(in: members, votes: { skills[$0.name] ?? [] }, valid: tagNames) {
                result.append(Suggestion(skill: skill.name, tag: tag, createsTag: false, reason: .sameFamily(peers: peers), preferredColor: nil))
            } else if let suggestion = keywordSuggestion(for: skill, tags: tags.map(\.name)) {
                result.append(suggestion)
                byKeywords[skill.name] = suggestion
            } else {
                unresolved.append(skill)
            }
        }

        // Keyword picks made before any family consensus is applied, so one
        // correction never feeds the next.
        let picks = byKeywords
        let keywordTags = Set(picks.values.map(\.tag))
        func consensus(for skill: Skill) -> (Suggestion, [String])? {
            guard let family = family(of: skill.name), let members = families[family],
                  let (tag, peers) = majority(in: members.filter { $0.name != skill.name },
                                              votes: { picks[$0.name].map { [$0.tag] } ?? [] }, valid: keywordTags),
                  let example = picks[peers[0]], example.tag == tag else { return nil }
            return (example, peers)
        }
        for skill in unresolved {
            guard let (example, peers) = consensus(for: skill), peers.count >= 2 else { continue }
            result.append(Suggestion(skill: skill.name, tag: example.tag, createsTag: example.createsTag,
                                     reason: .familyConsensus(peers: peers), preferredColor: example.preferredColor))
        }
        // A strong family (three or more siblings agreeing) outweighs a pick
        // that only rests on words in the description, e.g. figma-use reading
        // as a coding tool because its instructions mention JavaScript.
        result = result.map { suggestion in
            guard let own = picks[suggestion.skill], !own.namedByTitle,
                  let skill = inventory.first(where: { $0.name == suggestion.skill }),
                  let (example, peers) = consensus(for: skill), peers.count >= 3, example.tag != own.tag,
                  let family = family(of: skill.name),
                  peers.count * 3 >= 2 * (families[family] ?? []).filter({ picks[$0.name] != nil && $0.name != skill.name }).count
            else { return suggestion }
            return Suggestion(skill: suggestion.skill, tag: example.tag, createsTag: example.createsTag,
                              reason: .familyConsensus(peers: peers), preferredColor: example.preferredColor)
        }
        return result.sorted { ($0.tag, $0.skill) < ($1.tag, $1.skill) }
    }

    private static func family(of name: String) -> String? {
        let first = name.prefix { $0 != "-" && $0 != "_" }.lowercased()
        guard first.count >= 2, !genericPrefixes.contains(first) else { return nil }
        return first
    }

    /// Leading verbs and words that say nothing about what a skill belongs to.
    private static let genericPrefixes: Set<String> = [
        "add", "create", "make", "new", "get", "set", "use", "run", "update", "my", "the", "auto", "skill", "skills",
    ]

    private static func majority(in members: [Skill], votes: (Skill) -> [String], valid: Set<String>) -> (String, [String])? {
        var peersByTag: [String: [String]] = [:]
        var voters = 0
        for skill in members {
            let tags = Set(votes(skill))
            guard !tags.isEmpty else { continue }
            voters += 1
            for tag in tags.intersection(valid) { peersByTag[tag, default: []].append(skill.name) }
        }
        // A skill can carry several tags. If several have a majority, use the
        // strongest support and break equal support by tag name.
        guard let winner = peersByTag.sorted(by: {
            if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
            return $0.key < $1.key
        }).first, winner.value.count > voters / 2 else { return nil }
        return (winner.key, winner.value.sorted())
    }

    private struct Category {
        let name: String
        let key: String
        let color: String
        let english: [String: String]
        let chinese: [String]

        init(_ key: String, _ name: String, _ color: String, _ english: String, _ chinese: String) {
            self.name = name
            self.key = key
            self.color = color
            let terms = english.split(separator: "|").map(String.init)
            var spellings = Dictionary(uniqueKeysWithValues: terms.map { ($0, $0) })
            // Explicit keywords take precedence over generated spellings.
            for term in terms {
                for spelling in variants(of: term) where spellings[spelling] == nil {
                    spellings[spelling] = term
                }
            }
            self.english = spellings
            self.chinese = chinese.split(separator: "|").map(String.init)
        }
    }

    private static let categories = [
        Category("前端與設計", L("前端與設計"), "green",
                 "design|figma|ui|ux|css|html|frontend|component|layout|typography|color|animation|motion|swiftui|interface|website|web page|accessibility|a11y",
                 "設計|介面|前端|版面"),
        Category("寫作與文件", L("寫作與文件"), "purple",
                 "writing|write|docs|documentation|report|copy|copywriting|editorial|article|blog|markdown|handoff",
                 "寫作|文件|報告|文案|交接"),
        Category("開發工具", L("開發工具"), "orange",
                 "code|coding|debug|debugging|test|tdd|review|refactor|git|repo|pull request|cli|sdk|api|build|deploy|typescript|javascript|python|nodejs|swift",
                 "程式|開發|測試"),
        Category("自動化", L("自動化"), "blue",
                 "automate|automation|workflow|schedule|scheduled|playwright|browser|pipeline|batch|cron",
                 "自動|排程"),
        Category("圖像與影音", L("圖像與影音"), "pink",
                 "image|images|photo|video|poster|illustration|imagegen|audio|music|tts|render",
                 "圖片|圖像|影片|海報|照片|人物表|人物檔案"),
        Category("研究與知識", L("研究與知識"), "teal",
                 "research|wiki|knowledge|notion|obsidian|vault|notes|summarize|summary|search",
                 "研究|知識|筆記|收藏"),
        Category("Agent 工具", L("Agent 工具"), "gray",
                 "agent|agents|skill|skills|subagent|hook|hooks|statusline|mcp|prompt|codex|claude|cursor|rule|rules",
                 "代理"),
    ]

    private static func keywordSuggestion(for skill: Skill, tags: [String]) -> Suggestion? {
        let name = skill.name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        let nameWords = words(in: name)
        let descriptionWords = words(in: skill.description)
        let matches = categories.map { category in
            let inName = matchedKeywords(category, words: nameWords, text: name)
            let inDescription = matchedKeywords(category, words: descriptionWords, text: skill.description)
            return (category, 2 * inName.count + inDescription.subtracting(inName).count, inName.union(inDescription).sorted(), !inName.isEmpty)
        }.sorted { $0.1 > $1.1 }
        guard let (category, score, terms, named) = matches.first, score >= 2, score > (matches.dropFirst().first?.1 ?? 0) else { return nil }
        let existing = [category.name, category.key].first(where: tags.contains) ?? similarTag(to: category, in: tags)
        return Suggestion(skill: skill.name, tag: existing ?? category.name, createsTag: existing == nil,
                          reason: .keywords(terms), preferredColor: category.color, namedByTitle: named)
    }

    /// Words that mark a tag the user already made for the same kind of skill,
    /// such as 「圖片與影音」 for 圖像與影音, so no near-duplicate tag is created.
    private static let similarWords: [String: [String]] = [
        "前端與設計": ["設計", "前端", "design", "frontend"],
        "寫作與文件": ["寫作", "文件", "writing", "docs"],
        "開發工具": ["開發", "程式", "coding", "develop"],
        "自動化": ["自動", "automation"],
        "圖像與影音": ["圖片", "圖像", "影音", "影片", "照片", "image", "media", "video"],
        "研究與知識": ["研究", "知識", "筆記", "research", "knowledge"],
        "Agent 工具": ["agent"],
    ]

    private static func similarTag(to category: Category, in tags: [String]) -> String? {
        let marks = similarWords[category.key] ?? []
        return tags.first { tag in marks.contains { tag.lowercased().contains($0) } }
    }

    private static func words(in text: String) -> Set<String> {
        let parts = text.lowercased().split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }
        return Set(parts.map(String.init) + zip(parts, parts.dropFirst()).map { "\($0) \($1)" })
    }

    private static func matchedKeywords(_ category: Category, words: Set<String>, text: String) -> Set<String> {
        Set(words.compactMap { category.english[$0] } + category.chinese.filter { text.contains($0) })
    }

    private static func variants(of keyword: String) -> [String] {
        var variants = [keyword + "s"]
        guard keyword.count >= 4 else { return variants }
        if keyword.hasSuffix("s") || keyword.hasSuffix("ch") || keyword.hasSuffix("sh") || keyword.hasSuffix("x") {
            variants.append(keyword + "es")
        }
        if keyword.hasSuffix("y") {
            variants.append(String(keyword.dropLast()) + "ies")
        }
        let stem = keyword.hasSuffix("e") ? String(keyword.dropLast()) : keyword
        variants.append(stem + "ing")
        if ["blog", "debug"].contains(keyword), let last = keyword.last {
            variants.append(stem + String(last) + "ing")
        }
        return variants
    }
}
