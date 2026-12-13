import CryptoKit
import Foundation

/// Read-only index of the project receipts, including installations made before registration.
public struct ProjectReceipts: Sendable {
    public struct Owner: Hashable, Sendable {
        public let project: Project
        public let entry: LockEntry
    }

    private var projectsByPath: [String: [Project]] = [:]
    private var ownersByPath: [String: [String: Owner]] = [:]
    private var ownersByEntrance: [String: [String: Owner]] = [:]

    public init() {}

    private static func canonical(_ path: String) -> String {
        Paths.realpath(path) ?? URL(fileURLWithPath: path).standardizedFileURL.path
    }

    public init(store: Store = Store(), adapters: [HarnessAdapter] = AdapterConfig.load(), registered: [Project]) {
        let base = store.root.appendingPathComponent("projects")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs.sorted(by: { $0.path < $1.path }) {
            let key = dir.lastPathComponent
            guard key.count > 9, key.dropLast(8).last == "-",
                  let fallbackID = UUID(uuidString: String(key.suffix(8)) + "-0000-0000-0000-000000000000"),
                  let text = try? String(contentsOf: dir.appendingPathComponent("tackroom.lock"), encoding: .utf8),
                  let header = text.components(separatedBy: "\n").first, header.hasPrefix("# Project: /") else { continue }
            let path = String(header.dropFirst("# Project: ".count))
            let idLine = text.split(separator: "\n").prefix(2).first { $0.hasPrefix("# Project-ID: ") }
            let id = idLine.flatMap { UUID(uuidString: String($0.dropFirst("# Project-ID: ".count))) } ?? fallbackID
            var project = registered.first { store.projectDir($0).lastPathComponent == key }
                ?? Project(id: id, name: String(key.dropLast(9)), path: path)
            guard store.projectDir(project).lastPathComponent == key else { continue }
            let canonical = Self.canonical(project.path)
            if project.bookmark == nil {
                project.bookmark = registered.first { Self.canonical($0.path) == canonical }?.bookmark
            }
            projectsByPath[canonical, default: []].append(project)
            for (name, entry) in Lockfile.parse(text).skills {
                let owner = Owner(project: project, entry: entry)
                ownersByPath[canonical, default: [:]][name] = owner
                guard let gitBase = project.recordedGitBase(entry) else { continue }
                for target in project.targets(adapters: adapters, harnesses: entry.harnesses, name: name, gitBase: gitBase) {
                    ownersByEntrance[Self.entrance(target.dir), default: [:]][name] = owner
                }
            }
        }
    }

    public func project(at path: String, registered: [Project], skill: String? = nil) -> Project {
        let canonical = Self.canonical(path)
        if let skill, let owner = ownersByPath[canonical]?[skill] { return owner.project }
        if let prior = projectsByPath[canonical]?.first { return prior }
        if let existing = registered.first(where: { Self.canonical($0.path) == canonical }) { return existing }
        let digest = Array(SHA256.hash(data: Data(canonical.utf8)).prefix(16))
        let id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        return Project(id: id, name: (canonical as NSString).lastPathComponent, path: canonical)
    }

    public var knownProjects: [Project] { projectsByPath.values.compactMap(\.first) }

    private static func entrance(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        return URL(fileURLWithPath: canonical(url.deletingLastPathComponent().path)).appendingPathComponent(url.lastPathComponent).path
    }

    public func owner(of placement: Placement) -> Owner? {
        guard placement.scope == .project else { return nil }
        return ownersByEntrance[Self.entrance(placement.copy.entryPath)]?[placement.copy.name]
    }

    public func owner(of group: SkillGroup, at path: String?) -> Owner? {
        if let path, let own = ownersByPath[Self.canonical(path)]?[group.name] { return own }
        for placement in group.placements where placement.scope == .project {
            if let owner = owner(of: placement) { return owner }
        }
        return nil
    }
}

extension Project {
    /// Folders inside the project that a copy goes into, per chosen agent
    /// (agents that share a folder get one copy).
    func targets(adapters: [HarnessAdapter], harnesses: [String], name: String, gitBase: String? = nil) -> [(dir: String, agents: [String])] {
        var order: [String] = []
        var byDir: [String: [String]] = [:]
        for id in harnesses {
            guard let adapter = adapters.first(where: { $0.id == id }), let rel = adapter.projectWriteDir else { continue }
            let base = adapter.projectRoot == .nearestGitRoot ? (gitBase ?? Paths.gitRoot(above: path) ?? path) : path
            let dir = ((base as NSString).appendingPathComponent(rel) as NSString).appendingPathComponent(SkillName.folder(name))
            if byDir[dir] == nil { order.append(dir) }
            byDir[dir, default: []].append(id)
        }
        return order.map { ($0, byDir[$0]!) }
    }

    func relativeGitRoot(_ root: String) -> String? {
        let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        let parent = URL(fileURLWithPath: root).standardizedFileURL.pathComponents
        guard parts.starts(with: parent), parts.count > parent.count else { return nil }
        return Array(repeating: "..", count: parts.count - parent.count).joined(separator: "/")
    }

    func recordedGitBase(_ entry: LockEntry) -> String? {
        guard let expected = entry.projectGitRoot else { return path }
        guard let root = Paths.gitRoot(above: path), relativeGitRoot(root) == expected else { return nil }
        return root
    }

    func copyPathRecord(_ target: String, agent: String, adapters: [HarnessAdapter], gitBase: String,
                        useGitRoot: Bool = true) -> String? {
        let atGitRoot = useGitRoot && adapters.first { $0.id == agent }?.projectRoot == .nearestGitRoot
        let root = atGitRoot ? gitBase : path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard target.hasPrefix(prefix) else { return nil }
        return (atGitRoot ? "git:" : "project:") + target.dropFirst(prefix.count)
    }

}

struct ProjectGitLocation: Hashable, Sendable {
    let root: ProjectBinding
    // nil in an old receipt means unknown. "none" records a project outside Git.
    let directory: String

    init(_ path: String) throws {
        let conflict = TackroomError.conflict(ProjectUpdateReview.unverifiedGitRoot)
        let gitRoot = Paths.gitRoot(above: path)
        guard let root = ProjectBinding(gitRoot ?? path) else { throw conflict }
        self.root = root
        guard gitRoot != nil else { directory = "none"; return }

        let marker = URL(fileURLWithPath: root.path, isDirectory: true).appendingPathComponent(".git")
        if let admin = ProjectBinding(marker.path) {
            directory = admin.identity
        } else {
            // Linked worktrees and separate Git directories use a gitfile.
            guard (try? marker.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let text = try? String(contentsOf: marker, encoding: .utf8), text.hasPrefix("gitdir: ") else {
                throw conflict
            }
            let target = String(text.dropFirst("gitdir: ".count)).trimmingCharacters(in: .newlines)
            let adminPath = URL(fileURLWithPath: target, relativeTo: marker.deletingLastPathComponent()).path
            guard !target.isEmpty, let admin = ProjectBinding(adminPath) else { throw conflict }
            directory = admin.identity
        }
    }

    func check(_ project: ProjectBinding) -> Step {
        .verifyProjectRoot(project: project.path, expected: root.path, identity: root.identity, gitDirectory: directory)
    }

    static func verify(project: String, expected: String, identity: String?, gitDirectory: String?) throws {
        let matches: Bool
        if let gitDirectory {
            let git = try Self(project)
            matches = git.root.path == expected && git.root.identity == identity && git.directory == gitDirectory
        } else {
            // Old plans may record the Git root without its administrative directory or inode.
            let root = Paths.gitRoot(above: project) ?? project
            if let identity {
                let binding = ProjectBinding(root)
                matches = binding?.path == expected && binding?.identity == identity
            } else {
                matches = root == expected
            }
        }
        guard matches else { throw TackroomError.conflict(ProjectUpdateReview.unverifiedGitRoot) }
    }
}

/// Resolves installed entrances from the receipt, independently of adapter settings.
struct ProjectInstallationLocation: Hashable, Sendable {
    let project: ProjectBinding
    let git: ProjectGitLocation

    var rootCheck: Step { git.check(project) }

    init(_ path: String) throws {
        guard let binding = ProjectBinding(path) else {
            throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation)
        }
        project = binding
        git = try ProjectGitLocation(binding.path)
    }

    init(_ current: Project, entry: LockEntry, recordedPath: String?) throws {
        try self.init(current.path)
        if entry.projectGitIdentity != nil || entry.projectGitRoot != nil || entry.projectGitDirectory != nil {
            guard entry.projectGitIdentity.map({ $0 == git.root.identity }) ?? true,
                  entry.projectGitDirectory.map({ $0 == git.directory }) ?? true,
                  current.relativeGitRoot(git.root.path) == entry.projectGitRoot else {
                throw TackroomError.conflict(ProjectUpdateReview.unverifiedGitRoot)
            }
        }
        if let identity = entry.projectIdentity {
            guard identity == project.identity else { throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation) }
        } else if recordedPath.flatMap(Paths.realpath) != project.path {
            throw TackroomError.conflict(entry.projectGitRoot == nil
                ? ProjectUpdateReview.unverifiedLocation : ProjectUpdateReview.unverifiedGitRoot)
        }
    }

    func record(in entry: inout LockEntry, project current: Project, paths: [String: String]) {
        entry.projectIdentity = project.identity
        entry.projectGitRoot = current.relativeGitRoot(git.root.path)
        entry.projectGitIdentity = git.root.identity
        entry.projectGitDirectory = git.directory
        entry.projectCopyPaths = paths
    }

    static func target(_ saved: String, name: String, project: String, gitBase: String) throws -> String {
        let parts = saved.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "project" || parts[0] == "git" else { throw FoundSkill.changed }
        let components = parts[1].split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              components.last == Substring(SkillName.folder(name)) else { throw FoundSkill.changed }
        return ((parts[0] == "git" ? gitBase : project) as NSString).appendingPathComponent(String(parts[1]))
    }

    func entrances(_ entry: LockEntry, name: String, current: Project, adapters: [HarnessAdapter],
                   useConfiguredGitRoot: Bool = false) throws -> [String: String] {
        var paths = entry.projectCopyPaths ?? [:]
        if entry.projectCopyPaths == nil {
            // Older receipts with no relative Git root installed their copies
            // inside the project, even for agents that now share a parent repo.
            let useGitRoot = useConfiguredGitRoot || entry.projectGitRoot != nil || git.root.path == current.path
            let base = useGitRoot ? git.root.path : current.path
            for target in current.targets(adapters: adapters, harnesses: entry.harnesses, name: name, gitBase: base) {
                for id in target.agents {
                    paths[id] = current.copyPathRecord(target.dir, agent: id, adapters: adapters, gitBase: base, useGitRoot: useGitRoot)
                }
            }
        }
        let ids = Set(entry.harnesses)
        let missing = ids.filter { id in
            guard let path = paths[id] else { return true }
            if entry.projectCopyPaths != nil, path.hasPrefix("git:"), entry.projectGitIdentity == nil { return true }
            return (try? Self.target(path, name: name, project: project.path, gitBase: git.root.path)) == nil
        }
        guard !ids.isEmpty, missing.isEmpty else {
            let agents = missing.sorted().joined(separator: L("、"))
            throw TackroomError.conflict(missing.isEmpty ? ProjectUpdateReview.unverifiedLocation
                : L("無法確認這些 agent 的安裝入口：\(agents)。請先核對寫入路徑。"))
        }
        return paths.filter { ids.contains($0.key) }
    }

    func target(_ saved: String, name: String) throws -> String {
        let path = try Self.target(saved, name: name, project: project.path, gitBase: git.root.path)
        try Self.checkTarget(path, under: git.root.path)
        return path
    }

    static func checkTarget(_ path: String, under root: String) throws {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix),
              path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw FoundSkill.changed }
        var parent = (path as NSString).deletingLastPathComponent
        while parent != root {
            guard parent.hasPrefix(prefix) else { throw FoundSkill.changed }
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: parent)
                guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                    throw TackroomError.conflict(L("入口已變更：\(Paths.abbreviate(parent))"))
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // A recorded path can be recreated if an agent's copy was removed.
            }
            parent = (parent as NSString).deletingLastPathComponent
        }
    }
}

extension Store {
    func recordedProjectPath(_ project: Project) -> String? {
        guard let text = try? String(contentsOf: projectLockURL(project), encoding: .utf8),
              let header = text.split(separator: "\n", maxSplits: 1).first,
              header.hasPrefix("# Project: ") else { return nil }
        return String(header.dropFirst("# Project: ".count))
    }

    public func flatFolder(_ name: String) -> String {
        root.appendingPathComponent("flat-skills").appendingPathComponent(SkillName.folder(name)).path
    }

    func isManagedLink(_ path: String, name: String, source: String) -> Bool {
        Paths.pointsTo(path, source) || (Paths.pointsTo(path, flatFolder(name)) && Paths.pointsTo(flatFolder(name) + "/SKILL.md", source))
    }

    /// SkillReader opens managed files without following links. Resolve a known
    /// project entrance to the same base or variant the owner installed.
    public func deploymentSource(_ placement: Placement, entry: LockEntry) -> SkillReader.Source? {
        guard let deployment = entry.projectDeployments?.first(where: { $0.matches(placement) }) else { return nil }
        let path = placement.copy.entryPath
        if let hash = deployment.contentHash {
            guard !placement.copy.isSymlink, (placement.copy.contentHash ?? Scanner.hashFolder(path).0) == hash else { return nil }
            return .init(path: path, scope: .project, managed: true)
        }
        let name = placement.copy.name
        let target = location(of: name, entry: entry, harness: deployment.harness)
        guard isManagedLink(path, name: name, source: target) else { return nil }
        return .init(path: target, scope: .project, managed: true,
                     inStore: entry.linkedPath == nil || entry.variants?[deployment.harness] != nil)
    }

    public func managesGlobalCopy(_ placement: Placement, entry: LockEntry) -> Bool {
        guard placement.scope == .global else { return false }
        if linkedVariantPath(for: placement, entry: entry) != nil { return true }
        return isManagedLink(placement.copy.entryPath, name: placement.copy.name,
                             source: location(of: placement.copy.name, entry: entry))
    }

}
