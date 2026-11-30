import Foundation

/// The registered projects, kept in Tackroom's own Application Support folder.
/// Tackroom never writes anything into a project folder.
public struct ProjectList: Sendable {
    public var url: URL

    public init(url: URL = ProjectList.defaultURL) { self.url = url }

    public static var defaultURL: URL {
        Paths.home.appendingPathComponent("Library/Application Support/Tackroom/projects.json")
    }

    public func load() -> [Project] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Project].self, from: data)) ?? []
    }

    public func save(_ projects: [Project]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(projects).write(to: url, options: .atomic)
    }

    func verifyRegisteredProject(_ id: UUID, binding: ProjectBinding) throws {
        try withRegisteredProject(id, identity: binding.identity) { current in
            guard current.path == binding.path else { throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation) }
        }
    }

    func withRegisteredProject<T>(_ id: UUID, identity: String?, _ body: (Project) throws -> T) throws -> T {
        let matches = load().filter { $0.id == id }
        let conflict = TackroomError.conflict(L("目前登記的專案位置與操作紀錄不符，請先核對專案位置。"))
        guard matches.count == 1, let project = matches.first, let identity else { throw conflict }
        return try project.withResolvedAccess { current in
            guard ProjectBinding(current.path)?.identity == identity else { throw conflict }
            return try body(current)
        }
    }
}

public enum ProjectAccess: Sendable, Hashable {
    case ok
    /// The folder is gone or was moved.
    case missing
    /// macOS did not let Tackroom read it.
    case denied(String)
}

/// The directory approved for a plan, including CLI projects without a bookmark.
struct ProjectBinding: Codable, Sendable, Hashable {
    let path: String
    let device: UInt64
    let inode: UInt64

    var identity: String { "\(device):\(inode)" }

    func matches(_ currentPath: String) -> Bool { ProjectBinding(currentPath) == self }

    init?(_ path: String) {
        guard let resolved = Paths.realpath(path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: resolved),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        self.path = resolved
        self.device = device.uint64Value
        self.inode = inode.uint64Value
    }
}

private enum BookmarkAccess {
    case preferSecurityScope
    case requireResolution(allowStale: Bool)
}

public extension Project {
    /// Opens the saved bookmark (if any), runs `body`, and closes it again.
    /// The bookmark also follows the folder when it is moved or renamed.
    func withAccess<T>(_ body: (_ path: String, _ access: ProjectAccess) -> T) -> T {
        withAccess(resolving: .preferSecurityScope, body)
    }

    private func withAccess<T>(resolving bookmarkAccess: BookmarkAccess,
                                _ body: (_ path: String, _ access: ProjectAccess) -> T) -> T {
        var path = self.path
        var scoped: URL?
        if let bookmark {
            var stale = false
            let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
            if let url = try? URL(resolvingBookmarkData: bookmark, options: options.union(.withSecurityScope),
                                  relativeTo: nil, bookmarkDataIsStale: &stale) {
                if case .requireResolution(allowStale: false) = bookmarkAccess, stale { return body(path, .missing) }
                path = url.path
                if url.startAccessingSecurityScopedResource() { scoped = url }
            } else if case .requireResolution(let allowStale) = bookmarkAccess {
                // An unscoped bookmark can locate a folder already accessible to this process.
                guard let url = try? URL(resolvingBookmarkData: bookmark, options: options,
                                         relativeTo: nil, bookmarkDataIsStale: &stale),
                      allowStale || !stale else {
                    return body(path, .missing)
                }
                path = url.path
            }
        }
        defer { scoped?.stopAccessingSecurityScopedResource() }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return body(path, .missing)
        }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: path)
            return body(path, .ok)
        } catch {
            return body(path, .denied((error as NSError).localizedDescription))
        }
    }

    internal func withResolvedAccess<T>(allowStaleBookmark: Bool = true, _ body: (Project) throws -> T) throws -> T {
        try withAccess(resolving: .requireResolution(allowStale: allowStaleBookmark)) { path, access in
            Result {
                guard access == .ok, let resolved = Paths.realpath(path) else {
                    throw TackroomError.conflict(L("無法確認專案「\(name)」的位置，請重新登記後再檢視。"))
                }
                var current = self
                current.path = resolved
                return try body(current)
            }
        }.get()
    }

    static func makeBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}
