import Foundation
import Darwin
import CryptoKit

// MARK: - Finding updates

/// How the installed files relate to the upstream version they came from.
public enum LocalChange: Sendable, Hashable {
    /// Same as that version: an update can simply replace them.
    case none
    /// Edited since then (by you or an agent).
    case edited(whitespaceOnly: Bool)
    /// The version they came from is unknown, so nobody can tell which side changed.
    case unknown
}

/// A newer upstream version of a managed skill, waiting for review.
public struct UpdateCandidate: Sendable, Hashable, Identifiable {
    public var id: String { (project.map { $0.id.uuidString + ":" } ?? "") + name + "@" + newHash }
    public var key: UpdateScopeKey { UpdateScopeKey(name: name, project: project) }
    public let project: Project?
    let projectReview: ProjectUpdateReview?
    let projectRecoveryID: UUID?
    public var isRepairingProjectUpdate: Bool { projectRecoveryID != nil }

    /// A single local version can be merged when all edited copies agree.
    public var refusesProjectRename: Bool { project != nil && renamedTo != nil }
    public var canMergeLocalEdits: Bool { projectReview?.canMerge ?? true }

    public func withProjectAccess<T>(_ work: () throws -> T) throws -> T {
        guard let project, let projectReview else { return try work() }
        return try project.withResolvedAccess { current in
            guard projectReview.binding.matches(current.path) else { throw FoundSkill.changed }
            return try work()
        }
    }
    public let versionKey: String
    public var name: String
    /// The upstream commit the installed files came from, when known.
    public var fromCommit: String?
    public var toCommit: String
    /// The new version's folder (inside the cache).
    public var newPath: String
    /// The installed version's folder (inside the store).
    public var oldPath: String
    /// Hash of exactly the version the user reviews; applying checks it again.
    public let newHash: String
    /// The upstream version the installed files came from, unpacked, when it
    /// could be found. Comparing it with the new version shows only what the
    /// author changed; comparing it with the installed files shows your edits.
    public var basePath: String?
    public var baseHash: String?
    public let baseFingerprint: String?
    /// Hash of the installed files when checked; applying checks it again so
    /// edits made after the review are never lost.
    public var localHash: String
    public let reviewedLocal: String
    /// The historical digest format used in lockfile receipts.
    public let upstreamReceiptHash: String
    public var local: LocalChange
    /// The new version renames the skill (`name:` in SKILL.md).
    public var renamedTo: String?

    init(name: String, fromCommit: String?, toCommit: String, newPath: String, oldPath: String, newHash: String,
         upstreamReceiptHash: String, basePath: String? = nil, baseHash: String? = nil, baseFingerprint: String? = nil, localHash: String,
         reviewedLocal: String, local: LocalChange, renamedTo: String? = nil,
         project: Project? = nil, projectReview: ProjectUpdateReview? = nil, projectRecoveryID: UUID? = nil, versionKey: String? = nil) {
        self.project = project
        self.projectReview = projectReview
        self.projectRecoveryID = projectRecoveryID
        self.name = name
        self.fromCommit = fromCommit
        self.toCommit = toCommit
        self.newPath = newPath
        self.oldPath = oldPath
        self.newHash = newHash
        self.versionKey = versionKey ?? Scanner.hashFolder(newPath, forUpdate: true).0
        self.basePath = basePath
        self.baseHash = baseHash
        self.baseFingerprint = baseFingerprint
        self.localHash = localHash
        self.reviewedLocal = reviewedLocal
        self.upstreamReceiptHash = upstreamReceiptHash
        self.local = local
        self.renamedTo = renamedTo
    }

    /// What the author changed: base → new when the base is known, else
    /// installed → new.
    public var authorChangesFrom: String { basePath ?? oldPath }
    public var hasLocalEdits: Bool { if case .edited = local { return true } else { return false } }

    public func hasCurrentExplanationBaseline() -> Bool {
        guard let expected = basePath == nil ? reviewedLocal : baseFingerprint else { return false }
        var info = stat()
        return lstat(authorChangesFrom, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && (try? Scanner.removalFingerprint(at: authorChangesFrom)) == expected
    }

    public func isSkipped(by entry: LockEntry) -> Bool {
        Self.isSkipped(entry, fullHash: newHash, versionKey: versionKey, commit: toCommit)
    }

    fileprivate static func isSkipped(_ entry: LockEntry, fullHash: String, versionKey: String, commit: String) -> Bool {
        entry.skipped.contains(fullHash) || entry.skipped.contains(versionKey) || entry.skipped.contains(commit)
    }

    public var authorRisks: [RiskFinding] {
        (try? withProjectAccess {
            Differ.compare(old: authorChangesFrom, new: newPath).flatMap(\.risks).sorted { $0.severity > $1.severity }
        }) ?? []
    }
}

/// What one check found for one skill that has an upstream.
public enum UpstreamStatus: Sendable, Hashable {
    /// Upstream has nothing newer than the version installed.
    case current
    /// A newer version is waiting (see the update list).
    case update
    /// Newer upstream, skipped by the user.
    case skipped
    case failed(String)
}

public struct UpdateScopeKey: Hashable, Sendable {
    /// Nil for a project that could not be opened.
    public let name: String?
    public let project: Project?

    public init(name: String?, project: Project? = nil) {
        self.name = name
        self.project = project
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.project?.id == rhs.project?.id
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(project?.id)
    }

    public var label: String {
        guard let project else { return name ?? "" }
        return name.map { L("\($0)（專案 \(project.name)）") } ?? project.name
    }
}

public struct UpdateCheckResult: Sendable {
    public var updates: [UpdateCandidate] = []
    public var scopedStatus: [UpdateScopeKey: UpstreamStatus] = [:]
    public var scopedFailures: [UpdateScopeKey: String] {
        scopedStatus.compactMapValues { if case .failed(let why) = $0 { why } else { nil } }
    }
    public var status: [String: UpstreamStatus] {
        Dictionary(uniqueKeysWithValues: scopedStatus.compactMap { key, value in
            guard key.project == nil, let name = key.name else { return nil }
            return (name, value)
        })
    }
    public var failures: [String: String] {
        status.compactMapValues { if case .failed(let why) = $0 { why } else { nil } }
    }
    var confirmedMissing: Set<String> = []
    public internal(set) var packChecks: [PackCheck] = []

    public func verificationFailure(for name: String) -> String? {
        guard !confirmedMissing.contains(name) else { return nil }
        return scopedFailures[UpdateScopeKey(name: name)]
    }

    public func candidate(named name: String, version: String) -> UpdateCandidate? {
        updates.first { $0.project == nil && $0.name == name && $0.newHash == version }
    }
    /// Skills whose upstream base was worked out during the check (older
    /// records): name → (commit, hash). Stored the next time the skill is written.
    public var foundBases: [String: (commit: String, hash: String)] = [:]
}

public struct UpdateChecker: Sendable {
    public var store: Store
    public var cacheRoot: URL
    public var projectList: ProjectList
    public var adapters: [HarnessAdapter]
    var offlineLockWait: Duration = .seconds(10)
    /// Where renamed pack members wait for review. Tests keep them in their own folder.
    var memberParent = FileManager.default.temporaryDirectory
    /// Where skills.sh records what it installed (its folder hashes help find
    /// the upstream version of a skill taken over from it).
    public var skillsShLock: URL

    public init(store: Store = Store(),
                cacheRoot: URL = Paths.home.appendingPathComponent("Library/Caches/Tackroom/sources", isDirectory: true),
                skillsShLock: URL = Paths.home.appendingPathComponent(".agents/.skill-lock.json"),
                projectList: ProjectList = ProjectList(), adapters: [HarnessAdapter] = AdapterConfig.load()) {
        self.store = store
        self.cacheRoot = cacheRoot
        self.skillsShLock = skillsShLock
        self.projectList = projectList
        self.adapters = adapters
    }

    public init(store: Store, home: URL, adapters: [HarnessAdapter]? = nil) {
        self.init(store: store, cacheRoot: home.appendingPathComponent("Library/Caches/Tackroom/sources"),
                  skillsShLock: home.appendingPathComponent(".agents/.skill-lock.json"),
                  projectList: ProjectList(url: home.appendingPathComponent("Library/Application Support/Tackroom/projects.json")),
                  adapters: adapters ?? AdapterConfig.load(from: home.appendingPathComponent(".tackroom/adapters.toml")))
    }

    func cacheDir(for remote: String, ref: String?) -> URL {
        let key = remote.replacingOccurrences(of: "https://", with: "") + (ref.map { "@" + $0 } ?? "")
        let safe = String(key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" }.prefix(120))
        // The readable part alone can collide (a/b-c and a_b/c, or an address
        // ending in @x and a branch x); the digest keeps the two fields apart.
        let fields = Data(remote.utf8) + Data([0]) + (ref.map { Data([1]) + Data($0.utf8) } ?? Data([2]))
        let digest = SHA256.hash(data: fields).prefix(6).map { String(format: "%02x", $0) }.joined()
        // Its own folder, so a new name can never meet an older-style one.
        return cacheRoot.appendingPathComponent("v2/" + safe + "-" + digest, isDirectory: true)
    }

    /// The preview is a separate tree so later checks can refresh the
    /// upstream checkout without changing the reviewed installation files.
    func downloadForInstall(_ remote: String, ref: String? = nil) throws -> (folder: URL, commit: String) {
        let dir = cacheDir(for: remote, ref: ref)
        return try withSourceLock(dir, wait: .blocking) {
            adoptLegacyCache(for: remote, ref: ref, into: dir)
            let commit = try refresh(remote, into: dir, ref: ref)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tackroom-source-" + UUID().uuidString)
            do {
                let git = Git(directory: dir, offline: false, processTimeout: .seconds(300))
                try exportCachedTree(commit, with: git, to: folder)
                return (folder, commit)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
    }

    /// Where versions before the digest kept this source's download.
    func legacyCacheDir(for remote: String, ref: String?) -> URL {
        let key = remote.replacingOccurrences(of: "https://", with: "") + (ref.map { "@" + $0 } ?? "")
        return cacheRoot.appendingPathComponent(String(key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" }),
                                                isDirectory: true)
    }

    /// The cache root may itself be reached through an alias. Cache entries
    /// and Git directories below it must resolve to their own locations.
    private func isCacheDirectory(_ dir: URL) -> Bool {
        let root = cacheRoot.standardizedFileURL.path
        let path = dir.standardizedFileURL.path
        guard path.hasPrefix(root + "/"), let realRoot = Paths.realpath(root),
              Paths.realpath(path) == realRoot + path.dropFirst(root.count) else { return false }
        return (try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map {
            $0.isDirectory == true && $0.isSymbolicLink == false
        } == true
    }

    private func resolvesToCacheRepo(_ git: Git) -> Bool {
        let dir = git.directory
        let gitDir = dir.appendingPathComponent(".git")
        let common = gitDir.appendingPathComponent("commondir")
        guard isCacheDirectory(dir), isCacheDirectory(gitDir),
              (try? FileManager.default.attributesOfItem(atPath: common.path)) == nil,
              let expected = Paths.realpath(gitDir.path),
              let report = try? git.run(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"]) else { return false }
        let paths = report.split(separator: "\n")
        return paths.count == 2 && paths.allSatisfy { Paths.realpath(String($0)) == expected }
    }

    private func hasCacheOrigin(_ remote: String, at dir: URL) -> Bool {
        let git = Git(directory: dir, offline: true, processTimeout: .seconds(30))
        guard resolvesToCacheRepo(git) else { return false }
        return (try? git.run(["config", "--local", "--get", "remote.origin.url"])) == remote + "\n"
    }

    private func cacheMatches(_ remote: String, at dir: URL) -> Bool {
        guard hasCacheOrigin(remote, at: dir) else { return false }
        let git = Git(directory: dir, offline: true, processTimeout: .seconds(30))
        return (try? git.run(["remote", "get-url", "origin"])) == remote + "\n"
    }

    /// Moves an older-style download into `dir` when it really is this source
    /// (same address and branch), so updating Tackroom doesn't need a new
    /// download before updates can be reviewed offline. Call under the source lock.
    func adoptLegacyCache(for remote: String, ref: String?, into dir: URL) {
        let fm = FileManager.default
        let legacy = legacyCacheDir(for: remote, ref: ref)
        guard !fm.fileExists(atPath: dir.appendingPathComponent(".git").path),
              cacheMatches(remote, at: legacy) else { return }
        let git = Git(directory: legacy, offline: true, processTimeout: .seconds(30))
        if let ref {
            guard let branch = try? git.run(["rev-parse", "--abbrev-ref", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines),
                  branch == ref else { return }
        }
        let parent = dir.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard isCacheDirectory(parent) else { return }
        try? fm.removeItem(at: dir)
        try? fm.moveItem(at: legacy, to: dir)
    }

    /// Back-compat entry point.
    public func check() -> (updates: [UpdateCandidate], failures: [String: String]) {
        let r = run()
        return (r.updates, r.failures)
    }

    /// Fetches each upstream once (unless `fetch` is false: then the copies
    /// already downloaded are compared again, e.g. after a local change) and
    /// reports skills whose upstream folder changed since the installed
    /// version. Skills that are pinned or kept in your own folder are left out.
    /// Project scans are opt-in so global proposal verification stays scoped.
    public func run(fetch: Bool = true, includeProjects: Bool = false, inspectPacks: Bool = false) -> UpdateCheckResult {
        runChecks(fetch: fetch, includeProjects: includeProjects, globalLock: store.readLock(), inspectPacks: inspectPacks)
    }

    /// Keep this source's exports stable through a local explanation lookup.
    func withCachedCheck<T>(for name: String, _ use: (UpdateCheckResult) throws -> T) throws -> T {
        let lock = store.readLock()
        guard let entry = lock.skills[name], !entry.pinned, entry.linkedPath == nil, let remote = entry.remoteURL else {
            return try use(UpdateCheckResult())
        }
        let dir = cacheDir(for: remote, ref: entry.ref)
        return try withSourceLock(dir, wait: offlineWait()) {
            try use(runChecks(fetch: false, only: name, requireStoredDirectory: true, globalLock: lock, lockedSource: dir))
        }
    }

    func sourceLockURL(_ dir: URL) -> URL {
        cacheRoot.appendingPathComponent(".locks", isDirectory: true).appendingPathComponent(dir.lastPathComponent)
    }

    private func withSourceLock<T>(_ dir: URL, wait: FileLock.Wait, _ work: () throws -> T) throws -> T {
        let lock = sourceLockURL(dir)
        let parent = lock.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard isCacheDirectory(parent) else { throw UpdateVerificationUnavailable() }
        return try FileLock.withFile(at: lock, followSymlinks: false, wait: wait, work)
    }

    private func offlineWait(_ duration: Duration? = nil) -> FileLock.Wait {
        .bounded(duration ?? offlineLockWait, onTimeout: UpdateVerificationUnavailable())
    }

    private static func unavailableProject(_ project: Project) -> String {
        L("無法開啟專案 \(project.name)，略過檢查")
    }

    /// Recheck one installation against the latest cached upstream, without fetching.
    func recheck(_ update: UpdateCandidate) -> UpdateCheckResult {
        runChecks(fetch: false, only: update.name, requireStoredDirectory: update.project == nil,
                  includeProjects: update.project != nil, globalLock: store.readLock(), scope: update.key)
    }

    private func visitLocks(globalLock: Lockfile, includeProjects: Bool, scope: UpdateScopeKey?, unavailable: (Project) -> Void,
                            scan: (Lockfile, Project?) -> Void) {
        if scope?.project == nil { scan(globalLock, nil) }
        guard includeProjects else { return }
        for project in projectList.load() where scope == nil || project.id == scope?.project?.id {
            do {
                try project.withResolvedAccess { current in scan(store.readProjectLock(current), current) }
            } catch { unavailable(project) }
        }
    }

    private func runChecks(fetch: Bool, only skill: String? = nil, requireStoredDirectory: Bool = false,
                           includeProjects: Bool = false, globalLock: Lockfile, lockedSource: URL? = nil,
                           scope: UpdateScopeKey? = nil, inspectPacks: Bool = false) -> UpdateCheckResult {
        var result = UpdateCheckResult()
        var fetched: [URL: Result<String, Error>] = [:]
        let treesFromSkillsSh = SkillsShLock.folderTrees(url: skillsShLock)

        visitLocks(globalLock: globalLock, includeProjects: includeProjects, scope: scope, unavailable: { project in
            result.scopedStatus[UpdateScopeKey(name: nil, project: project)] = .failed(Self.unavailableProject(project))
        }) { lock, project in
            for name in lock.skills.keys.sorted() where skill == nil || name == skill {
                let entry = lock.skills[name]!
                let key = UpdateScopeKey(name: name, project: project)
                func fail(_ why: String) { result.scopedStatus[key] = .failed(why) }
                if let project {
                    do {
                        if let pending = try store.readAbandonedProjectUpdate(project, installation: entry.installationUUID) {
                            result.updates.append(try pending.projectRecoveryCandidate(store: store, project: project, name: name, entry: entry, adapters: adapters))
                            result.scopedStatus[key] = .update
                            continue
                        }
                    } catch { fail(Self.plain(error)); continue }
                }
                guard !entry.pinned, entry.linkedPath == nil, let remote = entry.remoteURL else { continue }
                let projectReview: ProjectUpdateReview?
                do {
                    projectReview = try project.map {
                        try ProjectUpdateReview(project: $0, name: name, entry: entry, store: store, adapters: adapters)
                    }
                } catch { fail(Self.plain(error)); continue }
                let dir = cacheDir(for: remote, ref: entry.ref)
                func checkSource() throws {
                    if fetched[dir] == nil {
                        fetched[dir] = Result {
                            adoptLegacyCache(for: remote, ref: entry.ref, into: dir)
                            if !fetch {
                                guard cacheMatches(remote, at: dir) else {
                                    throw TackroomError.notFound(L("尚未下載上游版本，請在 Tackroom 的「更新」頁檢查。"))
                                }
                                return try head(dir, offline: true)
                            }
                            return try refresh(remote, into: dir, ref: entry.ref)
                        }
                    }
                    let commit = try fetched[dir]!.get()
                    guard resolvesToCacheRepo(Git(directory: dir, offline: true, processTimeout: .seconds(30))) else {
                        throw UpdateVerificationUnavailable()
                    }
                    let git = Git(directory: dir, offline: !fetch, processTimeout: .seconds(300))
                    compareInstallation(name, entry: entry, project: project, review: projectReview,
                                        git: git, commit: commit, requireStoredDirectory: requireStoredDirectory,
                                        trees: project == nil ? treesFromSkillsSh : [:], result: &result)
                }
                do {
                    if lockedSource == dir { try checkSource() }
                    // A busy project source should not hold up a combined offline query.
                    else {
                        let wait: FileLock.Wait = fetch ? .blocking : offlineWait(project == nil || scope != nil ? offlineLockWait : .zero)
                        try withSourceLock(dir, wait: wait, checkSource)
                    }
                } catch {
                    fail(Self.plain(error))
                }
            }
        }
        if inspectPacks {
            let packs = Set(SkillPack.indexed(in: globalLock).values).sorted { $0.id < $1.id }
            for pack in packs where pack.settings.policy != .pinned {
                guard let remote = pack.remote, let member = pack.members.first else { continue }
                let directory = cacheDir(for: remote, ref: globalLock.skills[member]?.ref)
                guard let commit = try? fetched[directory]?.get(), pack.members.allSatisfy({ name in
                    guard let entry = globalLock.skills[name], let source = entry.remoteURL else { return false }
                    return (try? fetched[cacheDir(for: source, ref: entry.ref)]?.get()) == commit
                }) else { continue }
                do {
                    let found = try withSourceLock(directory, wait: offlineWait()) {
                        let git = Git(directory: directory, offline: !fetch, processTimeout: .seconds(300))
                        guard resolvesToCacheRepo(git), cacheMatches(remote, at: directory) else { throw UpdateVerificationUnavailable() }
                        let tree = try treeID(commit + "^{tree}", in: git)
                        let destination = versionDestination(tree, repo: directory)
                        _ = try export(tree: tree, with: git, to: destination)
                        return try GitHubSource.discover(in: destination, sourceFolder: pack.settings.sourceFolder)
                    }
                    let check = try PackCheck(pack: pack, lock: globalLock, commit: commit, found: found, result: result,
                                              memberParent: memberParent)
                    result.packChecks.append(check)
                    for name in check.removed + check.retired {
                        result.scopedStatus[UpdateScopeKey(name: name)] = .current
                    }
                } catch {
                    // A per-member diagnosis (especially a moved folder) is more
                    // useful than the resulting failure to compare the whole pack.
                    if !pack.members.contains(where: { result.verificationFailure(for: $0) != nil }) {
                        result.scopedStatus[UpdateScopeKey(name: member)] = .failed(Self.plain(error))
                    }
                }
            }
        }
        return result
    }

    private func movedSkill(named name: String, in commit: String, with git: Git) throws -> String? {
        let entries = try git.run(["ls-tree", "-r", "-z", "--full-tree", commit])
        for entry in entries.split(separator: "\0") {
            let fields = entry.split(separator: "\t", maxSplits: 1)
            guard fields.count == 2, fields[0].hasPrefix("100"),
                  fields[1] == "SKILL.md" || fields[1].hasSuffix("/SKILL.md") else { continue }
            let path = String(fields[1])
            let folder = (path as NSString).deletingLastPathComponent
            let header = try git.run(["cat-file", "blob", "\(commit):\(path)"])
            let declared = Frontmatter.parse(header)?.name
            let folderName = (folder as NSString).lastPathComponent
            if (declared.flatMap { $0.isEmpty ? nil : $0 } ?? folderName) == name {
                return folder.isEmpty ? L("根目錄") : folder
            }
        }
        return nil
    }

    private func compareInstallation(_ name: String, entry: LockEntry, project: Project?, review projectReview: ProjectUpdateReview?,
                                     git: Git, commit: String, requireStoredDirectory: Bool, trees: [String: String],
                                     result: inout UpdateCheckResult) {
        let key = UpdateScopeKey(name: name, project: project)
        func fail(_ why: String) { result.scopedStatus[key] = .failed(why) }

        let sub = entry.path == "." ? "" : entry.path ?? ""
        let tree = "\(commit):\(sub)"
        let headerPath = (sub.isEmpty ? "" : sub + "/") + "SKILL.md"
        let newPath: String
        let fullHash: String
        let declared: String?
        do {
            let header = try git.run(["--literal-pathspecs", "ls-tree", "--full-tree", commit, "--", headerPath])
            guard !header.isEmpty else {
                if let rel = try movedSkill(named: entry.upstreamName ?? name, in: commit, with: git) {
                    fail(L("上游已將此 skill 移至 \(rel)，原來源位置已不存在"))
                } else {
                    fail(L("上游已不再提供此 skill（\(entry.path ?? L("根目錄"))）"))
                    if project == nil { result.confirmedMissing.insert(name) }
                }
                return
            }
            // Exported versions are stable even after another process refreshes the checkout.
            let treeID = try self.treeID(tree, in: git)
            let namespace = entry.upstreamName.map { SkillNamespace(original: $0, name: name) }
            let destination = versionDestination(treeID, repo: git.directory, namespace: namespace)
            fullHash = try export(tree: treeID, with: git, to: destination, namespace: namespace)
            let text = try SkillReader.exportedHeader(at: destination.path)
            declared = Frontmatter.parse(text)?.name
            newPath = destination.path
        } catch { fail(Self.plain(error)); return }
        let localPath: String
        let localFingerprint: String
        do {
            localPath = projectReview?.localPath ?? store.location(of: name, entry: entry)
            if requireStoredDirectory { try SkillReader.validateDirectory(at: localPath, storeRoot: store.root) }
            guard let fingerprint = try Scanner.removalFingerprint(at: localPath) else {
                fail(L("本機檔案已不存在"))
                return
            }
            localFingerprint = fingerprint
        } catch { fail(Self.plain(error)); return }
        let receiptHash = Scanner.hashFolder(newPath).0
        let localHash = Scanner.hashFolder(localPath).0

        let newVersion = Scanner.hashFolder(newPath, forUpdate: true).0
        let localVersion = Scanner.hashFolder(localPath, forUpdate: true).0
        let renamed = declared.flatMap { $0.isEmpty || $0 == name ? nil : $0 }
        let installedPath = projectReview?.snapshot ?? localPath
        let installedHash = installedPath == localPath ? localHash : Scanner.hashFolder(installedPath).0
        let installedVersion = installedPath == localPath ? localVersion : Scanner.hashFolder(installedPath, forUpdate: true).0
        let base = findBase(name: name, entry: entry, git: git, head: commit, newPath: newPath, newHash: receiptHash,
                            newFingerprint: fullHash, snapshotPath: installedPath,
                            unambiguousLegacyHash: newVersion == receiptHash && installedVersion == installedHash && installedHash != receiptHash,
                            trees: trees)
        if project == nil, let base, base.found { result.foundBases[name] = (base.commit ?? commit, base.hash) }
        let baseFullHash = base?.fingerprint

        let skipped = UpdateCandidate.isSkipped(entry, fullHash: fullHash, versionKey: newVersion, commit: commit)
        func localChange() -> LocalChange {
            if let projectReview, projectReview.hasEditedCopies {
                return .edited(whitespaceOnly: projectReview.canMerge &&
                    Differ.localChange(base: projectReview.snapshot, local: localPath) == .edited(whitespaceOnly: true))
            }
            if let path = base?.path {
                return localFingerprint == baseFullHash ? .none : Differ.localChange(base: path, local: localPath)
            }
            // An older receipt cannot establish that ignored files or modes are unchanged.
            return .unknown
        }

        // Repair an already-installed rename through the usual review.
        if let renamed, !skipped, localVersion == newVersion, localHash == entry.contentHash,
           (localFingerprint == fullHash || (entry.commit == commit && localChange() == .none)) {
            result.updates.append(UpdateCandidate(name: name, fromCommit: entry.commit, toCommit: commit,
                newPath: newPath, oldPath: localPath, newHash: fullHash, upstreamReceiptHash: receiptHash,
                localHash: localHash, reviewedLocal: localFingerprint, local: projectReview?.hasEditedCopies == true ? localChange() : .none,
                renamedTo: renamed, project: project, projectReview: projectReview, versionKey: newVersion))
            result.scopedStatus[key] = .update
            return
        }

        // Legacy receipts omit tool leftovers and may omit file bytes or mode bits.
        // Prefer the exported base; keep the legacy comparison when there is no base to compare.
        if let review = projectReview, review.snapshotHash == fullHash, review.hasEditedCopies,
           entry.commit != commit, entry.upstreamHash != receiptHash || baseFullHash.map({ $0 != fullHash }) == true {
            fail(L("專案的快照已更新，但部分 agent 副本仍有差異。請先核對各 agent 的副本與更新紀錄。"))
            return
        }
        if baseFullHash == fullHash || (projectReview?.snapshotHash ?? localFingerprint) == fullHash
            || (project == nil && baseFullHash == nil && (installedVersion == newVersion
                || (installedHash != receiptHash && newVersion == receiptHash && base?.hash == receiptHash))) {
            if project == nil, localVersion == newVersion, entry.upstreamHash != receiptHash {
                result.foundBases[name] = (commit, receiptHash)
            }
            result.scopedStatus[key] = .current
            return
        }
        if skipped {
            result.scopedStatus[key] = .skipped
            return
        }
        result.updates.append(UpdateCandidate(
            name: name, fromCommit: base?.commit, toCommit: commit, newPath: newPath, oldPath: localPath,
            newHash: fullHash, upstreamReceiptHash: receiptHash, basePath: base?.path, baseHash: base?.hash,
            baseFingerprint: baseFullHash, localHash: localHash,
            reviewedLocal: localFingerprint, local: localChange(), renamedTo: renamed, project: project, projectReview: projectReview, versionKey: newVersion))
        result.scopedStatus[key] = .update
    }

    struct Base { var commit: String?; var hash: String; var path: String?; var fingerprint: String?; var found: Bool }

    private func versionDestination(_ tree: String, repo: URL, namespace: SkillNamespace? = nil) -> URL {
        let suffix = namespace.map { ns in
            let key = Data((ns.original + "\0" + ns.name).utf8)
            return "-" + SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        } ?? ""
        return cacheRoot.appendingPathComponent("versions/\(repo.lastPathComponent)/\(tree)" + suffix)
    }

    private func treeID(_ tree: String, in git: Git) throws -> String {
        try git.run(["rev-parse", "--verify", tree]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Git's checkout-index may fetch each missing blob separately. Hydrate
    /// only this tree in one request, then forbid network access during export.
    private func exportCachedTree(_ tree: String, with git: Git, to folder: URL) throws {
        let reader = Git(directory: git.directory, offline: true, processTimeout: git.processTimeout)
        if !git.offline,
           try reader.run(["config", "--local", "--bool", "--get", "remote.origin.promisor"], allowFailure: true) == "true\n" {
            let entries = try reader.run(["ls-tree", "-r", "--format=%(objecttype) %(objectname)", tree])
            let blobs = Set(entries.split(separator: "\n").compactMap { line in
                line.hasPrefix("blob ") ? String(line.dropFirst(5)) : nil
            })
            if !blobs.isEmpty {
                let checks = try reader.run(["cat-file", "--batch-check=%(objectname) %(objecttype)"],
                                            input: blobs.sorted().joined(separator: "\n") + "\n")
                let missing = checks.split(separator: "\n").compactMap { line in
                    line.hasSuffix(" missing") ? String(line.dropLast(" missing".count)) : nil
                }
                if !missing.isEmpty {
                    guard resolvesToCacheRepo(reader) else { throw UpdateVerificationUnavailable() }
                    try git.run(["-c", "fetch.negotiationAlgorithm=noop", "fetch", "-q", "--no-tags",
                                 "--no-write-fetch-head", "--recurse-submodules=no", "--filter=blob:none", "--stdin", "origin"],
                                input: missing.joined(separator: "\n") + "\n")
                }
            }
        }
        try reader.export(tree: tree, to: folder)
    }

    /// The caller holds the cache lock. Old exports without a receipt are rebuilt.
    private func export(tree: String, with git: Git, to destination: URL, namespace: SkillNamespace? = nil, expectedFingerprint: String? = nil) throws -> String {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let receipt = parent.appendingPathComponent(".fingerprints").appendingPathComponent(destination.lastPathComponent)
        var info = stat()
        let exists = lstat(destination.path, &info) == 0
        if exists, info.st_mode & S_IFMT == S_IFDIR,
           let expected = try? String(contentsOf: receipt, encoding: .utf8),
           let actual = try? Scanner.removalFingerprint(at: destination.path), actual == expected,
           expectedFingerprint.map({ actual == $0 }) ?? true {
            return actual
        }
        try fm.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try exportCachedTree(tree, with: git, to: temp)
        let paths = try git.run(["ls-tree", "-rz", "--name-only", tree])
        for path in paths.split(separator: "\0") {
            guard lstat(temp.appendingPathComponent(String(path)).path, &info) == 0 else {
                throw UpdateVerificationUnavailable()
            }
        }
        try namespace?.apply(in: temp)
        guard let fingerprint = try Scanner.removalFingerprint(at: temp.path),
              expectedFingerprint.map({ fingerprint == $0 }) ?? true else {
            throw UpdateVerificationUnavailable()
        }
        if exists {
            guard renameatx_np(AT_FDCWD, temp.path, AT_FDCWD, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try fm.moveItem(at: temp, to: destination)
        }
        try fingerprint.write(to: receipt, atomically: true, encoding: .utf8)
        return fingerprint
    }

    public func buildMerge(_ update: UpdateCandidate, into output: URL) throws -> MergeResult {
        try update.withProjectAccess {
            guard update.canMergeLocalEdits else { throw TackroomError.conflict(ProjectUpdateReview.multipleEdits) }
            let inputs = try verifiedMergeInputs(update)
            return try merge(update, from: inputs.base, into: output)
        }
    }

    func merge(_ update: UpdateCandidate, from base: String, into output: URL) throws -> MergeResult {
        let result = try Merger.merge(base: base, local: update.oldPath, new: update.newPath, into: output)
        guard result.matchesLocal(of: update) else { throw FoundSkill.changed }
        guard result.matchesUpstream(of: update) else { throw UpdateVerificationUnavailable() }
        return result
    }

    func verifiedMergeInputs(_ update: UpdateCandidate) throws -> (base: String, repaired: Bool) {
        guard let base = update.basePath, let expected = update.baseFingerprint else { throw UpdateVerificationUnavailable() }
        let baseIsIntact = (try? Scanner.removalFingerprint(at: base)) == expected
        let newIsIntact = (try? Scanner.removalFingerprint(at: update.newPath)) == update.newHash
        if baseIsIntact && newIsIntact { return (base, false) }

        do {
            guard let entry = (update.project.map(store.readProjectLock) ?? store.readLock()).skills[update.name], let remote = entry.remoteURL else {
                throw UpdateVerificationUnavailable()
            }
            let repo = cacheDir(for: remote, ref: entry.ref)
            try withSourceLock(repo, wait: offlineWait()) {
                guard cacheMatches(remote, at: repo) else { throw UpdateVerificationUnavailable() }
                let git = Git(directory: repo, offline: true, processTimeout: .seconds(30))
                let sub = entry.path == "." ? "" : entry.path ?? ""
                let namespace = entry.upstreamName.map { SkillNamespace(original: $0, name: update.name) }
                if !baseIsIntact {
                    guard let commit = update.fromCommit else { throw UpdateVerificationUnavailable() }
                    let tree = try treeID("\(commit):\(sub)", in: git)
                    let destination = versionDestination(tree, repo: repo, namespace: namespace)
                    guard destination.path == base else { throw UpdateVerificationUnavailable() }
                    _ = try export(tree: tree, with: git, to: destination, namespace: namespace, expectedFingerprint: expected)
                }
                if !newIsIntact {
                    let tree = try treeID("\(update.toCommit):\(sub)", in: git)
                    let destination = versionDestination(tree, repo: repo, namespace: namespace)
                    guard destination.path == update.newPath else { throw UpdateVerificationUnavailable() }
                    _ = try export(tree: tree, with: git, to: destination, namespace: namespace, expectedFingerprint: update.newHash)
                }
            }
            return (base, true)
        } catch {
            throw UpdateVerificationUnavailable()
        }
    }

    /// The upstream version the installed files came from.
    /// 1. Recorded (`upstreamHash`, with `commit` to unpack it).
    /// 2. Older records with only `commit`: unpack it and hash it.
    /// 3. Otherwise search the upstream history for a version that matches
    ///    the installed files, or the folder skills.sh recorded when it
    ///    installed the skill.
    func findBase(name: String, entry: LockEntry, git: Git, head: String, newPath: String, newHash: String,
                  newFingerprint: String, snapshotPath: String, unambiguousLegacyHash: Bool, trees: [String: String]) -> Base? {
        let sub = entry.path == "." ? "" : entry.path ?? ""
        func unpack(_ commit: String, hash: String? = nil, found: Bool) -> Base? {
            guard let tree = try? treeID("\(commit):\(sub)", in: git) else { return nil }
            let namespace = entry.upstreamName.map { SkillNamespace(original: $0, name: name) }
            let out = versionDestination(tree, repo: git.directory, namespace: namespace)
            guard let fingerprint = try? export(tree: tree, with: git, to: out, namespace: namespace) else { return nil }
            return Base(commit: commit, hash: hash ?? Scanner.hashFolder(out.path).0, path: out.path, fingerprint: fingerprint, found: found)
        }
        if let hash = entry.upstreamHash {
            if let commit = entry.commit, let base = unpack(commit, hash: hash, found: false) {
                return base
            }
            // An older installation may have a receipt but no upstream commit. Match the
            // recorded Git tree, which includes file bytes and executable bits.
            if entry.contentHash == hash,
               let relative = store.relativePath(of: snapshotPath),
               let tree = try? Git(directory: store.root, offline: git.offline).run(["rev-parse", "--verify", "HEAD:" + relative]),
               let commit = commitWithTree([tree.trimmingCharacters(in: .whitespacesAndNewlines)], path: sub, repo: git),
               let base = unpack(commit, found: true), base.hash == hash {
                return base
            }
            return Base(commit: entry.commit, hash: hash, found: false)
        }
        if let commit = entry.commit, let base = unpack(commit, found: true) {
            return base
        }
        // The recorded files equal the current upstream (installed before
        // Tackroom kept the base separately): that is the base.
        if unambiguousLegacyHash && entry.contentHash == newHash {
            return Base(commit: head, hash: newHash, path: newPath, fingerprint: newFingerprint, found: true)
        }
        var wanted: [String] = []
        if let t = try? git.treeID(of: snapshotPath) { wanted.append(t) }
        if let t = trees[name] { wanted.append(t) }
        guard !wanted.isEmpty, let commit = commitWithTree(wanted, path: sub, repo: git) else { return nil }
        return unpack(commit, found: true)
    }

    /// The newest commit whose folder at `path` is one of `trees`.
    func commitWithTree(_ trees: [String], path: String, repo git: Git) -> String? {
        let log = (try? git.run(["log", "-n", "400", "--format=%h", "HEAD", "--"] + (path.isEmpty ? [] : [path]))) ?? ""
        let commits = log.split(separator: "\n").map(String.init)
        guard !commits.isEmpty else { return nil }
        let query = commits.map { "\($0):\(path)" }.joined(separator: "\n") + "\n"
        guard let out = try? git.run(["cat-file", "--batch-check=%(objectname)"], allowFailure: true, input: query) else { return nil }
        let ids = out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (i, commit) in commits.enumerated() where i < ids.count {
            if trees.contains(ids[i]) { return commit }
        }
        return nil
    }

    func head(_ dir: URL, offline: Bool = false) throws -> String {
        try Git(directory: dir, offline: offline, processTimeout: .seconds(300)).run(["rev-parse", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Advances the cached commit and keeps its history. The working tree of
    /// an older cache is irrelevant: all callers export from Git objects.
    func refresh(_ remote: String, into dir: URL, ref: String?) throws -> String {
        let rejected = TackroomError.invalid(L("來源位址不被接受：\(remote)"))
        guard Self.allowedRemote(remote), ref.map({ !$0.hasPrefix("-") }) ?? true else { throw rejected }
        let fm = FileManager.default
        let parent = dir.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard isCacheDirectory(parent) else { throw rejected }

        let gitDir = dir.appendingPathComponent(".git")
        let offline = Git(directory: dir, offline: true, processTimeout: .seconds(30))
        let existing = hasCacheOrigin(remote, at: dir)
        if existing {
            guard try offline.run(["remote", "get-url", "origin"]) == remote + "\n" else { throw rejected }
        }
        if !existing || fm.fileExists(atPath: gitDir.appendingPathComponent("shallow").path) {
            if fm.fileExists(atPath: dir.path) || (try? fm.destinationOfSymbolicLink(atPath: dir.path)) != nil {
                try fm.removeItem(at: dir)
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            do {
                try offline.run(["init", "-q", "--template="])
                guard resolvesToCacheRepo(offline) else { throw rejected }
                try offline.run(["remote", "add", "origin", remote])
                // gitdir-conditional configuration is active here, before any transport starts.
                guard cacheMatches(remote, at: dir) else { throw rejected }
                try offline.run(["config", "--local", "remote.origin.promisor", "true"])
                try offline.run(["config", "--local", "remote.origin.partialclonefilter", "blob:none"])
            } catch {
                try? fm.removeItem(at: dir)
                throw error
            }
        }

        let git = Git(directory: dir, offline: false, processTimeout: .seconds(300))
        let filter = try offline.run(["config", "--local", "--get", "remote.origin.partialclonefilter"], allowFailure: true)
        let fetch = filter == "blob:none\n" ? ["fetch", "-q", "--filter=blob:none"] : ["fetch", "-q"]
        try git.run(fetch + ["origin", ref ?? "HEAD"])
        guard cacheMatches(remote, at: dir) else { throw rejected }
        let commit = try treeID("FETCH_HEAD^{commit}", in: offline)
        try offline.run(["update-ref", "--no-deref", "HEAD", commit])
        return try head(dir, offline: true)
    }

    /// Only ordinary addresses: https, ssh, git@host:… and local file:// (tests).
    static func allowedRemote(_ remote: String) -> Bool {
        guard !remote.hasPrefix("-") else { return false }
        return ["https://", "ssh://", "git@", "file://"].contains { remote.hasPrefix($0) }
    }

    /// Git's message turned into a plain reason.
    static func plain(_ error: Error) -> String {
        let text = error.localizedDescription
        let lower = text.lowercased()
        if lower.contains("could not resolve host") || lower.contains("unable to access") || lower.contains("network")
            || lower.contains("timed out") {
            return L("無法連線至來源（可能未連上網路）")
        }
        if lower.contains("not found") || lower.contains("does not appear to be a git repository")
            || lower.contains("repository") && lower.contains("does not exist") {
            return L("找不到來源 repo（可能已改名、刪除或設為私人）")
        }
        if lower.contains("authentication") || lower.contains("could not read username") {
            return L("來源需要登入才能讀取")
        }
        return text
    }
}
