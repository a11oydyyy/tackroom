import Foundation

/// Metadata follows the owner of the files, even when a different agent reads a link to them.
public struct SkillPlugin: Hashable, Sendable, Identifiable {
    public let harnessID: String
    public let name: String
    public let marketplace: String
    public let version: String?
    public let enabled: Bool?
    public let directory: String

    public var id: String { "plugin:\(harnessID)/\(marketplace)/\(name)" }

    /// Keep Claude Code's existing invocation names. Other plugin rows need a separate
    /// key from the unqualified skill the user can install and edit independently.
    func qualified(_ skill: String) -> String {
        if harnessID == DefaultAdapters.claudeCode.id { return name + ":" + skill }
        let origin = marketplace.isEmpty ? harnessID : marketplace
        return name + "@" + origin + ":" + skill
    }

    static let codexCache = "~/.codex/plugins/cache"
    static let antigravityFolder = "~/.gemini/config/plugins"

    /// Codex records the enabled plugin IDs in config.toml and retains old versions.
    /// Both the MCP and skill inventories must select the same installation.
    static func codex(cache: String, config: String) -> [Self] {
        guard let text = try? String(contentsOfFile: config, encoding: .utf8) else { return [] }
        var result: [Self] = []
        for table in MiniTOML.parse(text) where table.name.hasPrefix("plugins.") && table.values["enabled"]?.bool == true {
            let parts = table.name.dropFirst("plugins.".count).components(separatedBy: "@")
            guard parts.count == 2, parts.allSatisfy(SkillName.isSafe) else { continue }
            let folder = URL(fileURLWithPath: cache).appendingPathComponent(parts[1]).appendingPathComponent(parts[0])
            let versions = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                         options: [.skipsHiddenFiles])) ?? []
            let latest = versions.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                .max { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
            guard let latest else { continue }
            let manifest = manifest(at: latest.path, subdirectory: ".codex-plugin")
            result.append(Self(harnessID: DefaultAdapters.codex.id, name: parts[0], marketplace: parts[1],
                               version: manifest?.version ?? latest.lastPathComponent, enabled: true, directory: latest.path))
        }
        return result
    }

    private struct Manifest: Decodable {
        let name: String?
        let version: String?
    }

    private static func manifest(at directory: String, subdirectory: String) -> Manifest? {
        for path in [subdirectory + "/plugin.json", "plugin.json"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent(path)
            guard let data = try? Data(contentsOf: url) else { continue }
            if let manifest = try? JSONDecoder().decode(Manifest.self, from: data) { return manifest }
        }
        return nil
    }

    static func antigravity(directory: String) -> Self {
        let manifest = manifest(at: directory, subdirectory: ".antigravity-plugin")
        // A manifest's 'disabled' flag is only an install default. User choices can override it.
        return Self(harnessID: DefaultAdapters.antigravity.id,
                    name: manifest?.name ?? (directory as NSString).lastPathComponent,
                    marketplace: "", version: manifest?.version, enabled: nil, directory: directory)
    }
}

public extension SkillGroup {
    var plugin: SkillPlugin? { isHarnessOwned ? placements.first?.plugin : nil }
}

/// The trust boundary is the plugin directory itself, including disabled plugins
/// and old cache entries which may still be reached through a user's symlink.
struct PluginLocations {
    private let bases: [(id: String, path: String)]

    private let aliases: [(resolved: String, origin: String)]

    init(home: URL = Paths.home, resolvingInstallations: Bool = false) {
        let folders = [(DefaultAdapters.claudeCode.id, ClaudePlugins.cacheDir),
                       (DefaultAdapters.codex.id, SkillPlugin.codexCache),
                       (DefaultAdapters.antigravity.id, SkillPlugin.antigravityFolder)]
        bases = folders.flatMap { id, folder -> [(String, String)] in
            let path = home.appendingPathComponent(String(folder.dropFirst(2))).path
            guard let real = Paths.realpath(path), real != path else { return [(id, path)] }
            return [(id, path), (id, real)]
        }
        // An individual plugin installation or its skills directory can also
        // point outside the cache. Resolve these once per scan or transaction.
        var additional: [(String, String)] = []
        if resolvingInstallations {
            for (id, folder) in folders {
                let location = home.appendingPathComponent(String(folder.dropFirst(2))).path
                guard let base = Paths.realpath(location) else { continue }
                let pattern = id == DefaultAdapters.antigravity.id ? "/*" : "/*/*/*"
                for directory in Paths.glob(base + pattern) {
                    for path in [directory, directory + "/skills"] {
                        if let real = Paths.realpath(path), real != path { additional.append((real, path)) }
                    }
                }
            }
        }
        aliases = additional
    }

    func contains(_ path: String) -> Bool {
        bases.contains { path == $0.path || path.hasPrefix($0.path + "/") }
            || aliases.contains { path == $0.resolved || path.hasPrefix($0.resolved + "/") }
    }

    /// Some managers expose only SKILL.md through a symlink inside a real
    /// folder. Moving that folder would silently take over their entry point.
    func linkedHeaderOwner(in path: String) -> SkillPlugin? {
        let header = path + "/SKILL.md"
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: header)) != nil,
              let destination = Paths.realpath(header) else { return nil }
        return owner(of: destination)
    }

    func owner(of input: String) -> SkillPlugin? {
        let alias = aliases.first { input == $0.resolved || input.hasPrefix($0.resolved + "/") }
        let path = alias.map { $0.origin + String(input.dropFirst($0.resolved.count)) } ?? input
        guard let base = bases.first(where: { path.hasPrefix($0.path + "/") }) else { return nil }
        let parts = path.dropFirst(base.path.count + 1).split(separator: "/").map(String.init)
        if base.id == DefaultAdapters.antigravity.id, let name = parts.first {
            return SkillPlugin.antigravity(directory: base.path + "/" + name)
        }
        guard parts.count >= 3 else { return nil }
        return SkillPlugin(harnessID: base.id, name: parts[1], marketplace: parts[0], version: parts[2],
                           enabled: nil, directory: base.path + "/" + parts.prefix(3).joined(separator: "/"))
    }
}
