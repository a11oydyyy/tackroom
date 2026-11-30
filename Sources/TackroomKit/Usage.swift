import CryptoKit
import Darwin
import Foundation

/// Counts how often each skill was used, from the agents' own conversation
/// logs on this Mac. Only skill names are matched; no conversation text is
/// kept, stored or sent anywhere. A skill counts once per conversation.
public enum UsageCounter {
    /// Where Claude Code and Codex keep their conversation logs.
    public static var defaultLogRoots: [String] {
        ["~/.claude/projects", "~/.codex/sessions", "~/.codex/archived_sessions"].map(Paths.expand)
    }

    private static let cacheFilename = "usage-v2.json"

    public static var defaultCacheURL: URL {
        Paths.home.appendingPathComponent(".tackroom/cache").appendingPathComponent(cacheFilename)
    }

    public typealias Report = (counts: [String: Int], readable: Set<String>)

    /// Times each name was used in conversations changed since `since`.
    public static func count(names: Set<String>, roots: [String] = defaultLogRoots,
                             since: Date = Date().addingTimeInterval(-30 * 86400),
                             cache: URL? = nil) -> [String: Int] {
        report(names: names, roots: roots, since: since, cache: cache).counts
    }

    /// Which agent keeps its logs where (Claude Code, Codex).
    static func agent(ofRoot root: String) -> String? {
        if root.contains("/.claude/") || root.hasSuffix("/.claude") { return "claude-code" }
        if root.contains("/.codex/") || root.hasSuffix("/.codex") { return "codex" }
        return nil
    }

    /// The counts, and the agents whose logs were all read: a folder that
    /// exists but can't be listed, or a log that can't be opened, leaves that
    /// agent out, so nothing is called unused for want of reading.
    public static func report(names: Set<String>, roots: [String] = defaultLogRoots,
                              since: Date = Date().addingTimeInterval(-30 * 86400),
                              cache: URL? = nil) -> Report {
        report(names: names, roots: roots, since: since, cache: cache, isCancelled: { false }) ?? ([:], [])
    }

    /// Returns nil on cancellation instead of publishing partial counts.
    public static func report(names: Set<String>, roots: [String] = defaultLogRoots,
                              since: Date = Date().addingTimeInterval(-30 * 86400),
                              cache: URL? = nil, isCancelled shouldCancel: () -> Bool) -> Report? {
        var cancelled = false
        func isCancelled() -> Bool {
            cancelled = cancelled || shouldCancel()
            return cancelled
        }
        guard !isCancelled() else { return nil }
        if let cache = cache?.standardizedFileURL, cache.path == defaultCacheURL.standardizedFileURL.path {
            let legacy = cache.deletingLastPathComponent().appendingPathComponent("usage-v1.json")
            if let info = fileInfo(legacy), [S_IFREG, S_IFLNK].contains(info.st_mode & S_IFMT) {
                try? FileManager.default.removeItem(at: legacy)
            }
        }
        // Nothing to look for: no need to walk the logs at all.
        guard !names.isEmpty else { return ([:], []) }
        let requested = Dictionary(names.map { (hash($0), $0) }, uniquingKeysWith: { first, _ in first })
        let previous: [String: CacheEntry] = cache.flatMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode([String: CacheEntry].self, from: data)
        } ?? [:]
        var current: [String: CacheEntry] = [:]
        var totals: [String: Int] = [:]
        var found: Set<String> = []
        var failed: Set<String> = []
        let fm = FileManager.default
        for root in roots {
            guard !isCancelled() else { return nil }
            let agent = agent(ofRoot: root)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
            if let agent { found.insert(agent) }
            var broken = false
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [],
                                        options: [.skipsHiddenFiles], errorHandler: { _, _ in broken = true; return true }) else {
                if let agent { failed.insert(agent) }
                continue
            }
            for case let url as URL in e {
                guard !isCancelled() else { return nil }
                guard url.pathExtension == "jsonl" else { continue }
                guard let info = fileInfo(url) else { broken = true; continue }
                guard (info.st_mode & S_IFMT) == S_IFREG else { continue }
                let stamp = FileStamp(info)
                guard stamp.modified >= since else { continue }
                let key = cache.map { _ in hash(url.path) }
                let nameHashes: Set<String>
                if let key, let hit = previous[key], hit.stamp == stamp, hit.parserVersion == parserVersion {
                    current[key] = hit
                    nameHashes = hit.nameHashes
                } else {
                    // A log that can't be read to the end leaves the agent unjudged.
                    guard let namesInLog = read(url, isCancelled: isCancelled) else {
                        if isCancelled() { return nil }
                        broken = true
                        continue
                    }
                    nameHashes = Set(namesInLog.map(hash))
                    // An agent can append or replace its log while it is being read.
                    if let key {
                        if let after = fileInfo(url) {
                            if FileStamp(after) == stamp {
                                current[key] = CacheEntry(stamp: stamp, parserVersion: parserVersion, nameHashes: nameHashes)
                            }
                        } else {
                            broken = true
                        }
                    }
                }
                for digest in nameHashes {
                    if let name = requested[digest] { totals[name, default: 0] += 1 }
                }
            }
            if broken, let agent { failed.insert(agent) }
        }
        guard !isCancelled() else { return nil }
        if let cache, current != previous {
            saveCache(current, to: cache)
        }
        return isCancelled() ? nil : (totals, found.subtracting(failed))
    }

    private static let parserVersion = 2

    private struct CacheEntry: Codable, Equatable {
        let stamp: FileStamp
        let parserVersion: Int
        let nameHashes: Set<String>
    }

    private struct FileStamp: Codable, Equatable {
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
        let device: Int32
        let inode: UInt64

        init(_ info: stat) {
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
            device = info.st_dev
            inode = info.st_ino
        }

        var modified: Date {
            Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1_000_000_000)
        }
    }

    private static func fileInfo(_ url: URL) -> stat? {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path, lstat(path, &info) == 0 else { return nil }
            return info
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    private static func hash(_ value: String) -> String {
        var hex: [UInt8] = []
        hex.reserveCapacity(SHA256Digest.byteCount * 2)
        for byte in SHA256.hash(data: Data(value.utf8)) {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    private static func saveCache(_ entries: [String: CacheEntry], to url: URL) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        // Only you can read it: which logs changed when, and hashes of skill names.
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Names used in one conversation log. Cancellation and read errors return nil.
    private static func read(_ url: URL, isCancelled: () -> Bool) -> Set<String>? {
        guard !isCancelled(), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var scanner = LogScanner()
        do {
            while !isCancelled() {
                let hasChunk = try autoreleasepool {
                    guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                    chunk.withUnsafeBytes { scanner.consume($0) }
                    return true
                }
                if !hasChunk {
                    guard !isCancelled() else { return nil }
                    return scanner.finish()
                }
            }
        } catch { return nil }
        return nil
    }

    private struct LogScanner {
        /// A line crossing a chunk boundary, bounded at 8 MiB.
        private var carry = Data()
        private var skipping = false
        private var found: Set<String> = []

        mutating func consume(_ bytes: UnsafeRawBufferPointer) {
            guard let base = bytes.baseAddress else { return }
            var start = 0
            while start < bytes.count {
                let line = base.advanced(by: start)
                let newline = memchr(line, 0x0A, bytes.count - start)
                let end = newline.map { base.distance(to: $0) } ?? bytes.count
                let length = end - start
                if !skipping {
                    if carry.count + length > 8 << 20 {
                        carry.removeAll(keepingCapacity: true)
                        skipping = true
                    } else if newline != nil && carry.isEmpty {
                        Self.scan(UnsafeRawBufferPointer(start: line, count: length), into: &found)
                    } else {
                        carry.append(line.assumingMemoryBound(to: UInt8.self), count: length)
                        if newline != nil { scanCarry() }
                    }
                }
                guard newline != nil else { break }
                skipping = false
                start = end + 1
            }
        }

        private mutating func scanCarry() {
            carry.withUnsafeBytes { Self.scan($0, into: &found) }
            carry.removeAll(keepingCapacity: true)
        }

        mutating func finish() -> Set<String> {
            if !skipping { scanCarry() }
            return found
        }

        private static let skillCall = try! NSRegularExpression(pattern: #""name":"Skill","input":\{"(?:skill|command)":"/?([A-Za-z0-9_.:-]+)""#)
        private static let slashCommand = try! NSRegularExpression(pattern: #"<command-name>/([A-Za-z0-9_.:-]+)</command-name>"#)
        private static let skillFile = try! NSRegularExpression(pattern: #"skills/([A-Za-z0-9_.-]+)/SKILL\.md"#)

        private static let callMarker = Array(#""Skill""#.utf8)
        private static let slashMarker = Array("<command-name>".utf8)
        private static let fileMarker = Array("SKILL.md".utf8)
        private static let toolMarkers = [#""tool_use""#, #""function_call""#, "exec_command", #""custom_tool_call""#].map { Array($0.utf8) }

        private static func scan(_ bytes: UnsafeRawBufferPointer, into found: inout Set<String>) {
            func contains(_ marker: [UInt8]) -> Bool {
                guard bytes.count >= marker.count else { return false }
                return marker.withUnsafeBytes { memmem(bytes.baseAddress, bytes.count, $0.baseAddress, $0.count) != nil }
            }
            let isCall = contains(callMarker)
            let isSlash = contains(slashMarker)
            // A listed SKILL.md path is not a tool call.
            let isRead = contains(fileMarker) && toolMarkers.contains(where: contains)
            guard isCall || isSlash || isRead else { return }
            let text = String(decoding: bytes, as: UTF8.self)
            let range = NSRange(text.startIndex..., in: text)
            func collect(_ pattern: NSRegularExpression) {
                for match in pattern.matches(in: text, range: range) {
                    guard let capture = Range(match.range(at: 1), in: text) else { continue }
                    let name = text[capture]
                    let start = name.lastIndex(of: ":").map { name.index(after: $0) } ?? name.startIndex
                    found.insert(String(name[start...]))
                }
            }
            if isCall { collect(skillCall) }
            if isSlash { collect(slashCommand) }
            if isRead { collect(skillFile) }
        }
    }
}

/// Skills the user pinned to the top of the list, in `~/.tackroom/pins.json`.
public struct Pins: Sendable {
    public var url: URL
    public private(set) var names: [String] = []

    public init(url: URL = Paths.home.appendingPathComponent(".tackroom/pins.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([String].self, from: data) { names = list }
    }

    public func contains(_ name: String) -> Bool { names.contains(name) }

    mutating func renameSkill(_ old: String, to new: String) throws {
        guard names.contains(old) else { return }
        names.removeAll { $0 == new }
        names = names.map { $0 == old ? new : $0 }
        try JSONEncoder().encode(names).write(to: url, options: .atomic)
    }

    public mutating func set(_ name: String, pinned: Bool) throws {
        names.removeAll { $0 == name }
        if pinned { names.append(name) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(names).write(to: url, options: .atomic)
    }
}
