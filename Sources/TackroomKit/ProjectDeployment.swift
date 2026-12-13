import Foundation

/// An agent and its own project entrance for a skill in the global store.
/// The project and repository can move together. Never follow a replacement
/// folder at the old path or derive an old entrance from new adapter settings.
public struct ProjectDeployment: Codable, Sendable, Hashable {
    public let projectID: UUID
    public let harness: String
    let relativePath: String
    let projectIdentity: String
    let gitIdentity: String
    let gitDirectory: String
    public var contentHash: String?
    /// Includes ignored files and file modes, unlike the normal inventory hash.
    var fingerprint: String?
    public var excludeFromGit: Bool { contentHash == nil }

    init(project: Project, agent: String, path: String, location: ProjectInstallationLocation) {
        projectID = project.id
        harness = agent
        relativePath = path
        projectIdentity = location.project.identity
        gitIdentity = location.git.root.identity
        gitDirectory = location.git.directory
    }

    init?(record: String) {
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(record.utf8)) else { return nil }
        self = value
    }

    var record: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // This record consists of UUIDs and strings only.
        return String(decoding: try! encoder.encode(self), as: UTF8.self)
    }

    public func matches(_ placement: Placement) -> Bool {
        guard placement.projectID == projectID, placement.scope == .project,
              let separator = relativePath.firstIndex(of: ":") else { return false }
        let suffix = "/" + relativePath[relativePath.index(after: separator)...]
        let path = placement.copy.entryPath
        guard path.hasSuffix(suffix) else { return false }
        let identity = relativePath.hasPrefix("git:") ? gitIdentity : projectIdentity
        return ProjectBinding(String(path.dropLast(suffix.count)))?.identity == identity
    }

    func location(_ project: Project) throws -> ProjectInstallationLocation {
        let location = try ProjectInstallationLocation(project.path)
        guard project.id == projectID, projectIdentity == location.project.identity,
              gitIdentity == location.git.root.identity, gitDirectory == location.git.directory else {
            throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation)
        }
        return location
    }
}

/// A single physical entrance can have readers in several agents. Record both
/// sides of the change so replay can distinguish a completed swap from a new file.
public struct ProjectScopeChange: Codable, Sendable, Hashable {
    enum Entrance: Codable, Sendable, Hashable {
        case link(String)
        case copy(String)

        static func read(_ path: String) throws -> Self? {
            if let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path) { return .link(link) }
            return try Scanner.removalFingerprint(at: path).map(Self.copy)
        }
    }

    let name: String
    let deployment: ProjectDeployment
    let target: String
    let source: String
    let before: Entrance?
    let after: Entrance?

    var excludes: Bool {
        if case .link = after { return true }
        return false
    }

    func check(_ current: Entrance?, replay: Bool) throws {
        guard current == before || (replay && (current == after || current == nil)) else {
            throw TackroomError.conflict(L("專案入口已有其他內容，請先核對：\(Paths.abbreviate(target))"))
        }
    }
}

/// Keep a literal, root-anchored pattern per managed path. A change edits
/// its own block in the current file, so batch steps and other tools' entries
/// can coexist without overwriting unrelated exclusions.
struct ProjectExclude {
    let url: URL
    let block: String
    let shared: Bool

    init?(location: ProjectInstallationLocation, target: String) throws {
        guard location.git.directory != "none" else { return nil }
        let root = location.git.root.path
        let marker = URL(fileURLWithPath: root).appendingPathComponent(".git")
        let failure = TackroomError.conflict(ProjectUpdateReview.unverifiedGitRoot)
        let admin: URL
        switch try FileManager.default.attributesOfItem(atPath: marker.path)[.type] as? FileAttributeType {
        case .typeDirectory:
            admin = marker
        case .typeRegular:
            // A linked worktree uses the common repository's info/exclude.
            // Require a backlink to this very worktree before leaving its root.
            let pointer = try String(contentsOf: marker, encoding: .utf8)
            guard pointer.hasPrefix("gitdir: ") else { throw failure }
            let path = String(pointer.dropFirst(8)).trimmingCharacters(in: .newlines)
            let target = URL(fileURLWithPath: path, relativeTo: marker.deletingLastPathComponent())
            // Foundation standardization strips /private from temp directories.
            // Keep the canonical path and verify the same Git directory as the lock.
            guard let bound = ProjectBinding(target.path), bound.identity == location.git.directory else { throw failure }
            let directory = URL(fileURLWithPath: bound.path, isDirectory: true)
            let backlink = try String(contentsOf: directory.appendingPathComponent("gitdir"), encoding: .utf8)
                .trimmingCharacters(in: .newlines)
            guard !backlink.isEmpty,
                  Paths.realpath(URL(fileURLWithPath: backlink, relativeTo: directory).path) == marker.path,
                  directory.deletingLastPathComponent().lastPathComponent == "worktrees" else { throw failure }
            admin = directory.deletingLastPathComponent().deletingLastPathComponent()
        default: throw failure
        }
        guard Paths.realpath(admin.path) == admin.path else { throw failure }
        shared = FileManager.default.fileExists(atPath: admin.appendingPathComponent("worktrees").path)
        url = admin.appendingPathComponent("info/exclude")
        try ProjectInstallationLocation.checkTarget(url.path, under: admin.path)
        let relative = String(target.dropFirst(root.count))
        guard relative.hasPrefix("/"), relative.rangeOfCharacter(from: .newlines) == nil else { throw failure }
        var pattern = ""
        for character in relative {
            if "\\*?[] ".contains(character) { pattern.append("\\") }
            pattern.append(character)
        }
        block = "# Tackroom \(location.project.identity)\n" + pattern + "\n# /Tackroom\n"
    }

    func contents() throws -> String {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw FoundSkill.changed }
            return try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ""
        }
    }

    func reconcile(excluding: Bool) throws {
        let original = try contents()
        guard excluding != original.contains(block) else { return }
        let text = original.replacingOccurrences(of: block, with: "")
        let separator = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        let updated = excluding ? text + separator + block : text
        guard updated != original else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard try contents() == original else { throw FoundSkill.changed }
        try updated.write(to: url, atomically: true, encoding: .utf8)
    }
}
