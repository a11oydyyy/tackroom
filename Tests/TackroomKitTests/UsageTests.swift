import Foundation
import Testing
@testable import TackroomKit

@Test func usageCountsCallsSlashCommandsAndReadsButNotSkillLists() throws {
    let box = try Sandbox()
    defer { try? FileManager.default.removeItem(at: box.root) }
    let claude = box.root.appendingPathComponent("claude/proj")
    let codex = box.root.appendingPathComponent("codex/2026/11/26")
    try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
    // Two conversations use pdf-tools (one twice: still counts once).
    try """
    {"type":"assistant","message":{"content":[{"type":"tool_use","id":"a","name":"Skill","input":{"skill":"pdf-tools"}}]}}
    {"type":"assistant","message":{"content":[{"type":"tool_use","id":"b","name":"Skill","input":{"skill":"pdf-tools"}}]}}
    {"type":"user","message":{"content":"<command-name>/meeting-notes</command-name>"}}
    {"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"command":"vendor:bundle:slides"}}]}}
    """.write(to: claude.appendingPathComponent("one.jsonl"), atomically: true, encoding: .utf8)
    try """
    {"type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\\"cmd\\":\\"sed -n 1,200p /Users/x/.codex/skills/pdf-tools/SKILL.md\\"}"}}
    {"type":"session_meta","payload":{"instructions":"- web-search: Search (file: /Users/x/.codex/skills/web-search/SKILL.md)"}}
    """.write(to: codex.appendingPathComponent("rollout.jsonl"), atomically: true, encoding: .utf8)

    let counts = UsageCounter.count(names: ["pdf-tools", "meeting-notes", "slides", "web-search"],
                                    roots: [box.path("claude"), box.path("codex")], cache: nil)
    #expect(counts == ["pdf-tools": 2, "meeting-notes": 1, "slides": 1])
}

@Test func usageScansAcrossChunksAndSkipsOversizedLines() throws {
    let box = try Sandbox()
    defer { try? FileManager.default.removeItem(at: box.root) }
    let chunk = 1 << 20
    let maxLine = 8 * chunk
    let dropped = "<command-name>/oversized</command-name>"
    // The first oversized line ends in the chunk after the limit.
    var log = Data(dropped.utf8)
    log.append(Data(repeating: 0x20, count: maxLine - log.count + 10))
    log.append(contentsOf: "\n<command-name>/after-long-line</command-name>\n".utf8)
    // A separate oversized line has already been discarded before its newline.
    log.append(Data(repeating: 0x20, count: maxLine + chunk))
    log.append(contentsOf: (dropped + "\n").utf8)
    // Split the ASCII marker itself at a chunk boundary.
    log.append(Data(repeating: 0x20, count: chunk - log.count % chunk - 3))
    log.append(contentsOf: "<command-name>/split</command-name>\n".utf8)
    log.append(contentsOf: #"{"type":"custom_tool_call","input":"cat skills/final/SKILL.md"}"#.utf8)
    try log.write(to: box.root.appendingPathComponent("edges.jsonl"))

    let counts = UsageCounter.count(names: ["after-long-line", "oversized", "split", "final"], roots: [box.root.path], cache: nil)
    #expect(counts == ["after-long-line": 1, "split": 1, "final": 1])
}

@Test func usageCacheReusesAllNamesWithoutOpeningTheLogOrRewritingTheCache() throws {
    let box = try Sandbox()
    let fm = FileManager.default
    let root = box.root.appendingPathComponent(".claude/projects")
    let log = root.appendingPathComponent("private-conversation.jsonl")
    let cache = box.root.appendingPathComponent("cache/usage-v2.json")
    let legacy = cache.deletingLastPathComponent().appendingPathComponent("usage-v1.json")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: log.path)
        try? fm.removeItem(at: box.root)
    }
    try """
    <command-name>/first</command-name>
    <command-name>/vendor:second</command-name>
    <command-name>/internal-project</command-name>
    private conversation text
    """.write(to: log, atomically: true, encoding: .utf8)
    try fm.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
    let legacyData = Data(#"{"old-entry":{"parserVersion":1,"names":["internal-project"]}}"#.utf8)
    try legacyData.write(to: legacy, options: .atomic)
    #expect(UsageCounter.count(names: ["first"], roots: [root.path], cache: cache) == ["first": 1])
    #expect(try Data(contentsOf: legacy) == legacyData)
    let mode = try #require(fm.attributesOfItem(atPath: cache.path)[.posixPermissions] as? NSNumber)
    #expect(mode.intValue & 0o777 == 0o600)
    let data = try Data(contentsOf: cache)
    let entries = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(entries.count == 1)
    #expect(entries.keys.first?.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil)
    let encoded = String(decoding: data, as: UTF8.self)
    #expect(!encoded.contains("private"))
    #expect(!encoded.contains("internal-project"))
    let entry = try #require(entries.values.first as? [String: Any])
    let hashes = try #require(entry["nameHashes"] as? [String])
    #expect(hashes.count == 3)
    #expect(hashes.allSatisfy { $0.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil })

    let cacheDate = Date(timeIntervalSince1970: 100)
    try fm.setAttributes([.modificationDate: cacheDate], ofItemAtPath: cache.path)
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: log.path)
    #expect(UsageCounter.report(names: ["first", "second"], roots: [root.path], cache: nil).readable.isEmpty)
    let warm = UsageCounter.report(names: ["first", "second"], roots: [root.path], cache: cache)
    #expect(warm.readable == ["claude-code"])
    #expect(warm.counts == ["first": 1, "second": 1])
    #expect(try cache.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == cacheDate)
}

@Test func usageCacheInvalidatesOnAppendTruncationReplacementAndDeletion() throws {
    let box = try Sandbox()
    defer { try? FileManager.default.removeItem(at: box.root) }
    let log = box.root.appendingPathComponent("conversation.jsonl")
    let cache = box.root.appendingPathComponent("usage-v2.json")
    let first = "<command-name>/first</command-name>\n"
    let other = "<command-name>/other</command-name>\n"
    let names: Set<String> = ["first", "other"]
    func counts() -> [String: Int] { UsageCounter.count(names: names, roots: [box.root.path], cache: cache) }

    try first.write(to: log, atomically: false, encoding: .utf8)
    #expect(counts() == ["first": 1])
    do {
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(other.utf8))
    }
    #expect(counts() == ["first": 1, "other": 1])
    // Truncate in place. Then replace with the same size and mtime, changing only the file identity.
    try other.write(to: log, atomically: false, encoding: .utf8)
    let stamp = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: log.path)
    #expect(counts() == ["other": 1])
    try first.write(to: log, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: log.path)
    #expect(counts() == ["first": 1])
    try FileManager.default.removeItem(at: log)
    #expect(counts().isEmpty)
    #expect(try Data(contentsOf: cache) == Data("{}".utf8))
}

@Test func usageCacheRecoversFromCorruptionAndDropsAgedOutLogs() throws {
    let box = try Sandbox()
    defer { try? FileManager.default.removeItem(at: box.root) }
    let log = box.root.appendingPathComponent("conversation.jsonl")
    let cache = box.root.appendingPathComponent("usage-v2.json")
    try "<command-name>/skill</command-name>".write(to: log, atomically: true, encoding: .utf8)
    try "{invalid".write(to: cache, atomically: true, encoding: .utf8)
    #expect(UsageCounter.count(names: ["skill"], roots: [box.root.path], cache: cache) == ["skill": 1])
    let future = Date().addingTimeInterval(86400)
    #expect(UsageCounter.count(names: ["skill"], roots: [box.root.path], since: future, cache: cache).isEmpty)
    #expect(try Data(contentsOf: cache) == Data("{}".utf8))
}

@Test func usageCancellationDuringChunkedReadDoesNotPublishOrSavePartialCounts() throws {
    let box = try Sandbox()
    defer { try? FileManager.default.removeItem(at: box.root) }
    let log = box.root.appendingPathComponent("conversation.jsonl")
    let cache = box.root.appendingPathComponent("usage-v2.json")
    var data = Data("<command-name>/skill</command-name>\n".utf8)
    data.append(Data(repeating: 0x20, count: 3 << 20))
    try data.write(to: log)
    var checks = 0
    let report = UsageCounter.report(names: ["skill"], roots: [box.root.path], cache: cache) {
        checks += 1
        return checks == 6
    }
    #expect(report == nil)
    #expect(checks == 6)
    #expect(!FileManager.default.fileExists(atPath: cache.path))
}

@Test func pinsPersist() throws {
    let box = try Sandbox()
    var pins = Pins(url: box.root.appendingPathComponent("pins.json"))
    try pins.set("a", pinned: true)
    try pins.set("b", pinned: true)
    try pins.set("a", pinned: false)
    #expect(Pins(url: pins.url).names == ["b"])
}
