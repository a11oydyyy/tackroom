import Foundation

// MARK: - Claude Code plugins

/// The plugins Claude Code has installed for the user (`~/.claude/plugins`),
/// read only: which are on, where each lives, and the marketplace it came from.
/// Their skills are Claude Code's to manage; Tackroom only shows them.
public struct ClaudePlugins: Sendable, Equatable {
    public struct Plugin: Sendable, Equatable {
        /// `codex@openai-codex`
        public var id: String
        public var name: String
        public var marketplace: String
        /// `owner/repo` of the marketplace, when it is on GitHub.
        public var repo: String?
        public var version: String?
        public var installedAt: Date?
        /// Its folder, fully resolved.
        public var path: String
    }

    public var plugins: [Plugin] = []

    /// Where Claude Code keeps downloaded plugins; the adapter's plugin root points in here.
    public static let cacheDir = "~/.claude/plugins/cache"
    /// The files that decide which plugins are installed and on.
    public static let inputs = ["~/.claude/plugins/installed_plugins.json", "~/.claude/settings.json"]

    public static func load() -> ClaudePlugins {
        let base = URL(fileURLWithPath: Paths.expand("~/.claude/plugins"))
        func json(_ url: URL) -> [String: Any]? {
            (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        guard let installed = json(base.appendingPathComponent("installed_plugins.json"))?["plugins"] as? [String: [[String: Any]]]
        else { return ClaudePlugins() }
        let markets = json(base.appendingPathComponent("known_marketplaces.json")) ?? [:]
        // Turned off in settings = not loaded. Missing from settings = on (Claude Code's default).
        let enabled = json(URL(fileURLWithPath: Paths.expand("~/.claude/settings.json")))?["enabledPlugins"] as? [String: Bool] ?? [:]
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result = ClaudePlugins()
        for (id, installs) in installed.sorted(by: { $0.key < $1.key }) where enabled[id] != false {
            // Only the user's own installs: a project's plugins load only in that project.
            guard let install = installs.first(where: { ($0["scope"] as? String ?? "user") == "user" }),
                  let path = install["installPath"] as? String, let real = Paths.realpath(path) else { continue }
            let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
            let market = parts.count > 1 ? parts[1] : ""
            let source = (markets[market] as? [String: Any])?["source"] as? [String: Any]
            let repo = (source?["source"] as? String == "github") ? source?["repo"] as? String : nil
            let date = (install["installedAt"] as? String).flatMap { dates.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            result.plugins.append(Plugin(id: id, name: parts[0], marketplace: market, repo: repo,
                                         version: install["version"] as? String, installedAt: date, path: real))
        }
        return result
    }

    /// The `skills` folders of the plugins that are on.
    public var skillRoots: [String] { plugins.map { ($0.path as NSString).appendingPathComponent("skills") } }

    /// The plugin a file or folder belongs to.
    public func plugin(containing path: String) -> Plugin? {
        let real = Paths.realpath(path) ?? path
        return plugins.first { real == $0.path || real.hasPrefix($0.path + "/") }
    }

    /// Whether a skill folder an agent reads is one of Claude Code's plugin folders.
    public static func isPluginRoot(_ root: SkillRoot) -> Bool {
        root.role == .builtin && root.path.hasPrefix(cacheDir + "/")
    }
}

// MARK: - Origin

/// Where a skill not managed by Tackroom came from, worked out from what the
/// tools that put it there left on this Mac. Nothing is fetched and nothing
/// is written: a skill without any record says so.
public enum SkillProvenance: Sendable, Equatable {
    /// `npx skills add`: skills.sh recorded the repository.
    case skillsSh(repo: String, path: String?, installedAt: Date?)
    /// Came with a Claude Code plugin.
    case claudePlugin(ClaudePlugins.Plugin)
    case plugin(SkillPlugin)
    /// Shipped by the agent itself.
    case bundled(harnessID: String)
    /// The folder is a git checkout of this remote.
    case git(remote: String)
    /// A link to a folder elsewhere on this Mac.
    case link(target: String)
    /// What the user wrote down.
    case marked(text: String, date: Date)
    /// No record anywhere; the date its files first appeared, when known.
    case unknown(firstSeen: Date?)

    /// The web page of the repository, when there is one.
    public var url: URL? {
        switch self {
        case .skillsSh(let repo, let path, _):
            var s = "https://github.com/" + repo
            if let path, !path.isEmpty { s += "/tree/HEAD/" + path }
            return URL(string: s)
        case .claudePlugin(let plugin):
            return plugin.repo.flatMap { URL(string: "https://github.com/" + $0) }
        case .git(let remote):
            return Self.webURL(remote)
        case .marked(let text, _):
            let first = text.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            return first.hasPrefix("http://") || first.hasPrefix("https://") ? URL(string: first) : nil
        default:
            return nil
        }
    }

    /// When the installing tool put it here, if it said.
    public var installedAt: Date? {
        switch self {
        case .skillsSh(_, _, let date): date
        case .claudePlugin(let plugin): plugin.installedAt
        default: nil
        }
    }

    /// Whether the user may write down where it came from (there is no record that says).
    public var canMark: Bool {
        switch self {
        case .git, .link, .marked, .unknown: true
        default: false
        }
    }

    /// `git@github.com:o/r.git` and `https://github.com/o/r.git` → `https://github.com/o/r`.
    static func webURL(_ remote: String) -> URL? {
        var s = remote.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("git@"), let colon = s.firstIndex(of: ":") {
            s = "https://" + s[s.index(s.startIndex, offsetBy: 4)..<colon] + "/" + s[s.index(after: colon)...]
        }
        guard s.hasPrefix("https://") || s.hasPrefix("http://") else { return nil }
        if s.hasSuffix(".git") { s.removeLast(4) }
        // Drop a user name or token before the host.
        if var parts = URLComponents(string: s) { parts.user = nil; parts.password = nil; return parts.url }
        return nil
    }

    /// `owner/repo` for a GitHub remote, else the remote without its scheme.
    public static func shortRemote(_ remote: String) -> String {
        guard let url = webURL(remote) else { return remote }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return url.host == "github.com" ? path : (url.host ?? "") + "/" + path
    }
}

/// Everything the origins are read from, loaded once per scan.
public struct ProvenanceRecords: Sendable {
    var skillsSh: [String: (repo: String, path: String?, date: Date?)] = [:]
    public var plugins: ClaudePlugins

    public static func load() -> ProvenanceRecords {
        var records = ProvenanceRecords(plugins: ClaudePlugins.load())
        let url = URL(fileURLWithPath: Paths.expand("~/.agents/.skill-lock.json"))
        if let data = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let skills = json["skills"] as? [String: [String: Any]] {
            let dates = ISO8601DateFormatter()
            dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            for (name, info) in skills {
                // Only GitHub sources name a repository worth showing.
                guard let source = info["source"] as? String, (info["sourceType"] as? String ?? "github") == "github" else { continue }
                let path = (info["skillPath"] as? String).map { ($0 as NSString).deletingLastPathComponent }
                let date = (info["installedAt"] as? String).flatMap { dates.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
                records.skillsSh[name] = (source, path, date)
            }
        }
        return records
    }

    /// The origin of an unmanaged skill. Records the installing tool kept come
    /// first; the user's own mark comes before guesses from the folder itself.
    public func origin(of group: SkillGroup, mark: SkillNotes.Note?) -> SkillProvenance {
        let copies = group.placements.map(\.copy)
        for copy in copies {
            if let plugin = plugins.plugin(containing: copy.resolvedPath ?? copy.entryPath) { return .claudePlugin(plugin) }
        }
        if let plugin = group.plugin { return .plugin(plugin) }
        if group.isHarnessOwned, let first = group.placements.first { return .bundled(harnessID: first.harnessID) }
        // skills.sh installs globally; a project's own copy is not what it recorded.
        if !group.hasProjectCopy, let hit = skillsSh[group.name] {
            return .skillsSh(repo: hit.repo, path: hit.path, installedAt: hit.date)
        }
        if let mark { return .marked(text: mark.text, date: mark.date) }
        let globals = group.placements.filter { $0.scope == .global && !$0.copy.isBrokenLink }.map(\.copy)
        for copy in globals {
            if let remote = Self.gitRemote(of: copy) { return .git(remote: remote) }
        }
        let home = Paths.home.path
        for copy in globals where copy.isSymlink {
            guard let target = copy.resolvedPath else { continue }
            // A link into another agent's folder only says which folder, not where it came from.
            if !Self.agentFolders.contains(where: { target.hasPrefix(Paths.expand($0) + "/") }), target != home {
                return .link(target: target)
            }
        }
        let firstSeen = copies.compactMap { copy -> Date? in
            let path = copy.resolvedPath ?? copy.entryPath
            return (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
        }.min()
        return .unknown(firstSeen: firstSeen)
    }

    /// Folders agents and tools keep skills in, which are not a source in themselves.
    static let agentFolders = ["~/.agents", "~/.agent", "~/.claude", "~/.codex", "~/.gemini", "~/.cursor", "~/.dsh",
                               "~/.config/opencode", "~/.copilot", "~/.config/devin", "~/.tackroom",
                               "~/.openclaw", "~/.hermes", "~/.cline", "~/.kiro", "~/.factory", "~/.config/agents", "~/.roo",
                               "~/.kilo", "~/.qwen", "~/.trae", "~/.config/goose", "~/.augment", "~/.junie", "~/.continue",
                               "~/.config/crush", "~/.openhands", "~/.qoder", "~/.vibe"]

    /// The `origin` remote of the git checkout the skill's folder is in: the
    /// folder itself or a folder above it, but never the home folder or an
    /// agent's own folder (a dotfiles repository says nothing about one skill),
    /// unless the checkout is the skill's folder itself.
    static func gitRemote(of copy: SkillCopy) -> String? {
        guard let folder = copy.resolvedPath, !copy.isFlatFile,
              let root = Paths.gitRoot(above: folder) else { return nil }
        let home = Paths.home.path
        let own = (Paths.realpath(root) ?? root) == (Paths.realpath(folder) ?? folder)
        guard root != home, root != "/",
              own || !agentFolders.contains(where: { root == Paths.expand($0) || root.hasPrefix(Paths.expand($0) + "/") }) else { return nil }
        let gitPath = (root as NSString).appendingPathComponent(".git")
        var config = (gitPath as NSString).appendingPathComponent("config")
        // A worktree or submodule: `.git` is a file that names the real folder.
        if let pointer = try? String(contentsOfFile: gitPath, encoding: .utf8), pointer.hasPrefix("gitdir:") {
            let dir = pointer.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = dir.hasPrefix("/") ? dir : (root as NSString).appendingPathComponent(dir)
            let common = (resolved as NSString).appendingPathComponent("commondir")
            if let shared = try? String(contentsOfFile: common, encoding: .utf8) {
                let s = shared.trimmingCharacters(in: .whitespacesAndNewlines)
                config = ((s.hasPrefix("/") ? s : (resolved as NSString).appendingPathComponent(s)) as NSString).appendingPathComponent("config")
            } else {
                config = (resolved as NSString).appendingPathComponent("config")
            }
        }
        guard let text = try? String(contentsOfFile: config, encoding: .utf8) else { return nil }
        var inOrigin = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inOrigin = line == "[remote \"origin\"]"; continue }
            if inOrigin, line.hasPrefix("url") {
                let value = line.drop { $0 != "=" }.dropFirst().trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }
}
