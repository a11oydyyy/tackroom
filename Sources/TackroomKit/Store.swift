import Darwin
import Foundation

// MARK: - Lockfile

/// One managed skill, as written in `tackroom.lock`.
public struct LockEntry: Sendable, Hashable, Codable {
    /// Where it came from: `adopted`, `local:<path>`, `github:<owner/repo>`, or
    /// `linked:<path>` for a skill that stays in your own folder.
    public var source: String
    /// Path of the skill inside the source repo (GitHub sources).
    public var path: String?
    public var ref: String?
    /// The upstream commit the installed files came from (the base for updates).
    public var commit: String?
    /// Hash of the files when Tackroom last wrote or accepted them. Differs
    /// from `upstreamHash` once the user keeps changes of their own.
    public var contentHash: String
    /// Hash of the upstream version at `commit`, as published. Updates are
    /// found by comparing the upstream with this, never with `contentHash`,
    /// so local edits are not mistaken for new versions. nil when unknown
    /// (older records, or skills taken over from another installer).
    public var upstreamHash: String?
    /// Agents that have it turned on (adapter ids).
    public var harnesses: [String]
    /// Per-agent forks. The value is the last recorded content hash, not a path.
    public var variants: [String: String]?
    /// 獨立版本最近一次分支或合併時的完整指紋。其餘適配版沿用上游合併策略。
    public internal(set) var independentBases: [String: String]?
    /// Only the approved tool and digest belong in Git. Instructions are private.
    public var readaptations: [String: String]?
    /// 各 agent 使用非預設名稱的入口；關閉後仍保留，供再次啟用。
    public var entryFolders: [String: [String]]?
    /// 從登記專案到實際寫入的 Git 根目錄，例如 ../..。舊紀錄一律對應原專案。
    public var projectGitRoot: String?
    /// Scope switches for a skill held in the global store, independent of project installs.
    public var projectDeployments: [ProjectDeployment]?
    /// Filesystem identities and the installed agent paths relative to the recorded base.
    var projectIdentity: String?
    var projectGitIdentity: String?
    var projectGitDirectory: String?
    var projectCopyPaths: [String: String]?
    var projectSnapshotFingerprint: String?
    public var managedInPlace: Bool { source == "project:in-place" }
    /// The name declared upstream when this copy uses a pack-qualified local name.
    public var upstreamName: String?
    /// Unmodified plugin manifest hash, before applying a local namespace.
    var pluginSourceHash: String?
    public var pack: SkillPackSettings?
    public var removedUpstreamAt: Date?
    /// Full-content snapshot at retirement, covering modes, ignored files and large files.
    var retirementFingerprints: [String: String]?
    public var pinned: Bool
    /// Upstream versions the user chose to skip: content hashes (older
    /// records may hold commits).
    public var skipped: [String] = []
    public var tags: [String]
    public var installationID: String?
    public var installedAt: String

    public init(source: String, path: String? = nil, ref: String? = nil, commit: String? = nil,
                contentHash: String, upstreamHash: String? = nil, harnesses: [String], pinned: Bool = false, tags: [String] = [],
                installedAt: String = ISO8601DateFormatter().string(from: Date())) {
        self.source = source
        self.path = path
        self.ref = ref
        self.commit = commit
        self.contentHash = contentHash
        self.upstreamHash = upstreamHash
        self.harnesses = harnesses
        self.pinned = pinned
        self.tags = tags
        self.installedAt = installedAt
    }

    /// A git address Tackroom can check for new versions, if any.
    public var remoteURL: String? {
        if source.hasPrefix("github:") { return "https://github.com/\(source.dropFirst(7)).git" }
        if source.hasPrefix("git:") { return String(source.dropFirst(4)) }
        return nil
    }

    /// The skill's files differ from the upstream version they came from
    /// (the user kept edits of their own). nil when that version is unknown.
    public var hasLocalEdits: Bool? { upstreamHash.map { $0 != contentHash } }

    /// The skill's files live outside the store (your own folder); Tackroom only links to them.
    public var linkedPath: String? {
        source.hasPrefix("linked:") ? String(source.dropFirst("linked:".count)) : nil
    }
}

public struct Lockfile: Sendable, Hashable, Codable {
    public var skills: [String: LockEntry] = [:]

    public init(skills: [String: LockEntry] = [:]) { self.skills = skills }

    public static func parse(_ text: String) -> Lockfile {
        var lock = Lockfile()
        for table in MiniTOML.parse(text) where table.name.hasPrefix("skills.") && !table.isArrayItem {
            let name = String(table.name.dropFirst("skills.".count))
            let v = table.values
            guard let source = v["source"]?.string else { continue }
            lock.skills[name] = LockEntry(
                source: source, path: v["path"]?.string, ref: v["ref"]?.string, commit: v["commit"]?.string,
                contentHash: v["content_hash"]?.string ?? "", upstreamHash: v["upstream_hash"]?.string,
                harnesses: v["harnesses"]?.strings ?? [],
                pinned: v["pinned"]?.bool ?? false, tags: v["tags"]?.strings ?? [],
                installedAt: v["installed_at"]?.string ?? "")
            lock.skills[name]?.upstreamName = v["upstream_name"]?.string
            lock.skills[name]?.pluginSourceHash = v["plugin_source_hash"]?.string
            lock.skills[name]?.installationID = v["installation_id"]?.string
            lock.skills[name]?.independentBases = v["independent_bases"]?.table?.compactMapValues(\.string)
            lock.skills[name]?.variants = v["variants"]?.table?.compactMapValues(\.string)
            lock.skills[name]?.readaptations = v["readaptations"]?.table?.compactMapValues(\.string)
            lock.skills[name]?.projectGitRoot = v["project_git_root"]?.string
            if let records = v["project_deployments"]?.strings {
                lock.skills[name]?.projectDeployments = records.compactMap(ProjectDeployment.init(record:))
            }
            lock.skills[name]?.projectIdentity = v["project_identity"]?.string
            lock.skills[name]?.projectGitIdentity = v["project_git_identity"]?.string
            lock.skills[name]?.projectGitDirectory = v["project_git_directory"]?.string
            lock.skills[name]?.projectSnapshotFingerprint = v["project_snapshot"]?.string
            lock.skills[name]?.projectCopyPaths = v["project_copy_paths"]?.table?.compactMapValues(\.string)
            lock.skills[name]?.entryFolders = v["entry_folders"]?.table?.compactMapValues(\.strings)
            if let id = v["pack_id"]?.string {
                lock.skills[name]?.pack = SkillPackSettings(id: id, alias: v["pack_alias"]?.string,
                    policy: v["pack_policy"]?.string.flatMap(PackPolicy.init(rawValue:)) ?? .manual,
                    sourceFolder: v["pack_folder"]?.string)
                lock.skills[name]?.pack?.skippedMembers = v["pack_skipped"]?.table?.compactMapValues(\.string)
            }
            if let removed = v["removed_upstream_at"]?.string.flatMap(TimeInterval.init), removed.isFinite {
                lock.skills[name]?.removedUpstreamAt = Date(timeIntervalSince1970: removed)
                lock.skills[name]?.retirementFingerprints = v["retirement_fingerprints"]?.table?.compactMapValues(\.string)
            }
            lock.skills[name]?.skipped = v["skipped"]?.strings ?? []
        }
        return lock
    }

    /// Readable TOML, skills sorted by name.
    public func serialized() -> String {
        func q(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t")
                .replacingOccurrences(of: "\r", with: "\\r") + "\""
        }
        func list(_ a: [String]) -> String { "[" + a.map(q).joined(separator: ", ") + "]" }
        var out = "# Tackroom lockfile: the skills Tackroom manages.\n# Edited by Tackroom; safe to read.\nversion = 1\n"
        for name in skills.keys.sorted() {
            let e = skills[name]!
            out += "\n[skills.\(q(name))]\n"
            out += "source = \(q(e.source))\n"
            if let path = e.path { out += "path = \(q(path))\n" }
            if let ref = e.ref { out += "ref = \(q(ref))\n" }
            if let commit = e.commit { out += "commit = \(q(commit))\n" }
            out += "content_hash = \(q(e.contentHash))\n"
            if let up = e.upstreamHash { out += "upstream_hash = \(q(up))\n" }
            out += "harnesses = \(list(e.harnesses))\n"
            if let variants = e.variants {
                let pairs = variants.sorted { $0.key < $1.key }.map { q($0.key) + " = " + q($0.value) }
                out += "variants = { " + pairs.joined(separator: ", ") + " }\n"
            }
            if let bases = e.independentBases {
                let pairs = bases.sorted { $0.key < $1.key }.map { q($0.key) + " = " + q($0.value) }
                out += "independent_bases = { " + pairs.joined(separator: ", ") + " }\n"
            }
            if let rules = e.readaptations {
                let pairs = rules.sorted { $0.key < $1.key }.map { q($0.key) + " = " + q($0.value) }
                out += "readaptations = { " + pairs.joined(separator: ", ") + " }\n"
            }
            if let root = e.projectGitRoot { out += "project_git_root = \(q(root))\n" }
            if let deployments = e.projectDeployments, !deployments.isEmpty {
                out += "project_deployments = \(list(deployments.map(\.record)))\n"
            }
            if let identity = e.projectIdentity { out += "project_identity = \(q(identity))\n" }
            if let identity = e.projectGitIdentity { out += "project_git_identity = \(q(identity))\n" }
            if let directory = e.projectGitDirectory { out += "project_git_directory = \(q(directory))\n" }
            if let hash = e.projectSnapshotFingerprint { out += "project_snapshot = \(q(hash))\n" }
            if let paths = e.projectCopyPaths {
                let pairs = paths.sorted { $0.key < $1.key }.map { q($0.key) + " = " + q($0.value) }
                out += "project_copy_paths = { " + pairs.joined(separator: ", ") + " }\n"
            }
            if let folders = e.entryFolders, !folders.isEmpty {
                let pairs = folders.keys.sorted().map { q($0) + " = " + list(folders[$0]!) }
                out += "entry_folders = { " + pairs.joined(separator: ", ") + " }\n"
            }
            out += "pinned = \(e.pinned)\n"
            if let upstream = e.upstreamName { out += "upstream_name = \(q(upstream))\n" }
            if let hash = e.pluginSourceHash { out += "plugin_source_hash = \(q(hash))\n" }
            if let pack = e.pack {
                out += "pack_id = \(q(pack.id))\npack_policy = \(q(pack.policy.rawValue))\n"
                if let alias = pack.alias { out += "pack_alias = \(q(alias))\n" }
                if let folder = pack.sourceFolder { out += "pack_folder = \(q(folder))\n" }
                if let skipped = pack.skippedMembers {
                    let pairs = skipped.sorted { $0.key < $1.key }.map { q($0.key) + " = " + q($0.value) }
                    out += "pack_skipped = { " + pairs.joined(separator: ", ") + " }\n"
                }
            }
            if let removed = e.removedUpstreamAt {
                out += "removed_upstream_at = \(q(String(removed.timeIntervalSince1970)))\n"
                if let fingerprints = e.retirementFingerprints {
                    let pairs = fingerprints.sorted { $0.key < $1.key }.map { q($0.key) + " = " + q($0.value) }
                    out += "retirement_fingerprints = { " + pairs.joined(separator: ", ") + " }\n"
                }
            }
            if !e.skipped.isEmpty { out += "skipped = \(list(e.skipped))\n" }
            if !e.tags.isEmpty { out += "tags = \(list(e.tags))\n" }
            if let id = e.installationID { out += "installation_id = \(q(id))\n" }
            out += "installed_at = \(q(e.installedAt))\n"
        }
        return out
    }
}

// MARK: - Git

/// Runs the system `git`. (The plan calls for libgit2 so other people need no
/// git; while Tackroom is personal, the command-line tool does the same job.)
public struct Git: Sendable {
    public var directory: URL
    var offline = false
    var processTimeout: Duration?

    public init(directory: URL) { self.directory = directory }

    init(directory: URL, offline: Bool, processTimeout: Duration? = nil) {
        self.directory = directory
        self.offline = offline
        self.processTimeout = processTimeout
    }

    public static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: "/usr/bin/git") }

    @discardableResult
    public func run(_ args: [String], allowFailure: Bool = false, env extra: [String: String] = [:],
                    input: String? = nil) throws -> String {
        try runStatus(args, allowFailure: allowFailure, env: extra, input: input).output
    }

    /// Like `run`, but also returns the exit status (for commands such as
    /// `merge-file` whose status carries meaning).
    public func runStatus(_ args: [String], allowFailure: Bool = false, env extra: [String: String] = [:],
                          input: String? = nil) throws -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // Never run hooks or helpers a downloaded repo might bring, and never
        // download large-file payloads.
        process.arguments = ["-C", directory.path, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
                             "-c", "protocol.ext.allow=never"] + args
        var env = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                    "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_CEILING_DIRECTORIES",
                    "GIT_QUARANTINE_PATH", "GIT_SHALLOW_FILE", "GIT_GRAFT_FILE", "GIT_REPLACE_REF_BASE",
                    "GIT_PREFIX", "GIT_IMPLICIT_WORK_TREE"] {
            env.removeValue(forKey: key)
        }
        // Callers can supply a fresh temporary index for export or hashing.
        env["GIT_LFS_SKIP_SMUDGE"] = "1"
        for (k, v) in extra { env[k] = v }
        if processTimeout != nil && !offline {
            env["GIT_HTTP_LOW_SPEED_LIMIT"] = "1000"
            env["GIT_HTTP_LOW_SPEED_TIME"] = "60"
        }
        if offline {
            // A partial clone can fetch missing objects even during a read.
            env["GIT_NO_LAZY_FETCH"] = "1"
            env["GIT_ALLOW_PROTOCOL"] = ""
        }
        env["GIT_AUTHOR_NAME"] = "Tackroom"
        env["GIT_AUTHOR_EMAIL"] = "tackroom@localhost"
        env["GIT_COMMITTER_NAME"] = "Tackroom"
        env["GIT_COMMITTER_EMAIL"] = "tackroom@localhost"
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let inPipe = input.map { _ in Pipe() }
        if let inPipe { process.standardInput = inPipe } else { process.standardInput = FileHandle.nullDevice }
        try process.run()
        let deadline = processTimeout.map { ContinuousClock.now + $0 }
        let outFD = out.fileHandleForReading.fileDescriptor
        let errFD = err.fileHandleForReading.fileDescriptor
        func setNonBlocking(_ fd: Int32) {
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        }
        setNonBlocking(outFD)
        setNonBlocking(errFD)

        let inData = input.map { Data($0.utf8) } ?? Data()
        var inOffset = 0
        var inOpen = false
        var inFD: Int32 = -1
        if let inPipe {
            inFD = inPipe.fileHandleForWriting.fileDescriptor
            _ = fcntl(inFD, F_SETNOSIGPIPE, 1)
            if inData.isEmpty {
                try? inPipe.fileHandleForWriting.close()
            } else {
                setNonBlocking(inFD)
                inOpen = true
            }
        }

        var outData = Data()
        var errData = Data()
        var outOpen = true
        var errOpen = true
        var buffer = [UInt8](repeating: 0, count: 8192)

        func drain(_ fd: Int32, into target: inout Data) -> Bool {
            while true {
                let n = buffer.withUnsafeMutableBytes { ptr in
                    Darwin.read(fd, ptr.baseAddress, ptr.count)
                }
                if n > 0 {
                    target.append(contentsOf: buffer[..<n])
                } else if n == 0 {
                    return false
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return true
                } else {
                    return false
                }
            }
        }

        var timedOut = false
        while outOpen || errOpen || inOpen || (deadline != nil && process.isRunning) {
            if let deadline, ContinuousClock.now >= deadline {
                timedOut = true
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                break
            }
            var fds: [pollfd] = []
            if outOpen { fds.append(pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)) }
            if errOpen { fds.append(pollfd(fd: errFD, events: Int16(POLLIN), revents: 0)) }
            if inOpen { fds.append(pollfd(fd: inFD, events: Int16(POLLOUT), revents: 0)) }
            let ready = fds.withUnsafeMutableBufferPointer { buf in
                Darwin.poll(buf.baseAddress, nfds_t(buf.count), deadline == nil ? -1 : (buf.isEmpty ? 10 : 100))
            }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            for pfd in fds where pfd.revents != 0 {
                let revents = Int32(pfd.revents)
                if pfd.fd == inFD && inOpen {
                    if revents & (POLLOUT | POLLERR | POLLHUP | POLLNVAL) != 0 {
                        while inOffset < inData.count {
                            let written = inData.withUnsafeBytes { raw -> Int in
                                guard let base = raw.baseAddress else { return 0 }
                                return Darwin.write(inFD, base.advanced(by: inOffset), inData.count - inOffset)
                            }
                            if written > 0 {
                                inOffset += written
                            } else if written < 0 && errno == EINTR {
                                continue
                            } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                                break
                            } else {
                                inOffset = inData.count
                                break
                            }
                        }
                        if inOffset >= inData.count {
                            try? inPipe?.fileHandleForWriting.close()
                            inOpen = false
                        }
                    }
                } else if pfd.fd == outFD && outOpen {
                    if revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
                        outOpen = drain(outFD, into: &outData)
                    }
                } else if pfd.fd == errFD && errOpen {
                    if revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
                        errOpen = drain(errFD, into: &errData)
                    }
                }
            }
        }

        try? out.fileHandleForReading.close()
        try? err.fileHandleForReading.close()
        if inOpen { try? inPipe?.fileHandleForWriting.close() }
        process.waitUntilExit()
        if timedOut { throw TackroomError.git(args.first ?? "", L("Git 作業逾時，請稍後再試。")) }
        if process.terminationStatus != 0 && !allowFailure {
            throw TackroomError.git(args.first ?? "", String(decoding: errData, as: UTF8.self))
        }
        return (String(decoding: outData, as: UTF8.self), process.terminationStatus)
    }

    /// Copies one tree (`<commit>:<path>`) into an empty folder without
    /// touching the repo's own index or working files.
    public func export(tree: String, to folder: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let index = fm.temporaryDirectory.appendingPathComponent("tackroom-index-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: index) }
        let env = ["GIT_INDEX_FILE": index.path]
        try run(["read-tree", tree], env: env)
        try run(["--work-tree=" + folder.path, "checkout-index", "-a", "-f"], env: env)
    }

    /// The git tree id a folder would have if committed (ignoring the same
    /// leftovers Tackroom ignores), to match it against upstream history.
    /// Writes only blob objects into this repo.
    public func treeID(of folder: String) throws -> String {
        let fm = FileManager.default
        let index = fm.temporaryDirectory.appendingPathComponent("tackroom-index-\(UUID().uuidString)")
        let excludes = fm.temporaryDirectory.appendingPathComponent("tackroom-excludes-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: index); try? fm.removeItem(at: excludes) }
        try Scanner.gitExcludePatterns.joined(separator: "\n").write(to: excludes, atomically: true, encoding: .utf8)
        let env = ["GIT_INDEX_FILE": index.path]
        let work = Paths.realpath(folder) ?? folder
        try run(["-c", "core.excludesFile=" + excludes.path, "--work-tree=" + work, "add", "-A", "."], env: env)
        return try run(["write-tree"], env: env).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum TackroomError: Error, LocalizedError, Sendable {
    case git(String, String)
    case conflict(String)
    case notFound(String)
    case readOnly(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .git(let cmd, let msg): return L("git \(cmd) 失敗：\(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        case .conflict(let s), .notFound(let s), .readOnly(let s), .invalid(let s): return s
        }
    }
}

// MARK: - Store

/// `~/.tackroom/store`: a git repo holding managed skills and the lockfile.
public struct Store: Sendable {
    public var root: URL

    public init(root: URL = Store.defaultURL) { self.root = root }

    public static var defaultURL: URL { Paths.home.appendingPathComponent(".tackroom/store", isDirectory: true) }

    public var lockURL: URL { root.appendingPathComponent("tackroom.lock") }
    public var skillsDir: URL { root.appendingPathComponent("skills", isDirectory: true) }
    /// Tackroom's own working files (not committed).
    public var stateDir: URL { root.appendingPathComponent(".tackroom", isDirectory: true) }
    public var git: Git { Git(directory: root) }

    public func skillDir(_ name: String) -> URL { skillsDir.appendingPathComponent(SkillName.folder(name), isDirectory: true) }

    public var exists: Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) }

    /// Creates the store on first write.
    public func ensureExists() throws {
        let fm = FileManager.default
        guard !exists else { return }
        try fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try "/.tackroom/\n.DS_Store\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try """
        # Tackroom store

        Skills managed by Tackroom. Each folder under `skills/` is one skill;
        `tackroom.lock` lists them and which agents use them. Every change is
        one git commit, so `git log` is the full history.

        """.write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try Lockfile().serialized().write(to: lockURL, atomically: true, encoding: .utf8)
        try git.run(["init", "-q", "-b", "main"])
        try git.run(["add", "-A"])
        try git.run(["commit", "-q", "-m", "[gui] 建立 Tackroom 保管區"])
    }

    public func readLock() -> Lockfile {
        guard let text = try? String(contentsOf: lockURL, encoding: .utf8) else { return Lockfile() }
        return Lockfile.parse(text)
    }

    public func writeLock(_ lock: Lockfile) throws {
        try lock.serialized().write(to: lockURL, atomically: true, encoding: .utf8)
    }

    /// Bookkeeping for one registered project: `projects/<name>-<id>/`.
    public func projectDir(_ project: Project) -> URL {
        let suffix = "-" + project.id.uuidString.prefix(8).lowercased()
        let parent = root.appendingPathComponent("projects", isDirectory: true)
        // The folder keeps the name the project had when it was first used, so
        // a renamed or moved project still finds its records by its id.
        if let existing = ((try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [])
            .sorted().first(where: { $0.hasSuffix(suffix) }) {
            return parent.appendingPathComponent(existing, isDirectory: true)
        }
        let safe = project.name.replacingOccurrences(of: "/", with: "-")
        return parent.appendingPathComponent(safe + suffix, isDirectory: true)
    }

    public func projectLockURL(_ project: Project) -> URL { projectDir(project).appendingPathComponent("tackroom.lock") }

    func relativePath(of path: String) -> String? {
        let prefix = (Paths.realpath(root.path) ?? root.path) + "/"
        let full = Paths.realpath((path as NSString).deletingLastPathComponent).map {
            ($0 as NSString).appendingPathComponent((path as NSString).lastPathComponent)
        } ?? path
        guard full.hasPrefix(prefix), !full.hasPrefix(prefix + ".tackroom/") else { return nil }
        return String(full.dropFirst(prefix.count))
    }

    /// The approved version of a skill installed into a project.
    public func projectSnapshot(_ project: Project, _ name: String) -> URL {
        projectDir(project).appendingPathComponent("skills/\(SkillName.folder(name))", isDirectory: true)
    }

    /// Where one removal keeps the project copies exactly as they were, so
    /// undoing it brings back what was there (edits included), not the version
    /// first installed. Each removal has its own folder.
    public func projectRemovedCopies(_ project: Project, _ name: String) -> URL {
        projectDir(project).appendingPathComponent("removed/\(SkillName.folder(name))", isDirectory: true)
    }

    public static func removedCopyKey(_ relativePath: String) -> String {
        relativePath.replacingOccurrences(of: "/", with: "__")
    }

    public func readProjectLock(_ project: Project) -> Lockfile {
        guard let text = try? String(contentsOf: projectLockURL(project), encoding: .utf8) else { return Lockfile() }
        return Lockfile.parse(text)
    }

    public func storedCopy(of name: String, entry: LockEntry) -> SkillCopy? {
        let path = location(of: name, entry: entry)
        let flat = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        return Scanner.readEntry(path, name: flat ? name + ".md" : name, acceptFlatMarkdown: flat)
    }

    /// Where a managed skill's files are.
    public func location(of name: String, entry: LockEntry) -> String {
        entry.linkedPath ?? skillDir(name).path
    }
}

public extension Store {
    /// Managed skills whose files no longer match the lockfile. Skills kept
    /// in your own folder are left out: their files are yours to edit, and
    /// Tackroom holds no copy to put back.
    func driftedNames(_ lock: Lockfile) -> Set<String> {
        var result: Set<String> = []
        // Earlier receipts used a size-only digest for large files. Git also records
        // their bytes and executable bits. Read all tracked changes in one pass.
        let changed = try? git.run(["-c", "core.fileMode=true", "diff", "--no-ext-diff", "--no-textconv",
                                    "--no-renames", "--name-only", "-z", "HEAD", "--", "skills"])
        let changedFolders = Set((changed ?? "").split(separator: "\0").compactMap { path -> String? in
            let parts = path.split(separator: "/")
            guard parts.count >= 2, parts.first == "skills",
                  !parts.dropFirst(2).contains(where: { Scanner.isIgnored(String($0)) }) else { return nil }
            return String(parts[1])
        })
        for (name, entry) in lock.skills where entry.linkedPath == nil {
            let location = self.location(of: name, entry: entry)
            guard FileManager.default.fileExists(atPath: location) else { result.insert(name); continue }
            if changedFolders.contains(SkillName.folder(name)) || Scanner.hashFolder(location).0 != entry.contentHash {
                result.insert(name)
            }
        }
        return result
    }
}

public extension Store {
    /// The version last recorded for a skill in the store (its last commit),
    /// copied into a scratch folder so it can be compared with the files now.
    func recordedCopy(of name: String) -> URL? {
        guard exists else { return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tackroom-recorded-\(name)-\(UUID().uuidString.prefix(6))")
        do { try git.export(tree: "HEAD:skills/\(name)", to: out); return out } catch { return nil }
    }
}

/// Changes Tackroom noticed but did not make (source unknown). Kept beside the
/// store, outside its history.
public struct ExternalLog: Sendable {
    public struct Entry: Codable, Sendable, Hashable {
        public var name: String
        public var date: Date
    }

    public var url: URL

    public init(store: Store = Store()) { url = store.stateDir.appendingPathComponent("external.json") }

    public func load() -> [Entry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? decoder.decode([Entry].self, from: data)) ?? []
    }

    /// Records names that just started to differ; returns the full log.
    @discardableResult
    public func record(newlyDrifted names: [String]) -> [Entry] {
        var entries = load()
        guard !names.isEmpty else { return entries }
        entries += names.map { Entry(name: $0, date: Date()) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(entries.suffix(500)).write(to: url, options: .atomic)
        return entries
    }
}
