import Foundation
import Darwin

public enum Paths {
    /// Scope file services to a model's home without modifying process environment.
    @TaskLocal public static var scopedHome: URL?

    /// The home folder. `TACKROOM_HOME` points everything at a stand-in home,
    /// so the whole app can be tried without touching real skills.
    public static var home: URL {
        scopedHome ?? standInHome() ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// Reads the variable straight from the process (no copy of the whole
    /// environment), since every path the views show goes through `home`.
    public static func standInHome(in environment: [String: String]? = nil) -> URL? {
        let value = environment.map { $0["TACKROOM_HOME"] } ?? getenv("TACKROOM_HOME").map { String(cString: $0) }
        guard let override = value, !override.isEmpty else { return nil }
        return URL(fileURLWithPath: override, isDirectory: true)
    }

    /// Launch flags that can confirm writes require a stand-in for this model's home.
    public static func isIsolatedStandInHome(_ directory: URL) -> Bool {
        guard let override = standInHome(), override.path == directory.path,
              let accountHome else { return false }
        return isDifferentDirectory(directory, from: accountHome)
    }

    // Look up the account home independently of HOME and CFFIXED_USER_HOME,
    // which the isolated verification harness also sets to the test directory.
    private static let accountHome: URL? = {
        var record = passwd()
        var found: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        return buffer.withUnsafeMutableBufferPointer { bytes in
            guard getpwuid_r(getuid(), &record, bytes.baseAddress, bytes.count, &found) == 0,
                  found != nil, let path = record.pw_dir, path.pointee != 0 else { return nil }
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
    }()

    static func isDifferentDirectory(_ directory: URL, from other: URL) -> Bool {
        guard directory.standardizedFileURL.path != other.standardizedFileURL.path,
              let firstPath = realpath(directory.path), let secondPath = realpath(other.path),
              firstPath != secondPath else { return false }
        var first = stat(), second = stat()
        guard stat(firstPath, &first) == 0, stat(secondPath, &second) == 0,
              first.st_mode & S_IFMT == S_IFDIR, second.st_mode & S_IFMT == S_IFDIR else { return false }
        return first.st_dev != second.st_dev || first.st_ino != second.st_ino
    }

    static func isStandInHome(_ directory: URL) -> Bool {
        if standInHome() != nil { return true }
        let configured = FileManager.default.homeDirectoryForCurrentUser
        return (realpath(directory.path) ?? directory.standardizedFileURL.path)
            != (realpath(configured.path) ?? configured.standardizedFileURL.path)
    }

    /// Expands a leading `~`.
    public static func expand(_ path: String) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))).path }
        return path
    }

    /// Shortens a path under the home folder to `~/…` for display.
    public static func abbreviate(_ path: String) -> String {
        let h = home.path
        if path == h { return "~" }
        if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        return path
    }

    /// Fully resolved path, or nil when it does not exist.
    public static func realpath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func resolveAllowingMissing(_ url: URL) -> URL {
        if let path = realpath(url.path) { return URL(fileURLWithPath: path) }
        let parent = url.deletingLastPathComponent()
        guard parent.path != url.path else { return url.standardizedFileURL }
        return resolveAllowingMissing(parent).appendingPathComponent(url.lastPathComponent)
    }

    /// Expands `*` path segments (one folder level each); other paths come back as is.
    public static func glob(_ path: String) -> [String] {
        guard path.contains("*") else { return [path] }
        var results = ["/"]
        for segment in path.split(separator: "/").map(String.init) {
            if segment == "*" {
                results = results.flatMap { base -> [String] in
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
                    return names.filter { !$0.hasPrefix(".") }.sorted().map { (base as NSString).appendingPathComponent($0) }
                }
            } else {
                results = results.map { ($0 as NSString).appendingPathComponent(segment) }
            }
        }
        return results
    }

    /// Nearest folder at or above `path` that contains `.git`.
    public static func gitRoot(above path: String) -> String? {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        let fm = FileManager.default
        while true {
            if fm.fileExists(atPath: url.appendingPathComponent(".git").path) { return url.path }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { return nil }
            url = parent
        }
    }
}

extension Paths {
    static func pointsTo(_ path: String, _ target: String) -> Bool {
        if let real = Paths.realpath(path) { return real == Paths.realpath(target) }
        guard let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return false }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        return URL(fileURLWithPath: raw, relativeTo: parent).standardizedFileURL.path
            == URL(fileURLWithPath: target).standardizedFileURL.path
    }

}
