import Foundation

public struct LineDiff: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case same, removed, added }
    public var kind: Kind
    public var text: String
    public var oldNumber: Int?
    public var newNumber: Int?
}

public struct FileChange: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Encodable { case added, removed, modified }
    public var id: String { path }
    public var path: String
    public var kind: Kind
    /// nil for binary or very large files.
    public var lines: [LineDiff]?
    public var risks: [RiskFinding]
    var withheld = false
    public var isUnanalysed: Bool { lines == nil }
    public var severity: RiskSeverity { risks.map(\.severity).max() ?? .none }
    public var isInIgnoredPath: Bool { Differ.isIgnoredPath(path) }
}

public enum Differ {
    static let maxLines = 4000
    static let maxReviewBytes = 1024 * 1024

    static func isIgnoredPath(_ path: String) -> Bool {
        path.split(separator: "/").contains { Scanner.isIgnored(String($0)) }
    }

    /// Files that differ between two skill folders, riskiest first. Links
    /// inside a skill count as entries too (shown as 「捷徑 → 目標」), so
    /// a new link to a private file can't slip through as「沒有變更」.
    public static func compare(old: String, new: String) -> [FileChange] {
        let oldFiles = files(in: old, includingIgnored: true), newFiles = files(in: new, includingIgnored: true)
        return compare(paths: Set(oldFiles.keys).union(newFiles.keys), audience: .app) { path in
            let a = oldFiles[path].map {
                ReviewFile(content: .bytes($0), executable: executable(old, path))
            }
            let b = newFiles[path].map {
                ReviewFile(content: .bytes($0), executable: executable(new, path), runnable: linkTarget($0) == nil
                           && FileManager.default.isExecutableFile(atPath: (new as NSString).appendingPathComponent(path)))
            }
            return (a, b)
        }
    }

    struct ReviewFile {
        enum Content: Equatable {
            case bytes(Data)
            case digest(String)
            case withheld
        }

        let content: Content
        var executable: Bool? = nil
        var runnable = false

        var bytes: Data? {
            if case .bytes(let bytes) = content { return bytes }
            return nil
        }
    }

    static func compareForExplanation(old: String, new: String, oldStoreRoot: URL?) throws -> [FileChange] {
        let newFiles = try SkillReader.diffFiles(at: new)
        let oldFiles = try SkillReader.diffFiles(at: old, storeRoot: oldStoreRoot)
        return compare(paths: Set(oldFiles.keys).union(newFiles.keys), audience: .explanation) { (oldFiles[$0], newFiles[$0]) }
    }

    private enum Audience { case app, explanation }

    private static func compare(paths: Set<String>, audience: Audience,
                                lookup: (String) -> (ReviewFile?, ReviewFile?)) -> [FileChange] {
        var changes: [FileChange] = []
        for path in paths.sorted() {
            let (a, b) = lookup(path)
            let oldMode = a?.executable, newMode = b?.executable
            let modeChanged = oldMode != nil && newMode != nil && oldMode != newMode
            if let a, let b, a.content == b.content, !modeChanged { continue }
            let kind: FileChange.Kind = a == nil ? .added : (b == nil ? .removed : .modified)
            let oldBytes = a?.bytes, newBytes = b?.bytes
            let oldText = oldBytes.flatMap(readable), newText = newBytes.flatMap(readable)
            let privatePath = audience == .explanation ? SkillPrivacy.privatePrefix(in: path) : nil
            if audience == .explanation, SkillPrivacy.hasPrivateKey(oldText) || SkillPrivacy.hasPrivateKey(newText) {
                changes.append(withheldChange(path: privatePath ?? path, kind: kind, risks: [(.high, .secrets)]))
                continue
            }
            var lines: [LineDiff]?
            if (a == nil || oldText != nil) && (b == nil || newText != nil) {
                lines = diffLines(oldText ?? "", newText ?? "")
            }
            if modeChanged, let textLines = lines {
                let modes = [LineDiff(kind: .removed, text: oldMode == true ? "100755" : "100644"),
                             LineDiff(kind: .added, text: newMode == true ? "100755" : "100644")]
                lines = modes + (a?.content == b?.content ? [] : textLines)
            }
            var risks = RiskRules.findings(path: path, kind: kind, lines: lines, newIsExecutable: b?.runnable == true,
                                           newIsBinary: b != nil && newText == nil)
            if modeChanged, newMode == true {
                risks.insert(RiskFinding(severity: .high, topic: .addsProgram, text: L("新增會執行的程式：\(path)"), line: "100644 → 100755"), at: 0)
            }
            if let target = newBytes.flatMap(linkTarget), pointsOutside(target, from: path) {
                risks.insert(RiskFinding(severity: .high, text: L("捷徑指向 skill 以外的位置：\(path)"), line: "→ " + target), at: 0)
            }
            if audience == .explanation,
               privatePath != nil || a?.content == .withheld || b?.content == .withheld
                || (oldText != nil && oldBytes.map(SkillReader.isText) == false)
                || (newText != nil && newBytes.map(SkillReader.isText) == false) {
                changes.append(withheldChange(path: privatePath ?? path, kind: kind, risks: risks.map { ($0.severity, $0.topic) }))
                continue
            }
            changes.append(FileChange(path: path, kind: kind, lines: lines, risks: risks))
        }
        return changes.sorted {
            $0.severity != $1.severity ? $0.severity > $1.severity
                : ($0.path == "SKILL.md") != ($1.path == "SKILL.md") ? $0.path == "SKILL.md" : $0.path < $1.path
        }
    }

    private static func withheldChange(path: String, kind: FileChange.Kind, risks: [(RiskSeverity, RiskFinding.Topic)]) -> FileChange {
        // Keep severity and topic because rule text can quote private data.
        let redacted = risks.map {
            RiskFinding(severity: $0.0, topic: $0.1, text: L("已隱藏的檔案有風險：\(path)"))
        }
        return FileChange(path: path, kind: kind, lines: nil, risks: redacted, withheld: true)
    }

    /// The two folders hold the same files and the texts differ only in
    /// spaces, tabs or line breaks.
    public static func whitespaceOnly(old: String, new: String) -> Bool {
        localChange(base: old, local: new) == .edited(whitespaceOnly: true)
    }

    /// Ignore generated local entries unless they were part of the installed upstream tree.
    static func localChange(base: String, local: String) -> LocalChange {
        let a = files(in: base, includingIgnored: true)
        let b = files(in: local, includingIgnored: true).filter { a[$0.key] != nil || !isIgnoredPath($0.key) }
        guard Set(a.keys) == Set(b.keys) else { return .edited(whitespaceOnly: false) }
        var edited = false
        for (path, x) in a {
            guard executable(base, path) == executable(local, path) else { return .edited(whitespaceOnly: false) }
            guard let y = b[path], x != y else { continue }
            guard linkTarget(x) == nil, linkTarget(y) == nil,
                  let s = readable(x), let t = readable(y),
                  s.filter({ !$0.isWhitespace }) == t.filter({ !$0.isWhitespace }) else { return .edited(whitespaceOnly: false) }
            edited = true
        }
        return edited ? .edited(whitespaceOnly: true) : .none
    }

    static func executable(_ root: String, _ path: String) -> Bool? {
        let file = (root as NSString).appendingPathComponent(path)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file),
              attrs[.type] as? FileAttributeType == .typeRegular, let mode = attrs[.posixPermissions] as? NSNumber else { return nil }
        return mode.intValue & 0o100 != 0
    }

    static let linkMark = Data("\u{1}tackroom-link\u{1}".utf8)

    /// Every file and link in a skill folder: files by their bytes, links as
    /// a marked entry holding their target.
    static func files(in root: String, includingIgnored: Bool = false) -> [String: Data] {
        var result: [String: Data] = [:]
        let fm = FileManager.default
        let base = Paths.realpath(root) ?? root
        guard let walker = fm.enumerator(atPath: base) else { return result }
        for case let rel as String in walker {
            if !includingIgnored && Scanner.isIgnored((rel as NSString).lastPathComponent) { walker.skipDescendants(); continue }
            let path = (base as NSString).appendingPathComponent(rel)
            // attributesOfItem looks at the link itself, not where it points.
            let type = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
            if type == .typeSymbolicLink {
                if let target = try? fm.destinationOfSymbolicLink(atPath: path) { result[rel] = linkMark + Data(target.utf8) }
            } else if type == .typeRegular {
                result[rel] = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
            }
        }
        return result
    }

    static func linkTarget(_ data: Data) -> String? {
        guard data.starts(with: linkMark) else { return nil }
        return String(decoding: data.dropFirst(linkMark.count), as: UTF8.self)
    }

    /// Text to show for an entry: the file's text, or 「捷徑 → 目標」.
    static func readable(_ data: Data) -> String? {
        if let target = linkTarget(data) { return L("捷徑 → ") + target }
        guard data.count <= maxReviewBytes, !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Links inside a skill folder that lead out of it.
    public static func outsideLinks(in folder: String) -> [String] {
        files(in: folder).compactMap { path, data in
            linkTarget(data).flatMap { pointsOutside($0, from: path) ? "\(path) → \($0)" : nil }
        }.sorted()
    }

    /// A link target that leaves the skill folder (absolute, `~`, or too many `..`).
    static func pointsOutside(_ target: String, from path: String) -> Bool {
        if target.hasPrefix("/") || target.hasPrefix("~") { return true }
        var depth = path.split(separator: "/").count - 1
        for part in target.split(separator: "/") {
            if part == ".." { depth -= 1; if depth < 0 { return true } } else if part != "." { depth += 1 }
        }
        return false
    }

    /// Line diff by longest common subsequence (skill files are small).
    public static func diffLines(_ old: String, _ new: String) -> [LineDiff]? {
        let allA = old.isEmpty ? [] : old.components(separatedBy: "\n")
        let allB = new.isEmpty ? [] : new.components(separatedBy: "\n")
        // Lines the two share at the start and end need no table; only the
        // middle is compared, which keeps memory small for long files.
        var head = 0
        while head < allA.count, head < allB.count, allA[head] == allB[head] { head += 1 }
        var tail = 0
        while tail < allA.count - head, tail < allB.count - head, allA[allA.count - 1 - tail] == allB[allB.count - 1 - tail] { tail += 1 }
        let a = Array(allA[head..<(allA.count - tail)]), b = Array(allB[head..<(allB.count - tail)])
        guard a.count <= maxLines, b.count <= maxLines else { return nil }
        let n = a.count, m = b.count
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }
        var out: [LineDiff] = (0..<head).map { LineDiff(kind: .same, text: allA[$0], oldNumber: $0 + 1, newNumber: $0 + 1) }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                out.append(LineDiff(kind: .same, text: a[i], oldNumber: head + i + 1, newNumber: head + j + 1)); i += 1; j += 1
            } else if j < m, i == n || table[i][j + 1] >= table[i + 1][j] {
                out.append(LineDiff(kind: .added, text: b[j], oldNumber: nil, newNumber: head + j + 1)); j += 1
            } else {
                out.append(LineDiff(kind: .removed, text: a[i], oldNumber: head + i + 1, newNumber: nil)); i += 1
            }
        }
        for k in 0..<tail {
            let ai = allA.count - tail + k, bi = allB.count - tail + k
            out.append(LineDiff(kind: .same, text: allA[ai], oldNumber: ai + 1, newNumber: bi + 1))
        }
        return out
    }
}
