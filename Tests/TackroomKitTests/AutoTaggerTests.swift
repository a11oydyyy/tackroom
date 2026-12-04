import Testing
@testable import TackroomKit

struct AutoTaggerTests {
    private func suggest(_ names: [String], assignments: [String: [String]] = [:]) -> [AutoTagger.Suggestion] {
        AutoTagger.suggest(for: names.map { .init(name: $0, description: "") },
                           tags: TagBook.starters + [.init(name: "工作", color: "red")], skills: assignments)
    }

    @Test func sourceMajorityPrecedesFamilyAndKeywords() throws {
        let skills: [AutoTagger.Skill] = [
            .init(name: "suite-figma", description: "", source: "github:org/upstream"),
            .init(name: "suite-setup", description: "", source: "github:org/other"),
            .init(name: "first", description: "", source: "github:org/upstream"),
            .init(name: "second", description: "", source: "github:org/upstream"),
            .init(name: "third", description: "", source: "github:org/upstream"),
            .init(name: "fourth", description: "", source: "github:org/upstream"),
        ]
        let assigned = ["suite-setup": ["自動化"], "first": ["開發工具"], "second": ["開發工具"], "third": ["寫作與文件"]]
        let result = AutoTagger.suggest(for: skills, tags: TagBook.starters, skills: assigned)
        #expect(result.map(\.skill) == ["fourth", "suite-figma"])
        let target = try #require(result.last)
        #expect(target.tag == "開發工具")
        #expect(target.reason == .sameSource(peers: ["first", "second"]))
        #expect(!target.createsTag)

        let tie = AutoTagger.suggest(for: skills, tags: TagBook.starters, skills: assigned.merging(["second": ["寫作與文件"], "third": []]) { _, new in new })
        #expect(tie.map(\.reason) == [.sameFamily(peers: ["suite-setup"])])
    }

    @Test func taggedFamiliesMatchBothSeparatorsAndIgnoreCase() {
        let rosePeers = ["rosemorning-campaign-closeout", "rosemorning-shopify-listing", "rosemorning-prop-reference-sheet",
                         "rosemorning-wedding-styling", "rosemorning-standard-product-scene", "rosemorning-scene-style-director"]
        var assigned = Dictionary(uniqueKeysWithValues: rosePeers.map { ($0, ["工作"]) })
        assigned["rm-photo-edit-trial"] = ["工作"]
        let result = suggest(rosePeers + ["rosemorning-scene-image-production", "rm-photo-edit-trial", "RM_photo-import"],
                             assignments: assigned)
        #expect(result.map(\.skill) == ["RM_photo-import", "rosemorning-scene-image-production"])
        #expect(result.map(\.tag) == ["工作", "工作"])
        #expect(result.map(\.reason) == [.sameFamily(peers: ["rm-photo-edit-trial"]), .sameFamily(peers: rosePeers.sorted())])
    }

    @Test func familyRequiresMajorityAndTwoCharacterKey() {
        #expect(suggest(["suite-one", "suite-two", "suite-three", "x-one", "x-two"], assignments: [
            "suite-one": ["自動化", "自動化"], "suite-two": ["開發工具"], "x-one": ["自動化"],
        ]).isEmpty)
    }

    @Test func keywordThresholdTiesAndWordBoundaries() {
        let input: [AutoTagger.Skill] = [
            .init(name: "neutral", description: "images"),
            .init(name: "neutrality", description: "writing, writing"),
            .init(name: "claude-figma", description: ""),
            .init(name: "build_test", description: "layout"),
            .init(name: "rapid-cursorial", description: "previews"),
            .init(name: "misc", description: "a WEB PAGE for FIGMA"),
            .init(name: "deploying", description: "deploy"),
        ]
        let result = AutoTagger.suggest(for: input, tags: TagBook.starters, skills: [:])
        #expect(result.map(\.skill) == ["misc", "build_test", "deploying"])
        #expect(result.map(\.reason) == [.keywords(["figma", "web page"]), .keywords(["build", "test"]), .keywords(["deploy"])])
    }

    @Test func keywordsUseExistingTagAndNewCategoryColor() {
        let result = suggest(["figma-layout", "photo-illustration", "git-test"], assignments: ["git-test": ["工作"]])
        #expect(result.map(\.skill) == ["figma-layout", "photo-illustration"])
        #expect(result.map(\.tag) == ["前端與設計", "圖像與影音"])
        #expect(result.map(\.createsTag) == [false, true])
        #expect(result.map(\.preferredColor) == ["green", "pink"])
    }

    @Test func chineseKeywordsMatchInsideText() {
        let result = AutoTagger.suggest(for: [
            .init(name: "人物表", description: "保留照片原有光線"),
            .init(name: "整理", description: "整理研究筆記"),
        ], tags: [], skills: [:])
        #expect(result.map(\.tag) == ["圖像與影音", "研究與知識"])
        #expect(result.map(\.reason) == [.keywords(["人物表", "照片"]), .keywords(["研究", "筆記"])])
    }

    @Test func consensusUsesOnlyKeywordSuggestionsAndRequiresTwoVotes() {
        let names = ["media-photo", "media-video", "media-wiki", "media-one", "media-two", "small-photo", "small-one",
                     "split-photo", "split-video", "split-test", "split-cli", "split-one"]
        let result = suggest(names)
        let consensus = result.filter { if case .familyConsensus = $0.reason { true } else { false } }
        #expect(consensus.map(\.skill) == ["media-one", "media-two"])
        #expect(consensus.allSatisfy { $0.tag == "圖像與影音" && $0.createsTag && $0.preferredColor == "pink" &&
            $0.reason == .familyConsensus(peers: ["media-photo", "media-video"]) })

        let skills: [AutoTagger.Skill] = [
            .init(name: "mixed-unresolved", description: ""),
            .init(name: "mixed-photo", description: ""),
            .init(name: "mixed-video", description: "", source: "repo"),
            .init(name: "outside", description: "", source: "repo"),
        ]
        let mixed = AutoTagger.suggest(for: skills, tags: [.init(name: "圖像與影音", color: "pink")], skills: ["outside": ["圖像與影音"]])
        #expect(!mixed.contains { $0.skill == "mixed-unresolved" })
    }

    @Test func sortingAndPeerOrderAreStable() {
        let names = ["suite-z", "suite-b", "suite-a", "suite-m", "test-z", "test-a", "photo-z"]
        let assignments = ["suite-m": ["工作"], "suite-a": ["工作"]]
        let forward = suggest(names, assignments: assignments)
        #expect(forward == suggest(names.reversed(), assignments: assignments))
        #expect(forward.map(\.skill) == ["photo-z", "suite-b", "suite-z", "test-a", "test-z"])
    }
    @Test func strongFamilyOverridesADescriptionOnlyPick() {
        let skills: [AutoTagger.Skill] = [
            .init(name: "figma-spec", description: "Review designs"),
            .init(name: "figma-library", description: "Design components"),
            .init(name: "figma-motion", description: "Design animation"),
            .init(name: "figma-use", description: "Run javascript, debug and test plugin code"),
            .init(name: "figma-review", description: "Review code and test it"),
        ]
        let result = Dictionary(uniqueKeysWithValues: AutoTagger.suggest(for: skills, tags: [], skills: [:]).map { ($0.skill, $0) })
        // Only description words pointed elsewhere: the family wins.
        #expect(result["figma-use"]?.tag == "前端與設計")
        #expect(result["figma-use"]?.reason == .familyConsensus(peers: ["figma-library", "figma-motion", "figma-spec"]))
        // Its own name says review: the keyword pick stays.
        #expect(result["figma-review"]?.tag == "開發工具")
    }

    @Test func genericLeadingWordsDoNotFormAFamily() {
        let result = AutoTagger.suggest(for: [
            .init(name: "create-report", description: ""),
            .init(name: "create-poster", description: ""),
        ], tags: [.init(name: "工作", color: "red")], skills: ["create-report": ["工作"]])
        #expect(!result.contains { $0.skill == "create-poster" && $0.tag == "工作" })
    }

    @Test func similarExistingTagIsReusedInsteadOfANearDuplicate() {
        let result = AutoTagger.suggest(for: [.init(name: "imagegen", description: "Generate images and photos")],
                                        tags: [.init(name: "每週報告", color: "green"), .init(name: "圖片與影音", color: "pink")], skills: [:])
        #expect(result.map(\.tag) == ["圖片與影音"])
        #expect(result.map(\.createsTag) == [false])
    }
}
