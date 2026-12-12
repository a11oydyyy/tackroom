import Foundation

/// A plain-text summary for bug reports: versions, which agents were found and
/// what their folders hold, as counts. No skill names, file contents, MCP
/// settings or secrets; the home folder and user name are replaced.
public enum Diagnostics {
    public static func report(results: [HarnessResult], managed: Int, updates: Int, drifted: Int, projects: Int,
                              mcp: [MCPServer], pendingRequests: Int, appVersion: String) -> String {
        var lines: [String] = []
        let os = ProcessInfo.processInfo.operatingSystemVersion
        lines.append("Tackroom \(appVersion)")
        lines.append("macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(machine())")
        lines.append("Language: \(Locale.preferredLanguages.first ?? "?")")
        lines.append("Test home (TACKROOM_HOME): \(ProcessInfo.processInfo.environment["TACKROOM_HOME"] == nil ? "no" : "yes")")
        lines.append("")
        lines.append("Skills managed: \(managed), with updates: \(updates), changed outside Tackroom: \(drifted)")
        lines.append("Registered projects: \(projects), pending agent requests: \(pendingRequests)")
        lines.append("")
        for r in results {
            let writes = r.adapter.writeDir.map { "writes \(scrub($0))" } ?? "read only"
            lines.append("\(r.adapter.name) [\(r.adapter.id)] installed: \(r.isInstalled ? "yes" : "no"), \(writes)")
            let user = r.placements.filter { !$0.isHarnessOwned }
            var states: [String: Int] = [:]
            for p in user { states[stateWord(p.state), default: 0] += 1 }
            lines.append("  skills: \(user.count) (" + states.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")"
                         + ", plugin/builtin: \(r.placements.count - user.count)")
            for root in r.roots {
                var note = root.exists ? "\(root.skillCount)" : "missing"
                if let error = root.error { note += ", error: \(scrub(error))" }
                if root.sameFolderAs != nil { note += ", same folder as another" }
                lines.append("  \(scrub(root.path)) — \(note)")
            }
            let servers = mcp.filter { $0.harnessID == r.adapter.id }
            if !servers.isEmpty {
                lines.append("  MCP servers: \(servers.count) (on \(servers.filter(\.enabled).count), with plain-text secrets \(servers.filter { !$0.plaintextSecrets.isEmpty }.count))")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Replaces the home folder and the user name wherever they appear.
    public static func scrub(_ text: String) -> String {
        var out = text
        let home = Paths.home.path
        if home.count > 1 { out = out.replacingOccurrences(of: home, with: "~") }
        let user = NSUserName()
        if user.count > 2 { out = out.replacingOccurrences(of: user, with: "<user>") }
        return out
    }

    private static func stateWord(_ state: LoadState) -> String {
        switch state {
        case .loaded: return "loaded"
        case .loadedDuplicate: return "duplicate"
        case .runtimeCandidate: return "candidate"
        case .shadowed: return "shadowed"
        case .hiddenByStub, .disabledStub, .disabledInConfig: return "off"
        case .notLoadable: return "not loadable"
        }
    }

    private static func machine() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var buffer = [UInt8](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}
