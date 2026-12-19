import Foundation

/// The author's changes laid over the user's edits, file by file.
public struct MergeResult: Sendable, Hashable {
    /// The merged folder (in a scratch place), ready to copy in.
    public var path: String
    public var hash: String
    public let localFingerprint: String
    let baseFingerprint: String
    let newFingerprint: String
    /// Files both sides changed in the same place (or one deleted and the
    /// other edited); nothing is merged when any are listed.
    public var conflicts: [String]
    var reviewed: String? = nil
    /// Files taken from the new upstream version.
    public var fromUpstream: [String]
    /// Files where the user's edits were kept (alone or merged).
    public var kept: [String]
    public internal(set) var resolvedBy: SkillAssistant?

    func assistantPreview(comparedTo local: String) -> [PreviewLine] {
        guard let resolvedBy else { return [] }
        var result = [PreviewLine(kind: .change, text: L("由 \(resolvedBy.label) 合併 SKILL.md"))]
        let changes = Differ.compare(old: local, new: path)
        for line in changes.first(where: { $0.path == "SKILL.md" })?.lines ?? [] where line.kind != .same {
            result.append(.init(kind: line.kind == .added ? .add : .remove, text: line.text))
        }
        return result
    }

    public func matchesLocal(of update: UpdateCandidate) -> Bool {
        localFingerprint == update.reviewedLocal
    }

    func matchesUpstream(of update: UpdateCandidate) -> Bool {
        baseFingerprint == update.baseFingerprint && newFingerprint == update.newHash
    }
}

public enum Merger {
    @TaskLocal public static var assistant: SkillAssistant?
    /// Three-way merge of skill folders. A file changed on one side only
    /// takes that side; changed on both, its lines are merged with
    /// `git merge-file` when the changes don't overlap.
    public static func merge(base: String, local: String, new: String, into out: URL, preserveLocalFiles: Bool = false) throws -> MergeResult {
        guard let localFingerprint = try Scanner.removalFingerprint(at: local) else { throw FoundSkill.changed }
        guard let baseFingerprint = try? Scanner.removalFingerprint(at: base),
              let newFingerprint = try? Scanner.removalFingerprint(at: new) else { throw UpdateVerificationUnavailable() }
        func verifyInputs() throws {
            guard try Scanner.removalFingerprint(at: local) == localFingerprint else { throw FoundSkill.changed }
            guard (try? Scanner.removalFingerprint(at: base)) == baseFingerprint,
                  (try? Scanner.removalFingerprint(at: new)) == newFingerprint else { throw UpdateVerificationUnavailable() }
        }
        let b = try Differ.files(in: base)
        let n = try Differ.files(in: new)
        let l = try Differ.files(in: local).filter { path, _ in
            preserveLocalFiles || b[path] != nil || n[path] != nil || !Differ.isIgnoredPath(path)
        }
        var conflicts: [String] = [], fromUpstream: [String] = [], kept: [String] = []
        var resolvedBy: SkillAssistant?
        var merged: [String: Differ.ReviewFile] = [:]
        for path in Set(b.keys).union(l.keys).union(n.keys).sorted() {
            let x = b[path], y = l[path], z = n[path]
            if y == z { merged[path] = y; continue }
            if y == x {
                merged[path] = z
                if y?.executable == z?.executable { merged[path]?.mode = y?.mode }
                fromUpstream.append(path)
                continue
            }
            if z == x { merged[path] = y; kept.append(path); continue }

            // 同時修改時只合併三份普通檔案。刪除、改成捷徑或各自新增同名檔案都需手動處理。
            guard let x, let y, let z, let original = x.bytes, let mine = y.bytes, let theirs = z.bytes else {
                conflicts.append(path); continue
            }
            let data: Data
            if mine == original { data = theirs }
            else if theirs == original || mine == theirs { data = mine }
            else if let text = mergeText(base: original, local: mine, new: theirs) { data = text }
            else if path == "SKILL.md", let assistant,
                    let result = assistant.resolve(base: original, local: mine, upstream: theirs) {
                data = result
                resolvedBy = assistant
            } else { conflicts.append(path); continue }
            merged[path] = .init(content: .bytes(data), mode: y.executable != z.executable && y.executable == x.executable ? z.mode : y.mode)
            kept.append(path)
            fromUpstream.append(path)
        }

        // 一邊新增目錄，另一邊新增同名檔案或捷徑。寫入前先找出全部衝突。
        let directories = Set(merged.keys.flatMap { path -> [String] in
            path.indices.filter { path[$0] == "/" }.map { String(path[..<$0]) }
        })
        // A link or regular file added on one side cannot be a parent directory
        // on the other side. Reject the entire tree before creating any links.
        let caseSensitive = (try? out.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) ?? false
        func key(_ path: String) -> String { caseSensitive ? path : path.lowercased() }
        let paths = Set(merged.keys.map(key))
        conflicts += directories.filter { paths.contains(key($0)) }
        if paths.count != merged.count {
            let aliases = Dictionary(grouping: merged.keys, by: key)
            conflicts += aliases.values.filter { $0.count > 1 }.flatMap { $0 }
        }
        guard conflicts.isEmpty else {
            try verifyInputs()
            return MergeResult(path: out.path, hash: "", localFingerprint: localFingerprint,
                               baseFingerprint: baseFingerprint, newFingerprint: newFingerprint,
                               conflicts: Set(conflicts).sorted(), fromUpstream: fromUpstream, kept: kept)
        }

        let fm = FileManager.default
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: false)
        var finished = false
        defer { if !finished { try? fm.removeItem(at: out) } }
        // 先建完所有父目錄，避免在不分大小寫的磁碟上沿著新建捷徑寫出目錄。
        for directory in directories {
            try fm.createDirectory(at: out.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        for (path, file) in merged {
            let url = out.appendingPathComponent(path, isDirectory: false)
            switch file.content {
            case .link(let target):
                try fm.createSymbolicLink(atPath: url.path, withDestinationPath: target)
            case .bytes(let data):
                try data.write(to: url, options: .withoutOverwriting)
                if let mode = file.mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
            case .digest:
                throw FoundSkill.changed
            }
        }
        try verifyInputs()
        let result = MergeResult(path: out.path, hash: Scanner.hashFolder(out.path).0, localFingerprint: localFingerprint,
                                 baseFingerprint: baseFingerprint, newFingerprint: newFingerprint,
                                 conflicts: [], reviewed: try Scanner.removalFingerprint(at: out.path),
                                 fromUpstream: fromUpstream, kept: kept, resolvedBy: resolvedBy)
        finished = true
        return result
    }

    /// nil when the texts can't be merged cleanly (or aren't text).
    static func mergeText(base: Data, local: Data, new: Data) -> Data? {
        guard [base, local, new].allSatisfy({ !$0.contains(0) && String(data: $0, encoding: .utf8) != nil }) else { return nil }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("tackroom-merge-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let files = [("mine", local), ("base", base), ("theirs", new)].map { (dir.appendingPathComponent($0.0), $0.1) }
            for (url, data) in files { try data.write(to: url) }
            let (out, status) = try Git(directory: dir).runStatus(["merge-file", "-p", "-q"] + files.map(\.0.path), allowFailure: true)
            return status == 0 ? Data(out.utf8) : nil
        } catch {
            return nil
        }
    }
}
