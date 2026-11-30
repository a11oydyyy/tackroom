import Foundation
import Darwin
import Testing
@testable import TackroomKit

@Suite(.serialized) struct ReviewedProposalsTests {
    struct CachedUpdate {
        let t: OpsBox
        let upstream: Upstream
        let checker: UpdateChecker
        let queue: ProposalQueue

        init(prepare: (Upstream) throws -> Void = { _ in }) throws {
            let t = try OpsBox()
            self.t = t
            upstream = try Upstream(in: t.box)
            try prepare(upstream)
            checker = UpdateChecker(store: t.ops.store, home: t.box.root)
            queue = ProposalQueue(dir: t.box.root.appendingPathComponent(".tackroom/proposals"))
            let commit = try checker.head(upstream.dir)
            let plan = t.ops.planAdd(SkillFinder.find(in: upstream.dir.path), harnesses: ["codex"],
                                     source: "git:" + upstream.url, commit: commit)
            try t.ops.execute(plan)
        }

        func publish(_ description: String, name: String = "tk-up", body: String = "") throws -> UpdateCandidate {
            try upstream.write("skills/tk-up/SKILL.md", "---\nname: \(name)\ndescription: \(description)\n---\n\(body)\n")
            try upstream.commit(description)
            return try #require(checker.run().updates.first)
        }

        func submit(_ version: String = "") throws -> Proposal {
            try queue.submit(Proposal(agent: "qa", kind: .update(name: "tk-up", version: version), reason: "review"),
                             operations: t.ops)
        }

        func installedText() throws -> String {
            try String(contentsOf: t.ops.store.skillDir("tk-up").appendingPathComponent("SKILL.md"), encoding: .utf8)
        }
    }

    @Test func offlineCheckNeverCreatesMissingCheckout() throws {
        let fixture = try CachedUpdate()
        let offline = fixture.checker.run(fetch: false)
        #expect(offline.updates.isEmpty)
        #expect(offline.failures["tk-up"]?.contains("尚未下載上游版本") == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.checker.cacheDir(for: fixture.upstream.url, ref: nil).path))
        let checkout = fixture.checker.cacheDir(for: fixture.upstream.url, ref: nil)
        #expect(FileManager.default.fileExists(atPath: fixture.checker.sourceLockURL(checkout).path))
    }

    @Test func updateProposalUsesMatchingVersionAndWarnsBeforeChanges() throws {
        let fixture = try CachedUpdate()
        let links = (0..<7).map { "https://example\($0).test" }.joined(separator: "\n")
        let candidate = try fixture.publish("v2", body: "sudo something\n" + links)
        let ops = fixture.t.ops
        let pending = try fixture.submit()
        #expect(pending.kind == .update(name: "tk-up", version: candidate.newHash))
        #expect(try fixture.installedText().contains("v1"))
        let plan = ops.plan(for: pending, groups: []).made(with: ops)
        #expect(plan.blocker == nil)
        #expect(plan.preview.prefix(5).map(\.text) == candidate.authorRisks.prefix(5).map(\.text))
        #expect(plan.preview[5].text == L("還有 \(3) 項"))
        #expect(plan.preview.prefix(6).allSatisfy { $0.kind == .warning })
        try fixture.queue.approve(pending, plan: plan, operations: ops)
        #expect(fixture.queue.get(pending.id)?.status == .approved)
        #expect(try fixture.installedText().contains("v2"))
        #expect(Activity.recent(store: ops.store, skill: "tk-up").first?.actor == "cli:qa")
    }

    @Test(arguments: [false, true])
    func batchUndoShowsUpdateWarningsAndStopsForNewEdits(editedBeforeReview: Bool) async throws {
        let fixture = try CachedUpdate()
        let candidate = try fixture.publish("v2")
        let ops = fixture.t.ops
        try fixture.t.box.skill("local", "other")
        try ops.execute(ops.planAdd(SkillFinder.find(in: fixture.t.box.path("local")), harnesses: ["codex"], source: "local"))
        let requests = [
            Proposal(agent: "qa", kind: .update(name: "tk-up", version: candidate.newHash), reason: "review"),
            Proposal(agent: "qa", kind: .pin(name: "other", pinned: true), reason: "review"),
        ]
        let items = try fixture.queue.submitBatch(requests, operations: ops)
        let selected = Dictionary(uniqueKeysWithValues: items.map { ($0.id, ops.plan(for: $0, groups: [])) })
        try await fixture.queue.approveBatch(items, selected: selected, operations: ops) { ops.plan(for: $0, groups: []) }
        let batch = try #require(items[0].batch)
        func pendingUndo() -> [ActivityEntry] { Activity.load(store: ops.store).filter { $0.batch == batch && $0.canUndo } }
        let installed = ops.store.skillDir("tk-up").appendingPathComponent("SKILL.md")
        let updated = try fixture.installedText()
        let warning = PreviewLine(kind: .warning, text: L("更新之後又被改過的檔案會一起移到垃圾桶"))
        if editedBeforeReview {
            try (updated + "First edit").write(to: installed, atomically: true, encoding: .utf8)
        }
        let review = try ops.prepareUndoBatch(pendingUndo())
        #expect(review.confirmation.blocker == nil)
        #expect(review.confirmation.preview.contains { $0.kind == .change && $0.text.contains("換回") })
        #expect(review.confirmation.preview.contains(warning) == editedBeforeReview)

        let changed = updated + "Edit after the preview"
        try changed.write(to: installed, atomically: true, encoding: .utf8)
        #expect(throws: TackroomError.self) { try ops.undoBatch(review) }
        #expect(try fixture.installedText() == changed)
        #expect(ops.store.readLock().skills["other"]?.pinned == false)
        #expect(pendingUndo().count == 1)

        let reviewedEdits = try ops.prepareUndoBatch(pendingUndo())
        #expect(reviewedEdits.confirmation.preview.contains(warning))
        try ops.undoBatch(reviewedEdits)
        #expect(try fixture.installedText().contains("v1"))
        #expect(pendingUndo().isEmpty)
    }

    @Test func updateProposalRejectsLocalEditsRenamePinAndStaleVersion() throws {
        let fixture = try CachedUpdate()
        let candidate = try fixture.publish("v2")
        let ops = fixture.t.ops
        let installed = ops.store.skillDir("tk-up").appendingPathComponent("SKILL.md")
        let before = try Data(contentsOf: installed)
        func refusal(_ version: String) -> String? {
            do { _ = try fixture.submit(version); return nil } catch { return error.localizedDescription }
        }
        #expect(refusal("stale")?.contains("這個更新已經不在了") == true)
        try (before + Data("local edit".utf8)).write(to: installed)
        #expect(refusal(candidate.newHash) == L("這個 skill 在本機有修改，要保留哪些需要你在「更新」頁自己決定。"))
        try before.write(to: installed)
        try ops.execute(ops.planPin("tk-up", pinned: true))
        #expect(refusal(candidate.newHash) == L("這個 skill 的版本已固定。"))
        try ops.execute(ops.planPin("tk-up", pinned: false))
        let renamed = try fixture.publish("v3", name: "renamed")
        #expect(refusal(renamed.newHash)?.contains("更新會改名") == true)
        #expect(fixture.queue.all().isEmpty)
    }

    @Test func editsToTrackedDependenciesBlockAgentRequests() throws {
        let relative = "node_modules/pkg/index.js"
        let fixture = try CachedUpdate { upstream in
            try upstream.write("skills/tk-up/" + relative, "original")
            try upstream.commit("track a dependency")
        }
        let installed = fixture.t.ops.store.skillDir("tk-up").appendingPathComponent(relative)
        let candidate = try fixture.publish("v2")
        #expect(candidate.local == .none)

        try "my edit".write(to: installed, atomically: true, encoding: .utf8)
        let edited = try #require(fixture.checker.run(fetch: false).updates.first)
        #expect(edited.local == .edited(whitespaceOnly: false))
        #expect(throws: TackroomError.self) { try fixture.submit(edited.newHash) }
        #expect(fixture.queue.pending.isEmpty)
        let merge = try Merger.merge(base: try #require(edited.basePath), local: edited.oldPath, new: edited.newPath,
                                     into: fixture.t.box.root.appendingPathComponent("merged"))
        #expect(merge.kept == [relative])
        #expect(try String(contentsOfFile: merge.path + "/" + relative, encoding: .utf8) == "my edit")

        try "original".write(to: installed, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
        #expect(fixture.checker.run(fetch: false).updates.first?.local == .edited(whitespaceOnly: false))
        #expect(throws: TackroomError.self) { try fixture.submit(edited.newHash) }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: installed.path)
        try "generated".write(to: installed.deletingLastPathComponent().appendingPathComponent("generated.js"),
                              atomically: true, encoding: .utf8)
        #expect(fixture.checker.run(fetch: false).updates.first?.local == LocalChange.none)
    }

    @Test(arguments: [false, true])
    func corruptExportIsRebuiltFromGit(deleted: Bool) throws {
        let relative = "node_modules/pkg/index.js"
        let fixture = try CachedUpdate()
        try fixture.upstream.write("skills/tk-up/" + relative, "upstream bytes")
        let original = try fixture.publish("v2")
        let cached = URL(fileURLWithPath: original.newPath).appendingPathComponent(relative)
        if deleted {
            try FileManager.default.removeItem(at: cached)
        } else {
            try "changed bytes!".write(to: cached, atomically: true, encoding: .utf8)
        }
        let retry = fixture.checker.run(fetch: false)
        let recovered = try #require(retry.updates.first)
        #expect(retry.failures.isEmpty)
        #expect(recovered.newHash == original.newHash)
        #expect(recovered.newPath == original.newPath)
        #expect(try String(contentsOf: cached, encoding: .utf8) == "upstream bytes")
    }

    @Test func skippingOneDependencyVersionLeavesTheNextVersionAvailable() throws {
        let fixture = try CachedUpdate()
        let path = "skills/tk-up/node_modules/pkg/index.js"
        try fixture.upstream.write(path, "version A")
        let a = try fixture.publish("v2")
        let ops = fixture.t.ops
        try ops.execute(ops.planSkipUpdate(a))
        #expect(ops.store.readLock().skills[a.name]?.skipped == [a.newHash])
        #expect(fixture.checker.run(fetch: false).status[a.name] == .skipped)

        try fixture.upstream.write(path, "version B")
        try fixture.upstream.commit("dependency-only release")
        let b = try #require(fixture.checker.run().updates.first)
        #expect(b.versionKey == a.versionKey)
        #expect(b.newHash != a.newHash)
        #expect(fixture.checker.run(fetch: false).status[a.name] == .update)
    }

    @Test func legacyVersionKeyStillSkipsItsVersion() throws {
        let fixture = try CachedUpdate()
        let candidate = try fixture.publish("v2")
        let store = fixture.t.ops.store
        var lock = store.readLock()
        lock.skills[candidate.name]?.skipped = [candidate.versionKey]
        try store.writeLock(lock)
        #expect(fixture.checker.run(fetch: false).status[candidate.name] == .skipped)
    }

    @Test func riskScanCoversCollapsedTextAndFlagsUnanalysedChanges() throws {
        let path = "node_modules/pkg/"
        let fixture = try CachedUpdate { upstream in
            let skill = "skills/tk-up/" + path
            try upstream.write(skill + "index.js", "const value = 1;\n")
            try Data([0, 1]).write(to: upstream.dir.appendingPathComponent(skill + "blob"))
            try upstream.write(skill + "large.txt", "original")
            try upstream.commit("initial dependency")
        }
        let skill = "skills/tk-up/" + path
        try fixture.upstream.write(skill + "index.js", "const value = 1;\nfetch('https://example.test/');\n")
        try Data([0, 2]).write(to: fixture.upstream.dir.appendingPathComponent(skill + "blob"))
        try fixture.upstream.write(skill + "large.txt", String(repeating: "new line\n", count: Differ.maxLines + 1))
        try fixture.upstream.commit("change dependency only")
        let candidate = try #require(fixture.checker.run().updates.first)
        let files = Differ.compare(old: candidate.authorChangesFrom, new: candidate.newPath)
        let text = try #require(files.first { $0.path == path + "index.js" })
        #expect(text.kind == .modified && text.isInIgnoredPath && !text.isUnanalysed)
        #expect(text.risks.contains { $0.topic == .network && $0.severity == .medium })
        for name in ["blob", "large.txt"] {
            let file = try #require(files.first { $0.path == path + name })
            #expect(file.kind == .modified && file.isUnanalysed)
            #expect(file.risks.contains { $0.severity == .medium && $0.text == L("未分析：\(file.path)") })
        }
        #expect(candidate.authorRisks.filter { $0.severity == .medium }.count >= 3)
    }

    @Test func newCachedVersionInvalidatesPreviouslyReviewedUpdate() throws {
        let fixture = try CachedUpdate()
        let v2 = try fixture.publish("v2")
        let proposal = try fixture.submit(v2.newHash)
        let ops = fixture.t.ops
        let plan = ops.plan(for: proposal, groups: []).made(with: ops)
        let v3 = try fixture.publish("v3")
        #expect(v3.newHash != v2.newHash)
        #expect(try String(contentsOfFile: v2.newPath + "/SKILL.md", encoding: .utf8).contains("v2"))
        #expect(ops.plan(for: proposal, groups: []).blocker?.contains("這個更新已經不在了") == true)
        #expect(throws: TackroomError.self) { try fixture.queue.approve(proposal, plan: plan, operations: ops) }
        #expect(fixture.queue.get(proposal.id)?.status == .failed)
        #expect(try fixture.installedText().contains("v1"))
    }

    @Test func dependencyOnlyVersionsHaveDistinctBindingsAndVisibleFileRisks() throws {
        let fixture = try CachedUpdate()
        let path = "node_modules/fixture"
        let newFile = "skills/tk-up/" + path + "/run"
        try fixture.upstream.write(newFile, "version A")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.upstream.dir.appendingPathComponent(newFile).path)
        let binary = fixture.upstream.dir.appendingPathComponent("skills/tk-up/" + path + "/blob")
        try Data([0, 65]).write(to: binary)
        try fixture.upstream.commit("dependency version A")
        let a = try #require(fixture.checker.run().updates.first)
        let proposal = try fixture.submit(a.newHash)
        let ops = fixture.t.ops
        let reviewed = ops.plan(for: proposal, groups: [])
        #expect(reviewed.blocker == nil)
        #expect(reviewed.preview.contains { $0.text == path + "/run" && $0.kind == .add })
        #expect(reviewed.preview.contains { $0.text == path + "/blob" && $0.kind == .add })
        let changes = Differ.compare(old: a.authorChangesFrom, new: a.newPath)
        #expect(changes.contains { $0.path == path + "/run" && $0.lines != nil && $0.severity == .high })
        #expect(changes.contains { $0.path == path + "/blob" && $0.lines == nil && $0.severity == .medium })
        try fixture.upstream.write(newFile, "version B")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.upstream.dir.appendingPathComponent(newFile).path)
        try FileManager.default.removeItem(at: binary)
        try fixture.upstream.commit("dependency version B")
        let b = try #require(fixture.checker.run().updates.first)
        #expect(a.versionKey == b.versionKey && a.upstreamReceiptHash == b.upstreamReceiptHash)
        #expect(a.newHash != b.newHash)
        let delta = Differ.compare(old: a.newPath, new: b.newPath)
        #expect(delta.contains { $0.path == path + "/run" && $0.kind == .modified })
        #expect(delta.contains { $0.path == path + "/blob" && $0.kind == .removed })
        #expect(throws: TackroomError.self) { try fixture.queue.approve(proposal, plan: reviewed, operations: ops) }
        #expect(fixture.queue.get(proposal.id)?.status == .failed)
        #expect(!FileManager.default.fileExists(atPath: a.oldPath + "/" + path + "/run"))
    }

    @Test func lockedCacheHasABoundedOfflineWait() throws {
        let fixture = try CachedUpdate()
        _ = try fixture.publish("v2")
        var checker = fixture.checker
        checker.offlineLockWait = .milliseconds(150)
        let lock = checker.sourceLockURL(checker.cacheDir(for: fixture.upstream.url, ref: nil))
        let fd = open(lock.path, O_RDWR | O_CLOEXEC)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let start = ContinuousClock.now
        let busy = checker.run(fetch: false)
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(busy.updates.isEmpty)
        #expect(busy.verificationFailure(for: "tk-up") != nil)
        try #require(flock(fd, LOCK_UN) == 0)
        #expect(checker.run(fetch: false).updates.count == 1)
    }

    @Test func timedGitCommandCannotHoldAnUpdateOpenIndefinitely() throws {
        let fixture = try CachedUpdate()
        let git = Git(directory: fixture.upstream.dir, offline: false, processTimeout: .milliseconds(150))
        let start = ContinuousClock.now
        #expect(throws: TackroomError.self) {
            try git.run(["-c", "alias.waitfixture=!exec /bin/sleep 3", "waitfixture"])
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func missingCheckoutIsRetryableAndCorruptExportsRecoverBeforeApproval() throws {
        let fixture = try CachedUpdate()
        try fixture.upstream.write("skills/tk-up/note.txt", "cached")
        let update = try fixture.publish("v2")
        let proposal = try fixture.submit(update.newHash)
        let ops = fixture.t.ops
        let approved = ops.plan(for: proposal, groups: [])
        let checkout = fixture.checker.cacheDir(for: fixture.upstream.url, ref: nil)
        let moved = fixture.t.box.root.appendingPathComponent("temporarily-offline")
        let fm = FileManager.default
        try fm.moveItem(at: checkout, to: moved)
        let missing = ops.plan(for: proposal, groups: [])
        #expect(missing.blocker != nil && missing.retryableBlocker == true)
        try fixture.queue.noteRetry(proposal, reason: try #require(missing.blocker))
        #expect(try fixture.queue.refreshed(operations: ops).first?.status == .pending)
        #expect(throws: UpdateVerificationUnavailable.self) { try fixture.queue.approve(proposal, plan: approved, operations: ops) }
        #expect(fixture.queue.get(proposal.id)?.note == missing.blocker)
        #expect(fixture.queue.get(proposal.id)?.approvalToken == nil)

        try fm.moveItem(at: moved, to: checkout)
        let cachedNote = URL(fileURLWithPath: update.newPath + "/note.txt")
        let note = try Data(contentsOf: cachedNote)
        try fm.removeItem(at: cachedNote)
        #expect(ops.plan(for: proposal, groups: []).blocker == nil)
        #expect(try Data(contentsOf: cachedNote) == note)
        #expect(try fixture.queue.refreshed(operations: ops).first?.status == .pending)
        let header = URL(fileURLWithPath: update.newPath + "/SKILL.md")
        let text = try Data(contentsOf: header)
        try Data([0xFF]).write(to: header)
        #expect(ops.plan(for: proposal, groups: []).blocker == nil)
        #expect(try Data(contentsOf: header) == text)
        #expect(try fixture.queue.refreshed(operations: ops).first?.status == .pending)

        let retry = try #require(fixture.queue.refreshed(operations: ops).first)
        #expect(retry.status == .pending && retry.note == nil)
        try fixture.queue.approve(retry, plan: approved, operations: ops)
        #expect(fixture.queue.get(proposal.id)?.status == .approved)
    }

    @Test func confirmedMissingUpstreamVersionFailsTheRequest() throws {
        let fixture = try CachedUpdate()
        _ = try fixture.publish("v2")
        let proposal = try fixture.submit()
        try FileManager.default.removeItem(at: fixture.upstream.dir.appendingPathComponent("skills/tk-up"))
        try fixture.upstream.commit("upstream removed")
        _ = fixture.checker.run()
        let plan = fixture.t.ops.plan(for: proposal, groups: [])
        #expect(plan.blocker != nil && plan.retryableBlocker != true)
        #expect(try fixture.queue.refreshed(operations: fixture.t.ops).first?.status == .failed)
    }

    @Test func pinAndUnpinEachRequireAStateChangeAndApproval() throws {
        let fixture = try CachedUpdate()
        let ops = fixture.t.ops
        let queue = fixture.queue
        func request(_ name: String, _ pinned: Bool) -> Proposal {
            Proposal(agent: "qa", kind: .pin(name: name, pinned: pinned), reason: "review")
        }
        #expect(throws: TackroomError.self) { try queue.submit(request("absent", true), operations: ops) }
        for pinned in [true, false] {
            #expect(throws: TackroomError.self) { try queue.submit(request("tk-up", !pinned), operations: ops) }
            let proposal = try queue.submit(request("tk-up", pinned), operations: ops)
            #expect(ops.store.readLock().skills["tk-up"]?.pinned == !pinned)
            let plan = ops.plan(for: proposal, groups: []).made(with: ops)
            #expect(!plan.preview.isEmpty)
            try queue.approve(proposal, plan: plan, operations: ops)
            #expect(ops.store.readLock().skills["tk-up"]?.pinned == pinned)
            #expect(queue.get(proposal.id)?.status == .approved)
        }
    }

    @Test func pinPreviewUsesSubmittedRecordAndRefusesANoOpEvenIfTheRecordReturns() throws {
        let fixture = try CachedUpdate()
        let ops = fixture.t.ops
        let queue = fixture.queue
        let request = Proposal(agent: "qa", kind: .pin(name: "tk-up", pinned: true), reason: "review")
        let proposal = try queue.submit(request, operations: ops)
        let initial = ops.store.readLock()
        try ops.execute(ops.planPin("tk-up", pinned: true))
        let noOp = ops.planPin("tk-up", pinned: true)
        let reviewed = ops.plan(for: proposal, groups: [])
        #expect(reviewed.steps != noOp.steps)
        if case .patchLock(let base, let new, _)? = reviewed.steps.first {
            #expect(base.skills["tk-up"] == initial.skills["tk-up"])
            #expect(new.skills["tk-up"]?.pinned == true)
        } else { Issue.record("Missing pin patch") }
        // Simulate the record returning to the submit-time snapshot.
        try ops.execute(ops.planPin("tk-up", pinned: false))
        #expect(throws: TackroomError.self) { try queue.approve(proposal, plan: noOp, operations: ops) }
        #expect(queue.get(proposal.id)?.status == .failed)
        #expect(ops.store.readLock().skills["tk-up"]?.pinned == false)
    }

    @Test func tagPreviewUsesSubmittedTagExistenceAndApprovalChecksTheSameSnapshot() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "one")
        let ops = t.ops
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent("proposals"))
        let proposal = try queue.submit(Proposal(agent: "qa", kind: .tag(name: "one", tag: "later", on: true), reason: "review"),
                                        operations: ops)
        var book = ops.readTagBook()
        try book.create("later")
        let plan = ops.plan(for: proposal, groups: [])
        #expect(plan.preview.map(\.text).first == L("新建標籤「\("later")」"))
        #expect(throws: TackroomError.self) { try queue.approveTag(proposal, operations: ops) }
        #expect(queue.get(proposal.id)?.status == .failed)
        #expect(ops.readTagBook().tags(of: "one").isEmpty)
    }

    @Test func tagProposalsCreateAddRemoveAndRefuseAStaleTagList() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "one")
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent(".tackroom/proposals"))
        let ops = t.ops
        let originalBook = ops.readTagBook()
        func request(_ tag: String, on: Bool, name: String = "one") -> Proposal {
            Proposal(agent: "qa", kind: .tag(name: name, tag: tag, on: on), reason: "review")
        }
        #expect(throws: TackroomError.self) { try queue.submit(request("new", on: false), operations: ops) }
        #expect(throws: TackroomError.self) { try queue.submit(request("new", on: true, name: "absent"), operations: ops) }
        let add = try queue.submit(request(" new ", on: true), operations: ops)
        #expect(add.kind == .tag(name: "one", tag: "new", on: true))
        let plan = ops.plan(for: add, groups: []).made(with: ops)
        #expect(plan.blocker == nil && plan.steps.isEmpty)
        #expect(plan.preview.first?.text == L("新建標籤「\("new")」"))
        #expect(ops.readTagBook() == originalBook)
        #expect(throws: TackroomError.self) { try queue.approve(add, plan: plan, operations: ops) }
        try queue.approveTag(add, operations: ops)
        #expect(ops.readTagBook().tag(named: "new") != nil)
        #expect(ops.readTagBook().tags(of: "one") == ["new"])
        #expect(queue.get(add.id)?.status == .approved)
        #expect(throws: TackroomError.self) { try queue.submit(request("new", on: true), operations: ops) }

        let remove = try queue.submit(request("new", on: false), operations: ops)
        var book = ops.readTagBook()
        try book.create("other")
        try book.set("other", on: true, for: ["one"])
        #expect(throws: TackroomError.self) { try queue.approveTag(remove, operations: ops) }
        #expect(queue.get(remove.id)?.status == .failed)
        #expect(ops.readTagBook().tags(of: "one") == ["new", "other"])
        let revised = try queue.submit(request("new", on: false), operations: ops)
        try queue.approveTag(revised, operations: ops)
        #expect(ops.readTagBook().tags(of: "one") == ["other"])
        #expect(ops.readTagBook().tag(named: "new") != nil)
        #expect(Activity.load(store: ops.store).isEmpty)
    }

    @Test func oldProposalJSONWithoutScopeOrBasisStillDecodes() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(Proposal.self, from: Data("""
        {"id":"old-request","createdAt":"2025-06-01T12:00:00Z","agent":"codex",
         "kind":{"remove":{"name":"one"}},"reason":"cleanup","status":"pending"}
        """.utf8))
        #expect(old.kind == .remove(name: "one", explicitlyGlobal: nil))
        #expect(old.basis == nil && old.approvalToken == nil)
    }

    @Test func interruptedTagApprovalRecoversFromTheBookReceipt() throws {
        let t = try OpsBox()
        try t.box.skill(".claude/skills", "one")
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent(".tackroom/proposals"))
        for saved in [false, true] {
            let token = UUID()
            let request = Proposal(agent: "qa", kind: .tag(name: "one", tag: "new", on: true), reason: "review")
            var pending = try queue.submit(request, operations: t.ops)
            pending.approvalToken = token
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(pending).write(to: queue.url(pending.id), options: .atomic)
            if saved {
                var book = t.ops.readTagBook()
                try book.set("new", on: true, for: ["one"], approval: token)
            }
            let actual = try queue.refreshed(operations: t.ops).first { $0.id == pending.id }
            #expect(actual?.status == (saved ? .approved : .failed))
            #expect(t.ops.readTagBook().tags(of: "one") == (saved ? ["new"] : []))
        }
    }

    @Test func changedBatchIsRejectedBeforeTheFirstInstallation() throws {
        let t = try OpsBox()
        let root = t.box.path("src")
        _ = try t.box.skill("src", "one")
        let two = try t.box.skill("src", "two")
        let hidden = URL(fileURLWithPath: two).appendingPathComponent(".DS_Store")
        try Data("old".utf8).write(to: hidden)
        let found = SkillFinder.find(in: root)
        let global = t.ops.planAdd(found, harnesses: ["claude-code"], source: "local")
        let project = Project(name: "app", path: t.box.path("app"))
        try FileManager.default.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        let scoped = t.ops.planProjectAdd(found, project: project, harnesses: ["claude-code"], source: "local")
        try Data("new".utf8).write(to: hidden)
        for plan in [global, scoped] {
            #expect(throws: (any Error).self) { try t.ops.execute(plan) }
            #expect(t.ops.pendingPlan() == nil)
        }
        #expect(t.ops.store.readLock().skills.isEmpty && t.ops.store.readProjectLock(project).skills.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: t.ops.store.skillDir("one").path))
        #expect(!FileManager.default.fileExists(atPath: t.ops.store.projectSnapshot(project, "one").path))
    }

    @Test func duplicateOrExpiredRequestNeverApprovesTheReplacement() throws {
        let t = try OpsBox()
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent("proposals"))
        let disable = Proposal(agent: "test", kind: .toggle(name: "one", agent: "codex", on: false), reason: "test")
        #expect(throws: (any Error).self) { try queue.submit(disable, operations: t.ops) }
        let found = SkillFinder.find(in: try t.box.skill("src", "one"))
        func install() throws { try t.ops.execute(t.ops.planAdd(found, harnesses: ["codex"], source: "local")) }
        try install()
        let pending = try queue.submit(disable, operations: t.ops)
        let oldPlan = t.ops.plan(for: pending, groups: [])
        #expect(throws: (any Error).self) { try queue.submit(disable, operations: t.ops) }
        try t.ops.execute(t.ops.planRemove("one"))
        try install()
        #expect(throws: (any Error).self) { try queue.approve(pending, plan: oldPlan, operations: t.ops) }
        #expect(queue.get(pending.id)?.status == .failed)
        #expect(t.isLink(".codex/skills/one"))
    }

    @Test func simultaneousSubmissionsCreateOnePendingRequest() async throws {
        let t = try OpsBox()
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent("proposals"))
        let source = try t.box.skill("src", "one")
        let ops = t.ops
        let successes = await withTaskGroup(of: Bool.self) { tasks in
            for _ in 0..<2 {
                tasks.addTask {
                    let request = Proposal(agent: "qa", kind: .install(source: source, skills: [], agents: ["codex"], projectPath: nil), reason: "install")
                    return (try? queue.submit(request, operations: ops)) != nil
                }
            }
            var count = 0
            for await success in tasks where success { count += 1 }
            return count
        }
        #expect(successes == 1)
        #expect(queue.pending.count == 1)
    }

    @Test func approvedRequestOnlyFinishesAfterInterruptedOperationResumes() throws {
        let t = try OpsBox(failTrash: true)
        try t.box.skill(".codex/skills", "one")
        let queue = ProposalQueue(dir: t.box.root.appendingPathComponent("proposals"))
        let request = try queue.submit(Proposal(agent: "qa", kind: .adopt(name: "one"), reason: "test"), operations: t.ops)
        let plan = t.ops.plan(for: request, groups: [try #require(t.group("one"))])
        #expect(throws: (any Error).self) { try queue.approve(request, plan: plan, operations: t.ops) }
        #expect(try queue.refreshed(operations: t.ops).first?.status == .pending)
        var recovered = t.ops
        let trash = t.box.root.appendingPathComponent(".Trash")
        recovered.trash = { url in try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString)) }
        try recovered.resumePending()
        #expect(try queue.refreshed(operations: recovered).first?.status == .approved)
        #expect(t.isLink(".codex/skills/one"))
    }
}
