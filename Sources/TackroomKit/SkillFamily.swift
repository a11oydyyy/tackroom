import Foundation

/// Skills that came from the same place: one GitHub repository, one git
/// remote, or one agent plugin. The list uses it to light a skill's siblings
/// while the pointer rests on it.
public enum SkillFamily {
    /// The family of a skill, or nil when its origin is unknown or only its own
    /// (made here, copied from a folder).
    /// - Parameters:
    ///   - source: the lockfile source ("github:owner/repo", "git:<url>"), if managed.
    ///   - installedBy: the source skills.sh recorded for it, if any.
    ///   - paths: where its copies are, for skills that came with an agent plugin.
    public static func key(source: String?, installedBy: String? = nil, paths: [String] = []) -> String? {
        if let key = repository(source) ?? repository(installedBy) { return key }
        for path in paths { if let key = plugin(path) { return key } }
        return nil
    }

    /// 「github:owner/repo」 for GitHub (however it was written), 「git:host/path」 for other remotes.
    static func repository(_ source: String?) -> String? {
        guard var s = source?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        var github = false
        if s.hasPrefix("github:") {
            s = String(s.dropFirst(7)); github = true
        } else if s.hasPrefix("git:") {
            s = String(s.dropFirst(4))
        } else if !s.contains("://") {
            return nil
        }
        // A URL or scp-style address: keep host and path only.
        if let scheme = s.range(of: "://") { s = String(s[scheme.upperBound...]) }
        if let at = s.firstIndex(of: "@"), !s[..<at].contains("/") { s = String(s[s.index(after: at)...]) }
        s = s.replacingOccurrences(of: ":", with: "/").lowercased()
        var parts = s.split(separator: "/").map(String.init)
        if let last = parts.last, last.hasSuffix(".git") { parts[parts.count - 1] = String(last.dropLast(4)) }
        if parts.first == "github.com" { parts.removeFirst(); github = true }
        guard parts.count >= 2 else { return nil }
        return github ? "github:\(parts[0])/\(parts[1])" : "git:" + parts.joined(separator: "/")
    }

    /// 「plugin:<marketplace>/<plugin>」 for a copy inside an agent's plugin cache.
    static func plugin(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let i = parts.indices.dropLast(2).first(where: { parts[$0] == "plugins" && parts[$0 + 1] == "cache" }),
              i + 3 < parts.count else { return nil }
        return "plugin:\(parts[i + 2])/\(parts[i + 3])"
    }
}
