import Darwin
import Foundation
import Testing
@testable import TackroomKit

@Suite struct ExplainTests {
    private struct Fixture {
        let box: Sandbox
        let store: Store
        let service: ExplainService
        let source: SkillReader.Source
        let subject: ExplainRequest.Subject

        init() throws {
            box = try Sandbox()
            store = Store(root: box.root.appendingPathComponent(".tackroom/store"))
            service = ExplainService(checker: UpdateChecker(store: store, home: box.root))
            let path = try box.skill(".codex/skills", "one")
            source = SkillReader.Source(path: path, scope: .global, managed: false)
            subject = .skill(name: "one", source: source, hash: try source.contentHash(for: "one", store: store))
        }

        var queue: ExplainQueue { service.queue }
        func remove() { try? FileManager.default.removeItem(at: box.root) }
    }

    @Test func queueUsesTheStoreParentAndEvictsOldestFinishedFirst() throws {
        let f = try Fixture()
        defer { f.remove() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(f.queue.dir.path == f.box.path(".tackroom/explain"))
        #expect(try f.queue.all(now: now).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.queue.dir.path))

        let waiting = try f.queue.create(f.subject, now: now)
        let answered = try f.queue.create(f.subject, now: now.addingTimeInterval(1))
        let reply = try f.queue.answer(answered, text: "answer", agent: "qa", now: { now.addingTimeInterval(2) })
        #expect(reply.answeredAt == now.addingTimeInterval(2))
        let expired = try f.queue.create(f.subject, now: now.addingTimeInterval(3))
        try f.queue.cancel(expired.id, now: now.addingTimeInterval(4))
        var ids = [waiting.id, answered.id, expired.id]
        for i in 5..<52 {
            ids.append(try f.queue.create(f.subject, now: now.addingTimeInterval(TimeInterval(i))).id)
        }
        #expect(ids.count == 50)
        #expect(Set(ids).count == ids.count && ids.allSatisfy(ExplainRequest.validID))
        _ = try f.queue.create(f.subject, now: now.addingTimeInterval(52))
        let firstTrim = try f.queue.all(now: now.addingTimeInterval(52))
        #expect(firstTrim.count == 50)
        #expect(!firstTrim.contains { $0.id == answered.id })
        #expect(firstTrim.contains { $0.id == expired.id && $0.status == .expired })
        #expect(firstTrim.contains { $0.id == waiting.id && $0.status == .waiting })
        _ = try f.queue.create(f.subject, now: now.addingTimeInterval(53))
        let allWaiting = try f.queue.all(now: now.addingTimeInterval(53))
        #expect(allWaiting.allSatisfy { $0.status == .waiting })
        #expect(allWaiting.contains { $0.id == waiting.id })
        _ = try f.queue.create(f.subject, now: now.addingTimeInterval(54))
        #expect(try !f.queue.all(now: now.addingTimeInterval(54)).contains { $0.id == waiting.id })
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.queue.dir.path).count == 50)
    }

    @Test func waitingRequestsExpireAfter24HoursAndCannotBeAnswered() throws {
        let f = try Fixture()
        defer { f.remove() }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let request = try f.queue.create(f.subject, now: start)
        #expect(try f.queue.waiting(request.id, now: start.addingTimeInterval(86_399)).status == .waiting)
        #expect(throws: TackroomError.self) { try f.service.answer(request.id, text: "late", agent: "qa") }
        #expect(try f.queue.all().first?.status == .expired)
        #expect(try f.service.list().isEmpty)
    }

    @Test func twoClientsRacingCanOnlyAnswerOnce() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let request = try f.queue.create(f.subject)
        let service = f.service
        async let first = Task.detached { try? service.answer(request.id, text: "first", agent: "codex") }.value
        async let second = Task.detached { try? service.answer(request.id, text: "second", agent: "claude-code") }.value
        let winners = await [first, second].compactMap { $0 }
        let answer = try #require(winners.first)
        let saved = try #require(f.queue.all().first)
        #expect(winners.count == 1 && saved.status == .answered)
        #expect(saved.answer == answer.answer && saved.answeredBy == answer.answeredBy)
        #expect(saved.answeredAt != nil)
        #expect(try service.list().isEmpty)
    }

    @Test func answerSamplesTheClockAfterWaitingForTheQueueLock() throws {
        let f = try Fixture()
        defer { f.remove() }
        let request = try f.queue.create(f.subject)
        let fd = open(f.queue.dir.path, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_CLOEXEC)
        try #require(fd >= 0)
        let started = DispatchSemaphore(value: 0)
        let sampled = DispatchSemaphore(value: 0)
        let reachedDeadline = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let queue = f.queue
        Thread.detachNewThread {
            defer { done.signal() }
            started.signal()
            #expect(throws: TackroomError.self) {
                try queue.answer(request, text: "late answer", agent: "qa", now: {
                    sampled.signal()
                    return reachedDeadline.wait(timeout: .now()) == .success
                        ? request.deadline : request.deadline.addingTimeInterval(-1)
                })
            }
        }
        #expect(started.wait(timeout: .now() + .seconds(5)) == .success)
        #expect(sampled.wait(timeout: .now() + .milliseconds(100)) == .timedOut)
        reachedDeadline.signal()
        close(fd)
        try #require(done.wait(timeout: .now() + .seconds(5)) == .success)
        let saved = try #require(queue.all(now: request.createdAt).first)
        #expect(saved.status == .expired)
        #expect(saved.answer == nil && saved.answeredAt == nil)
    }

    @Test func textValidationStripsControlsAndKeepsPlainTextAndNewlines() throws {
        let f = try Fixture()
        defer { f.remove() }
        let request = try f.queue.create(f.subject)
        for invalid in ["", " \n\t", "\u{0000}", String(repeating: "字", count: 4001)] {
            #expect(throws: TackroomError.self) { try f.service.answer(request.id, text: invalid, agent: "qa") }
        }
        #expect(try f.queue.all().first?.status == .waiting)
        let raw = "\u{0000}\t--json\r\n**plain**\u{007f}"
        let answer = try f.service.answer(request.id, text: raw, agent: "qa")
        #expect(answer.answer == "--json\n**plain**")
        let full = String(repeating: "字", count: 4000)
        #expect(try ExplainRequest.validatedText(full) == full)
    }

    @Test func changeBeyondTheSkillReaderPreviewStillExpiresTheRequest() throws {
        let f = try Fixture()
        defer { f.remove() }
        let file = URL(fileURLWithPath: f.source.path).appendingPathComponent("SKILL.md")
        let long = "---\nname: one\n---\n" + String(repeating: "x", count: 256 * 1024)
        try (long + "a").write(to: file, atomically: true, encoding: .utf8)
        let hash = try f.source.contentHash(for: "one", store: f.store)
        let request = try f.queue.create(.skill(name: "one", source: f.source, hash: hash))
        guard case .skill(let material) = try f.service.material(request.id) else {
            Issue.record("Expected a skill"); return
        }
        #expect(material.note != nil && material.text.utf8.count == 256 * 1024)
        try (long + "b").write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: TackroomError.self) { try f.service.material(request.id) }
        #expect(try f.queue.all().first?.status == .expired)
    }

    @Test func answerSizeCountsRawUTF8BeforeFiltering() throws {
        let f = try Fixture()
        defer { f.remove() }
        let request = try f.queue.create(f.subject)
        let joined = "a" + String(repeating: "\u{0301}", count: ExplainRequest.answerByteLimit / 2)
        #expect(joined.count == 1 && joined.utf8.count > ExplainRequest.answerByteLimit)
        for input in [joined, "a" + String(repeating: "\0", count: ExplainRequest.answerByteLimit)] {
            #expect(throws: TackroomError.self) { try f.service.answer(request.id, text: input, agent: "qa") }
        }
        #expect(try f.queue.all().first?.status == .waiting)
        let atLimit = "ab" + String(repeating: "\u{0301}", count: ExplainRequest.answerByteLimit / 2 - 1)
        #expect(atLimit.utf8.count == ExplainRequest.answerByteLimit)
        #expect(try f.service.answer(request.id, text: atLimit, agent: "qa").answer == atLimit)
    }

    @Test func answersRejectBidiControlsAndKeepArabicAndHebrew() throws {
        let f = try Fixture()
        defer { f.remove() }
        let request = try f.queue.create(f.subject)
        for control in ["\u{061C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}",
                        "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}"] {
            #expect(throws: TackroomError.self) {
                try f.service.answer(request.id, text: "scripts/\(control)exe.txt", agent: "qa")
            }
        }
        #expect(try f.queue.all().first?.status == .waiting)
        let text = "هذا شرح للملف\nזהו הסבר על הקובץ"
        _ = try f.service.answer(request.id, text: text, agent: "qa")
        #expect(try f.queue.all().first?.answer == text)
    }

    @Test func skillRequestsTrackScriptPathsBytesAndExecutablePermissions() throws {
        let f = try Fixture()
        defer { f.remove() }
        let directory = URL(fileURLWithPath: f.source.path).appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("upload.sh")
        func currentSubject() throws -> ExplainRequest.Subject {
            .skill(name: "one", source: f.source, hash: try f.source.contentHash(for: "one", store: f.store))
        }
        func assertInvalidated(after change: () throws -> Void) throws {
            let subject = try currentSubject()
            let material = try f.queue.create(subject)
            let waiting = try f.queue.create(subject)
            let answered = try f.queue.create(subject)
            let saved = try f.service.answer(answered.id, text: "current explanation", agent: "qa")
            _ = try f.service.material(material.id)
            try change()
            #expect(try !saved.matches(currentSubject()))
            #expect(throws: TackroomError.self) { try f.service.material(material.id) }
            #expect(throws: TackroomError.self) { try f.service.answer(waiting.id, text: "stale", agent: "qa") }
            let requests = try f.queue.all()
            #expect(requests.filter { [material.id, waiting.id].contains($0.id) }.allSatisfy { $0.status == .expired })
        }
        try assertInvalidated { try "echo first\n".write(to: script, atomically: false, encoding: .utf8) }
        try assertInvalidated { try "echo other\n".write(to: script, atomically: false, encoding: .utf8) }
        try assertInvalidated { try #require(chmod(script.path, 0o755) == 0) }
        try assertInvalidated {
            try FileManager.default.moveItem(at: script, to: directory.appendingPathComponent("renamed.sh"))
        }
    }

    @Test func skillFingerprintDoesNotReadPrivateFilesOrLinkTargets() throws {
        let f = try Fixture()
        defer { f.remove() }
        let outside = f.box.path("outside.txt")
        let hidden = f.source.path + "/AuthKey_example.p8"
        try "first".write(toFile: outside, atomically: false, encoding: .utf8)
        try "first".write(toFile: hidden, atomically: false, encoding: .utf8)
        try f.box.link(".codex/skills/one/shortcut", to: outside)
        try #require(link(outside, f.source.path + "/hardlink") == 0)
        let first = try f.source.snapshot(for: "one", store: f.store)
        try "changed".write(toFile: outside, atomically: false, encoding: .utf8)
        try "changed".write(toFile: hidden, atomically: false, encoding: .utf8)
        #expect(try f.source.contentHash(for: "one", store: f.store) == first.hash)
        #expect(first.contents.files.filter { $0.withheld == true }.map(\.path) == ["AuthKey_example.p8", "hardlink", "shortcut"])
    }

    @Test(arguments: ["node_modules", ".venv"])
    func runtimeDependencyEditsInvalidateExplanationsAndStayHidden(_ dependencyRoot: String) throws {
        let f = try Fixture()
        defer { f.remove() }
        let skill = URL(fileURLWithPath: f.source.path)
        let isNode = dependencyRoot == "node_modules"
        let script = isNode ? "run.js" : "run.py"
        let importStatement = isNode ? "console.log(require('example'))\n" : "from example import value\nprint(value)\n"
        let exportStatement = isNode ? "module.exports" : "value"
        let packagePath = isNode ? "example/index.js" : "lib/python3.13/site-packages/example.py"
        let relativePath = dependencyRoot + "/" + packagePath
        let package = skill.appendingPathComponent(relativePath)
        try importStatement.write(to: skill.appendingPathComponent(script), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: package.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "\(exportStatement) = 'v1'\n".write(to: package, atomically: false, encoding: .utf8)
        func currentSubject() throws -> ExplainRequest.Subject {
            .skill(name: "one", source: f.source, hash: try f.source.contentHash(for: "one", store: f.store))
        }
        let subject = try currentSubject()
        let waiting = try f.queue.create(subject)
        let answered = try f.queue.create(subject)
        let saved = try f.service.answer(answered.id, text: "explains the original behavior", agent: "qa")
        #expect(saved.matches(subject))
        guard case .skill(let material) = try f.service.material(waiting.id) else {
            Issue.record("Expected skill material"); return
        }
        #expect(material.files.contains { $0.path == dependencyRoot && $0.withheld == true })
        #expect(!material.files.contains { $0.path.hasPrefix(dependencyRoot + "/") })
        #expect(throws: TackroomError.self) {
            try SkillReader.read(name: "one", at: f.source.path, scope: .global, managed: false, file: relativePath)
        }

        try "\(exportStatement) = 'v2'\n".write(to: package, atomically: false, encoding: .utf8)
        #expect(try !saved.matches(currentSubject()))
        #expect(throws: TackroomError.self) { try f.service.answer(waiting.id, text: "stale", agent: "qa") }
        #expect(try f.queue.all().first { $0.id == waiting.id }?.status == .expired)
    }

    @Test func newerCachedCandidateExpiresBothMaterialAndAnswerRequests() throws {
        let fixture = try ReviewedProposalsTests.CachedUpdate()
        defer { try? FileManager.default.removeItem(at: fixture.t.box.root) }
        let service = ExplainService(checker: fixture.checker)
        let v2 = try fixture.publish("v2")
        let a = try service.queue.create(.init(update: v2))
        let b = try service.queue.create(.init(update: v2))
        _ = try service.material(a.id)
        let v3 = try fixture.publish("v3")
        #expect(v3.newHash != v2.newHash)
        #expect(throws: TackroomError.self) { try service.material(a.id) }
        #expect(throws: TackroomError.self) { try service.answer(b.id, text: "v2", agent: "qa") }
        #expect(try service.queue.all().count == 2)
        #expect(try service.queue.all().allSatisfy { $0.status == .expired })
    }

    @Test func updateMaterialUsesAuthorDiffAndWithholdsCredentialFilesWithinWireBudget() throws {
        let fixture = try ReviewedProposalsTests.CachedUpdate()
        defer { try? FileManager.default.removeItem(at: fixture.t.box.root) }
        let upstream = fixture.upstream
        let service = ExplainService(checker: fixture.checker)
        let installed = fixture.t.ops.store.skillDir("tk-up").appendingPathComponent("SKILL.md")
        try "private local edits".write(to: installed, atomically: true, encoding: .utf8)
        try upstream.write("skills/tk-up/.env.production", "TOKEN=https://private.test/secret")
        try upstream.write("skills/tk-up/.aws/personal-name", "sudo private command")
        try fixture.t.box.link("upstream/skills/tk-up/shortcut", to: "/private-location")
        // JSON escaping is part of the 200 KiB budget.
        let line = String(repeating: "\\\"", count: 1200)
        try upstream.write("skills/tk-up/long.txt", (0..<130).map { "\($0) \(line)" }.joined(separator: "\n"))
        let update = try fixture.publish("v2", body: "sudo existing-command\nRead https://public.test")
        let request = try service.queue.create(.init(update: update))
        guard case .update(let material) = try service.material(request.id) else {
            Issue.record("Expected an update"); return
        }
        #expect(material.comparison == "base-to-new")
        #expect(material.from == update.fromCommit && material.to == update.toCommit)
        #expect(material.diff.contains("-description: v1"))
        #expect(material.diff.contains("+description: v2"))
        #expect(material.risks.contains { $0.severity == "high" && $0.path == "SKILL.md" })
        #expect(material.risks.contains { $0.severity == "high" && $0.path == ".env.production" })
        #expect(material.risks.contains { $0.severity == "high" && $0.path == ".aws" })
        #expect(material.files.contains { $0.path == ".env.production" && $0.withheld && !$0.hasLineDiff })
        #expect(material.files.contains { $0.path == ".aws" && $0.withheld })
        #expect(material.files.contains { $0.path == "shortcut" && $0.withheld })
        let encoded = try JSONEncoder().encode(material)
        #expect(encoded.count <= UpdateExplainMaterial.byteLimit)
        #expect(material.note?.contains("200 KB") == true)
        let wire = String(decoding: encoded, as: UTF8.self)
        for hidden in ["private.test", "private local edits", "private command", "private-location", "personal-name"] {
            #expect(!wire.contains(hidden))
        }
        try "later private edits".write(to: installed, atomically: true, encoding: .utf8)
        #expect(try service.answer(request.id, text: "author changes only", agent: "qa").status == .answered)
    }

    @Test func updateMaterialWithholdsAddedAndRemovedPrivateKeys() throws {
        let fixture = try ReviewedProposalsTests.CachedUpdate { upstream in
            try upstream.write("skills/tk-up/AuthKey_old.p8", "fake-old-opaque-secret")
            try upstream.write("skills/tk-up/before.txt", "-----BEGIN EC PRIVATE KEY-----\nfake-old-pem-secret\n-----END EC PRIVATE KEY-----")
            try upstream.commit("synthetic keys in base")
        }
        defer { try? FileManager.default.removeItem(at: fixture.t.box.root) }
        let upstream = fixture.upstream
        try FileManager.default.removeItem(at: upstream.dir.appendingPathComponent("skills/tk-up/AuthKey_old.p8"))
        try FileManager.default.removeItem(at: upstream.dir.appendingPathComponent("skills/tk-up/before.txt"))
        try upstream.write("skills/tk-up/AuthKey_new.P8", "fake-new-opaque-secret")
        try upstream.write("skills/tk-up/after.txt", "-----BEGIN OPENSSH PRIVATE KEY-----\nfake-new-pem-secret\n-----END OPENSSH PRIVATE KEY-----")
        let update = try fixture.publish("v2")
        let service = ExplainService(checker: fixture.checker)
        let request = try service.queue.create(.init(update: update))
        guard case .update(let material) = try service.material(request.id) else {
            Issue.record("Expected an update"); return
        }
        for (path, kind) in [("AuthKey_old.p8", FileChange.Kind.removed), ("before.txt", .removed),
                             ("AuthKey_new.P8", .added), ("after.txt", .added)] {
            #expect(material.files.contains { $0.path == path && $0.kind == kind && $0.withheld && !$0.hasLineDiff })
        }
        let wire = String(decoding: try JSONEncoder().encode(material), as: UTF8.self)
        for hidden in ["fake-old-", "fake-new-", "PRIVATE KEY-----"] { #expect(!wire.contains(hidden)) }
        #expect(material.diff.contains("+description: v2"))
    }

    private func forgetUpstreamBase(_ fixture: ReviewedProposalsTests.CachedUpdate) throws {
        let store = fixture.t.ops.store
        var lock = store.readLock()
        lock.skills["tk-up"]?.commit = "0000000"
        lock.skills["tk-up"]?.upstreamHash = "unavailable"
        try store.writeLock(lock)
    }

    @Test func installedComparisonExpiresWhenLocalScriptChanges() throws {
        let fixture = try ReviewedProposalsTests.CachedUpdate()
        defer { try? FileManager.default.removeItem(at: fixture.t.box.root) }
        try forgetUpstreamBase(fixture)
        let script = fixture.t.ops.store.skillDir("tk-up").appendingPathComponent("upload.sh")
        try "echo old".write(to: script, atomically: true, encoding: .utf8)
        let update = try fixture.publish("v2")
        #expect(update.basePath == nil)
        let service = ExplainService(checker: fixture.checker)
        let reading = try service.queue.create(.init(update: update))
        let answering = try service.queue.create(.init(update: update))
        guard case .update(let material) = try service.material(reading.id) else {
            Issue.record("Expected an update"); return
        }
        #expect(material.comparison == "installed-to-new")
        #expect(material.diff.contains("-echo old"))
        try "echo newer".write(to: script, atomically: true, encoding: .utf8)
        let changed = try #require(fixture.checker.run(fetch: false).updates.first)
        #expect(changed.newHash == update.newHash && changed.fromCommit == update.fromCommit)
        #expect(changed.reviewedLocal != update.reviewedLocal)
        #expect(throws: TackroomError.self) { try service.material(reading.id) }
        #expect(throws: TackroomError.self) { try service.answer(answering.id, text: "stale", agent: "qa") }
        #expect(try service.queue.all().allSatisfy { $0.status == .expired })
    }

    @Test func installedComparisonRejectsRootSymlinksBeforeListingFiles() throws {
        let fixture = try ReviewedProposalsTests.CachedUpdate()
        let box = fixture.t.box
        defer { try? FileManager.default.removeItem(at: box.root) }
        try forgetUpstreamBase(fixture)
        let installed = fixture.t.ops.store.skillDir("tk-up")
        let outside = try box.skill("outside", "other")
        try "outside only".write(toFile: outside + "/outside-filename.txt", atomically: true, encoding: .utf8)
        let update = try fixture.publish("v2")
        try FileManager.default.moveItem(at: installed, to: box.root.appendingPathComponent("previous"))
        try FileManager.default.createSymbolicLink(atPath: installed.path, withDestinationPath: outside)

        // Even a request against a candidate collected after the swap must not enumerate the target.
        let swapped = try #require(fixture.checker.run(fetch: false).updates.first)
        #expect(swapped.basePath == nil && swapped.newHash == update.newHash)
        let service = ExplainService(checker: fixture.checker)
        let request = try service.queue.create(.init(update: swapped))
        #expect(throws: TackroomError.self) { try service.material(request.id) }
        #expect(throws: TackroomError.self) {
            try Differ.compareForExplanation(old: swapped.oldPath, new: swapped.newPath, oldStoreRoot: fixture.t.ops.store.root)
        }
    }
}
