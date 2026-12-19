import Foundation
import Testing
@testable import TackroomApp
@testable import TackroomKit

@MainActor
struct UpdateAndTagReviewTests {
    @Test func completedPackCannotReappearDuringAQueuedCheck() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        let ops = model.operations
        let names = ["existing", "incoming", "other", "next"]
        for name in names {
            try FileManager.default.createDirectory(at: box.url(name), withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: Test\n---\nBody".write(
                to: box.url("\(name)/SKILL.md"), atomically: true, encoding: .utf8)
        }
        let found = SkillFinder.find(in: box.root.path)
        try Paths.$scopedHome.withValue(box.root) {
            for name in ["existing", "other"] {
                let source = "github:team/" + name
                try ops.execute(ops.planAdd(found.filter { $0.name == name }, harnesses: [], source: source,
                                            pack: SkillPackSettings(id: source)))
            }
        }
        model.lock = ops.store.readLock()
        func check(_ name: String, adding member: String) throws -> PackCheck {
            let pack = try #require(model.packs[name])
            return try PackCheck(pack: pack, lock: model.lock, commit: "new",
                                 found: found.filter { $0.name == name || $0.name == member }, result: UpdateCheckResult())
        }
        let first = try check("existing", adding: "incoming")
        let second = try check("other", adding: "next")
        let original = [first, second]
        model.packChecks = original
        model.packIssues = [first.id: "first", second.id: "second"]
        let plan = try Paths.$scopedHome.withValue(box.root) {
            let plan = ops.planSyncPack(first)
            try #require(plan.blocker == nil)
            #expect(model.pendingUpdateCount == 2)
            try ops.execute(plan)
            return plan
        }
        model.updateCheckInFlight = true
        model.updateCheckFetching = true
        model.pendingUpdateFetch = true
        let generation = model.checkGeneration
        model.finishPackReview(plan)
        #expect(model.pendingUpdateCount == 1 && model.packChecks.first?.id == second.id)
        #expect(model.packIssues == [second.id: "second"])
        #expect(model.checkGeneration != generation && model.pendingUpdateFetch == true)
        model.previewSync(first)
        #expect(model.packPreviewID == nil)
        model.packChecks = original
        model.lock = ops.store.readLock()
        #expect(model.packChecks.map(\.id) == [second.id])
        #expect(model.currentPackChecks(original).map(\.id) == [second.id])
        model.lock.skills["other"]?.pack?.skippedMembers = ["next": "next"]
        #expect(model.packChecks.isEmpty && model.pendingUpdateCount == 0)
        #expect(model.currentPackChecks(original).isEmpty)
    }

    @Test func packChoicesRequireEveryDecisionAndTheCurrentReview() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let model = AppModel(home: box.root, adapters: [], defaults: nil)
        model.selection = .updates
        for name in ["installed", "member"] {
            try FileManager.default.createDirectory(at: box.url(name), withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: Test\n---\nBody".write(
                to: box.url("\(name)/SKILL.md"), atomically: true, encoding: .utf8)
        }
        let found = SkillFinder.find(in: box.root.path)
        let file = try #require(found.first { $0.name == "member" })
        var entry = LockEntry(source: "github:team/pack", path: "installed", contentHash: "one", harnesses: [])
        entry.pack = SkillPackSettings(id: "github:team/pack")
        let lock = Lockfile(skills: ["installed": entry])
        let pack = try #require(SkillPack.indexed(in: lock)["installed"])
        let check = try PackCheck(pack: pack, lock: lock, commit: "new", found: found, result: UpdateCheckResult())
        let conflict = PackNameConflict(skill: file, alternate: "pack-member", paths: [file.path], managed: nil)
        let review = PackConflictReview(check: check, conflicts: [conflict], generation: model.checkGeneration)
        model.packConflictReview = review
        #expect(!model.canReviewPack && !model.paletteAvailable)
        model.reviewChoices([:], for: review)
        #expect(model.packConflictReview?.id == review.id)
        model.selection = .overview
        model.reviewChoices([conflict: .keep], for: review)
        #expect(model.packConflictReview == nil && model.packPreviewID == nil && model.proposal == nil)
    }

    @Test func pendingBatchOwnsReviewUntilDismissal() async throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let model = AppModel(home: sandbox.root, adapters: [], defaults: nil)
        model.updates = ["first", "second"].map { name in
            UpdateCandidate(name: name, fromCommit: "old", toCommit: "new", newPath: sandbox.root.path,
                            oldPath: sandbox.root.path, newHash: "new", upstreamReceiptHash: "new",
                            localHash: "old", reviewedLocal: "old", local: .none)
        }
        model.packPreviewID = UUID()
        model.previewID = UUID()
        try #require(model.proposeUpdateBatch())
        let id = try #require(model.updateBatch?.id)
        #expect(model.packPreviewID == nil && model.previewID == nil)
        #expect(!model.canReviewPack)
        model.cancelUpdateBatch(id)
        for _ in 0..<100 where model.progress.current != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.updateBatch == nil)
        #expect(model.canReviewPack)
    }

    @Test(arguments: [true, false])
    func individualUpdateSelectionSurvivesAPendingListRefresh(removedBeforeClick: Bool) throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let model = AppModel(home: sandbox.root, adapters: [], defaults: nil)
        defer { model.toastDismissal?.cancel() }
        func candidate(_ name: String) -> UpdateCandidate {
            UpdateCandidate(name: name, fromCommit: "old", toCommit: "new", newPath: sandbox.root.path,
                            oldPath: sandbox.root.path, newHash: "new", upstreamReceiptHash: "new",
                            localHash: "old", reviewedLocal: "old", local: .none)
        }
        let first = candidate("first"), target = candidate("target")
        model.updates = [first, target]
        #expect(model.currentUpdate == first)
        let review = UpdateBatchReview()
        model.updateBatch = review
        if removedBeforeClick { model.updates = [first] }
        model.openIndividualUpdate(target, from: review.id)
        if removedBeforeClick {
            #expect(model.toast == L("這個更新已不在待審清單。"))
            #expect(model.toastPlain)
        } else {
            #expect(model.currentUpdate == target)
            model.updates = [first]
        }
        #expect(model.selection == .updates)
        #expect(model.updateSelection == target.key)
        #expect(model.currentUpdate == nil)
        model.selectUpdate(first)
        #expect(model.currentUpdate == first)
    }

    /// A row picked in the list (not from 全部更新) gives way to the next
    /// pending update once it is applied, skipped or pinned.
    @Test func aNormallySelectedUpdateThatLeavesFallsBackToTheNextOne() throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let model = AppModel(home: sandbox.root, adapters: [], defaults: nil)
        defer { model.toastDismissal?.cancel() }
        func candidate(_ name: String) -> UpdateCandidate {
            UpdateCandidate(name: name, fromCommit: "old", toCommit: "new", newPath: sandbox.root.path,
                            oldPath: sandbox.root.path, newHash: "new", upstreamReceiptHash: "new",
                            localHash: "old", reviewedLocal: "old", local: .none)
        }
        let first = candidate("first"), second = candidate("second")
        model.updates = [first, second]
        model.selectUpdate(first)
        #expect(!model.updateSelectionPinned)
        model.updates = [second]
        #expect(model.currentUpdate == second)

        let review = UpdateBatchReview()
        model.updates = [first, second]
        model.updateBatch = review
        model.openIndividualUpdate(second, from: review.id)
        #expect(model.updateSelectionPinned)
        // A write on another skill keeps the pin; one on the pinned update ends it.
        func plan(_ op: JournalOp) -> Plan { Plan(title: "t", op: op, actor: "test", preview: [], steps: [], blocker: nil) }
        model.releaseUpdatePin(for: [plan(.toggle(name: "first", harness: "codex", on: false))])
        #expect(model.updateSelectionPinned)
        model.releaseUpdatePin(for: [plan(.update(name: "second"))])
        #expect(!model.updateSelectionPinned)
        model.updates = [first]
        #expect(model.currentUpdate == first)
    }

    @Test func autoTagUsesTheUntaggedPageAndUndoesOnlyTheCheckedSuggestions() throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let agent = DefaultAdapters.claudeCode
        let model = AppModel(home: sandbox.root, adapters: [agent], defaults: nil)
        defer { model.toastDismissal?.cancel() }

        var placements: [Placement] = []
        for name in ["peer", "target", "figma-layout", "wiki-notes"] {
            let folder = sandbox.url(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: Example\n---\nInstructions.\n"
                .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            let copy = try #require(Scanner.readEntry(folder.path, name: name, acceptFlatMarkdown: false))
            let root = SkillRoot(sandbox.root.path, .global, rank: 0,
                                 role: name == "wiki-notes" ? .builtin : .user)
            placements.append(.init(harnessID: agent.id, copy: copy, root: root, rootPath: root.path, state: .loaded))
        }
        model.globalResults = [.init(adapter: agent, placements: placements, roots: [])]
        for name in ["peer", "target"] {
            model.lock.skills[name] = .init(source: "github:org/example", contentHash: "", harnesses: [])
        }
        model.setTag("開發工具", on: true, for: ["peer"])
        model.searchText = "query that matches nothing"
        #expect(model.skillCount == 3)
        #expect(model.untaggedPageCount == 2)
        #expect(model.tagCounts.first { $0.name == "開發工具" }?.count == 1)

        model.openAutoTag()
        #expect(model.selection == .untagged)
        let draft = try #require(model.autoTagDraft)
        #expect(draft.selected == ["figma-layout", "target"])
        #expect(draft.suggestions.last?.reason == .sameSource(peers: ["peer"]))

        model.selection = .overview
        #expect(model.autoTagDraft == nil)
        model.openAutoTag()
        model.autoTagDraft?.selected.remove("figma-layout")
        model.applyAutoTag()
        #expect(model.autoTagDraft == nil)
        #expect(model.tags(of: "target") == ["開發工具"])
        #expect(model.tags(of: "figma-layout").isEmpty)
        #expect(model.toastUndo != nil)
        model.undoToast()
        #expect(model.tags(of: "target").isEmpty)
        #expect(model.tags(of: "peer") == ["開發工具"])
        #expect(model.toastUndo == nil)
    }

    @Test func navigatingWhileAnInstallWaitsForTheWriterKeepsTheNewPage() async throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let model = AppModel(home: sandbox.root, defaults: nil)
        defer { model.changeTask?.cancel(); model.watcher = nil; model.usageTimer?.cancel() }
        let legacyUsage = sandbox.url(".tackroom/cache/usage-v1.json")
        try FileManager.default.createDirectory(at: legacyUsage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: legacyUsage)
        model.updateTimerStarted = true
        let name = "new-skill"
        let source = sandbox.url(name)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: New skill\n---\nInstructions.\n"
            .write(to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let ops = model.operations
        let plan = ops.planAdd(SkillFinder.find(in: source.path), harnesses: [], source: "local:")

        try ops.withWriter {
            model.run(plan)
            #expect(model.isWriting)
            model.selection = .activity
            model.searchText = "keep this"
            #expect(ops.store.readLock().skills[name] == nil)
        }

        let deadline = ContinuousClock.now + .seconds(10)
        while (model.lastScan == nil || model.usageCompletedAt == nil) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(model.lastScan != nil)
        try #require(model.usageCompletedAt != nil)
        #expect(!FileManager.default.fileExists(atPath: legacyUsage.path))
        #expect(model.lock.skills[name] != nil)
        #expect(model.selection == .activity)
        #expect(model.searchText == "keep this")
        #expect(model.spotlight.isEmpty)
    }

    @Test func spotlightOpensTheGlobalCopyWhenAProjectHasTheSameName() async throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let agent = DefaultAdapters.claudeCode
        let model = AppModel(home: sandbox.root, adapters: [agent], defaults: nil)
        model.welcomeShown = false
        let name = "same-name"
        let project = Project(name: "sample", path: sandbox.url("sample").path)
        let projectRoot = try #require(agent.projectRoots.first)
        let projectCopy = sandbox.url("sample/skills/\(name)")
        let storedCopy = model.operations.store.skillDir(name)
        for (folder, description) in [(projectCopy, "Project copy"), (storedCopy, "Global copy")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: \(description)\n---\nInstructions.\n"
                .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        let copy = try #require(Scanner.readEntry(projectCopy.path, name: name, acceptFlatMarkdown: false))
        let placement = Placement(harnessID: agent.id, copy: copy, root: projectRoot,
                                  rootPath: projectCopy.deletingLastPathComponent().path, state: .loaded, projectID: project.id)
        model.projects = [project]
        model.projectScans[project.id] = ProjectScan(access: .ok, results: [HarnessResult(adapter: agent, placements: [placement], roots: [])])
        model.lock.skills[name] = LockEntry(source: "local:", contentHash: "test", harnesses: [])
        let stored = try #require(Scanner.readEntry(storedCopy.path, name: name, acceptFlatMarkdown: false))
        model.storedCopies[name] = stored
        model.selection = .project(project.id)
        #expect(model.detailGroup(named: name, in: .project(project.id))?.description == "Project copy")

        model.spotlightInstalled([name], projectNames: [], project: nil)

        #expect(model.selection == .overview)
        #expect(model.spotlight == [name])
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(model.selectedSkill == name)
        #expect(model.detailGroup(named: name, in: .overview)?.description == "Global copy")
    }

    @Test func spotlightUsesTheInstalledCopyForDetailsPreviewAndExport() async throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let claude = DefaultAdapters.claudeCode
        let codex = DefaultAdapters.codex
        let model = AppModel(home: sandbox.root, adapters: [claude, codex], defaults: nil)
        model.welcomeShown = false
        let name = "lint"
        let unmanaged = sandbox.url("claude/lint")
        let installed = model.operations.store.skillDir(name)
        for (folder, description) in [(unmanaged, "Claude original"), (installed, "Codex installed")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "---\nname: lint\ndescription: \(description)\n---\n\(description) instructions.\n"
                .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        let codexLink = sandbox.url("codex/lint")
        try FileManager.default.createDirectory(at: codexLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: codexLink, withDestinationURL: installed)
        model.globalResults = try [(claude, unmanaged), (codex, codexLink)].map { agent, folder in
            let copy = try #require(Scanner.readEntry(folder.path, name: name, acceptFlatMarkdown: false))
            let root = try #require(agent.globalRoots.first)
            let placement = Placement(harnessID: agent.id, copy: copy, root: root,
                                      rootPath: folder.deletingLastPathComponent().path, state: .loaded)
            return HarnessResult(adapter: agent, placements: [placement], roots: [])
        }
        var entry = LockEntry(source: "local:", contentHash: "test", harnesses: [codex.id])
        entry.installationID = UUID().uuidString
        model.lock.skills[name] = entry
        let stored = try #require(model.operations.store.storedCopy(of: name, entry: entry))
        model.storedCopies[name] = stored
        let before = try #require(model.detailGroup(named: name, in: .overview))
        let oldCopy = try #require(model.shownCopy(of: before))
        #expect(oldCopy.description == "Claude original")
        let guide = unmanaged.appendingPathComponent("guide.md")
        try "Claude guide".write(to: guide, atomically: true, encoding: .utf8)
        let opened = SkillDocument.OpenFile(copyPath: oldCopy.entryPath, path: guide.path)
        let oldDocument = SkillDocument(copyPath: oldCopy.entryPath, folder: oldCopy.resolvedPath, entryFile: oldCopy.skillFile)
        #expect(oldDocument.documentPath(openFile: opened) == guide.path)
        model.previewedSkill = (name, .overview)
        #expect(model.previewURL?.path == oldCopy.skillFile)

        model.spotlightInstalled([name], projectNames: [], project: nil)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(model.selectedSkill == name)
        let detail = try #require(model.detailGroup(named: name, in: .overview))
        #expect(detail.description == "Codex installed")
        let newCopy = try #require(model.shownCopy(of: detail))
        #expect(newCopy.entryPath == installed.path)
        let newDocument = SkillDocument(copyPath: newCopy.entryPath, folder: newCopy.resolvedPath, entryFile: newCopy.skillFile)
        let documentPath = try #require(newDocument.documentPath(openFile: opened))
        #expect((documentPath as NSString).lastPathComponent == "SKILL.md")
        #expect(try String(contentsOfFile: documentPath, encoding: .utf8).contains("Codex installed instructions."))
        let preview = try #require(model.previewURL)
        #expect(try String(contentsOf: preview, encoding: .utf8).contains("Codex installed instructions."))

        let source = try #require(model.exportSource(for: name, in: .overview))
        let archive = try SkillExport.zip(source.path, name: name, recordedFile: source.recorded)
        defer { try? FileManager.default.removeItem(at: archive.url.deletingLastPathComponent()) }
        let unpacked = try SkillFinder.unzip(archive.url)
        defer { try? FileManager.default.removeItem(at: unpacked) }
        #expect(SkillFinder.find(in: unpacked.path).first?.description == "Codex installed")
    }

    @Test func usageRequiresACompletedReadableCountAndRetainsTheSavedSort() throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let agent = DefaultAdapters.codex
        let model = AppModel(home: sandbox.root, adapters: [agent], defaults: nil)
        let root = try #require(agent.globalRoots.first)
        let folder = sandbox.url("metered")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: metered\ndescription: Counted skill\n---\nInstructions.\n"
            .write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let copy = try #require(Scanner.readEntry(folder.path, name: "metered", acceptFlatMarkdown: false))
        let placement = Placement(harnessID: agent.id, copy: copy, root: root,
                                  rootPath: sandbox.root.path, state: .loaded)
        let group = SkillGroup(name: copy.name, description: copy.description, placements: [placement], issues: [])
        model.skillSort = .usage
        #expect(model.knownUsage(of: group) == nil)
        model.usageCounted = [group.name]
        #expect(model.knownUsage(of: group) == nil)
        model.usageReadable = [agent.id]
        #expect(model.knownUsage(of: group) == 0)
        model.usage = [group.name: 2]
        #expect(model.knownUsage(of: group) == 2)

        model.usageCounting = false
        #expect(model.knownUsage(of: group) == nil)
        #expect(model.displayedSort == .smart)
        #expect(model.skillSort == .usage)
    }

    @Test func updateSourceSeparatesTheUpstreamFromInstallationHistory() throws {
        var entry = LockEntry(source: "github:GoogleChrome/modern-web-guidance", contentHash: "a", harnesses: ["codex"])
        let source = UpdateSource(entry)
        #expect(source.label == "GoogleChrome/modern-web-guidance")
        #expect(source.caption == "GitHub · GoogleChrome/modern-web-guidance")
        #expect(source.commitURL("f86bda7")?.absoluteString == "https://github.com/GoogleChrome/modern-web-guidance/commit/f86bda7")
        #expect(source.commitURL("../bad") == nil)
        #expect(UpdateSource.method(entry, name: "one", projectID: nil, history: []) == L("未記錄"))
        let project = UUID()
        let adoption = ActivityEntry(id: "a", date: Date(), actor: "gui", title: "adopt",
                                     op: .adopt(name: "one", originals: []), undone: false)
        #expect(UpdateSource.method(entry, name: "one", projectID: nil, history: [adoption]) == L("接管既有 Skill"))
        #expect(UpdateSource.method(entry, name: "one", projectID: project, history: [adoption]) == L("未記錄"))
        entry.harnesses = [SharedSkills.id, "codex"]
        let readers: [String: Set<String>] = ["codex": ["one"], "cursor": ["one"], "opencode": ["two"]]
        #expect(UpdateSource.affectedAgents(entry, name: "one", sharedLoads: readers) == ["codex", "cursor"])
        entry.source = "git:https://name:private@example.test/a/b.git?token=hidden#extra"
        let other = UpdateSource(entry)
        #expect(other.label == "example.test/a/b")
        #expect(other.location == "https://example.test/a/b.git")
        #expect(other.repository?.absoluteString == "https://example.test/a/b")
        #expect(other.commitURL("f86bda7") == nil)
    }

    @Test func reviewGroupsFindingsWithoutLosingEvidenceOrLoweringSeverity() throws {
        let box = try AppTestSandbox()
        defer { box.remove() }
        let old = box.url("old"), new = box.url("new")
        for dir in [old, new] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        for path in ["SKILL.md", "usage.md"] {
            try "Before\nEXAMPLE_TOKEN\nAfter".write(to: new.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        try "https://one.example\nhttps://two.example\nSyntax: fetch()".write(to: new.appendingPathComponent("links.md"), atomically: true, encoding: .utf8)
        let changes = Differ.compare(old: old.path, new: new.path)
        let groups = UpdateRiskGroup.group(changes)
        #expect(groups.map(\.id.severity) == [.high, .medium, .medium])
        #expect(groups.map { $0.evidence.count } == [2, 2, 1])
        #expect(groups.last?.id.title == L("涉及網路連線的指令"))
        let first = try #require(groups.first?.evidence.first)
        #expect(first.location == "SKILL.md:2")
        #expect(first.context == "  Before\n› EXAMPLE_TOKEN\n  After")
        #expect(first.finding.text == L("涉及金鑰、密碼或登入資訊"))
        #expect(groups.flatMap(\.evidence).count == changes.flatMap(\.risks).count)
    }

    @Test func reviewKeepsLocalEditsAndWaitsForAFreshMerge() throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let base = sandbox.url("base"), local = sandbox.url("local"), new = sandbox.url("new")
        let dependency = "node_modules/pkg/index.js"
        for folder in [base, local, new] {
            let file = folder.appendingPathComponent(dependency)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "original".write(to: file, atomically: true, encoding: .utf8)
        }
        try "base".write(to: base.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "base".write(to: local.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "new".write(to: new.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let file = local.appendingPathComponent(dependency)
        let checker = UpdateChecker(store: Store(root: sandbox.url("store")), cacheRoot: sandbox.url("cache"),
                                    skillsShLock: sandbox.url("no-skills-sh.json"))

        func candidate() throws -> UpdateCandidate {
            let newHash = try Scanner.removalFingerprint(at: new.path)
            let baseFingerprint = try Scanner.removalFingerprint(at: base.path)
            let localFingerprint = try Scanner.removalFingerprint(at: local.path)
            return UpdateCandidate(name: "one", fromCommit: "base", toCommit: "new", newPath: new.path, oldPath: local.path,
                                   newHash: try #require(newHash), upstreamReceiptHash: "new",
                                   basePath: base.path, baseFingerprint: baseFingerprint, localHash: Scanner.hashFolder(local.path).0,
                                   reviewedLocal: try #require(localFingerprint),
                                   local: Differ.localChange(base: base.path, local: local.path))
        }

        try "first edit".write(to: file, atomically: true, encoding: .utf8)
        let a = try candidate()
        #expect(UpdateReview(update: a).offersKeepLocalVersion)
        let first = try UpdateReviewDetails(candidate: a, checker: checker, output: sandbox.url("merge-a"))
        #expect(first.matchingMerge(for: a)?.conflicts.isEmpty == true)

        try "second edit".write(to: file, atomically: true, encoding: .utf8)
        let b = try candidate()
        #expect(b.id == a.id)
        #expect(b.localHash == a.localHash)
        #expect(first.matchingMerge(for: b) == nil)
        let refreshed = try UpdateReviewDetails(candidate: b, checker: checker, output: sandbox.url("merge-b"))
        let merge = try #require(refreshed.matchingMerge(for: b))
        #expect(merge.conflicts.isEmpty)
        #expect(try String(contentsOfFile: merge.path + "/" + dependency, encoding: .utf8) == "second edit")
    }

    @Test func appListHonoursFullSkipsAndLegacyKeys() throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        func candidate(_ hash: String) -> UpdateCandidate {
            UpdateCandidate(name: "one", fromCommit: "base", toCommit: hash, newPath: sandbox.root.path,
                            oldPath: sandbox.root.path, newHash: hash, upstreamReceiptHash: "same",
                            localHash: "local", reviewedLocal: "local", local: .none)
        }
        let a = candidate("full-a"), b = candidate("full-b")
        #expect(a.versionKey == b.versionKey)
        var lock = Lockfile()
        lock.skills[a.name] = LockEntry(source: "github:example/one", contentHash: "base", harnesses: [])
        lock.skills[a.name]?.skipped = [a.newHash]
        #expect(!AppModel.keepsUpdate(a, in: lock))
        #expect(AppModel.keepsUpdate(b, in: lock))
        lock.skills[a.name]?.skipped = [a.versionKey]
        #expect(!AppModel.keepsUpdate(a, in: lock))
    }

    @Test func tagPromptsSaveDuringStoreWritesAndRetainFailedInput() throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let url = sandbox.url("tags.json")
        let model = AppModel(home: sandbox.root, adapters: [], tagBook: TagBook(url: url), defaults: nil)
        model.isWriting = true

        model.tagPrompt = TagPrompt(.create(["one"]))
        model.tagPrompt?.text = "Original"
        model.saveTagPrompt()
        #expect(model.tagPrompt == nil)
        #expect(TagBook(url: url).tags(of: "one") == ["Original"])

        #expect(model.createTag("Taken", for: []))
        model.selection = .tag("Original")
        model.tagPrompt = TagPrompt(.rename("Original"))
        model.tagPrompt?.text = "  Taken  "
        model.saveTagPrompt()
        #expect(model.tagPrompt?.text == "  Taken  ")
        #expect(model.tagPrompt?.error == TagError.exists("Taken").localizedDescription)
        #expect(TagBook(url: url).tags(of: "one") == ["Original"])

        model.tagPrompt?.text = "Renamed"
        model.saveTagPrompt()
        #expect(model.tagPrompt == nil)
        #expect(model.selection == .tag("Renamed"))
        #expect(TagBook(url: url).tags(of: "one") == ["Renamed"])
        #expect(model.isWriting)

        model.tagPrompt = TagPrompt(.delete("Renamed"))
        model.saveTagPrompt()
        #expect(model.tagPrompt == nil)
        #expect(TagBook(url: url).tag(named: "Renamed") == nil)
    }

    @Test func tagPromptRejectsAnOldManagedNameAfterAnUpdateRenamesTheSkill() throws {
        let sandbox = try AppTestSandbox()
        defer { sandbox.remove() }
        let url = sandbox.url(".tackroom/tags.json")
        let model = AppModel(home: sandbox.root, adapters: [], tagBook: TagBook(url: url), defaults: nil)
        let upstream = sandbox.url("upstream")
        let skill = upstream.appendingPathComponent("skills/old-name")
        let trash = sandbox.url("trash")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let ops = Operations(store: model.operations.store, adapters: [], home: sandbox.root, trash: { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        })
        let git = Git(directory: upstream)
        try git.run(["init", "-qb", "main"])
        let header = skill.appendingPathComponent("SKILL.md")
        func publish(_ name: String) throws {
            try "---\nname: \(name)\ndescription: tag target\n---\n".write(to: header, atomically: true, encoding: .utf8)
            try git.run(["add", "skills/old-name/SKILL.md"])
            try git.run(["commit", "-qm", name])
        }
        try publish("old-name")
        let commit = try git.run(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let remote = upstream.absoluteString
        try ops.execute(ops.planAdd(SkillFinder.find(in: upstream.path), harnesses: [], source: "git:" + remote, commit: commit))
        model.lock = ops.store.readLock()
        #expect(model.createTag("Existing", for: ["old-name"]))
        model.openCreateTagPrompt(for: ["old-name"])
        model.tagPrompt?.text = "New tag"

        try publish("new-name")
        let checker = UpdateChecker(store: ops.store, cacheRoot: sandbox.url("cache"), skillsShLock: sandbox.url("no-skills-sh.json"))
        let update = try #require(checker.run().updates.first)
        #expect(update.renamedTo == "new-name")
        try ops.execute(ops.planApplyUpdate(update))
        #expect(model.lock.skills["old-name"] != nil)
        #expect(ops.store.readLock().skills["new-name"] != nil)

        model.saveTagPrompt()
        #expect(model.tagPrompt?.text == "New tag")
        #expect(model.tagPrompt?.error == L("這個 skill 剛改名或已移除，請重新選擇。"))
        let book = TagBook(url: url)
        #expect(book.tags(of: "old-name").isEmpty)
        #expect(book.tags(of: "new-name") == ["Existing"])
        #expect(book.tag(named: "New tag") == nil)

        model.lock = ops.store.readLock()
        model.openCreateTagPrompt(for: ["new-name"])
        model.tagPrompt?.text = "New tag"
        model.saveTagPrompt()
        #expect(model.tagPrompt == nil)
        #expect(TagBook(url: url).tags(of: "new-name") == ["Existing", "New tag"])
    }

    @Test func changesAreMarkedOnTheSentenceWithOneLineOfContext() {
        func line(_ kind: LineDiff.Kind, _ text: String, _ old: Int?, _ new: Int?) -> LineDiff {
            LineDiff(kind: kind, text: text, oldNumber: old, newNumber: new)
        }
        // The differ may list the new line before the old one; both read as one edit.
        let lines = [line(.same, "# Steps", 1, 1), line(.same, "", 2, 2), line(.same, "Step one.", 3, 3),
                     line(.added, "Step two: check the answer against the source.", nil, 4),
                     line(.removed, "Step two: check the answer.", 4, nil),
                     line(.same, "Step three.", 5, 5), line(.same, "x", 6, 6), line(.same, "y", 7, 7),
                     line(.added, "New closing line.", nil, 8)]
        let prose = ProseDiff.prose(lines)
        #expect(ProseDiff.hunks(lines) == 2)
        #expect(prose.count == 6)
        #expect(prose[0]?.context == true && prose[0]?.number == 3)
        let edited = prose[1]!.pieces
        #expect(edited.map(\.mark) == [.same, .inserted, .same])
        #expect(edited.map(\.text) == ["Step two: check the answer ", "against the source", "."])
        #expect(ProseDiff.words("Draft an answer.", "Draft a short answer.").map(\.text)
                == ["Draft ", "an", " ", "a short", " answer."])
        #expect(prose[2]?.number == 5 && prose[2]?.context == true)
        #expect(prose[3] == nil)
        #expect(prose[4]?.number == 7 && prose[5]?.pieces.map(\.mark) == [.inserted])
        // Chinese splits per character, so only what changed is marked.
        #expect(ProseDiff.words("先整理重點。", "先整理決議。").map(\.text) == ["先整理", "重點", "決議", "。"])
    }
}

struct AppTestSandbox {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tackroom-app-tests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
