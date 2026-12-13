import Foundation
import Testing
@testable import TackroomKit

struct InstallReviewTests {
    @Test func reimportReusesTheSameMemberAndAddsTheRest() throws {
        let t = try OpsBox()
        try t.box.skill("repo", "tdd")
        try t.ops.execute(t.ops.planInstallSelection(SkillFinder.find(in: t.box.path("repo")), harnesses: ["claude-code"],
                                                    source: "github:Tools/PStack"))
        let before = try #require(t.ops.store.readLock().skills["tdd"])
        try t.box.skill("repo", "other")
        let skills = SkillFinder.find(in: t.box.path("repo"))
        let source = "git:https://github.com/tools/pstack.git"
        let plan = t.ops.planInstallSelection(skills, harnesses: ["codex"], source: source)
        #expect(plan.preview.contains { $0.kind == .keep && $0.text.contains("tdd") })
        try t.ops.execute(plan)
        let lock = t.ops.store.readLock()
        #expect(lock.skills["tdd"] == before)
        #expect(lock.skills["other"]?.harnesses == ["codex"])
        #expect(lock.skills.count == 2)
        #expect(InstallReview(skills, source: source, lock: lock).members.allSatisfy { $0.reuse })
        #expect(InstallReview(skills, source: source, ref: "other", lock: lock).members.allSatisfy { $0.separate })
        #expect(t.ops.planAdd(skills, harnesses: [], source: source).blocker != nil)
    }

    @Test func separateNamesSurviveUpdatesAndPackMembershipChecks() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "tk-up", description: "personal")
        try t.ops.execute(t.ops.planAdopt(try #require(t.group("tk-up"))))
        let personal = t.ops.store.readLock().skills["tk-up"]
        let up = try Upstream(in: t.box)
        try up.write("skills/other/SKILL.md", "---\nname: other\ndescription: other\n---\n")
        try up.commit("pack")
        let checker = t.checker()
        let tree = try checker.downloadForInstall(up.url)
        defer { try? FileManager.default.removeItem(at: tree.folder) }
        let found = SkillFinder.find(in: tree.folder.path)
        let source = "git:" + up.url
        let plan = t.ops.planInstallSelection(found, harnesses: ["claude-code", "codex"], source: source, commit: tree.commit)
        try #require(plan.blocker == nil)
        try t.ops.execute(plan)
        let lock = t.ops.store.readLock()
        let name = "upstream-tk-up"
        #expect(lock.skills["tk-up"] == personal)
        #expect(lock.skills[name]?.upstreamName == "tk-up")
        #expect(lock.skills[name]?.path == "skills/tk-up")
        #expect(t.group(name)?.description == "v1")
        #expect(t.group("tk-up")?.description == "personal")
        #expect(t.isLink(".claude/skills/" + name))
        #expect(t.isLink(".codex/skills/" + name))
        #expect(SkillFinder.find(in: tree.folder.path) == found)
        #expect(InstallReview(found, source: source, lock: lock).members.allSatisfy { $0.reuse })
        let initial = try #require(checker.run(fetch: false, inspectPacks: true).packChecks.first)
        #expect(!initial.needsReview)
        try up.write("skills/tk-up/SKILL.md", "---\nname: tk-up\ndescription: v2\n---\nChanged\n")
        try up.commit("update")
        let check = try #require(checker.run(inspectPacks: true).packChecks.first)
        #expect(check.updates.map(\.name) == [name])
        #expect(check.updates.first?.renamedTo == nil)
        #expect(check.added.isEmpty && check.removed.isEmpty)
        try t.ops.execute(t.ops.planSyncPack(check))
        #expect(t.group(name)?.description == "v2")
        #expect(t.group("tk-up")?.description == "personal")
        #expect(t.ops.store.readLock().skills["tk-up"] == personal)
        #expect(checker.run(fetch: false, inspectPacks: true).packChecks.first?.needsReview == false)
    }

    @Test func namesAreUniqueAcrossSourcesAndCannotReplaceRemoteOrLinkedCopies() throws {
        let t = try OpsBox()
        try t.box.skill("repo", "tdd")
        let found = SkillFinder.find(in: t.box.path("repo"))
        let lock = Lockfile(skills: [
            "tdd": LockEntry(source: "github:one/tools", path: "tdd", contentHash: "a", harnesses: []),
            "tools-tdd": LockEntry(source: "linked:~/mine", contentHash: "b", harnesses: [])
        ])
        let row = try #require(InstallReview(found, source: "github:two/tools", lock: lock, takingOver: true).members.first)
        #expect(row.separate && !row.canTakeOver)
        #expect(row.name == "tools-tdd-2")
        #expect(NewSkill.nameProblem(row.name) == nil)
        let nested = InstallReview(found, source: "github:one/tools", lock: lock)
        #expect(nested.members.first?.reuse == true)
        var other = found
        other[0].pathInSource = "elsewhere/tdd"
        #expect(InstallReview(other, source: "github:one/tools", lock: lock).members.first?.separate == true)
        let local = Lockfile(skills: ["tdd": LockEntry(source: "adopted", contentHash: "b", harnesses: [])])
        #expect(InstallReview(found, source: "github:two/tools", lock: local).members.first?.separate == true)
        #expect(InstallReview(found, source: "github:two/tools", lock: local, takingOver: true).members.first?.name == "tdd")
    }

    @Test func bindingRequiresOneChoicePerMemberAndSyncRemembersThePath() throws {
        let t = try OpsBox()
        try t.box.skill("local", "one")
        try t.box.skill("local", "two")
        try t.ops.execute(t.ops.planInstallSelection(SkillFinder.find(in: t.box.path("local")), harnesses: [],
                                                    source: "local:mine"))
        let lock = t.ops.store.readLock()
        let pack = try #require(SkillPack.indexed(in: lock)["one"])
        try t.box.skill("source/a", "one")
        try t.box.skill("source/b", "one")
        try t.box.skill("source", "two")
        let found = SkillFinder.find(in: t.box.path("source"))
        let review = InstallReview(found, source: "github:test/tools", lock: lock, binding: pack)
        let selected = Set(found.filter { $0.pathInSource != "b/one" }.map(\.id))
        #expect(t.ops.planReviewedInstall(review, choosing: Set(found.map(\.id)), harnesses: []).blocker != nil)
        let plan = t.ops.planReviewedInstall(review, choosing: selected, harnesses: [])
        try #require(plan.blocker == nil)
        try t.ops.execute(plan)
        let next = t.ops.store.readLock()
        #expect(next.skills["one"]?.path == "a/one")
        let remote = try #require(SkillPack.indexed(in: next)["one"])
        let check = try PackCheck(pack: remote, lock: next, commit: "new", found: found, result: UpdateCheckResult())
        #expect(check.added.isEmpty)
    }

    @Test func namespacesNeverFollowLinkedHeadersOrApproveChangedInputs() throws {
        let t = try OpsBox()
        try t.box.skill("base", "tdd")
        try t.box.skill("other", "tdd")
        try t.ops.execute(t.ops.planInstallSelection(SkillFinder.find(in: t.box.path("base")), harnesses: [], source: "github:a/base"))
        let found = SkillFinder.find(in: t.box.path("other"))
        let plan = t.ops.planInstallSelection(found, harnesses: ["codex"], source: "github:b/other")
        try #require(plan.blocker == nil)
        let file = t.box.path("other/tdd/SKILL.md")
        try "changed".write(toFile: file, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.store.readLock().skills["other-tdd"] == nil)
        let target = t.box.path("base/tdd/SKILL.md")
        let original = try Data(contentsOf: URL(fileURLWithPath: target))
        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
        #expect(throws: (any Error).self) {
            try SkillNamespace(original: "tdd", name: "other-tdd").apply(in: URL(fileURLWithPath: t.box.path("other/tdd")))
        }
        #expect(try Data(contentsOf: URL(fileURLWithPath: target)) == original)
    }
}
