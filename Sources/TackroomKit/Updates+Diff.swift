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
        do {
            return try compare(files(in: old), files(in: new), audience: .app)
        } catch {
            let risk = RiskFinding(severity: .high, text: L("無法核對檔案：\(error.localizedDescription)"))
            return [FileChange(path: L("未分析"), kind: .modified, lines: nil, risks: [risk])]
        }
    }

    public static func installRisks(at path: String) throws -> [RiskFinding] {
        try installChanges(at: path).flatMap(\.risks)
    }

    static func installChanges(at path: String) throws -> [FileChange] {
        try compare([:], files(in: path), audience: .app)
    }

    // 確認頁只列檔案，不再重跑逐行比對與風險規則。
    static func changedFiles(old: String, new: String) throws -> [(path: String, kind: FileChange.Kind)] {
        try changes(files(in: old), files(in: new))
    }

    private static func changes(_ old: [String: ReviewFile], _ new: [String: ReviewFile]) -> [(path: String, kind: FileChange.Kind)] {
        Set(old.keys).union(new.keys).sorted().compactMap { path in
            let a = old[path], b = new[path]
            guard a != b else { return nil }
            return (path, a == nil ? .added : b == nil ? .removed : .modified)
        }
    }

    struct ReviewFile: Equatable {
        // 與 Git 一致，只比較內容、檔案類型和擁有者的執行位元。
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.executable == rhs.executable && lhs.content == rhs.content
        }

        enum Content: Equatable {
            case bytes(Data)
            case link(String)
            case digest(String)
            case withheld
        }

        let content: Content
        var mode: Int?
        var executable: Bool? { mode.map { $0 & 0o100 != 0 } }
        var runnable: Bool { (mode ?? 0) & 0o111 != 0 }

        var text: String? {
            if case .link(let target) = content { return L("捷徑 → ") + target }
            return bytes.flatMap(Differ.readable)
        }

        // 即使捷徑的顯示文字可讀，也不能把目標路徑放入提供給 AI 的內容。
        var withheldFromExplanation: Bool {
            switch content {
            case .link, .withheld: return true
            case .bytes(let data): return !SkillReader.isText(data)
            case .digest: return false
            }
        }

        var bytes: Data? {
            if case .bytes(let bytes) = content { return bytes }
            return nil
        }
    }

    static func compareForExplanation(old: String, new: String, oldStoreRoot: URL?) throws -> [FileChange] {
        let newFiles = try SkillReader.diffFiles(at: new)
        let oldFiles = try SkillReader.diffFiles(at: old, storeRoot: oldStoreRoot)
        return compare(oldFiles, newFiles, audience: .explanation)
    }

    private enum Audience { case app, explanation }

    private static func compare(_ old: [String: ReviewFile], _ new: [String: ReviewFile],
                                audience: Audience) -> [FileChange] {
        var changes: [FileChange] = []
        for (path, kind) in Self.changes(old, new) {
            let a = old[path], b = new[path]
            let oldMode = a?.executable, newMode = b?.executable
            let modeChanged = oldMode != nil && newMode != nil && oldMode != newMode
            let oldText = a?.text, newText = b?.text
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
            if case .link(let target) = b?.content, pointsOutside(target, from: path) {
                risks.insert(RiskFinding(severity: .high, text: L("捷徑指向 skill 以外的位置：\(path)"), line: "→ " + target), at: 0)
            }
            if audience == .explanation,
               privatePath != nil || a?.withheldFromExplanation == true || b?.withheldFromExplanation == true {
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
        guard let a = try? files(in: base), let localFiles = try? files(in: local) else { return .unknown }
        let b = localFiles.filter { a[$0.key] != nil || !isIgnoredPath($0.key) }
        guard Set(a.keys) == Set(b.keys) else { return .edited(whitespaceOnly: false) }
        var edited = false
        for (path, x) in a {
            guard let y = b[path], x.executable == y.executable else { return .edited(whitespaceOnly: false) }
            if x.content == y.content { continue }
            guard x.bytes != nil, y.bytes != nil, let s = x.text, let t = y.text,
                  s.filter({ !$0.isWhitespace }) == t.filter({ !$0.isWhitespace }) else { return .edited(whitespaceOnly: false) }
            edited = true
        }
        return edited ? .edited(whitespaceOnly: true) : .none
    }

    static func executable(_ root: String, _ path: String) -> Bool? {
        let file = (root as NSString).appendingPathComponent(path)
        var info = stat()
        guard lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return info.st_mode & 0o100 != 0
    }

    // 同時讀取類型、權限與內容。捷徑目標獨立儲存，任何檔案內容都不能改變檔案類型。
    static func files(in root: String) throws -> [String: ReviewFile] {
        var result: [String: ReviewFile] = [:]
        let fm = FileManager.default
        let base = Paths.realpath(root) ?? root
        func visit(_ path: String, _ relative: String) throws {
            var info = stat()
            guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                for name in try fm.contentsOfDirectory(atPath: path) {
                    try visit(path + "/" + name, relative.isEmpty ? name : relative + "/" + name)
                }
            case S_IFLNK:
                result[relative] = ReviewFile(content: .link(try fm.destinationOfSymbolicLink(atPath: path)))
            case S_IFREG:
                let data = try Data(contentsOf: URL(fileURLWithPath: path, isDirectory: false), options: .mappedIfSafe)
                result[relative.isEmpty ? "SKILL.md" : relative] = ReviewFile(content: .bytes(data), mode: Int(info.st_mode & 0o777))
            default:
                throw TackroomError.invalid(L("無法核對檔案：\(path)"))
            }
        }
        try visit(base, "")
        return result
    }

    static func readable(_ data: Data) -> String? {
        guard data.count <= maxReviewBytes, !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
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
        let n = allA.count - head - tail, m = allB.count - head - tail
        guard n <= maxLines, m <= maxLines else { return nil }
        let a = Array(allA[head..<(head + n)]), b = Array(allB[head..<(head + m)])
        // 每個位置只記下回溯方向，長度只需一列。同長時仍優先列出新增行。
        var add = [Bool](repeating: false, count: n * m)
        if n > 0 && m > 0 {
            var ids: [String: Int] = [:]
            let left = a.map { line in
                if let id = ids[line] { return id }
                let id = ids.count
                ids[line] = id
                return id
            }
            let right = b.map { ids[$0] ?? -1 }
            var lengths = [Int](repeating: 0, count: m + 1)
            for i in (0..<n).reversed() {
                var diagonal = 0
                for j in (0..<m).reversed() {
                    let below = lengths[j]
                    if left[i] == right[j] {
                        lengths[j] = diagonal + 1
                    } else if lengths[j + 1] >= below {
                        lengths[j] = lengths[j + 1]
                        add[i * m + j] = true
                    }
                    diagonal = below
                }
            }
        }
        var out: [LineDiff] = (0..<head).map { LineDiff(kind: .same, text: allA[$0], oldNumber: $0 + 1, newNumber: $0 + 1) }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                out.append(LineDiff(kind: .same, text: a[i], oldNumber: head + i + 1, newNumber: head + j + 1)); i += 1; j += 1
            } else if j < m, i == n || add[i * m + j] {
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
