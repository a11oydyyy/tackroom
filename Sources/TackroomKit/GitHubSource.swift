import Foundation

/// An installation can start at a repository, a folder, or a SKILL.md permalink.
public struct GitHubSource: Sendable {
    public let repository: String
    public let ref: String?
    let directory: [String]
    let fileLink: Bool
    public var sourceFolder: String? { directory.isEmpty ? nil : directory.joined(separator: "/") }

    public init(_ address: String) throws {
        let invalid = TackroomError.invalid(L("請輸入 GitHub 倉庫、資料夾或 SKILL.md 的網址。"))
        var value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let end = value.firstIndex(where: { $0 == "#" || $0 == "?" }) { value = String(value[..<end]) }
        for prefix in ["https://github.com/", "http://github.com/", "github.com/", "github:", "git@github.com:"] {
            if value.lowercased().hasPrefix(prefix) { value.removeFirst(prefix.count); break }
        }
        while value.hasSuffix("/") { value.removeLast() }
        var parts = try value.split(separator: "/", omittingEmptySubsequences: false).map {
            guard let part = String($0).removingPercentEncoding, !part.isEmpty, part != ".", part != "..",
                  part.lowercased() != ".git", !part.contains("/"), !part.contains("\\"),
                  part.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid }
            return part
        }
        guard parts.count >= 2 else { throw invalid }
        if parts[1].hasSuffix(".git") { parts[1].removeLast(4) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.prefix(2).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix("-")
            && $0.unicodeScalars.allSatisfy(allowed.contains) }) else { throw invalid }
        repository = parts.prefix(2).joined(separator: "/")
        fileLink = parts.count > 2 && parts[2] == "blob"
        guard parts.count > 2 else { ref = nil; directory = []; return }
        guard parts.count >= 4, ["tree", "blob"].contains(parts[2]),
              !parts[3].hasPrefix("-"), !parts[3].contains(".."),
              parts[3].unicodeScalars.allSatisfy(allowed.contains) else { throw invalid }
        ref = parts[3]
        if fileLink {
            guard parts.count >= 5, parts.last == "SKILL.md" else { throw invalid }
            parts.removeLast()
        }
        directory = Array(parts.dropFirst(4))
    }

    func download() throws -> (folder: URL, source: String, commit: String) {
        let (folder, commit) = try UpdateChecker().downloadForInstall("https://github.com/\(repository).git", ref: ref)
        return (folder, "github:" + repository, commit)
    }

    public func fetch() throws -> ([FoundSkill], String, String?) {
        let result: (folder: URL, source: String, commit: String)
        do { result = try download() }
        catch { throw TackroomError.invalid(UpdateChecker.plain(error)) }
        return (try skills(in: result.folder), result.source, result.commit)
    }

    /// Keep paths relative to the repository for future checks. Never follow a
    /// directory symlink from a downloaded tree, including intermediate ones.
    func skills(in root: URL) throws -> [FoundSkill] {
        try Self.discover(in: root, sourceFolder: sourceFolder, fileLink: fileLink)
    }

    static func discover(in root: URL, sourceFolder: String?, fileLink: Bool = false) throws -> [FoundSkill] {
        var folder = root
        let directory = sourceFolder?.components(separatedBy: "/") ?? []
        for part in directory {
            guard !part.isEmpty, part != ".", part != "..", part.lowercased() != ".git",
                  !part.contains("\\"), part.rangeOfCharacter(from: .controlCharacters) == nil else { throw FoundSkill.changed }
            folder.appendPathComponent(part)
            guard let values = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                  values.isDirectory == true, values.isSymbolicLink == false else {
                throw TackroomError.invalid(L("找不到指定的技能資料夾，請檢查 GitHub 分支與路徑。"))
            }
        }
        if fileLink {
            let file = folder.appendingPathComponent("SKILL.md")
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false else {
                throw TackroomError.invalid(L("找不到指定的技能資料夾，請檢查 GitHub 分支與路徑。"))
            }
        }
        return SkillFinder.find(in: folder.path).map { found in
            var skill = found
            if !directory.isEmpty {
                skill.pathInSource = (directory + [found.pathInSource].compactMap { $0 }).joined(separator: "/")
            }
            return skill
        }
    }
}
