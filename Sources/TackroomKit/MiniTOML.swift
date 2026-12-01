import Foundation

/// A tolerant reader for the small part of TOML Tackroom needs: tables,
/// arrays of tables, and string / bool / number / string-array values.
/// Lines it does not understand are skipped, so it can read large config
/// files written by other tools (for example `~/.codex/config.toml`).
public indirect enum TOMLValue: Sendable, Hashable {
    case string(String)
    case bool(Bool)
    case number(Double)
    case strings([String])
    /// An inline table: `{ KEY = "v", other = 1 }`.
    case table([String: TOMLValue])

    public var string: String? { if case .string(let s) = self { return s } else { return nil } }
    public var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }
    public var strings: [String]? { if case .strings(let a) = self { return a } else { return nil } }
    public var table: [String: TOMLValue]? { if case .table(let t) = self { return t } else { return nil } }
}

public struct TOMLTable: Sendable {
    /// Dotted header, e.g. `harness.codex` or `skills.config`.
    public var name: String
    public var isArrayItem: Bool
    public var values: [String: TOMLValue]
    var sourceName: String? = nil
    var sourceValues: [String: TOMLValue] = [:]
}

public enum MiniTOML {
    public static func parse(_ text: String) -> [TOMLTable] {
        parse(text, preservingKeys: false)
    }

    static func parse(_ text: String, preservingKeys: Bool) -> [TOMLTable] {
        var tables: [TOMLTable] = [TOMLTable(name: "", isArrayItem: false, values: [:])]
        var lines = text.components(separatedBy: "\n")[...]
        while let rawLine = lines.popFirst() {
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[[") && line.hasSuffix("]]") {
                let name = String(line.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                tables.append(TOMLTable(name: unquoteKey(name), isArrayItem: true, values: [:], sourceName: preservingKeys ? name : nil))
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                tables.append(TOMLTable(name: unquoteKey(name), isArrayItem: false, values: [:], sourceName: preservingKeys ? name : nil))
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let sourceKey = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let key = unquoteKey(sourceKey)
            var valueText = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)

            // Multi-line strings and arrays: gather lines until they close.
            if valueText.hasPrefix("\"\"\"") || valueText.hasPrefix("'''") {
                let fence = String(valueText.prefix(3))
                if valueText.dropFirst(3).contains(fence) == false {
                    while let next = lines.popFirst() { if next.contains(fence) { break } }
                }
                continue
            }
            if valueText.hasPrefix("[") || valueText.hasPrefix("{") {
                while !balanced(valueText), let next = lines.popFirst() {
                    valueText += " " + stripComment(next).trimmingCharacters(in: .whitespaces)
                }
            }
            if let value = parseValue(valueText) {
                tables[tables.count - 1].values[key] = value
                if preservingKeys { tables[tables.count - 1].sourceValues[sourceKey] = value }
            }
        }
        return tables
    }

    /// A basic string that reads back the same, control characters included.
    static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// Lines that continue a value begun on an earlier line (multi-line
    /// strings and arrays), read the way `parse` reads them. Text on these
    /// lines is never a table header or a key.
    static func continuationLines(_ lines: [String]) -> Set<Int> {
        var hidden: Set<Int> = []
        var i = 0
        while i < lines.count {
            let line = stripComment(lines[i]).trimmingCharacters(in: .whitespaces)
            i += 1
            guard !line.isEmpty, !line.hasPrefix("["), let eq = line.firstIndex(of: "=") else { continue }
            var valueText = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if valueText.hasPrefix("\"\"\"") || valueText.hasPrefix("'''") {
                let fence = String(valueText.prefix(3))
                if valueText.dropFirst(3).contains(fence) == false {
                    while i < lines.count { hidden.insert(i); let closes = lines[i].contains(fence); i += 1; if closes { break } }
                }
                continue
            }
            if valueText.hasPrefix("[") || valueText.hasPrefix("{") {
                while !balanced(valueText), i < lines.count {
                    hidden.insert(i)
                    valueText += " " + stripComment(lines[i]).trimmingCharacters(in: .whitespaces)
                    i += 1
                }
            }
        }
        return hidden
    }

    static func parseValue(_ text: String) -> TOMLValue? {
        if text == "true" { return .bool(true) }
        if text == "false" { return .bool(false) }
        if let s = parseString(text) { return .string(s) }
        if text.hasPrefix("[") && text.hasSuffix("]") {
            let inner = text.dropFirst().dropLast()
            var items: [String] = []
            for part in splitTopLevel(String(inner)) {
                let trimmed = part.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                guard let s = parseString(trimmed) else { return nil }
                items.append(s)
            }
            return .strings(items)
        }
        if text.hasPrefix("{") && text.hasSuffix("}") {
            var table: [String: TOMLValue] = [:]
            for part in splitTopLevel(String(text.dropFirst().dropLast())) {
                guard let eq = part.firstIndex(of: "=") else { continue }
                let key = unquoteKey(String(part[..<eq]).trimmingCharacters(in: .whitespaces))
                if let v = parseValue(String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespaces)) { table[key] = v }
            }
            return .table(table)
        }
        if let d = Double(text.replacingOccurrences(of: "_", with: "")) { return .number(d) }
        return nil
    }

    static func parseString(_ text: String, requireKnownEscapes: Bool = false) -> String? {
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\""), closingQuote(text) == text.index(before: text.endIndex) {
            var out = ""
            var escaped = false
            var chars = text.dropFirst().dropLast()[...]
            while let ch = chars.popFirst() {
                if escaped {
                    escaped = false
                    switch ch {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    case "\\", "\"": out.append(ch)
                    case "u", "U":
                        let n = ch == "u" ? 4 : 8
                        let hex = String(chars.prefix(n))
                        chars = chars.dropFirst(n)
                        if let v = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(v),
                           !requireKnownEscapes || hex.count == n {
                            out.unicodeScalars.append(scalar)
                        } else if requireKnownEscapes { return nil }
                    default:
                        if requireKnownEscapes { return nil }
                        out.append(ch)
                    }
                } else if ch == "\\" {
                    escaped = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }
        if text.count >= 2, text.hasPrefix("'"), text.hasSuffix("'"),
           !requireKnownEscapes || closingQuote(text) == text.index(before: text.endIndex) {
            return String(text.dropFirst().dropLast())
        }
        return nil
    }

    /// Where the string that opens `text` closes (backslash escapes count in "…").
    static func closingQuote(_ text: String) -> String.Index? {
        guard let q = text.first, q == "\"" || q == "'" else { return nil }
        var escaped = false
        var i = text.index(after: text.startIndex)
        while i < text.endIndex {
            let ch = text[i]
            if escaped { escaped = false } else if q == "\"" && ch == "\\" { escaped = true } else if ch == q { return i }
            i = text.index(after: i)
        }
        return nil
    }

    /// Walks `text`, telling `visit` for every character whether it sits
    /// inside a quoted string (escapes in "…" included).
    static func walk(_ text: String, _ visit: (String.Index, Character, Bool) -> Bool) {
        var inString: Character? = nil
        var escaped = false
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            var quoted = inString != nil
            if let q = inString {
                if escaped { escaped = false } else if q == "\"" && ch == "\\" { escaped = true } else if ch == q { inString = nil }
            } else if ch == "\"" || ch == "'" {
                inString = ch
                quoted = true
            }
            if !visit(i, ch, quoted) { return }
            i = text.index(after: i)
        }
    }

    /// `a."b.c".d` → `a.b.c.d`, keeping dots inside quotes as part of the name.
    static func unquoteKey(_ key: String) -> String {
        var parts: [String] = []
        var current = ""
        walk(key) { _, ch, quoted in
            if ch == "." && !quoted { parts.append(current); current = "" } else { current.append(ch) }
            return true
        }
        parts.append(current)
        return parts.map { part -> String in
            let p = part.trimmingCharacters(in: .whitespaces)
            return parseString(p) ?? p
        }
        .joined(separator: ".")
    }

    static func stripComment(_ line: String) -> String {
        var cut: String.Index?
        walk(line) { i, ch, quoted in
            if ch == "#" && !quoted { cut = i; return false }
            return true
        }
        return cut.map { String(line[..<$0]) } ?? line
    }

    static func balanced(_ text: String) -> Bool {
        var depth = 0
        walk(text) { _, ch, quoted in
            if !quoted { if ch == "[" || ch == "{" { depth += 1 } else if ch == "]" || ch == "}" { depth -= 1 } }
            return true
        }
        return depth <= 0
    }

    static func splitTopLevel(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var nest = 0
        walk(text) { _, ch, quoted in
            if !quoted {
                if ch == "[" || ch == "{" { nest += 1 } else if ch == "]" || ch == "}" { nest -= 1 }
                if ch == "," && nest == 0 { parts.append(current); current = ""; return true }
            }
            current.append(ch)
            return true
        }
        parts.append(current)
        return parts
    }
}

// MARK: - adapters.toml

public enum AdapterConfig {
    /// `~/.tackroom/adapters.toml`. Each `[harness.<id>]` table replaces the
    /// folders of a built-in agent, or adds a new agent.
    public static var defaultURL: URL {
        Paths.home.appendingPathComponent(".tackroom/adapters.toml")
    }

    /// The agents on this Mac: built-in ones that are installed, plus any
    /// that `adapters.toml` adds or changes.
    public static func load(from url: URL = defaultURL, base: [HarnessAdapter] = DefaultAdapters.all) -> [HarnessAdapter] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return base.filter(\.isPresent) }
        return apply(MiniTOML.parse(text), to: base).filter(\.isPresent)
    }

    /// The folder set with `main_dir` for one agent, if any. Like `apply`,
    /// a later table of the same name wins.
    public static func mainDir(_ id: String, url: URL = defaultURL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return MiniTOML.parse(text).last { $0.name == "harness.\(id)" && !$0.isArrayItem && $0.values["main_dir"] != nil }?
            .values["main_dir"]?.string
    }

    /// Sets (or with nil, removes) `main_dir` for one agent, keeping the rest
    /// of the file as written. A file that exists but cannot be read stops
    /// here, so other agents' settings are never written over.
    public static func setMainDir(_ id: String, to path: String?, url: URL = defaultURL) throws {
        var text = ""
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            // No file yet: start from nothing.
        }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let name = "harness.\(id)"
        if let path, isDiskRoot(path) {
            throw TackroomError.invalid(L("不能把整個磁碟設為 skill 資料夾，請選一個資料夾。"))
        }
        let value = path.map { "main_dir = " + MiniTOML.quote($0) }
        var hidden = MiniTOML.continuationLines(lines)

        /// The table a line opens, read the way `MiniTOML.parse` reads it.
        func header(_ index: Int) -> (name: String, array: Bool)? {
            if hidden.contains(index) { return nil }
            let line = lines[index]
            let t = MiniTOML.stripComment(line).trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[[") && t.hasSuffix("]]") {
                return (MiniTOML.unquoteKey(String(t.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)), true)
            }
            if t.hasPrefix("[") && t.hasSuffix("]") {
                return (MiniTOML.unquoteKey(String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)), false)
            }
            return nil
        }
        func isMainDirKey(_ index: Int) -> Bool {
            if hidden.contains(index) { return false }
            let t = MiniTOML.stripComment(lines[index])
            guard let eq = t.firstIndex(of: "=") else { return false }
            return MiniTOML.unquoteKey(String(t[..<eq]).trimmingCharacters(in: .whitespaces)) == "main_dir"
        }
        func tableEnd(after start: Int) -> Int {
            ((start + 1)..<lines.count).first { header($0) != nil } ?? lines.count
        }

        // Every table of this name loses its `main_dir`; the first one gets the new value.
        // Line numbers shift as lines go: remove from the bottom up, then
        // work out the hidden lines again.
        let starts = lines.indices.filter { header($0).map { $0.name == name && !$0.array } ?? false }
        var removals: [Int] = []
        for start in starts {
            let end = tableEnd(after: start)
            for key in ((start + 1)..<end).filter(isMainDirKey) {
                // The key, and the lines its value runs on to.
                var last = key
                while hidden.contains(last + 1) { last += 1 }
                removals += Array(key...last)
            }
        }
        for i in removals.sorted(by: >) { lines.remove(at: i) }
        hidden = MiniTOML.continuationLines(lines)
        let firstStart = lines.indices.first { header($0).map { $0.name == name && !$0.array } ?? false }
        if let start = firstStart, let value { lines.insert(value, at: start + 1) }
        hidden = MiniTOML.continuationLines(lines)
        // Drop tables of this name left with nothing at all (comments are kept).
        for start in lines.indices.filter({ header($0).map { $0.name == name && !$0.array } ?? false }).reversed() {
            let end = tableEnd(after: start)
            if lines[(start + 1)..<end].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                lines.removeSubrange(start..<end)
                hidden = MiniTOML.continuationLines(lines)
            }
        }
        if starts.isEmpty, let value {
            if let last = lines.last, !last.isEmpty { lines.append("") }
            lines += ["[\(name)]", value]
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// `~` expanded, `.` and `..` and a trailing `/` taken out, so two ways of
    /// writing one folder compare equal.
    public static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: Paths.expand(path)).standardizedFileURL.path
    }

    /// The top of a disk (`/`, `/Volumes/<disk>`, or any volume's mount
    /// point): never a skill folder, since agents would walk the whole disk.
    static func isDiskRoot(_ path: String) -> Bool {
        // As written (a disk not plugged in yet), then where a link really leads.
        for p in [normalized(path), Paths.realpath(normalized(path))].compactMap({ $0 }) {
            if p == "/" { return true }
            let parts = p.split(separator: "/")
            if parts.count == 2, parts[0] == "Volumes" { return true }
            if (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.isVolumeKey]).isVolume) == true { return true }
        }
        return false
    }

    public static func apply(_ tables: [TOMLTable], to base: [HarnessAdapter]) -> [HarnessAdapter] {
        var adapters = base
        for table in tables where table.name.hasPrefix("harness.") {
            let id = String(table.name.dropFirst("harness.".count))
            let v = table.values
            var adapter = adapters.first(where: { $0.id == id })
                ?? HarnessAdapter(id: id, name: id, roots: [], sameName: .lowestRankWins, accentHex: "#8E8E93")
            if let name = v["name"]?.string { adapter.name = name; adapter.shortName = v["short_name"]?.string ?? name }
            if let rule = v["same_name"]?.string { adapter.sameName = rule == "lists_all" ? .listsAll : .lowestRankWins }
            if let app = v["app"]?.string { adapter.appPath = app }
            if let color = v["color"]?.string { adapter.accentHex = color }
            if let flat = v["flat_markdown"]?.bool { adapter.acceptsFlatMarkdown = flat }
            if let write = v["write_dir"]?.string { adapter.writeDir = write.isEmpty ? nil : write }
            if let write = v["project_write_dir"]?.string { adapter.projectWriteDir = write.isEmpty ? nil : write }
            if let files = v["mcp_files"]?.strings { adapter.mcpFiles = files }
            if let files = v["mcp_project_files"]?.strings { adapter.mcpProjectFiles = files }
            if let files = v["mcp_plugin_files"]?.strings { adapter.mcpPluginFiles = files }

            let keys = ["global_dirs", "legacy_dirs", "builtin_dirs", "project_dirs"]
            if keys.contains(where: { v[$0] != nil }) {
                let globalFirst = v["global_first"]?.bool ?? false
                func ranked(_ key: String, _ scope: RootScope, _ role: RootRole, _ base: Int) -> [SkillRoot] {
                    (v[key]?.strings ?? []).enumerated().map { SkillRoot($1, scope, rank: base + $0, role: role) }
                }
                let g = globalFirst ? 10 : 100
                let p = globalFirst ? 100 : 10
                adapter.roots = ranked("project_dirs", .project, .user, p)
                    + ranked("global_dirs", .global, .user, g)
                    + ranked("legacy_dirs", .global, .legacy, g + 30)
                    + ranked("builtin_dirs", .global, .builtin, g + 40)
            }
            // `main_dir`: the agent's own global folder lives somewhere else.
            // Folders inside it (Codex's `skills/.system`) move along; folders
            // other agents share stay where they are.
            if let main = v["main_dir"]?.string, !main.isEmpty, !isDiskRoot(main), let primary = adapter.mainDir {
                let old = normalized(primary)
                let new = main.count > 1 && main.hasSuffix("/") ? String(main.dropLast()) : main
                for i in adapter.roots.indices where adapter.roots[i].scope == .global {
                    let path = normalized(adapter.roots[i].path)
                    if path == old {
                        adapter.roots[i].path = new
                    } else if path.hasPrefix(old + "/") {
                        adapter.roots[i].path = new + path.dropFirst(old.count)
                    }
                }
                if adapter.writeDir != nil { adapter.writeDir = new } else { adapter.ownDir = new }
            }
            if let index = adapters.firstIndex(where: { $0.id == id }) {
                adapters[index] = adapter
            } else {
                adapters.append(adapter)
            }
        }
        return adapters
    }
}

// MARK: - Codex per-skill switches

public enum CodexConfig {
    /// Paths turned off with `[[skills.config]] enabled = false` in `~/.codex/config.toml`.
    public static func disabledSkillFiles(configURL: URL = Paths.home.appendingPathComponent(".codex/config.toml")) -> Set<String> {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return [] }
        var result: Set<String> = []
        for table in MiniTOML.parse(text) where table.isArrayItem && table.name == "skills.config" {
            guard let path = table.values["path"]?.string, table.values["enabled"]?.bool == false else { continue }
            let expanded = Paths.expand(path)
            result.insert(expanded)
            result.insert(Paths.realpath(expanded) ?? expanded)
        }
        return result
    }
}
