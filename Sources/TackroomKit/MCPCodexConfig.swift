import Foundation

enum MCPEnabled: String, Codable, Hashable, Sendable {
    case absent, on, off
}

struct MCPCodexConfig {
    struct Entry {
        var span: Range<Int>
        var enabledLine: Int?
        var enabled: MCPEnabled
        var standaloneComments: [Int]
        var body: String
    }

    let lines: [String]
    let newline: String

    init(_ text: String) {
        let pieces = text.components(separatedBy: "\n")
        lines = pieces.enumerated().compactMap { index, piece in
            if index < pieces.count - 1 { return piece + "\n" }
            return piece.isEmpty ? nil : piece
        }
        newline = text.contains("\r\n") ? "\r\n" : "\n"
    }

    static func keyPath(_ text: String, requireComparableKeys: Bool = false) -> [String]? {
        var parts: [String] = []
        var key = ""
        var valid = true
        func append() {
            let value = key.trimmingCharacters(in: .whitespaces)
            if let parsed = MiniTOML.parseString(value, requireKnownEscapes: requireComparableKeys) { parts.append(parsed) }
            else if value.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil { parts.append(value) }
            else { valid = false }
            key = ""
        }
        MiniTOML.walk(text) { _, character, quoted in
            if character == "." && !quoted { append() } else { key.append(character) }
            return true
        }
        append()
        return valid ? parts : nil
    }

    func entry(_ name: String) throws -> Entry? {
        let stripped = lines.map { MiniTOML.stripComment($0.trimmingCharacters(in: .newlines)).trimmingCharacters(in: .whitespaces) }
        let hidden = MiniTOML.continuationLines(stripped)
        var previous: [String] = []
        var start: Int?
        var end: Int?
        var enabledLine: Int?
        var enabled = MCPEnabled.absent
        var seen = Set<[String]>()
        var comments: [Int] = []
        for (index, line) in stripped.enumerated() {
            if hidden.contains(index) {
                // A backslash before a fence makes MiniTOML's closing line ambiguous.
                if lines[index].contains(#"\""""#) ||
                    (line.hasPrefix("[") && line.contains("mcp_servers")) { throw MCPWriteIssue.unsafeCodex }
                continue
            }
            if line.isEmpty {
                if start != nil && end == nil { comments.append(index) }
                continue
            }
            if line.hasPrefix("[") {
                let array = line.hasPrefix("[[") && line.hasSuffix("]]")
                guard line.hasSuffix("]"), let path = Self.keyPath(String(line.dropFirst(array ? 2 : 1).dropLast(array ? 2 : 1))) else {
                    throw MCPWriteIssue.unsafeCodex
                }
                previous = path
                if path.starts(with: ["mcp_servers", name]) {
                    guard !array, end == nil, seen.insert(path).inserted else { throw MCPWriteIssue.unsafeCodex }
                    if path.count == 2 {
                        guard start == nil else { throw MCPWriteIssue.unsafeCodex }
                        start = index
                    } else if start == nil { throw MCPWriteIssue.unsafeCodex }
                } else if start != nil && end == nil {
                    end = index
                }
                continue
            }
            if let (key, value) = Self.assignment(line) {
                let absolute = previous + key
                if absolute == ["mcp_servers"] ||
                    (absolute.starts(with: ["mcp_servers", name]) && !previous.starts(with: ["mcp_servers", name])) {
                    throw MCPWriteIssue.unsafeCodex
                }
                guard previous.starts(with: ["mcp_servers", name]) else { continue }
                guard key.count == 1, !value.hasPrefix("\"\"\""), !value.hasPrefix("'''") else { throw MCPWriteIssue.unsafeCodex }
                if previous.count == 2 && key == ["enabled"] {
                    guard enabledLine == nil, value == "true" || value == "false" else { throw MCPWriteIssue.unsafeCodex }
                    enabledLine = index
                    enabled = value == "true" ? .on : .off
                }
            } else if previous.starts(with: ["mcp_servers", name]) {
                throw MCPWriteIssue.unsafeCodex
            }
        }
        guard let start else { return nil }
        var stop = end ?? lines.count
        while stop > start + 1 && stripped[stop - 1].isEmpty && !hidden.contains(stop - 1) { stop -= 1 }
        let span = start..<stop
        return Entry(span: span, enabledLine: enabledLine, enabled: enabled,
                     standaloneComments: comments.filter(span.contains), body: lines[span].joined())
    }

    static func assignment(_ line: String, requireComparableKeys: Bool = false) -> ([String], String)? {
        var equals: String.Index?
        MiniTOML.walk(line) { index, character, quoted in
            guard character == "=", !quoted else { return true }
            equals = index
            return false
        }
        guard let equals, let key = keyPath(String(line[..<equals]), requireComparableKeys: requireComparableKeys) else { return nil }
        return (key, line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
    }

    func parsedTables() -> [TOMLTable] {
        MiniTOML.parse(lines.map { $0.trimmingCharacters(in: .newlines) }.joined(separator: "\n"))
    }

    /// MiniTOML is tolerant for inventory. Check each assignment before comparing a full entry.
    func comparableTables() throws -> [TOMLTable] {
        let tables = parsedTables()
        let stripped = lines.map { MiniTOML.stripComment($0.trimmingCharacters(in: .newlines)).trimmingCharacters(in: .whitespaces) }
        let continuation = MiniTOML.continuationLines(stripped)
        var keys = Set<String>()
        var table = 0
        for (index, line) in stripped.enumerated() where !line.isEmpty && !continuation.contains(index) {
            if line.hasPrefix("[") {
                guard line.hasSuffix("]"),
                      Self.keyPath(String(line.dropFirst().dropLast()), requireComparableKeys: true) != nil,
                      keys.count == tables[table].values.count, table + 1 < tables.count else {
                    throw MCPWriteIssue.invalidSnippet
                }
                table += 1
                keys.removeAll()
                continue
            }
            guard let (key, value) = Self.assignment(line, requireComparableKeys: true),
                  key.count == 1, keys.insert(key[0]).inserted else {
                throw MCPWriteIssue.invalidSnippet
            }
            var combined = value
            var next = index + 1
            while continuation.contains(next) { combined += " " + stripped[next]; next += 1 }
            guard let parsed = MiniTOML.parseValue(combined), MiniTOML.balanced(combined),
                  tables[table].values[key[0]] == parsed else {
                throw MCPWriteIssue.invalidSnippet
            }
            switch parsed {
            case .table(let values):
                let body = combined.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                let pairs = body.isEmpty ? [] : MiniTOML.splitTopLevel(body)
                let assignments = pairs.compactMap { Self.assignment($0, requireComparableKeys: true) }
                guard assignments.count == pairs.count, values.count == pairs.count,
                      Set(assignments.map(\.0)).count == pairs.count,
                      assignments.allSatisfy({ key, value in
                          key.count == 1 && Self.isComparableString(value)
                              && values[key[0]]?.string == MiniTOML.parseString(value)
                      }) else { throw MCPWriteIssue.invalidSnippet }
            case .strings:
                let body = combined.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                var items = MiniTOML.splitTopLevel(body).map { $0.trimmingCharacters(in: .whitespaces) }
                if items.last == "" { items.removeLast() }
                guard items.allSatisfy(Self.isComparableString) else { throw MCPWriteIssue.invalidSnippet }
            case .string:
                guard Self.isComparableString(combined) else { throw MCPWriteIssue.invalidSnippet }
            default: break
            }
        }
        guard table == tables.count - 1, keys.count == tables[table].values.count else {
            throw MCPWriteIssue.invalidSnippet
        }
        return tables
    }

    private static func isComparableString(_ text: String) -> Bool {
        MiniTOML.parseString(text, requireKnownEscapes: true) != nil
    }

    func toggling(_ entry: Entry, to enabled: MCPEnabled) throws -> String {
        var next = lines
        if let line = entry.enabledLine {
            if enabled == .absent {
                let raw = next[line]
                let code = MiniTOML.stripComment(raw)
                if code != raw {
                    let indentation = raw.prefix { $0 == " " || $0 == "\t" }
                    next[line] = String(indentation + raw.dropFirst(code.count))
                } else { next.remove(at: line) }
            } else {
                let raw = next[line]
                let code = MiniTOML.stripComment(raw)
                let old = entry.enabled == .on ? "true" : "false"
                guard let value = code.range(of: old, options: .backwards) else { throw MCPWriteIssue.unsafeCodex }
                next[line].replaceSubrange(value, with: enabled == .on ? "true" : "false")
            }
        } else if enabled != .absent {
            if !next[entry.span.lowerBound].hasSuffix("\n") && !next[entry.span.lowerBound].hasSuffix("\r\n") {
                throw MCPWriteIssue.unsafeCodex
            }
            next.insert("enabled = \(enabled == .on ? "true" : "false")" + newline, at: entry.span.lowerBound + 1)
        }
        return next.joined()
    }

    func removing(_ entry: Entry) -> String {
        let kept = Set(entry.standaloneComments)
        return lines.enumerated().filter { !entry.span.contains($0.offset) || kept.contains($0.offset) }.map(\.element).joined()
    }

    func appending(_ block: String) -> String {
        let current = lines.joined()
        let prefix: String
        if current.isEmpty { prefix = "" }
        else if lines.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            prefix = current.utf8.last == 10 ? "" : newline
        }
        else { prefix = current.utf8.last == 10 ? newline : newline + newline }
        return current + prefix + block.replacingOccurrences(of: "\n", with: newline) + newline
    }
}
