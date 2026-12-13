import Foundation
import Testing
@testable import TackroomKit

struct AdoptionReviewTests {
    private func permissions(_ path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path + "/SKILL.md")[.posixPermissions] as? Int
    }

    private func mode(_ folder: String, _ value: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: value], ofItemAtPath: folder + "/SKILL.md")
    }

    @Test func privateCopiesWithDifferentModesAlsoNeedReview() throws {
        let t = try OpsBox()
        let claude = try t.box.skill(".claude/skills", "sample")
        let codex = try t.box.skill(".codex/skills", "sample")
        try mode(claude, 0o600)
        try mode(codex, 0o644)
        let plan = t.ops.planAdopt(try #require(t.group("sample")))
        #expect(plan.blocker != nil)
    }

    @Test func externalSourceStaysLinkedAndReportsNoUpstream() throws {
        let t = try OpsBox()
        let source = try t.box.skill("mine", "sample")
        try t.box.link(".claude/skills/sample", to: source)
        try t.box.link(".agents/skills/sample", to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: source)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source) }
        let plan = t.ops.planAdopt(try #require(t.group("sample")))
        #expect(plan.preview.contains { $0.kind == .warning && $0.text == L("沒有上游來源，不會收到更新") })
        try t.ops.execute(plan)
        #expect(t.ops.store.readLock().skills["sample"]?.linkedPath == Paths.realpath(source))
        #expect(Paths.pointsTo(t.box.path(".agents/skills/sample"), source))
        #expect(Paths.pointsTo(t.box.path(".claude/skills/sample"), source))
    }

    @Test(arguments: [true, false])
    func choosingPermissionsPreviewsBothOriginalsAndUndoRestoresEach(_ useShared: Bool) throws {
        let t = try OpsBox(withDSH: true)
        let shared = try t.box.skill(".agents/skills", "sample")
        let claude = try t.box.skill(".claude/skills", "sample")
        try mode(shared, 0o600)
        try mode(claude, 0o644)
        let group = try #require(t.group("sample"))
        #expect(group.differingPair == nil)
        let blocked = t.ops.planAdopt(group)
        #expect(blocked.blocker != nil)
        let review = try #require(blocked.adoptionReview)
        #expect(review.canChooseSource)
        #expect(review.paths == [shared, claude])
        #expect(review.differences.map(\.relativePath) == ["SKILL.md"])
        #expect(review.differences.first?.modes == ["600", "644"])
        let source = useShared ? shared : claude
        let plan = t.ops.planAdopt(group, reviewing: review, sourcePath: source)
        #expect(plan.blocker == nil)
        #expect(plan.preview.contains { $0.text.contains(source) })
        #expect(plan.preview.contains { $0.text.contains("SKILL.md") && $0.text.contains(useShared ? "600" : "644") })
        let fm = FileManager.default
        let store = t.ops.store.skillDir("sample").path
        #expect(!fm.fileExists(atPath: store))
        #expect(try permissions(shared) == 0o600)
        #expect(try permissions(claude) == 0o644)
        try t.ops.execute(plan)
        #expect(Paths.pointsTo(shared, store) && Paths.pointsTo(claude, store))
        #expect(try permissions(store) == (useShared ? 0o600 : 0o644))
        #expect(Set(t.ops.store.readLock().skills["sample"]?.harnesses ?? []) == [SharedSkills.id, "claude-code"])
        let undo = t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first))
        try t.ops.execute(undo)
        #expect(!fm.fileExists(atPath: store))
        #expect(!t.isLink(".agents/skills/sample"))
        #expect(!t.isLink(".claude/skills/sample"))
        #expect(try permissions(shared) == 0o600)
        #expect(try permissions(claude) == 0o644)
        #expect(t.ops.store.readLock().skills["sample"] == nil)
    }

    @Test func onlyReviewedPermissionsCanChange() throws {
        let t = try OpsBox()
        let shared = try t.box.skill(".agents/skills", "sample")
        let claude = try t.box.skill(".claude/skills", "sample")
        try mode(shared, 0o600)
        try mode(claude, 0o644)
        let group = try #require(t.group("sample"))
        let review = try #require(t.ops.planAdopt(group).adoptionReview)
        #expect(t.ops.planAdopt(group, reviewing: review, sourcePath: t.box.path("elsewhere")).blocker != nil)
        let plan = t.ops.planAdopt(group, reviewing: review, sourcePath: claude)
        try mode(shared, 0o640)
        #expect(t.ops.planAdopt(group, reviewing: review, sourcePath: claude).blocker != nil)
        #expect(throws: (any Error).self) { try t.ops.execute(plan) }
        #expect(t.ops.pendingPlan() == nil)
        #expect(!t.isLink(".agents/skills/sample"))
        #expect(!t.isLink(".claude/skills/sample"))
        #expect(!FileManager.default.fileExists(atPath: t.ops.store.skillDir("sample").path))
    }

    @Test func ignoredFilesAndUnsafeLinksCannotBeApprovedAsPermissions() throws {
        let t = try OpsBox()
        let shared = try t.box.skill(".agents/skills", "sample")
        let claude = try t.box.skill(".claude/skills", "sample")
        try mode(shared, 0o600)
        try mode(claude, 0o644)
        try "private".write(toFile: shared + "/.DS_Store", atomically: true, encoding: .utf8)
        let group = try #require(t.group("sample"))
        let review = try #require(t.ops.planAdopt(group).adoptionReview)
        #expect(!review.canChooseSource)
        #expect(review.differences.contains { $0.relativePath == ".DS_Store" && $0.contentDiffers && $0.modes.last! == nil })
        #expect(t.ops.planAdopt(group, reviewing: review, sourcePath: claude).blocker != nil)
        try t.box.link(".agents/skills/sample/.cache", to: claude)
        let unsafe = t.ops.planAdopt(group)
        #expect(unsafe.blocker != nil)
        #expect(unsafe.adoptionReview == nil)
    }

    @Test func accessErrorsIdentifyTheSourceFileOrParentToReplace() throws {
        let t = try OpsBox()
        let parent = t.box.path(".claude/skills")
        let folder = try t.box.skill(".claude/skills", "sample")
        let group = try #require(t.group("sample"))
        try mode(folder, 0)
        let denied = try #require(t.ops.planAdopt(group).adoptionAccessPath)
        #expect(denied == Paths.realpath(folder + "/SKILL.md"))
        try mode(folder, 0o600)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent) }
        #expect(t.ops.planAdopt(group).adoptionAccessPath == parent)
    }

    @Test func adoptingPermissionsRetargetsDependentLinksAndUndoRestoresTheirOriginalRoute() throws {
        let t = try OpsBox(withDSH: true)
        let shared = try t.box.skill(".agents/skills", "sample")
        let claude = try t.box.skill(".claude/skills", "sample")
        try mode(shared, 0o600)
        try mode(claude, 0o644)
        let link = ".codex/skills/sample"
        let original = "../../.claude/skills/sample"
        try t.box.link(link, to: original)
        let group = try #require(t.group("sample"))
        let review = try #require(t.ops.planAdopt(group).adoptionReview)
        let plan = t.ops.planAdopt(group, reviewing: review, sourcePath: shared)
        try #require(plan.blocker == nil)
        try t.ops.execute(plan)
        let stored = t.ops.store.skillDir("sample").path
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: t.box.path(link)) == stored)
        #expect(t.ops.store.readLock().skills["sample"]?.harnesses.contains("codex") == true)
        try t.ops.execute(t.ops.planUndo(try #require(Activity.load(store: t.ops.store).first)))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: t.box.path(link)) == original)
        #expect(Paths.pointsTo(t.box.path(link), claude))
        #expect(try permissions(claude) == 0o644)
    }
}
