import Foundation

// MARK: - Finding skills to install

public struct FoundSkill: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var description: String
    public var hasScripts: Bool
    /// Folder inside the source (for GitHub installs).
    public var pathInSource: String?
    var fingerprint: String?
    var contentHash: String
    var fileCount: Int

    static var changed: TackroomError { .conflict(L("安裝內容已變更，請重新檢視後再安裝。")) }

    func validateReview() throws {
        guard let fingerprint, try Scanner.removalFingerprint(at: path, forInstall: true) == fingerprint else { throw Self.changed }
    }
}

public enum SkillFinder {
    /// Skills inside a folder: the folder itself, or up to three levels below it.
    public static func find(in root: String) -> [FoundSkill] {
        let fm = FileManager.default
        var result: [FoundSkill] = []
        func visit(_ dir: String, depth: Int) {
            if fm.fileExists(atPath: (dir as NSString).appendingPathComponent("SKILL.md")) {
                let name = (dir as NSString).lastPathComponent
                let fingerprint = try? Scanner.removalFingerprint(at: dir)
                guard let copy = Scanner.readEntry(dir, name: name, acceptFlatMarkdown: false),
                      let hash = copy.contentHash else { return }
                let rel = dir == root ? nil : String(dir.dropFirst(root.count + 1))
                result.append(FoundSkill(name: copy.name, path: dir, description: copy.description,
                                         hasScripts: copy.hasScripts, pathInSource: rel, fingerprint: fingerprint,
                                         contentHash: hash, fileCount: copy.fileCount))
                return
            }
            guard depth < 3, let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for child in names.sorted() where !child.hasPrefix(".") && child != "node_modules" {
                let path = (dir as NSString).appendingPathComponent(child)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { visit(path, depth: depth + 1) }
            }
        }
        visit(root, depth: 0)
        return result
    }

    /// Unpacks a .zip into a new temporary folder.
    public static func unzip(_ zip: URL) throws -> URL {
        try SkillArchive.extract(zip)
    }

    /// Downloads a GitHub repo (`owner/repo` or a github.com URL) into a temporary folder.
    public static func fetchGitHub(_ spec: String) throws -> (folder: URL, source: String, commit: String) {
        var repo = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "http://github.com/", "github.com/", "github:"] where repo.hasPrefix(prefix) {
            repo = String(repo.dropFirst(prefix.count))
        }
        let parts = repo.split(separator: "/").prefix(2).map { String($0).replacingOccurrences(of: ".git", with: "") }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && $0.unicodeScalars.allSatisfy(allowed.contains) }) else { throw TackroomError.invalid(L("無法辨識此網址：\(spec)")) }
        let ownerRepo = parts.joined(separator: "/")
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tackroom-gh-\(UUID().uuidString)")
        try Git(directory: FileManager.default.temporaryDirectory)
            .run(["clone", "--depth", "1", "-q", "--", "https://github.com/\(ownerRepo).git", out.path])
        defer { try? FileManager.default.removeItem(at: out) }
        let git = Git(directory: out)
        let commit = try git.run(["rev-parse", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let files = FileManager.default.temporaryDirectory.appendingPathComponent("tackroom-source-" + UUID().uuidString)
        do { try git.export(tree: commit, to: files) }
        catch { try? FileManager.default.removeItem(at: files); throw error }
        return (files, "github:" + ownerRepo, commit)
    }
}
