import Foundation

// MARK: - skills.sh

/// Reads `~/.agents/.skill-lock.json` (written by skills.sh) to learn where a skill came from.
public struct SkillsShLock: Sendable {
    var entries: [String: (source: String, path: String?)] = [:]

    public static func load(url: URL = Paths.home.appendingPathComponent(".agents/.skill-lock.json")) -> SkillsShLock {
        var lock = SkillsShLock()
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let skills = json["skills"] as? [String: [String: Any]] else { return lock }
        for (name, info) in skills {
            guard let source = info["source"] as? String else { continue }
            let type = info["sourceType"] as? String ?? "github"
            let skillPath = (info["skillPath"] as? String).map { ($0 as NSString).deletingLastPathComponent }
            lock.entries[name] = ((type == "github" ? "github:" : "") + source, skillPath)
        }
        return lock
    }

    public func source(for name: String) -> (source: String, path: String?)? { entries[name] }

    /// The git tree id skills.sh recorded for each skill's folder when it
    /// installed it (`skillFolderHash`).
    public static func folderTrees(url: URL = Paths.home.appendingPathComponent(".agents/.skill-lock.json")) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let skills = json["skills"] as? [String: [String: Any]] else { return [:] }
        return skills.compactMapValues { $0["skillFolderHash"] as? String }
    }
}
