import Foundation
import Testing
@testable import TackroomKit

struct FileReviewTests {
    @Test func isolatedSweepRequiresExplicitScratchSpaceAndLeavesUnrelatedFolders() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let now = Date(), old = now.addingTimeInterval(-8 * 86_400)
        let preview = box.root.appendingPathComponent("merges/" + UUID().uuidString)
        let other = box.root.appendingPathComponent("merges/notes")
        let member = box.root.appendingPathComponent("tackroom-member-" + UUID().uuidString)
        for folder in [preview, other, member] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)
        }
        Paths.$scopedHome.withValue(box.root) {
            #expect(TempSweep.run(caches: box.root, now: now) == 0)
            #expect(TempSweep.run(temporary: box.root, caches: box.root, now: now) == 2)
        }
        #expect(!FileManager.default.fileExists(atPath: preview.path))
        #expect(!FileManager.default.fileExists(atPath: member.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func mergePreservesOrdinaryBytesAndExistingDestination() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let base = try box.skill("base", "demo"), new = try box.skill("new", "demo")
        let data = Data("\u{1}tackroom-link\u{1}file.txt".utf8)
        try data.write(to: URL(fileURLWithPath: new + "/payload"))
        let out = box.root.appendingPathComponent("merged")
        let result = try Merger.merge(base: base, local: base, new: new, into: out)
        #expect(result.conflicts.isEmpty)
        let file = out.appendingPathComponent("payload")
        #expect(try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
        #expect(try Data(contentsOf: file) == data)
        let keep = out.appendingPathComponent("unrelated")
        try data.write(to: keep)
        #expect(throws: (any Error).self) { try Merger.merge(base: base, local: base, new: new, into: out) }
        #expect(try Data(contentsOf: keep) == data)
    }

    @Test func updatingTextKeepsLocalFilePermissions() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let base = try box.skill("base", "demo"), local = try box.skill("local", "demo")
        let new = try box.skill("new", "demo", description: "new")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: local + "/SKILL.md")
        let out = box.root.appendingPathComponent("merged")
        let result = try Merger.merge(base: base, local: local, new: new, into: out)
        #expect(result.fromUpstream == ["SKILL.md"])
        let attrs = try FileManager.default.attributesOfItem(atPath: out.appendingPathComponent("SKILL.md").path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
    }

    @Test func fileAndDirectoryConflictsAreDetectedBeforeWriting() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let base = try box.skill("base", "demo"), local = try box.skill("local", "demo"), new = try box.skill("new", "demo")
        let outside = try box.skill("outside", "demo", description: "untouched")
        try box.link("local/demo/templates", to: outside)
        try box.skill("new/demo", "templates")
        let before = try Scanner.removalFingerprint(at: outside)
        let out = box.root.appendingPathComponent("merged")
        let result = try Merger.merge(base: base, local: local, new: new, into: out)
        #expect(result.conflicts == ["templates"])
        #expect(try Scanner.removalFingerprint(at: outside) == before)
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func flatDocumentsAndFoldersCompareAgainstTheSameSkillFile() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let folder = try box.skill("a", "demo")
        let flat = box.root.appendingPathComponent("demo.md")
        try FileManager.default.copyItem(atPath: folder + "/SKILL.md", toPath: flat.path)
        #expect(Differ.compare(old: flat.path, new: folder).isEmpty)
        try Data("changed".utf8).write(to: flat)
        let diff = try #require(Differ.compare(old: folder, new: flat.path).first)
        #expect(diff.kind == .modified && diff.path == "SKILL.md")
        #expect(diff.lines?.contains { $0.kind == .added && $0.text == "changed" } == true)
        #expect(Differ.compare(old: folder, new: box.path("missing")).first?.severity == .high)
        #expect(throws: (any Error).self) { try Differ.installRisks(at: box.path("missing")) }
        try Data("echo hello".utf8).write(to: URL(fileURLWithPath: folder + "/run.sh"))
        #expect(try Differ.installRisks(at: folder).contains { $0.severity == .high })
        let summary = try Differ.changedFiles(old: flat.path, new: folder)
        #expect(summary.map(\.path) == ["SKILL.md", "run.sh"])
        #expect(summary.map(\.kind) == [.modified, .added])
    }

    @Test func explanationWithholdsBothOldAndNewLinkTargets() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let old = try box.skill("old", "demo"), new = try box.skill("new", "demo")
        try box.link("old/demo/removed", to: "private-old")
        try box.link("new/demo/added", to: "/private-new")
        let app = Differ.compare(old: old, new: new)
        #expect(app.count == 2 && app.allSatisfy { $0.lines != nil })
        let shared = try Differ.compareForExplanation(old: old, new: new, oldStoreRoot: nil)
        #expect(shared.count == 2 && shared.allSatisfy { $0.withheld && $0.lines == nil })
        #expect(shared.contains { $0.path == "added" && $0.severity == .high })
        #expect(shared.flatMap(\.risks).allSatisfy { $0.line == nil && !$0.text.contains("private-") })
    }

    @Test func lineDiffReconstructsBothSidesAndKeepsLongestSubsequence() throws {
        let samples = ["", "a", "a\n", "a\nb", "b\na", "a\nb\na", "b\nb\na\na", "a\n\na\nb", "中\n文\n中"]
        for old in samples {
            for new in samples {
                let lines = try #require(Differ.diffLines(old, new))
                let left = lines.filter { $0.kind != .added }, right = lines.filter { $0.kind != .removed }
                #expect(left.map(\.text).joined(separator: "\n") == old)
                #expect(right.map(\.text).joined(separator: "\n") == new)
                #expect(left.compactMap(\.oldNumber) == left.indices.map { $0 + 1 })
                #expect(right.compactMap(\.newNumber) == right.indices.map { $0 + 1 })
                #expect(lines.filter { $0.kind != .same }.count == right.map(\.text).difference(from: left.map(\.text)).count)
            }
        }
    }

    @Test func folderHashTracksLinksWithoutFollowingTheirTargets() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let folder = try box.skill("test", "demo")
        let file = box.root.appendingPathComponent("outside")
        try Data("original".utf8).write(to: file)
        try box.link("test/demo/link", to: file.path)
        let before = Scanner.hashFolder(folder)
        #expect(before.1 == 2)
        try Data("changed".utf8).write(to: file)
        #expect(Scanner.hashFolder(folder).0 == before.0)
        try FileManager.default.removeItem(at: file)
        #expect(Scanner.hashFolder(folder).0 == before.0)
        #expect(Scanner.hashFolder(folder, forUpdate: true).0 == before.0)
    }
}
