import Foundation

/// The author's changes laid over the user's edits, file by file.
public struct MergeResult: Sendable, Hashable {
    /// The merged folder (in a scratch place), ready to copy in.
    public var path: String
    public var hash: String
    public let localFingerprint: String
    fileprivate let baseFingerprint: String
    fileprivate let newFingerprint: String
    /// Files both sides changed in the same place (or one deleted and the
    /// other edited); nothing is merged when any are listed.
    public var conflicts: [String]
    var reviewed: String? = nil
    /// Files taken from the new upstream version.
    public var fromUpstream: [String]
    /// Files where the user's edits were kept (alone or merged).
    public var kept: [String]

    public func matchesLocal(of update: UpdateCandidate) -> Bool {
        localFingerprint == update.reviewedLocal
    }

    func matchesUpstream(of update: UpdateCandidate) -> Bool {
        baseFingerprint == update.baseFingerprint && newFingerprint == update.newHash
    }
}

public enum Merger {
    /// Three-way merge of skill folders. A file changed on one side only
    /// takes that side; changed on both, its lines are merged with
    /// `git merge-file` when the changes don't overlap.
    public static func merge(base: String, local: String, new: String, into out: URL) throws -> MergeResult {
        guard let localFingerprint = try Scanner.removalFingerprint(at: local) else { throw FoundSkill.changed }
        guard let baseFingerprint = try? Scanner.removalFingerprint(at: base),
              let newFingerprint = try? Scanner.removalFingerprint(at: new) else { throw UpdateVerificationUnavailable() }
        func verifyInputs() throws {
            guard try Scanner.removalFingerprint(at: local) == localFingerprint else { throw FoundSkill.changed }
            guard (try? Scanner.removalFingerprint(at: base)) == baseFingerprint,
                  (try? Scanner.removalFingerprint(at: new)) == newFingerprint else { throw UpdateVerificationUnavailable() }
        }
        let b = Differ.files(in: base, includingIgnored: true)
        let n = Differ.files(in: new, includingIgnored: true)
        let l = Differ.files(in: local, includingIgnored: true).filter { path, _ in
            b[path] != nil || n[path] != nil || !Differ.isIgnoredPath(path)
        }
        let fm = FileManager.default
        try? fm.removeItem(at: out)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        var conflicts: [String] = [], fromUpstream: [String] = [], kept: [String] = []
        var merged: [String: Data] = [:]
        var executable: [String: Bool] = [:]
        for path in Set(b.keys).union(l.keys).union(n.keys).sorted() {
            let x = b[path], y = l[path], z = n[path]
            let originalMode = Differ.executable(base, path)
            let localMode = Differ.executable(local, path)
            let newMode = Differ.executable(new, path)
            if localMode == newMode { executable[path] = localMode }
            else if localMode == originalMode { executable[path] = newMode }
            else if newMode == originalMode { executable[path] = localMode }
            else { conflicts.append(path); continue }
            if y == z { if let y { merged[path] = y }; continue }
            if y == x { if let z { merged[path] = z }; fromUpstream.append(path); continue }
            if z == x { if let y { merged[path] = y }; kept.append(path); continue }
            // Both sides changed it.
            guard let y, let z else { conflicts.append(path); continue }
            guard let text = mergeText(base: x ?? Data(), local: y, new: z) else { conflicts.append(path); continue }
            merged[path] = text
            kept.append(path)
            fromUpstream.append(path)
        }
        guard conflicts.isEmpty else {
            try verifyInputs()
            return MergeResult(path: out.path, hash: "", localFingerprint: localFingerprint,
                               baseFingerprint: baseFingerprint, newFingerprint: newFingerprint,
                               conflicts: conflicts, fromUpstream: fromUpstream, kept: kept)
        }
        for (path, data) in merged {
            let url = out.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Links stay links, pointing where they pointed.
            if let target = Differ.linkTarget(data) {
                try fm.createSymbolicLink(atPath: url.path, withDestinationPath: target)
                continue
            }
            try data.write(to: url)
            // Keep programs runnable as they were on the side the file came from.
            let source = [local, new].filter { Differ.executable($0, path) == executable[path] }.map { ($0 as NSString).appendingPathComponent(path) }.first { fm.fileExists(atPath: $0) }
            if let source, let mode = (try? fm.attributesOfItem(atPath: source))?[.posixPermissions] {
                try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            }
        }
        try verifyInputs()
        return MergeResult(path: out.path, hash: Scanner.hashFolder(out.path).0, localFingerprint: localFingerprint,
                           baseFingerprint: baseFingerprint, newFingerprint: newFingerprint,
                           conflicts: [], reviewed: try Scanner.removalFingerprint(at: out.path), fromUpstream: fromUpstream, kept: kept)
    }

    /// nil when the texts can't be merged cleanly (or aren't text).
    static func mergeText(base: Data, local: Data, new: Data) -> Data? {
        guard [base, local, new].allSatisfy({ Differ.linkTarget($0) == nil }), String(data: base, encoding: .utf8) != nil, String(data: local, encoding: .utf8) != nil,
              String(data: new, encoding: .utf8) != nil else { return nil }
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
