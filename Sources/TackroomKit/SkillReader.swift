import Foundation
import Darwin
import CryptoKit

public enum SkillReader {
    /// The copy selected by Tackroom, with the same constraints as a normal skill read.
    public struct Source: Codable, Sendable, Hashable {
        public let path: String
        public let scope: RootScope
        public let managed: Bool
        public let inStore: Bool

        public init(path: String, scope: RootScope, managed: Bool, inStore: Bool = false) {
            self.path = path
            self.scope = scope
            self.managed = managed
            self.inStore = inStore
        }

        public func contentHash(for name: String, store: Store) throws -> String {
            try snapshot(for: name, store: store, listFiles: false).hash
        }

        func snapshot(for name: String, store: Store, listFiles: Bool = true) throws -> (contents: Contents, hash: String) {
            let (contents, hash) = try SkillReader.readEntry(name: name, at: path, scope: scope, managed: managed,
                file: nil, storeRoot: inStore ? store.root : nil, includeHash: true, listFiles: listFiles)
            guard let hash else { throw SkillReader.unavailable }
            return (contents, hash)
        }
    }

    public struct File: Encodable, Sendable {
        public let path: String
        public let size: Int?
        public let withheld: Bool?
    }

    public struct Contents: Encodable, Sendable {
        public let name: String
        public let scope: RootScope
        public let managed: Bool
        public let path: String
        public let files: [File]
        public let text: String
        public let note: String?
    }

    private static let byteLimit = 256 * 1024
    private static let openFlags = O_RDONLY | O_CLOEXEC | O_NONBLOCK
    private static var unavailable: TackroomError { .notFound(L("找不到這個 skill 的檔案。")) }
    private static var outside: TackroomError { .invalid(L("檔案路徑必須在 skill 資料夾內。")) }
    private static var withheldNote: String { L("這個檔案可能含有憑據或私人資料，已隱藏。") }
    private static var withheld: TackroomError { .invalid(withheldNote) }

    /// For managed skills, source is the lockfile's store location or linkedPath.
    public static func read(name: String, at source: String, scope: RootScope, managed: Bool,
                            file: String? = nil, storeRoot: URL? = nil) throws -> Contents {
        try readEntry(name: name, at: source, scope: scope, managed: managed, file: file, storeRoot: storeRoot).0
    }

    private static func pathParts(_ relative: String) throws -> [String] {
        let parts = relative.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.isEmpty, !relative.hasPrefix("/"), !parts.contains(".."), !relative.utf8.contains(0) else { throw outside }
        guard !parts.contains(where: SkillPrivacy.isPrivate) else { throw withheld }
        return parts
    }

    private static func readEntry(name: String, at source: String, scope: RootScope, managed: Bool,
                                  file: String?, storeRoot: URL?, includeHash: Bool = false,
                                  listFiles: Bool = true) throws -> (Contents, String?) {
        let parts = try pathParts(file ?? "SKILL.md")
        let isSkillFile = parts == ["SKILL.md"]

        return try withEntry(at: source, managed: managed, storeRoot: storeRoot) { fd, path, directory in
            let result: ReadText
            let files: [File]
            let hash: String?
            if directory {
                if !managed || isSkillFile {
                    let header = try readFile(["SKILL.md"], in: fd, truncate: true, includeHash: includeHash)
                    if !managed {
                        let frontmatter = Frontmatter.parse(header.text)
                        let firstLine = header.text.prefix { $0 != "\n" && $0 != "\r" }
                        if header.truncated && frontmatter == nil,
                           firstLine.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}"))) == "---" {
                            throw unavailable
                        }
                        let declared = frontmatter?.name
                        let actual = declared.flatMap { $0.isEmpty ? nil : $0 } ?? (path as NSString).lastPathComponent
                        // A Claude Code plugin's skill is listed as `plugin:skill`.
                        let cache = Paths.expand(ClaudePlugins.cacheDir)
                        // Judged by the entry as listed, before any link in it is followed.
                        let entryParent = (source as NSString).deletingLastPathComponent
                        let plugin = [source, (Paths.realpath(entryParent) ?? entryParent) + "/"].contains { p in
                            [cache, Paths.realpath(cache) ?? cache].contains { p.hasPrefix($0 + "/") }
                        }
                        guard actual == name || (plugin && name.hasSuffix(":" + actual)) else { throw TackroomError.invalid(L("入口指向的 skill 名稱不符，請重新查詢。")) }
                    }
                    result = isSkillFile ? header : try readFile(parts, in: fd, truncate: false)
                } else {
                    result = try readFile(parts, in: fd, truncate: false)
                }
                (files, hash) = try inventory(in: fd, listFiles: listFiles, headerHash: result.hash)
            } else {
                guard isSkillFile else { throw unavailable }
                let size = try fileSize(fd)
                result = try readText(fd, size: size, truncate: true, includeHash: includeHash)
                files = [File(path: "SKILL.md", size: size, withheld: nil)]
                hash = result.hash
            }
            let containsKey = SkillPrivacy.hasPrivateKey(result.text)
            let note = containsKey ? withheldNote : (result.truncated ? L("SKILL.md 超過 256 KB，只顯示開頭的 256 KB。") : nil)
            let contents = Contents(name: name, scope: scope, managed: managed, path: path, files: files,
                                    text: containsKey ? "" : result.text, note: note)
            return (contents, hash)
        }
    }

    /// Discover names for show without hashing arbitrary files in agent folders.
    static func lookupHeader(at source: String, flat: Bool) throws -> String {
        try withEntry(at: source, managed: false, storeRoot: nil) { fd, _, directory in
            guard directory != flat else { throw unavailable }
            if directory { return try readFile(["SKILL.md"], in: fd, truncate: true).text }
            return try readText(fd, size: fileSize(fd), truncate: true).text
        }
    }

    /// An upstream export may use relative links for its header. Resolve each
    /// component from an open directory so leaving the export is never allowed.
    static func exportedHeader(at source: String) throws -> String {
        try withEntry(at: source, managed: true, storeRoot: nil) { root, _, directory in
            guard directory else { throw unavailable }
            var directories = [root]
            defer { for fd in directories.dropFirst() { close(fd) } }
            var remaining = ["SKILL.md"]
            var links = 0
            while !remaining.isEmpty {
                let component = remaining.removeFirst()
                if component == "." { continue }
                if component == ".." {
                    guard directories.count > 1 else { throw outside }
                    close(directories.removeLast())
                    continue
                }
                guard !SkillPrivacy.isPrivate(component) else { throw withheld }
                let parent = directories.last!
                var info = stat()
                guard fstatat(parent, component, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw unavailable }
                if info.st_mode & S_IFMT == S_IFLNK {
                    links += 1
                    guard links <= 40 else { throw unavailable }
                    var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
                    let count = buffer.withUnsafeMutableBytes { readlinkat(parent, component, $0.baseAddress, $0.count) }
                    guard count > 0, count < buffer.count,
                          let target = String(bytes: buffer.prefix(count), encoding: .utf8) else { throw unavailable }
                    guard !target.hasPrefix("/") else { throw outside }
                    let parts = target.split(separator: "/").map(String.init)
                    remaining = parts + (target.hasSuffix("/") ? ["."] : []) + remaining
                } else if remaining.isEmpty {
                    return try readFile([component], in: parent, truncate: true).text
                } else {
                    let next = openat(parent, component, openFlags | O_NOFOLLOW | O_DIRECTORY)
                    guard next >= 0 else { throw unavailable }
                    directories.append(next)
                }
            }
            throw unavailable
        }
    }

    private static func withEntry<T>(at source: String, managed: Bool, storeRoot: URL?,
                                     _ use: (Int32, String, Bool) throws -> T) throws -> T {
        let leaf = (source as NSString).lastPathComponent
        guard let parent = Paths.realpath((source as NSString).deletingLastPathComponent) else { throw unavailable }
        if let storeRoot {
            let stored = storeRoot.standardizedFileURL.path
            let sourceParent = URL(fileURLWithPath: source).deletingLastPathComponent().standardizedFileURL.path
            guard sourceParent.hasPrefix(stored + "/"), let canonical = Paths.realpath(stored),
                  parent == canonical + sourceParent.dropFirst(stored.count) else { throw outside }
        }
        let direct = (parent as NSString).appendingPathComponent(leaf)
        guard let root = managed ? direct : Paths.realpath(source) else { throw unavailable }

        let dir = open(root, openFlags | O_NOFOLLOW_ANY | O_DIRECTORY)
        if dir >= 0 {
            defer { close(dir) }
            return try use(dir, root, true)
        }

        guard managed || (direct == root && leaf.hasSuffix(".md")) else {
            throw TackroomError.invalid(L("單檔 skill 必須是原位的 Markdown 檔案，或已由 Tackroom 登記。"))
        }
        guard SkillPrivacy.privatePrefix(in: source + "/" + direct) == nil else {
            throw withheld
        }
        let fd = open(direct, openFlags | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        return try use(fd, parent, false)
    }

    private static func fileSize(_ fd: Int32) throws -> Int {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw unavailable }
        guard info.st_nlink == 1 else { throw withheld }
        return Int(info.st_size)
    }

    private static func readFile(_ parts: [String], in dir: Int32, truncate: Bool,
                                 includeHash: Bool = false) throws -> ReadText {
        try withFile(parts, in: dir) { fd, size in
            try readText(fd, size: size, truncate: truncate, includeHash: includeHash)
        }
    }

    static func validateDirectory(at root: String, storeRoot: URL) throws {
        try withEntry(at: root, managed: true, storeRoot: storeRoot) { _, _, directory in
            guard directory else { throw unavailable }
        }
    }

    static func diffFiles(at root: String, storeRoot: URL? = nil) throws -> [String: Differ.ReviewFile] {
        try withEntry(at: root, managed: true, storeRoot: storeRoot) { fd, path, directory in
            guard directory else { throw unavailable }
            var files: [String: Differ.ReviewFile] = [:]
            try walk(in: fd, prunePrivate: false) { path, entry, _ in
                switch entry {
                case .withheld:
                    files[path] = .init(content: .withheld)
                case .link(let target):
                    files[path] = .init(content: .bytes(Differ.linkMark + Data(target.utf8)))
                case .file(let child, let info):
                    let handle = FileHandle(fileDescriptor: child, closeOnDealloc: false)
                    let limit = Differ.maxReviewBytes
                    let initial = try handle.read(upToCount: limit + 1) ?? Data()
                    let content: Differ.ReviewFile.Content = initial.count <= limit
                        ? .bytes(initial) : .digest(try digestFile(handle, leading: initial))
                    files[path] = .init(content: content, executable: info.st_mode & 0o100 != 0,
                                        runnable: info.st_mode & 0o111 != 0)
                }
            }
            // Reject a root replaced during enumeration, even though its open descriptor
            // could still return the original directory's contents.
            var opened = stat(), current = stat()
            guard fstat(fd, &opened) == 0, lstat(path, &current) == 0,
                  opened.st_dev == current.st_dev, opened.st_ino == current.st_ino else { throw unavailable }
            return files
        }
    }

    private static func withFile<T>(_ parts: [String], in dir: Int32, _ use: (Int32, Int) throws -> T) throws -> T {
        var parent = dir
        defer { if parent != dir { close(parent) } }
        for component in parts.dropLast() {
            let next = openat(parent, component, openFlags | O_NOFOLLOW | O_DIRECTORY)
            guard next >= 0 else { throw unavailable }
            if parent != dir { close(parent) }
            parent = next
        }
        let fd = openat(parent, parts.last!, openFlags | O_NOFOLLOW)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        return try use(fd, fileSize(fd))
    }

    private enum Entry {
        case withheld(fingerprint: String = "withheld")
        case link(String)
        case file(Int32, stat)
    }

    private static func inventory(in root: Int32, listFiles: Bool, headerHash: String?) throws -> ([File], String?) {
        guard listFiles || headerHash != nil else { return ([], nil) }
        var files: [File] = []
        var fingerprints: [String: String] = [:]
        try walk(in: root, fingerprintDependencies: headerHash != nil,
                 while: { headerHash != nil || files.count < 300 }) { path, entry, listed in
            var size: Int?
            switch entry {
            case .withheld(let fingerprint):
                if headerHash != nil { fingerprints[path] = fingerprint }
            case .link(let target):
                if headerHash != nil { fingerprints[path] = "link:" + target }
            case .file(let fd, let info):
                size = Int(info.st_size)
                if let headerHash {
                    let hash = path == "SKILL.md" ? headerHash : try digestFile(FileHandle(fileDescriptor: fd, closeOnDealloc: false))
                    fingerprints[path] = "\(info.st_mode & 0o111):" + hash
                }
            }
            if listed, listFiles, files.count < 300 {
                files.append(File(path: path, size: size, withheld: size == nil ? true : nil))
            }
        }
        let hash = headerHash.map { headerHash in
            var digest = SHA256()
            digest.update(data: Data(("skill-directory\0" + headerHash + "\0").utf8))
            for path in fingerprints.keys.sorted() {
                digest.update(data: Data((path + "\0" + fingerprints[path]! + "\0").utf8))
            }
            return "sha256:" + hex(digest.finalize())
        }
        return (files.sorted { $0.path < $1.path }, hash)
    }

    private static let runtimeDependencyNames: Set<String> = ["node_modules", ".venv"]

    private static func walk(in root: Int32, prunePrivate: Bool = true, fingerprintDependencies: Bool = false,
                             while keepGoing: () -> Bool = { true },
                             visit: (String, Entry, Bool) throws -> Void) throws {
        func descend(_ fd: Int32, prefix: String, listed: Bool) throws {
            let copy = openat(fd, ".", openFlags | O_NOFOLLOW | O_DIRECTORY)
            guard copy >= 0 else { throw unavailable }
            guard let directory = fdopendir(copy) else { close(copy); throw unavailable }
            defer { closedir(directory) }
            while keepGoing() {
                errno = 0
                guard let entry = readdir(directory) else {
                    if errno != 0 { throw unavailable }
                    break
                }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(validatingCString: $0)
                    }
                }
                guard let name, name != ".", name != ".." else { continue }
                let path = prefix + name
                var listEntry = listed
                if prunePrivate, SkillPrivacy.isPrivate(name) {
                    if listed { try visit(path, .withheld(), true) }
                    // Keep the public placeholder. Use the dependency tree only for the local fingerprint.
                    guard fingerprintDependencies, runtimeDependencyNames.contains(name.lowercased()) else { continue }
                    listEntry = false
                }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw unavailable }
                let kind = info.st_mode & S_IFMT
                if kind == S_IFLNK {
                    var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
                    let count = buffer.withUnsafeMutableBytes { readlinkat(fd, name, $0.baseAddress, $0.count) }
                    if count > 0, count < buffer.count, let target = String(bytes: buffer.prefix(count), encoding: .utf8) {
                        try visit(path, .link(target), listEntry)
                    } else {
                        try visit(path, .withheld(), listEntry)
                    }
                    continue
                }
                guard kind == S_IFDIR || kind == S_IFREG else { continue }
                let child = openat(fd, name, openFlags | O_NOFOLLOW | (kind == S_IFDIR ? O_DIRECTORY : 0))
                guard child >= 0 else {
                    guard listEntry else { throw unavailable }
                    try visit(path, .withheld(), true)
                    continue
                }
                defer { close(child) }
                guard fstat(child, &info) == 0, info.st_mode & S_IFMT == kind else { throw unavailable }
                if kind == S_IFDIR {
                    if !listEntry { try visit(path, .withheld(fingerprint: "directory:\(info.st_mode & 0o777)"), false) }
                    try descend(child, prefix: path + "/", listed: listEntry)
                } else if info.st_nlink == 1 {
                    try visit(path, .file(child, info), listEntry)
                } else if !listEntry {
                    // Package managers can hard-link dependencies. Track inode changes without reading linked bytes.
                    let changed = info.st_ctimespec
                    let fingerprint = "hardlink:\(info.st_dev):\(info.st_ino):\(changed.tv_sec):\(changed.tv_nsec)"
                    try visit(path, .withheld(fingerprint: fingerprint), false)
                } else {
                    try visit(path, .withheld(), true)
                }
            }
        }
        try descend(root, prefix: "", listed: true)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func digestFile(_ handle: FileHandle, leading: Data = Data()) throws -> String {
        var digest = SHA256()
        digest.update(data: leading)
        while let chunk = try handle.read(upToCount: byteLimit), !chunk.isEmpty { digest.update(data: chunk) }
        return hex(digest.finalize())
    }

    static func isText(_ data: Data) -> Bool {
        !data.contains { $0 < 32 && ![9, 10, 12, 13].contains($0) || $0 == 127 }
    }

    private struct ReadText {
        let text: String
        let truncated: Bool
        let hash: String?
    }

    private static func readText(_ fd: Int32, size: Int, truncate: Bool, includeHash: Bool = false,
                                 limit: Int = byteLimit) throws -> ReadText {
        if !truncate && size > limit { throw TackroomError.invalid(L("檔案超過 256 KB，無法讀取。")) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        let truncated = data.count > limit
        if truncated && !truncate { throw TackroomError.invalid(L("檔案超過 256 KB，無法讀取。")) }
        var end = min(data.count, limit)
        if truncated {
            // Leave a multibyte character out if the boundary split it.
            while end > limit - 4 && data[end] & 0xc0 == 0x80 { end -= 1 }
        }
        let prefix = data.prefix(end)
        guard isText(prefix), let text = String(data: prefix, encoding: .utf8) else {
            throw TackroomError.invalid(L("無法讀取二進位檔，只支援 UTF-8 文字。"))
        }
        let hash = includeHash ? "sha256:" + (try digestFile(handle, leading: data)) : nil
        return ReadText(text: text, truncated: truncated, hash: hash)
    }
}
