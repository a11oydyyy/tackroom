import Foundation
import Testing
@testable import TackroomKit

struct ProvenanceTests {
    private func write(_ text: String, _ path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// A home with one plugin on (two versions in the cache) and one turned off.
    private func pluginHome() throws -> Sandbox {
        let box = try Sandbox()
        let cache = ".claude/plugins/cache/mkt"
        try box.skill(cache + "/tool/1.0/skills", "rescue")
        try box.skill(cache + "/tool/0.9/skills", "rescue")
        try box.skill(cache + "/off/2.0/skills", "quiet")
        try box.skill(".claude/skills", "rescue")
        try write("""
        {"version": 2, "plugins": {
          "tool@mkt": [{"scope": "user", "installPath": "\(box.path(cache + "/tool/1.0"))", "version": "1.0",
                        "installedAt": "2026-11-28T14:16:10.998Z"}],
          "off@mkt": [{"scope": "user", "installPath": "\(box.path(cache + "/off/2.0"))", "version": "2.0"}]
        }}
        """, box.path(".claude/plugins/installed_plugins.json"))
        try write(#"{"mkt": {"source": {"source": "github", "repo": "someone/market"}}}"#,
                  box.path(".claude/plugins/known_marketplaces.json"))
        try write(#"{"enabledPlugins": {"tool@mkt": true, "off@mkt": false}}"#, box.path(".claude/settings.json"))
        return box
    }

    @Test func pluginSkillsAreListedUnderThePluginsNameAndOnlyFromWhatIsOn() throws {
        let box = try pluginHome()
        let placements = Paths.$scopedHome.withValue(box.root) {
            Inventory.scan(adapters: [DefaultAdapters.claudeCode], codexDisabled: [])[0].placements
        }
        let names = placements.map(\.copy.name).sorted()
        #expect(names == ["rescue", "tool:rescue"])
        let plugin = try #require(placements.first { $0.copy.name == "tool:rescue" })
        #expect(plugin.isHarnessOwned)
        #expect(plugin.copy.entryPath.contains("/1.0/"))
        // Apart from the user's own skill of the same name: neither hides the other.
        #expect(placements.allSatisfy { $0.state == .loaded })
    }

    @Test func pluginOriginNamesThePluginAndItsMarketplace() throws {
        let box = try pluginHome()
        let origin = Paths.$scopedHome.withValue(box.root) { () -> SkillProvenance in
            let results = Inventory.scan(adapters: [DefaultAdapters.claudeCode], codexDisabled: [])
            let group = Overview.groups(from: results).first { $0.name == "tool:rescue" }!
            return ProvenanceRecords.load().origin(of: group, mark: nil)
        }
        guard case .claudePlugin(let plugin) = origin else { Issue.record("\(origin)"); return }
        #expect(plugin.id == "tool@mkt")
        #expect(plugin.repo == "someone/market")
        #expect(plugin.version == "1.0")
        #expect(origin.installedAt != nil)
        #expect(origin.url?.absoluteString == "https://github.com/someone/market")
        #expect(!origin.canMark)
    }

    private func origins(_ box: Sandbox, marks: [String: String] = [:]) -> [String: SkillProvenance] {
        Paths.$scopedHome.withValue(box.root) {
            let results = Inventory.scan(adapters: [DefaultAdapters.claudeCode], codexDisabled: [])
            let records = ProvenanceRecords.load()
            var out: [String: SkillProvenance] = [:]
            for group in Overview.groups(from: results) {
                out[group.name] = records.origin(of: group, mark: marks[group.name].map { .init(text: $0, date: Date()) })
            }
            return out
        }
    }

    @Test func recordsGitLinksAndUnknownAreToldApart() throws {
        let box = try Sandbox()
        try box.skill(".claude/skills", "fromsh")
        try write("""
        {"version": 3, "skills": {"fromsh": {"source": "matt/skills", "sourceType": "github",
          "skillPath": "skills/fromsh/SKILL.md", "installedAt": "2026-07-09T06:12:36.317Z"}}}
        """, box.path(".agents/.skill-lock.json"))
        let repo = try box.skill("code/repo/skills", "cloned")
        try write("[core]\n\tbare = false\n[remote \"origin\"]\n\turl = git@github.com:owner/repo.git\n", box.path("code/repo/.git/config"))
        try box.link(".claude/skills/cloned", to: repo)
        let loose = try box.skill("Downloads/pack", "linked")
        try box.link(".claude/skills/linked", to: loose)
        try box.skill(".claude/skills", "mystery")

        let found = origins(box)
        #expect(found["fromsh"] == .skillsSh(repo: "matt/skills", path: "skills/fromsh",
                                              installedAt: found["fromsh"]?.installedAt))
        #expect(found["fromsh"]?.installedAt != nil)
        #expect(found["fromsh"]?.url?.absoluteString == "https://github.com/matt/skills/tree/HEAD/skills/fromsh")
        #expect(found["cloned"] == .git(remote: "git@github.com:owner/repo.git"))
        #expect(found["cloned"]?.url?.absoluteString == "https://github.com/owner/repo")
        guard case .link(let target) = found["linked"] else { Issue.record("\(String(describing: found["linked"]))"); return }
        #expect(target.hasSuffix("Downloads/pack/linked"))
        guard case .unknown(let seen) = found["mystery"] else { Issue.record("not unknown"); return }
        #expect(seen != nil)
        #expect(found["mystery"]?.canMark == true)
        #expect(found["fromsh"]?.canMark == false)
    }

    @Test func aMarkComesBeforeGuessesButNotBeforeRecords() throws {
        let box = try Sandbox()
        try box.skill(".claude/skills", "fromsh")
        try write(#"{"skills": {"fromsh": {"source": "matt/skills"}}}"#, box.path(".agents/.skill-lock.json"))
        let loose = try box.skill("Downloads/pack", "linked")
        try box.link(".claude/skills/linked", to: loose)
        let found = origins(box, marks: ["fromsh": "elsewhere", "linked": "https://example.com/pack 朋友給的"])
        guard case .skillsSh = found["fromsh"] else { Issue.record("record should win"); return }
        guard case .marked(let text, _) = found["linked"] else { Issue.record("mark should win"); return }
        #expect(text.hasPrefix("https://example.com/pack"))
        #expect(found["linked"]?.url?.absoluteString == "https://example.com/pack")
    }

    @Test func remotesAreShownWithoutCredentials() {
        #expect(SkillProvenance.webURL("https://user:token@github.com/o/r.git")?.absoluteString == "https://github.com/o/r")
        #expect(SkillProvenance.shortRemote("https://github.com/o/r.git") == "o/r")
        #expect(SkillProvenance.shortRemote("https://gitlab.com/g/p") == "gitlab.com/g/p")
        #expect(SkillProvenance.shortRemote("ssh://git@host/x") == "ssh://git@host/x")
    }

    @Test func aDotfilesRepositoryAboveTheAgentFolderIsNotASource() throws {
        let box = try Sandbox()
        try box.skill(".claude/skills", "plain")
        try write("[remote \"origin\"]\n\turl = https://github.com/me/dotfiles\n", box.path(".claude/.git/config"))
        guard case .unknown = origins(box)["plain"] else { Issue.record("dotfiles taken as source"); return }
    }

    @Test func aSkillClonedStraightIntoAnAgentFolderKeepsItsSource() throws {
        let box = try Sandbox()
        try box.skill(".claude/skills", "cloned")
        try write("[remote \"origin\"]\n\turl = https://github.com/me/cloned\n", box.path(".claude/skills/cloned/.git/config"))
        #expect(origins(box)["cloned"] == .git(remote: "https://github.com/me/cloned"))
    }
}
