import Foundation
import Testing
@testable import TackroomKit

@Suite(.serialized) struct ProposalBatchTests {
    private struct Fixture {
        let t: OpsBox
        let queue: ProposalQueue
        var ops: Operations { t.ops }

        init(_ names: [String] = ["one", "two", "three"], withDSH: Bool = false) throws {
            t = try OpsBox(withDSH: withDSH)
            queue = ProposalQueue(dir: t.box.root.appendingPathComponent(".tackroom/proposals"))
            for name in names { try t.box.skill("src", name) }
            try ops.execute(ops.planAdd(SkillFinder.find(in: t.box.path("src")), harnesses: ["codex"], source: "local"))
        }

        func submit(_ kinds: Proposal.Kind...) throws -> [Proposal] {
            try queue.submitBatch(kinds.map { Proposal(agent: "qa", kind: $0, reason: "test") }, operations: ops)
        }

        func plan(_ item: Proposal) -> Plan {
            switch item.kind {
            case .install(let source, _, _, let path):
                return ops.plan(for: item, groups: [], found: SkillFinder.find(in: source), source: source,
                                project: path.map { ops.proposalProject(path: $0) })
            case .projectRemove(let name, let path):
                return ops.plan(for: item, groups: [], project: ops.proposalProject(path: path, skill: name))
            case .adopt(let name, _):
                return ops.plan(for: item, groups: t.group(name).map { [$0] } ?? [])
            default:
                return ops.plan(for: item, groups: [])
            }
        }

        func plans(_ items: [Proposal]) -> [String: Plan] {
            Dictionary(uniqueKeysWithValues: items.map { ($0.id, plan($0)) })
        }

        func approve(_ items: [Proposal], selected: [String: Plan]? = nil) async throws {
            try await queue.approveBatch(items, selected: selected ?? plans(items), operations: ops) { plan($0) }
        }

        func statuses(_ items: [Proposal]) -> [Proposal.Status] {
            items.compactMap { queue.get($0.id)?.status }
        }

        var activity: [ActivityEntry] { Activity.load(store: ops.store) }

        func registerProject(_ relativePath: String, withBookmark: Bool = true) throws -> Project {
            let url = t.box.root.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let project = Project(name: "Test Project", path: url.path, bookmark: withBookmark ? try url.bookmarkData() : nil)
            let list = ProjectList(url: t.box.root.appendingPathComponent("Library/Application Support/Tackroom/projects.json"))
            try list.save([project])
            return project
        }
    }

    @Test func invalidAndConflictingSubmissionsLeaveTheQueueUnchanged() throws {
        let f = try Fixture()
        let pin = Proposal.Kind.pin(name: "one", pinned: true)
        let old = try f.queue.submit(Proposal(agent: "qa", kind: pin, reason: "existing"), operations: f.ops)
        let before = f.queue.all()
        for kind in [pin, .pin(name: "missing", pinned: true)] {
            do {
                _ = try f.submit(.pin(name: "two", pinned: true), kind)
                Issue.record("Invalid batch was saved")
            } catch {
                #expect(error.localizedDescription.contains("第 2 項"))
                #expect(error.localizedDescription.contains(kind == pin ? "one" : "missing"))
            }
            #expect(f.queue.all() == before)
            #expect(f.queue.get(old.id)?.status == .pending)
        }
    }

    @Test func conflictsWithinBatchAreRefused() throws {
        let f = try Fixture()
        let toggle = Proposal.Kind.toggle(name: "one", agent: "codex", on: false)
        let pin = Proposal.Kind.pin(name: "one", pinned: true)
        let tag = Proposal.Kind.tag(name: "one", tag: "qa", on: true)
        let cases = [(toggle, toggle), (toggle, .toggle(name: "one", agent: "codex", on: true)),
                     (pin, pin), (tag, .tag(name: "one", tag: " qa ", on: true)),
                     (tag, .tag(name: "one", tag: "qa", on: false)),
                     (tag, .remove(name: "one"))]
        for (one, two) in cases {
            #expect(throws: TackroomError.self) { try f.submit(one, two) }
            #expect(f.queue.all().isEmpty)
        }
    }

    @Test func globalInstallAndAdoptConflictInBothOrdersBeforePublication() throws {
        let f = try Fixture()
        let source = try f.t.box.skill("new", "unmanaged")
        try f.t.box.skill(".claude/skills", "unmanaged")
        let install = Proposal.Kind.install(source: source, skills: [], agents: ["codex"], projectPath: nil)
        let adopt = Proposal.Kind.adopt(name: "unmanaged")
        for kind in [install, adopt] {
            let request = Proposal(agent: "qa", kind: kind, reason: "test")
            let plan = kind == install
                ? f.ops.plan(for: request, groups: [], found: SkillFinder.find(in: source), source: source)
                : f.ops.plan(for: request, groups: [try #require(f.t.group("unmanaged"))])
            #expect(plan.blocker == nil)
        }
        for (first, second) in [(install, adopt), (adopt, install)] {
            do {
                _ = try f.submit(first, second)
                Issue.record("The duplicate global receipt was published")
            } catch {
                #expect(error.localizedDescription.contains(L("與第 \(1) 項重複或衝突。")))
            }
        }
        #expect(f.queue.all().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.queue.dir.path).allSatisfy { !$0.hasSuffix(".batch") })
    }

    @Test func firstSelectedRemovalStopsWhenAProjectCopyReappears() async throws {
        let f = try Fixture()
        let projectURL = f.t.box.root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
        let project = f.ops.proposalProject(path: projectURL.path)
        let found = SkillFinder.find(in: f.t.box.path("src")).filter { $0.name == "one" }
        try f.ops.execute(f.ops.planProjectAdd(found, project: project, harnesses: ["codex", "claude-code"], source: "local"))
        let targets = project.targets(adapters: f.t.adapters, harnesses: ["codex", "claude-code"], name: "one")
        #expect(targets.count == 2)
        let missing = try #require(targets.last?.dir)
        let saved = f.t.box.path("temporarily-missing")
        try FileManager.default.moveItem(atPath: missing, toPath: saved)
        let items = try f.submit(.projectRemove(name: "one", path: projectURL.path),
                                 .pin(name: "two", pinned: true))
        let reviewed = f.plans(items)
        #expect(reviewed[items[0].id]?.preview.filter { $0.kind == .remove }.count == 1)
        try FileManager.default.moveItem(atPath: saved, toPath: missing)
        #expect(f.plan(items[0]).preview.filter { $0.kind == .remove }.count == 2)

        await #expect(throws: TackroomError.self) { try await f.approve(items, selected: reviewed) }
        #expect(f.statuses(items) == [.pending, .pending])
        #expect(f.ops.store.readProjectLock(project).skills["one"] != nil)
        #expect(targets.allSatisfy { FileManager.default.fileExists(atPath: $0.dir) })
    }

    @Test func batchCountBoundsAndSenderValidation() throws {
        let f = try Fixture()
        let make: (String) -> Proposal = { Proposal(agent: $0, kind: .pin(name: "one", pinned: true), reason: "test") }
        for n in [0, 1, 21] {
            #expect(throws: TackroomError.self) {
                try f.queue.submitBatch(Array(repeating: make("qa"), count: n), operations: f.ops)
            }
        }
        #expect(throws: TackroomError.self) {
            try f.queue.submitBatch([make("qa"), make("other")], operations: f.ops)
        }
        #expect(f.queue.all().isEmpty)
        let tags = (1...20).map {
            Proposal(agent: "qa", kind: .tag(name: "one", tag: "tag-\($0)", on: true), reason: "test")
        }
        #expect(try f.queue.submitBatch(tags, operations: f.ops).count == 20)
    }

    @Test func oldProposalDecodesWithoutBatchAndNewBatchReadsInSubmittedOrder() throws {
        let f = try Fixture()
        let legacy = try f.queue.submit(Proposal(agent: "qa", kind: .pin(name: "one", pinned: true), reason: "old"),
                                        operations: f.ops)
        let raw = try Data(contentsOf: f.queue.url(legacy.id))
        let json = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(json["batch"] == nil)
        #expect(try f.queue.decoder.decode(Proposal.self, from: raw).batch == nil)
        let items = try f.submit(.pin(name: "three", pinned: true), .pin(name: "two", pinned: true))
        let batch = try #require(items[0].batch)
        #expect(UUID(uuidString: batch) != nil)
        #expect(f.queue.all().filter { $0.batch == batch }.map(\.id) == items.map(\.id))
    }

    @Test func approvesOnlyCheckedItemsInOrderAndRoundTripsActivity() async throws {
        let f = try Fixture()
        let items = try f.submit(.pin(name: "three", pinned: true), .pin(name: "one", pinned: true), .pin(name: "two", pinned: true))
        let batch = try #require(items[0].batch)
        #expect(f.activity.allSatisfy { $0.batch == nil })
        #expect(f.ops.store.readLock().skills.values.allSatisfy { !$0.pinned })
        try await f.approve(items.reversed(), selected: f.plans([items[0], items[2]]))
        #expect(f.statuses(items) == [.approved, .rejected, .approved])
        #expect(f.queue.get(items[1].id)?.note == L("使用者沒有選這一項"))
        #expect(f.ops.store.readLock().skills["one"]?.pinned == false)
        let entries = f.activity.filter { $0.batch == batch }
        #expect(entries.map(\.skillNames) == [["two"], ["three"]])
        #expect(entries.allSatisfy { $0.actor == "cli:qa" && $0.canUndo })
        #expect(try f.ops.store.git.run(["log", "-1", "--format=%B"]).contains("Tackroom-Batch: \(batch)"))
    }

    @Test func rejectsAllPendingItemsTogether() throws {
        let f = try Fixture()
        let items = try f.submit(.pin(name: "one", pinned: true), .pin(name: "two", pinned: true))
        try f.queue.rejectBatch(items)
        #expect(f.statuses(items) == [.rejected, .rejected])
        #expect(f.activity.allSatisfy { $0.batch == nil })
    }

    @Test func stopsWhenEarlierItemChangesTheNextPreviewAndCanReviewAgain() async throws {
        let f = try Fixture()
        let items = try f.submit(.tag(name: "one", tag: "shared", on: true),
                                 .tag(name: "two", tag: "shared", on: true), .pin(name: "three", pinned: true))
        let reviewed = f.plans(items)
        #expect(reviewed[items[1].id]?.preview.count == 2)
        do {
            try await f.approve(items, selected: reviewed)
            Issue.record("Batch should have stopped when the tag already existed")
        } catch {
            #expect(error.localizedDescription == L("第 \(2) 項在預覽後有變化，請重新檢視。"))
        }
        #expect(f.statuses(items) == [.approved, .pending, .pending])
        #expect(f.plan(items[1]).preview.count == 1)
        try await f.approve(Array(items.dropFirst()))
        #expect(f.statuses(items) == [.approved, .approved, .approved])
        let entries = f.activity.filter { $0.batch == items[0].batch }
        try f.ops.undoBatch(f.ops.prepareUndoBatch(entries))
        #expect(f.ops.readTagBook().tag(named: "shared") == nil)
        #expect(f.ops.store.readLock().skills["three"]?.pinned == false)
        #expect(f.activity.prefix(3).map(\.op) == entries.reversed().map { .undo(of: $0.id) })
        #expect(f.activity.filter { $0.batch == items[0].batch }.allSatisfy { $0.undone })
    }

    @Test func stopsOnExecutionFailureAndKeepsLaterItemsPending() async throws {
        let f = try Fixture()
        let items = try f.submit(.pin(name: "one", pinned: true),
                                 .toggle(name: "two", agent: "codex", on: false), .pin(name: "three", pinned: true))
        do {
            try await f.queue.approveBatch(items, selected: f.plans(items), operations: f.ops) { item in
                var plan = f.plan(item)
                if item.id == items[1].id {
                    // A verification can fail after rebuilding even though the preview is identical.
                    plan.steps.insert(.verifyText(path: f.t.box.path("absent"), text: "old"), at: 0)
                }
                return plan
            }
            Issue.record("Execution should have stopped")
        } catch {
            #expect(error.localizedDescription.contains("第 2 項"))
            #expect(error.localizedDescription.contains("two"))
        }
        #expect(f.statuses(items) == [.approved, .failed, .pending])
        #expect(f.activity.filter { $0.batch == items[0].batch }.count == 1)
    }

    @Test func independentSwitchesOnTheSameSkillCanBothBeApproved() async throws {
        let f = try Fixture()
        try f.ops.execute(f.ops.planToggle("one", harness: "claude-code", on: true))
        let items = try f.submit(.toggle(name: "one", agent: "codex", on: false),
                                 .toggle(name: "one", agent: "claude-code", on: false))
        try await f.approve(items)
        #expect(f.statuses(items) == [.approved, .approved])
        #expect(f.ops.store.readLock().skills["one"]?.harnesses.isEmpty == true)
    }

    @Test func blockedBatchPreviewStaysPendingThroughRefresh() throws {
        let f = try Fixture()
        let items = try f.submit(.pin(name: "one", pinned: true), .pin(name: "two", pinned: true))
        try f.ops.execute(f.ops.planPin("one", pinned: true))
        #expect(f.plan(items[0]).blocker != nil)
        #expect(try f.queue.refreshed(operations: f.ops).map(\.status) == [.pending, .pending])
    }

    @Test func batchUndoStopsAtFirstBlockerAfterRestoringTheNewestEntry() async throws {
        let f = try Fixture()
        let items = try f.submit(.pin(name: "one", pinned: true), .pin(name: "two", pinned: true), .pin(name: "three", pinned: true))
        try await f.approve(items)
        let entries = f.activity.filter { $0.batch == items[0].batch }
        let review = try f.ops.prepareUndoBatch(entries)
        try f.ops.execute(f.ops.planPin("two", pinned: false))
        do {
            try f.ops.undoBatch(review)
            Issue.record("Undo should have stopped")
        } catch {
            #expect(error.localizedDescription.contains("第 2 項"))
            #expect(error.localizedDescription.contains("two"))
        }
        #expect(f.activity.first?.op == .undo(of: entries[0].id))
        #expect(f.activity.filter { $0.batch == items[0].batch }.map(\.undone) == [true, false, false])
        #expect(f.ops.store.readLock().skills["one"]?.pinned == true)
    }

    @Test func shortcutOnlyApprovalRecordsAndUndoesTheActualLinkWithoutChangingItsReceipt() async throws {
        let f = try Fixture()
        let path = f.t.box.path(".codex/skills/one")
        let link = try FileManager.default.destinationOfSymbolicLink(atPath: path)
        let receipt = try #require(f.ops.store.readLock().skills["one"])
        try FileManager.default.removeItem(atPath: path)
        let items = try f.submit(.toggle(name: "one", agent: "codex", on: true), .pin(name: "two", pinned: true))
        var repaired = f.plan(items[0])
        repaired.batch = items[0].batch
        try await f.approve(items, selected: [items[0].id: repaired])
        #expect(f.statuses(items) == [.approved, .rejected])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path) == link)
        #expect(f.ops.store.readLock().skills["one"] == receipt)
        let entry = try #require(f.activity.first)
        #expect(entry.batch == items[0].batch && entry.canUndo)
        #expect(entry.op == .repair(name: "one", entries: [RepairEntry(path: path, newLink: link)],
                                    shortcut: ShortcutRepair(harness: "codex", on: true)))
        #expect(try f.ops.store.git.run(["diff-tree", "--no-commit-id", "--name-only", "-r", entry.id]).isEmpty)

        // The commit succeeded, but the journal cursor was not saved before interruption.
        let interrupted = Operations.Pending(plan: repaired, done: repaired.steps.count - 1)
        try JSONEncoder().encode(interrupted).write(to: f.ops.pendingURL)
        try f.ops.resumePending()
        #expect(f.activity.filter { $0.batch == items[0].batch }.map(\.id) == [entry.id])

        try f.ops.undoBatch(f.ops.prepareUndoBatch([entry]))
        #expect(!f.t.isLink(".codex/skills/one"))
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(f.ops.store.readLock().skills["one"] == receipt)
        #expect(f.activity.first?.op == .undo(of: entry.id))
    }

    @Test func confirmedEntriesCanBeUndoneInHistoryOrderBeyondTheActivityWindow() async throws {
        let f = try Fixture()
        let items = try f.submit(.pin(name: "one", pinned: true), .pin(name: "two", pinned: true))
        try await f.approve(items)
        let batch = try #require(items[0].batch)
        let entries = f.activity.filter { $0.batch == batch }
        for _ in 0..<199 {
            try f.ops.store.git.run(["commit", "-q", "--allow-empty", "-m", "Unrelated activity"])
        }
        #expect(f.activity.count == 200)
        #expect(f.activity.filter { $0.batch == batch } == [entries[0]])
        let review = try f.ops.prepareUndoBatch(batch)
        var late = f.ops.planPin("three", pinned: true)
        late.op = .pin(name: "three", wasPinned: false)
        late.batch = batch
        try f.ops.execute(late)
        try f.ops.undoBatch(review)
        #expect(f.activity.prefix(2).map(\.op) == entries.reversed().map { .undo(of: $0.id) })
        #expect(f.ops.store.readLock().skills["one"]?.pinned == false)
        #expect(f.ops.store.readLock().skills["two"]?.pinned == false)
        #expect(f.ops.store.readLock().skills["three"]?.pinned == true)
        #expect(throws: TackroomError.self) { try f.ops.undoBatch(review) }
        try f.ops.undoBatch(f.ops.prepareUndoBatch(batch))
        #expect(f.ops.store.readLock().skills["three"]?.pinned == false)
    }

    @Test func batchUndoIsOfferedWhenItsOnlyVisibleEntryWasUndone() async throws {
        let f = try Fixture()
        let items = try f.submit(.pin(name: "one", pinned: true), .pin(name: "two", pinned: true))
        try await f.approve(items)
        let batch = try #require(items[0].batch)
        let entries = f.activity.filter { $0.batch == batch }
        try f.ops.execute(f.ops.planUndo(entries[0]))
        for _ in 0..<198 {
            try f.ops.store.git.run(["commit", "-q", "--allow-empty", "-m", "Unrelated activity"])
        }

        let visible = f.activity
        #expect(visible.count == 200)
        #expect(visible.filter { $0.batch == batch }.map(\.id) == [entries[0].id])
        #expect(visible.first { $0.batch == batch }?.undone == true)
        #expect(Activity.undoableBatches(in: visible, store: f.ops.store).contains(batch))
        try f.ops.undoBatch(f.ops.prepareUndoBatch(batch))
        #expect(f.activity.first?.op == .undo(of: entries[1].id))
        #expect(f.ops.store.readLock().skills["one"]?.pinned == false)
        #expect(!Activity.undoableBatches(in: visible, store: f.ops.store).contains(batch))
    }

    @Test(arguments: [true, false])
    func projectInstallUndoUsesTheMovedBookmarkOrLeavesTheReceiptAlone(withBookmark: Bool) async throws {
        let f = try Fixture()
        let fm = FileManager.default
        let original = f.t.box.root.appendingPathComponent("original")
        let moved = f.t.box.root.appendingPathComponent("moved")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        // An ordinary bookmark follows a folder by identity without needing a signed test host.
        let bookmark = withBookmark ? try original.bookmarkData() : nil
        let project = Project(name: "Test Project", path: original.path, bookmark: bookmark)
        let projects = ProjectList(url: f.t.box.root.appendingPathComponent("Library/Application Support/Tackroom/projects.json"))
        try projects.save([project])
        let items = try f.submit(.install(source: f.t.box.path("src"), skills: ["one"], agents: ["claude-code"],
                                          projectPath: original.path), .pin(name: "two", pinned: true))
        try await f.approve(items)
        let entries = f.activity.filter { $0.batch == items[0].batch }
        #expect(entries.count == 2)
        let beforeMove = try f.ops.prepareUndoBatch(entries)
        #expect(beforeMove.confirmation.blocker == nil)
        try fm.moveItem(at: original, to: moved)
        let copy = moved.appendingPathComponent(".claude/skills/one/SKILL.md")
        let snapshot = f.ops.store.projectSnapshot(project, "one")

        #expect(throws: TackroomError.self) { try f.ops.undoBatch(beforeMove) }
        #expect(fm.fileExists(atPath: copy.path))
        #expect(fm.fileExists(atPath: snapshot.path))
        #expect(f.ops.store.readProjectLock(project).skills["one"] != nil)
        let afterMove = try f.ops.prepareUndoBatch(f.activity.filter { $0.batch == items[0].batch && $0.canUndo })
        if withBookmark {
            #expect(afterMove.confirmation.blocker == nil)
            #expect(afterMove.confirmation.preview.contains { $0.kind == .remove && $0.text.contains(".claude/skills/one") })
            try f.ops.undoBatch(afterMove)
            #expect(!fm.fileExists(atPath: copy.path))
            #expect(!fm.fileExists(atPath: snapshot.path))
            #expect(f.ops.store.readProjectLock(project).skills["one"] == nil)
        } else {
            #expect(afterMove.confirmation.blocker != nil)
            #expect(throws: TackroomError.self) { try f.ops.undoBatch(afterMove) }
            #expect(fm.fileExists(atPath: copy.path))
            #expect(fm.fileExists(atPath: snapshot.path))
            #expect(f.ops.store.readProjectLock(project).skills["one"] != nil)
        }
    }

    @Test func oneInstallRequestHasOneCommitEvenWithSeveralSkills() async throws {
        let f = try Fixture()
        try f.t.box.skill("new", "four")
        try f.t.box.skill("new", "five")
        let source = f.t.box.path("new")
        let items = try f.submit(.install(source: source, skills: [], agents: ["codex"], projectPath: nil),
                                 .pin(name: "one", pinned: true))
        try await f.approve(items)
        let entries = f.activity.filter { $0.batch == items[0].batch }
        #expect(entries.count == 2)
        #expect(Set(entries[1].skillNames) == ["four", "five"])
        try f.ops.execute(f.ops.planUndo(entries[1]))
        #expect(f.ops.store.readLock().skills["four"] == nil)
        #expect(f.ops.store.readLock().skills["five"] == nil)
        #expect(f.ops.store.readLock().skills["one"]?.pinned == true)
    }

    @Test(arguments: [true, false])
    func discardedMultiInstallUndoRetriesOnlyTheRemainingSkills(inProject: Bool) async throws {
        let f = try Fixture()
        let fm = FileManager.default
        let project = try f.registerProject("project")
        let previous = SkillFinder.find(in: f.t.box.path("src")).filter { $0.name == "three" }
        try f.ops.execute(f.ops.planProjectAdd(previous, project: project, harnesses: ["claude-code"], source: "local"))
        let previousFile = URL(fileURLWithPath: project.path + "/.claude/skills/three/SKILL.md")
        let previousEdit = try Data(contentsOf: previousFile) + Data("original project edit\n".utf8)
        try previousEdit.write(to: previousFile)
        try f.t.box.skill("new", "four")
        try f.t.box.skill("new", "five")
        let items = try f.submit(.projectRemove(name: "three", path: project.path),
                                 .install(source: f.t.box.path("new"), skills: [], agents: ["claude-code"],
                                          projectPath: inProject ? project.path : nil))
        try await f.approve(items)
        let batch = try #require(items[0].batch)
        let installed = try #require(f.activity.first { $0.batch == batch && $0.skillNames.count == 2 })
        let removed = try #require(installed.skillNames.last)
        let remaining = try #require(installed.skillNames.first)
        func folder(_ name: String) -> URL {
            inProject ? URL(fileURLWithPath: project.path + "/.claude/skills/\(name)") : f.ops.store.skillDir(name)
        }
        func registered() -> Set<String> {
            Set((inProject ? f.ops.store.readProjectLock(project) : f.ops.store.readLock()).skills.keys)
        }
        let before = registered()
        let removedEdit = Data("edit on the first removed skill\n".utf8)
        try removedEdit.write(to: folder(removed).appendingPathComponent("notes.txt"))
        let remainingPath = try #require(Paths.realpath(folder(remaining).path))
        let review = try f.ops.prepareUndoBatch(batch)
        var interrupted = f.ops
        let trash = interrupted.trash
        interrupted.trash = { url in
            if Paths.realpath(url.path) == remainingPath { throw TackroomError.invalid("interrupt after the first receipt was removed") }
            try trash(url)
        }
        #expect(throws: TackroomError.self) { try interrupted.undoBatch(review) }
        let pending = try JSONDecoder().decode(Operations.Pending.self, from: Data(contentsOf: f.ops.pendingURL))
        #expect(pending.plan.op == .undo(of: installed.id))
        #expect(registered() == before.subtracting([removed]))
        #expect(!fm.fileExists(atPath: folder(removed).path))
        #expect(f.ops.planUndo(installed).blocker != nil)

        let remainingEdit = Data("remaining skill edited before resume\n".utf8)
        let remainingFile = folder(remaining).appendingPathComponent("notes.txt")
        try remainingEdit.write(to: remainingFile)
        #expect(throws: TackroomError.self) { try f.ops.resumePending() }
        #expect(try Data(contentsOf: remainingFile) == remainingEdit)
        try f.ops.discardPending().get()
        let single = f.ops.planUndo(installed)
        try #require(single.blocker == nil)
        #expect(single.steps.flatMap(\.writtenPaths).allSatisfy { !$0.hasSuffix("/\(removed)") })
        let retry = try f.ops.prepareUndoBatch(batch)
        try f.ops.undoBatch(retry)
        #expect(f.ops.pendingPlan() == nil)
        #expect(registered() == before.subtracting([remaining, removed]).union(inProject ? ["three"] : []))
        #expect(!fm.fileExists(atPath: folder(remaining).path))
        #expect(!fm.fileExists(atPath: folder(removed).path))
        #expect(try Data(contentsOf: previousFile) == previousEdit)
        #expect(f.activity.filter { $0.batch == batch }.allSatisfy { $0.undone })
        let trashCopies = try fm.contentsOfDirectory(at: f.t.box.root.appendingPathComponent(".Trash"), includingPropertiesForKeys: nil)
        let notes = trashCopies.compactMap { try? Data(contentsOf: $0.appendingPathComponent("notes.txt")) }
        #expect(notes.contains(removedEdit))
        #expect(notes.contains(remainingEdit))
        let undo = try #require(f.activity.first { $0.op == .undo(of: installed.id) })
        if inProject {
            let files = try f.ops.store.git.run(["show", "--name-only", "--format=", undo.id])
            for (skill, contents) in [(removed, removedEdit), (remaining, remainingEdit)] {
                let backup = try #require(files.split(separator: "\n").first { $0.contains("/removed/\(skill)/") && $0.hasSuffix("/notes.txt") })
                #expect(try f.ops.store.git.run(["show", "\(undo.id):\(backup)"]) == String(decoding: contents, as: UTF8.self))
            }
        } else {
            for skill in [removed, remaining] {
                let tracked = try f.ops.store.git.run(["ls-tree", undo.id, "--", "skills/\(skill)"])
                #expect(tracked.isEmpty)
            }
        }
    }

    @Test(arguments: [true, false])
    func toggleUndoRequiresTheOriginalInstallationAndAppliedSwitch(reinstall: Bool) async throws {
        let f = try Fixture()
        try f.ops.execute(f.ops.planToggle("one", harness: "codex", on: false))
        let items = try f.submit(.pin(name: "two", pinned: true), .toggle(name: "one", agent: "codex", on: true))
        try await f.approve(items)
        let batch = try #require(items[0].batch)
        let entry = try #require(f.activity.first)
        let review = try f.ops.prepareUndoBatch(batch)
        #expect(review.confirmation.blocker == nil)

        if reinstall {
            try f.ops.execute(f.ops.planRemove("one"))
            let replacement = try f.t.box.skill("replacement", "one", description: "new installation")
            let found = SkillFinder.find(in: replacement)
            try f.ops.execute(f.ops.planAdd(found, harnesses: ["codex"], source: "local:" + replacement))
        } else {
            try f.ops.execute(f.ops.planToggle("one", harness: "codex", on: false))
        }
        let receipt = f.ops.store.readLock().skills["one"]
        #expect(f.t.isLink(".codex/skills/one") == reinstall)
        #expect(f.ops.planUndo(entry).blocker != nil)
        #expect(try f.ops.prepareUndoBatch(batch).confirmation.blocker != nil)
        #expect(throws: TackroomError.self) { try f.ops.undoBatch(review) }
        #expect(f.t.isLink(".codex/skills/one") == reinstall)
        #expect(f.ops.store.readLock().skills["one"] == receipt)
        #expect(f.ops.store.readLock().skills["two"]?.pinned == true)
    }

    @Test(arguments: [true, false])
    func movedGitRepositoryRestoresTheExactRemovedCopy(legacy: Bool) async throws {
        let f = try Fixture(withDSH: true)
        let fm = FileManager.default
        let project = try f.registerProject("repo/apps/demo")
        try fm.createDirectory(atPath: f.t.box.path("repo/.git"), withIntermediateDirectories: true)
        let found = SkillFinder.find(in: f.t.box.path("src")).filter { $0.name == "one" }
        try f.ops.execute(f.ops.planProjectAdd(found, project: project, harnesses: ["deepseek"], source: "local"))
        let originalCopy = f.t.box.path("repo/.dsh/skills/one")
        let edit = Data("local edits from before removal\n".utf8)
        try edit.write(to: URL(fileURLWithPath: originalCopy + "/notes.txt"))
        let items = try f.submit(.projectRemove(name: "one", path: project.path), .pin(name: "two", pinned: true))
        var reviewed = f.plans(items)
        var removal = try #require(reviewed[items[0].id])
        let (oldTarget, backup) = try #require(removal.steps.compactMap { step -> (String, String)? in
            if case .createCopy(let from, let to) = step, Paths.realpath(from) == Paths.realpath(originalCopy) { return (from, to) }
            return nil
        }.first)
        #expect(URL(fileURLWithPath: backup).lastPathComponent.hasPrefix("v2-"))
        if legacy {
            // Recreate the old on-disk key and journal steps, then record a real removal commit.
            let oldKey = Store.removedCopyKey(f.ops.short(oldTarget))
            let oldBackup = URL(fileURLWithPath: backup).deletingLastPathComponent().appendingPathComponent(oldKey)
            removal.steps = removal.steps.map {
                switch $0 {
                case .createCopy(let from, let to) where to == backup: return .copyDir(from: from, to: oldBackup.path)
                case .trashPath(let path, _): return .trash(path)
                default: return $0
                }
            }
            reviewed[items[0].id] = removal
        }
        let plans = reviewed
        try await f.queue.approveBatch(items, selected: plans, operations: f.ops) { plans[$0.id]! }
        #expect(!fm.fileExists(atPath: originalCopy))
        try fm.moveItem(atPath: f.t.box.path("repo"), toPath: f.t.box.path("relocated"))
        let review = try f.ops.prepareUndoBatch(try #require(items[0].batch))
        try f.ops.undoBatch(review)
        #expect(try Data(contentsOf: f.t.box.root.appendingPathComponent("relocated/.dsh/skills/one/notes.txt")) == edit)
        #expect(!fm.fileExists(atPath: originalCopy))
    }

    @Test func renamedProjectSubdirectoryRestoresEditsForBothInstallationRoots() throws {
        let f = try Fixture(withDSH: true)
        let project = try f.registerProject("repo/apps/demo")
        let fm = FileManager.default
        try fm.createDirectory(atPath: f.t.box.path("repo/.git"), withIntermediateDirectories: true)
        let found = SkillFinder.find(in: f.t.box.path("src")).filter { $0.name == "one" }
        try f.ops.execute(f.ops.planProjectAdd(found, project: project, harnesses: ["claude-code", "deepseek"], source: "local"))
        let claudeNotes = f.t.box.root.appendingPathComponent("repo/apps/demo/.claude/skills/one/notes.txt")
        let deepSeekNotes = f.t.box.root.appendingPathComponent("repo/.dsh/skills/one/notes.txt")
        let claudeEdit = Data("Claude project edit\n".utf8)
        let deepSeekEdit = Data("DeepSeek repository edit\n".utf8)
        try claudeEdit.write(to: claudeNotes)
        try deepSeekEdit.write(to: deepSeekNotes)
        try f.ops.execute(f.ops.planProjectRemove("one", project: project))
        let entry = try #require(f.activity.first)
        let moved = f.t.box.path("repo/apps/renamed")
        try fm.moveItem(atPath: project.path, toPath: moved)

        let undo = f.ops.planUndo(entry)
        try #require(undo.blocker == nil)
        try f.ops.execute(undo)
        #expect(try Data(contentsOf: URL(fileURLWithPath: moved + "/.claude/skills/one/notes.txt")) == claudeEdit)
        #expect(try Data(contentsOf: deepSeekNotes) == deepSeekEdit)
        #expect(!fm.fileExists(atPath: claudeNotes.path))
    }

    @Test(arguments: [true, false], [true, false])
    func interruptedProjectInstallChecksTheProjectBeforeWriting(moved: Bool, withBookmark: Bool) async throws {
        let f = try Fixture()
        let fm = FileManager.default
        let project = try f.registerProject("project", withBookmark: withBookmark)
        let items = try f.submit(.install(source: f.t.box.path("src"), skills: ["one"], agents: ["claude-code"],
                                         projectPath: project.path), .pin(name: "two", pinned: true))
        let reviewed = f.plans(items)
        let gate = f.t.box.path("interrupt")
        let snapshot = f.ops.store.projectSnapshot(project, "one").path
        let firstCopy = try #require(reviewed[items[0].id]?.steps.firstIndex {
            if case .copyDir(_, let target) = $0 { return target == snapshot }
            return false
        })
        await #expect(throws: TackroomError.self) {
            try await f.queue.approveBatch(items, selected: reviewed, operations: f.ops) { item in
                var plan = reviewed[item.id]!
                if item.id == items[0].id {
                    plan.steps.insert(.verifyText(path: gate, text: "resume"), at: firstCopy + 1)
                }
                return plan
            }
        }
        let journal = try Data(contentsOf: f.ops.pendingURL)
        let pending = try JSONDecoder().decode(Operations.Pending.self, from: journal)
        #expect(pending.done == firstCopy + 1)
        #expect(fm.fileExists(atPath: snapshot))
        #expect(f.statuses(items) == [.pending, .pending])
        let copy = f.t.box.path("project/.claude/skills/one")
        if moved {
            try fm.moveItem(atPath: project.path, toPath: f.t.box.path("relocated"))
            try fm.createDirectory(atPath: project.path, withIntermediateDirectories: true)
        }
        try "resume".write(toFile: gate, atomically: true, encoding: .utf8)
        if moved {
            #expect(throws: TackroomError.self) { try f.ops.resumePending() }
            #expect(try Data(contentsOf: f.ops.pendingURL) == journal)
            var legacy = pending
            legacy.plan.projectBinding = nil
            let oldJournal = try JSONEncoder().encode(legacy)
            try oldJournal.write(to: f.ops.pendingURL)
            #expect(f.ops.pendingPlan()?.op == pending.plan.op)
            #expect(throws: TackroomError.self) { try f.ops.resumePending() }
            #expect(try Data(contentsOf: f.ops.pendingURL) == oldJournal)
            #expect(!fm.fileExists(atPath: copy))
            #expect(!fm.fileExists(atPath: f.t.box.path("relocated/.claude/skills/one")))
            #expect(f.ops.store.readProjectLock(project).skills["one"] == nil)
            _ = try f.queue.refreshed(operations: f.ops)
            #expect(f.statuses(items) == [.pending, .pending])
        } else {
            try f.ops.resumePending()
            _ = try f.queue.refreshed(operations: f.ops)
            #expect(fm.fileExists(atPath: copy))
            #expect(f.statuses(items) == [.approved, .pending])
        }
    }

    @Test func interruptedUndoPreservesChangesMadeAfterTheBackup() async throws {
        let f = try Fixture()
        let project = try f.registerProject("project")
        let items = try f.submit(.pin(name: "two", pinned: true),
                                 .install(source: f.t.box.path("src"), skills: ["one"], agents: ["claude-code"],
                                          projectPath: project.path))
        try await f.approve(items)
        let copy = URL(fileURLWithPath: try #require(Paths.realpath(f.t.box.path("project/.claude/skills/one"))))
        let fingerprint = try Scanner.removalFingerprint(at: copy.path)
        let expected = try #require(fingerprint)
        let review = try f.ops.prepareUndoBatch(try #require(items[0].batch))
        var interrupted = f.ops
        interrupted.trash = { _ in throw TackroomError.invalid("interrupt after backup") }
        #expect(throws: TackroomError.self) { try interrupted.undoBatch(review) }
        let journal = try Data(contentsOf: f.ops.pendingURL)
        let pending = try JSONDecoder().decode(Operations.Pending.self, from: journal)
        #expect(pending.plan.steps[pending.done] == .trashPath(path: copy.path, fingerprint: expected))
        let backup = try #require(pending.plan.steps.prefix(pending.done).compactMap { step -> String? in
            if case .createCopy(let from, let to) = step, from == copy.path { return to }
            return nil
        }.last)
        #expect(try Scanner.removalFingerprint(at: backup) == expected)
        let newFile = copy.appendingPathComponent("updated.txt")
        let edit = Data("changed after backup\n".utf8)
        try edit.write(to: newFile)
        #expect(throws: TackroomError.self) { try f.ops.resumePending() }
        #expect(try Data(contentsOf: newFile) == edit)
        #expect(try Data(contentsOf: f.ops.pendingURL) == journal)
        #expect(f.ops.store.readProjectLock(project).skills["one"] != nil)
        #expect(f.activity.filter { $0.batch == items[0].batch }.allSatisfy { !$0.undone })

        var legacy = pending
        legacy.plan.steps[pending.done] = .trash(copy.path)
        let legacyData = try JSONEncoder().encode(legacy)
        try legacyData.write(to: f.ops.pendingURL)
        #expect(f.ops.pendingPlan()?.steps[pending.done] == .trash(copy.path))
        #expect(throws: TackroomError.self) { try f.ops.resumePending() }
        #expect(try Data(contentsOf: newFile) == edit)
        try journal.write(to: f.ops.pendingURL)
        try FileManager.default.removeItem(at: newFile)
        try f.ops.resumePending()
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(f.ops.store.readProjectLock(project).skills["one"] == nil)
    }

    @Test func discardedProjectInstallUndoCanBeReviewedAgainWithACleanBackupPath() throws {
        let f = try Fixture()
        let project = try f.registerProject("project")
        let found = SkillFinder.find(in: f.t.box.path("src")).filter { $0.name == "one" }
        try f.ops.execute(f.ops.planProjectAdd(found, project: project, harnesses: ["claude-code"], source: "local"))
        let installed = try #require(f.activity.first)
        let copy = f.t.box.root.appendingPathComponent("project/.claude/skills/one")
        let initial = f.ops.planUndo(installed)
        var interrupted = f.ops
        interrupted.trash = { _ in throw TackroomError.invalid("interrupt after backup") }
        #expect(throws: TackroomError.self) { try interrupted.execute(initial) }
        let pending = try JSONDecoder().decode(Operations.Pending.self, from: Data(contentsOf: f.ops.pendingURL))
        let oldBackup = try #require(pending.plan.steps.prefix(pending.done).compactMap { step -> URL? in
            if case .createCopy(_, let path) = step { return URL(fileURLWithPath: path) }
            return nil
        }.first)
        #expect(FileManager.default.fileExists(atPath: oldBackup.path))

        let note = copy.appendingPathComponent("new-note.txt")
        let edit = Data("changed after backup\n".utf8)
        try edit.write(to: note)
        #expect(throws: TackroomError.self) { try f.ops.resumePending() }
        #expect(try Data(contentsOf: note) == edit)
        try f.ops.discardPending().get()
        let reviewedAgain = f.ops.planUndo(installed)
        let newBackup = try #require(reviewedAgain.steps.compactMap { step -> URL? in
            if case .createCopy(_, let path) = step { return URL(fileURLWithPath: path) }
            return nil
        }.first)
        #expect(newBackup.deletingLastPathComponent() != oldBackup.deletingLastPathComponent())
        try f.ops.execute(reviewedAgain)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(f.ops.store.readProjectLock(project).skills["one"] == nil)
        #expect(try Data(contentsOf: newBackup.appendingPathComponent(note.lastPathComponent)) == edit)
        #expect(!FileManager.default.fileExists(atPath: oldBackup.appendingPathComponent(note.lastPathComponent).path))
        #expect(f.activity.first?.op == .undo(of: installed.id))
    }

    @Test(arguments: ["edited", "missing backup", "unbacked snapshot", "matching"])
    func legacyProjectRemovalResumesOnlyWithProvenBackups(scenario: String) throws {
        let f = try Fixture()
        var project = try f.registerProject("project")
        project.path = try #require(Paths.realpath(project.path))
        let found = SkillFinder.find(in: f.t.box.path("src")).filter { $0.name == "one" }
        try f.ops.execute(f.ops.planProjectAdd(found, project: project, harnesses: ["claude-code"], source: "local"))
        var legacy = f.ops.planProjectRemove("one", project: project)
        legacy.projectBinding = nil
        legacy.steps = legacy.steps.map { step in
            switch step {
            case .createCopy(let from, let to): return .copyDir(from: from, to: to)
            case .trashPath(let path, _): return .trash(path)
            default: return step
            }
        }
        var interrupted = f.ops
        interrupted.trash = { _ in throw TackroomError.invalid("interrupt after legacy backup") }
        #expect(throws: TackroomError.self) { try interrupted.execute(legacy) }
        let journal = try Data(contentsOf: f.ops.pendingURL)
        let pending = try JSONDecoder().decode(Operations.Pending.self, from: journal)
        try #require(pending.done > 0)
        guard case .copyDir(let original, let backup) = pending.plan.steps[pending.done - 1] else {
            Issue.record("Legacy copy should already be completed")
            return
        }
        #expect(pending.plan.steps[pending.done] == .trash(original))
        #expect(pending.plan.projectBinding == nil)
        let fm = FileManager.default
        let snapshot = f.ops.store.projectSnapshot(project, "one")
        if scenario == "unbacked snapshot" {
            try "unrecorded snapshot edit".write(to: snapshot.appendingPathComponent("extra.txt"), atomically: true, encoding: .utf8)
        }
        if scenario == "missing backup" { try fm.removeItem(atPath: backup) }
        let note = URL(fileURLWithPath: original).appendingPathComponent("new-note.txt")
        let edit = Data("changed after backup\n".utf8)
        if scenario == "edited" { try edit.write(to: note) }

        if scenario == "matching" {
            try f.ops.resumePending()
            #expect(!fm.fileExists(atPath: original))
            #expect(f.ops.pendingPlan() == nil)
            #expect(f.ops.store.readProjectLock(project).skills["one"] == nil)
        } else {
            do {
                try f.ops.resumePending()
                Issue.record("Legacy removal resumed without a matching backup")
            } catch {
                #expect(error.localizedDescription == L("這筆未完成的專案移除無法核對原件與備份，請重新檢視。"))
            }
            #expect(fm.fileExists(atPath: original))
            #expect(fm.fileExists(atPath: snapshot.path))
            #expect(try Data(contentsOf: f.ops.pendingURL) == journal)
            #expect(f.ops.store.readProjectLock(project).skills["one"] != nil)
            if scenario == "edited" { #expect(try Data(contentsOf: note) == edit) }
        }
    }

    @Test(arguments: [true, false])
    func legacyProjectRemovalAfterTrashingOriginalRestoresItsSavedEdits(reReview: Bool) throws {
        let f = try Fixture()
        let fm = FileManager.default
        var project = try f.registerProject("project")
        project.path = try #require(Paths.realpath(project.path))
        let found = SkillFinder.find(in: f.t.box.path("src")).filter { $0.name != "three" }
        try f.ops.execute(f.ops.planProjectAdd(found, project: project, harnesses: ["claude-code"], source: "local"))
        let original = URL(fileURLWithPath: project.path + "/.claude/skills/one")
        let other = URL(fileURLWithPath: project.path + "/.claude/skills/two/SKILL.md")
        let otherContents = try Data(contentsOf: other)
        let edit = Data("edits saved by the legacy removal\n".utf8)
        try edit.write(to: original.appendingPathComponent("notes.txt"))
        let snapshot = f.ops.store.projectSnapshot(project, "one")
        let snapshotPath = try #require(Paths.realpath(snapshot.path))
        var legacy = f.ops.planProjectRemove("one", project: project)
        legacy.projectBinding = nil
        legacy.steps = legacy.steps.map { step in
            switch step {
            case .createCopy(let from, let to):
                let oldKey = Store.removedCopyKey(".claude/skills/one")
                let backup = URL(fileURLWithPath: to).deletingLastPathComponent().appendingPathComponent(oldKey)
                return .copyDir(from: from, to: backup.path)
            case .trashPath(let path, _): return .trash(path)
            default: return step
            }
        }
        var interrupted = f.ops
        let trash = interrupted.trash
        interrupted.trash = { url in
            if Paths.realpath(url.path) == snapshotPath { throw TackroomError.invalid("interrupt after trashing the original") }
            try trash(url)
        }
        #expect(throws: TackroomError.self) { try interrupted.execute(legacy) }
        let pending = try JSONDecoder().decode(Operations.Pending.self, from: Data(contentsOf: f.ops.pendingURL))
        #expect(pending.plan.steps.prefix(pending.done).last == .trash(original.path))
        #expect(pending.plan.steps.dropFirst(pending.done).first == .trash(snapshot.path))
        #expect(!fm.fileExists(atPath: original.path))
        #expect(Set(f.ops.store.readProjectLock(project).skills.keys) == ["one", "two"])
        if reReview {
            let changed = snapshot.appendingPathComponent("unrecorded.txt")
            try Data("snapshot changed after interruption\n".utf8).write(to: changed)
            #expect(throws: TackroomError.self) { try f.ops.resumePending() }
            #expect(fm.fileExists(atPath: changed.path))
            try f.ops.discardPending().get()
            try f.ops.execute(f.ops.planProjectRemove("one", project: project))
        } else {
            try f.ops.resumePending()
        }
        #expect(f.ops.pendingPlan() == nil)
        #expect(!fm.fileExists(atPath: snapshot.path))
        #expect(!fm.fileExists(atPath: original.path))
        #expect(Set(f.ops.store.readProjectLock(project).skills.keys) == ["two"])
        let removal = try #require(f.activity.first)
        #expect(removal.op == .projectRemove(name: "one", project: project))
        try f.ops.execute(f.ops.planUndo(removal))
        #expect(Set(f.ops.store.readProjectLock(project).skills.keys) == ["one", "two"])
        #expect(try Data(contentsOf: original.appendingPathComponent("notes.txt")) == edit)
        #expect(try Data(contentsOf: original.appendingPathComponent("SKILL.md")) == Data(contentsOf: URL(fileURLWithPath: f.t.box.path("src/one/SKILL.md"))))
        #expect(try Data(contentsOf: other) == otherContents)
    }

    @Test func undoOfLegacyDuplicateCleanupRestoresTheShortcutAndReceipt() async throws {
        let f = try Fixture()
        let canonical = f.t.box.path(".codex/skills/one")
        let original = f.t.box.path(".codex/skills/old-entrance")
        let destination = try FileManager.default.destinationOfSymbolicLink(atPath: canonical)
        try f.t.box.link(".codex/skills/old-entrance", to: destination)
        let receipt = try #require(f.ops.store.readLock().skills["one"])
        #expect(receipt.entryFolders?["codex"] == nil)
        let items = try f.submit(.pin(name: "two", pinned: true), .toggle(name: "one", agent: "codex", on: true))
        try await f.approve(items)
        #expect(!f.t.isLink(".codex/skills/one"))
        #expect(f.ops.store.readLock().skills["one"]?.entryFolders?["codex"] == ["old-entrance"])
        #expect(f.activity.first?.op == .repair(name: "one", entries: [RepairEntry(path: canonical, priorLink: destination)],
                                               shortcut: ShortcutRepair(harness: "codex", on: true, after: ["old-entrance"])))
        try f.ops.undoBatch(f.ops.prepareUndoBatch(try #require(items[0].batch)))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: canonical) == destination)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: original) == destination)
        #expect(f.ops.store.readLock().skills["one"] == receipt)
    }

    @Test func shortcutRepairDecodesBeforeReceiptChangesWereRecorded() throws {
        let data = Data(#"{"repair":{"name":"one","entries":[{"path":"shortcut","priorLink":"original"}]}}"#.utf8)
        let op = try JSONDecoder().decode(JournalOp.self, from: data)
        #expect(op == .repair(name: "one", entries: [RepairEntry(path: "shortcut", priorLink: "original")]))
    }

    @Test(arguments: [true, false], ["unmanaged", "Unmanaged"])
    func expandedZipInstallConflictsWithSelectedAdoption(installFirst: Bool, installedName: String) async throws {
        let f = try Fixture()
        let source = try f.t.box.skill("new", installedName)
        try f.t.box.skill(".claude/skills", "unmanaged")
        let archive = f.t.box.root.appendingPathComponent("new.zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--keepParent", source, archive.path]
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        let extracted = try SkillFinder.unzip(archive)
        defer { try? FileManager.default.removeItem(at: extracted) }
        let install = Proposal.Kind.install(source: archive.path, skills: [], agents: ["codex"], projectPath: nil)
        let adopt = Proposal.Kind.adopt(name: "unmanaged")
        let items = try f.submit(installFirst ? install : adopt, installFirst ? adopt : install,
                                 .pin(name: "two", pinned: true))
        let toInstall = try #require(items.first { $0.kind == install })
        #expect(toInstall.basis == .install([]))
        let selected = Dictionary(uniqueKeysWithValues: items.prefix(2).map { item in
            (item.id, item.kind == install ? f.ops.plan(for: item, groups: [], found: SkillFinder.find(in: extracted.path),
                                                       source: archive.path) : f.plan(item))
        })
        #expect(selected.values.allSatisfy { $0.blocker == nil })
        let volume = try f.ops.store.skillsDir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        if installedName != "unmanaged", volume.volumeSupportsCaseSensitiveNames == true {
            try await f.queue.approveBatch(items, selected: selected, operations: f.ops) { selected[$0.id]! }
            #expect(f.statuses(items) == [.approved, .approved, .rejected])
            #expect(f.t.isLink(".claude/skills/unmanaged"))
            #expect(f.t.isLink(".codex/skills/" + installedName))
            return
        }
        await #expect(throws: TackroomError.self) {
            try await f.queue.approveBatch(items, selected: selected, operations: f.ops) { selected[$0.id]! }
        }
        #expect(f.statuses(items) == [.pending, .pending, .pending])
        #expect(f.ops.store.readLock().skills["unmanaged"] == nil)
        #expect(f.ops.store.readLock().skills[installedName] == nil)
        #expect(!f.t.isLink(".claude/skills/unmanaged"))
        #expect(!f.t.isLink(".codex/skills/" + installedName))
        #expect(f.activity.allSatisfy { $0.batch == nil })
        try await f.queue.approveBatch(items, selected: [toInstall.id: try #require(selected[toInstall.id])], operations: f.ops) {
            selected[$0.id]!
        }
        #expect(f.queue.get(toInstall.id)?.status == .approved)
        #expect(f.t.isLink(".codex/skills/" + installedName))
    }
}
