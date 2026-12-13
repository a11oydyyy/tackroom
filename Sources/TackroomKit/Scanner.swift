import Foundation
import CryptoKit

/// One skill folder (or flat `.md` file) found in one root.
public struct SkillCopy: Sendable, Hashable, Identifiable {
    public var id: String { entryPath }
    /// The skill's name: `name:` from the frontmatter, else the folder name.
    public var name: String
    /// The folder (or file) name, when it differs from `name`.
    public var folderName: String?
    public var description: String
    /// Where the entry sits inside the root (may be a symlink).
    public var entryPath: String
    /// Where the files really are.
    public var resolvedPath: String?
    /// The instruction file (`SKILL.md`, or the flat `.md`).
    public var skillFile: String?
    public var isSymlink: Bool
    public var linkTarget: String?
    public var isBrokenLink: Bool
    public var isFlatFile: Bool
    public var contentHash: String?
    public var fileCount: Int
    /// The skill ships files that can run (scripts or executables).
    public var hasScripts: Bool = false
    public var modelInvocable: Bool
    public var userInvocable: Bool
    /// Codex: `agents/openai.yaml` sets `allow_implicit_invocation: false`.
    public var codexImplicitOff: Bool = false
    /// Why an agent may refuse to load this copy (missing SKILL.md, no frontmatter…).
    public var problem: String?
}

/// The result of reading one root folder.
public struct RootScan: Sendable, Hashable {
    public var path: String
    public var realPath: String?
    public var exists: Bool
    /// Set when the folder exists but could not be read.
    public var error: String?
    public var copies: [SkillCopy]
}

/// Skill names become folder names, so a name read from a SKILL.md (which
/// anyone can write) must never reach outside the folder it is put in.
public enum SkillName {
    /// A single plain folder name: no `/`, no leading `.`, no control
    /// characters, at most 128 characters.
    public static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128, !name.hasPrefix("."), !name.hasPrefix("-") else { return false }
        return !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0 == ":" || $0.properties.generalCategory == .control }
    }

    /// The folder name to use: the name itself when safe, else a fixed
    /// stand-in, so even a tampered record can't point outside.
    public static func folder(_ name: String) -> String {
        if isSafe(name) { return name }
        let hex = SHA256.hash(data: Data(name.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "invalid-name-" + hex
    }

    public static let problem = L("名稱含有不允許的字元（例如 / 或開頭的 .），基於安全考量無法安裝或納入管理。")
}

public enum Scanner {
    /// Files and folders that tools create inside skills and that are not
    /// part of the skill itself.
    public static let ignoredNames: Set<String> = [".DS_Store", ".git", "node_modules", ".venv", "venv", "__pycache__", ".cache"]

    /// Leftovers that come and go on their own: the names above, Finder's
    /// `._` copies on other disks, and editors' swap files while a file is
    /// open. Counting them would report a change nobody made.
    public static func isIgnored(_ name: String) -> Bool {
        ignoredNames.contains(name) || name.hasPrefix("._") || name.hasSuffix(".swp") || name.hasSuffix(".swo")
            || name == "Icon\r"
    }

    /// The same rules as `isIgnored`, written for git.
    static let gitExcludePatterns = [".DS_Store", ".git", "node_modules/", ".venv/", "venv/", "__pycache__/", ".cache/",
                                     "._*", "*.swp", "*.swo"]
    static let maxHashedFileSize = 20 * 1024 * 1024

    public static func scanRoot(_ path: String, acceptFlatMarkdown: Bool, depth: SkillSearchDepth = .direct,
                                forReading: Bool = false) -> RootScan {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
            return RootScan(path: path, realPath: nil, exists: false, error: nil, copies: [])
        }
        guard isDir.boolValue else {
            return RootScan(path: path, realPath: Paths.realpath(path), exists: true, error: L("不是資料夾"), copies: [])
        }
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: path)
        } catch {
            return RootScan(path: path, realPath: Paths.realpath(path), exists: true,
                            error: L("無法讀取：\((error as NSError).localizedDescription)"), copies: [])
        }
        var copies: [SkillCopy] = []
        if depth == .direct {
            for name in names.sorted() where !name.hasPrefix(".") {
                let entry = (path as NSString).appendingPathComponent(name)
                if let copy = readEntry(entry, name: name, acceptFlatMarkdown: acceptFlatMarkdown, forReading: forReading) { copies.append(copy) }
            }
        } else {
            // 連結可通往其他技能集合。僅排除本次路徑的祖先，避免循環。
            var ancestors: Set<String> = []
            func visit(_ directory: String, level: Int, names: [String]? = nil) {
                guard let real = Paths.realpath(directory), ancestors.insert(real).inserted else { return }
                defer { ancestors.remove(real) }
                guard let children = names ?? (try? fm.contentsOfDirectory(atPath: directory)) else { return }
                if children.contains("SKILL.md"),
                   let copy = readEntry(directory, name: (directory as NSString).lastPathComponent, acceptFlatMarkdown: false, forReading: forReading) {
                    copies.append(copy)
                }
                if depth == .codex && level == 6 { return }
                for name in children.sorted() where depth == .recursiveIncludingHidden || !name.hasPrefix(".") {
                    let entry = (directory as NSString).appendingPathComponent(name)
                    var isDirectory: ObjCBool = false
                    if fm.fileExists(atPath: entry, isDirectory: &isDirectory) {
                        if isDirectory.boolValue { visit(entry, level: level + 1) }
                    } else if directory == path, let broken = readEntry(entry, name: name, acceptFlatMarkdown: false, forReading: forReading), broken.isBrokenLink {
                        copies.append(broken)
                    }
                }
            }
            visit(path, level: 0, names: names)
        }
        return RootScan(path: path, realPath: Paths.realpath(path), exists: true, error: nil, copies: copies)
    }

    public static func readEntry(_ entry: String, name: String, acceptFlatMarkdown: Bool, forReading: Bool = false) -> SkillCopy? {
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: entry)
        let isSymlink = (attrs?[.type] as? FileAttributeType) == .typeSymbolicLink
        let linkTarget = isSymlink ? try? fm.destinationOfSymbolicLink(atPath: entry) : nil
        let resolved = Paths.realpath(entry)

        if isSymlink && resolved == nil {
            return SkillCopy(name: name, folderName: nil, description: "", entryPath: entry, resolvedPath: nil,
                             skillFile: nil, isSymlink: true, linkTarget: linkTarget, isBrokenLink: true,
                             isFlatFile: false, contentHash: nil, fileCount: 0, modelInvocable: false,
                             userInvocable: false, problem: L("連結指向的位置不存在"))
        }
        guard let resolved else { return nil }
        var isDir: ObjCBool = false
        fm.fileExists(atPath: resolved, isDirectory: &isDir)

        if isDir.boolValue {
            let skillFile = (resolved as NSString).appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: skillFile) else {
                // Not a skill: folders without SKILL.md are ignored by every agent.
                return nil
            }
            let header = forReading ? try? SkillReader.lookupHeader(at: entry, flat: false) : try? String(contentsOfFile: skillFile, encoding: .utf8)
            var copy = parse(skillFile: skillFile, name: name, entry: entry, resolved: resolved,
                             isSymlink: isSymlink, linkTarget: linkTarget, flat: false, header: header)
            if !forReading {
                let (hash, count, scripts) = FolderHashMemo.current?.hash(resolved) ?? hashFolder(resolved)
                copy.contentHash = hash
                copy.fileCount = count
                copy.hasScripts = scripts
                copy.codexImplicitOff = readsImplicitOff((resolved as NSString).appendingPathComponent("agents/openai.yaml"))
            }
            return copy
        }
        if acceptFlatMarkdown, name.hasSuffix(".md") {
            let base = String(name.dropLast(3))
            let header = forReading ? try? SkillReader.lookupHeader(at: entry, flat: true) : try? String(contentsOfFile: resolved, encoding: .utf8)
            var copy = parse(skillFile: resolved, name: base, entry: entry, resolved: resolved,
                             isSymlink: isSymlink, linkTarget: linkTarget, flat: true, header: header)
            if !forReading { copy.contentHash = hashFile(resolved) }
            copy.fileCount = 1
            return copy
        }
        return nil
    }

    static func parse(skillFile: String, name: String, entry: String, resolved: String,
                      isSymlink: Bool, linkTarget: String?, flat: Bool, header: String?) -> SkillCopy {
        var copy = SkillCopy(name: name, folderName: nil, description: "", entryPath: entry, resolvedPath: resolved,
                             skillFile: skillFile, isSymlink: isSymlink, linkTarget: linkTarget, isBrokenLink: false,
                             isFlatFile: flat, contentHash: nil, fileCount: 0, modelInvocable: true,
                             userInvocable: true, problem: nil)
        guard let text = header else {
            copy.problem = L("無法讀取 SKILL.md，或其並非文字檔")
            return copy
        }
        guard let fm = Frontmatter.parse(text) else {
            copy.problem = L("SKILL.md 開頭缺少 frontmatter（name、description）")
            return copy
        }
        if let declared = fm.name, !declared.isEmpty, declared != name { copy.folderName = name; copy.name = declared }
        copy.description = fm.description ?? ""
        if fm.description == nil || fm.description?.isEmpty == true { copy.problem = L("缺少 description") }
        if fm.bool("disable-model-invocation") == true { copy.modelInvocable = false }
        if fm.bool("user-invocable") == false { copy.userInvocable = false }
        return copy
    }

    static func readsImplicitOff(_ yamlPath: String) -> Bool {
        guard let text = try? String(contentsOfFile: yamlPath, encoding: .utf8) else { return false }
        return text.components(separatedBy: "\n").contains {
            let t = $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
            return t.hasPrefix("allow_implicit_invocation:false")
        }
    }

    /// Hash of every file's relative path and bytes, so any edit changes it.
    public static let scriptExtensions: Set<String> = ["sh", "bash", "zsh", "py", "js", "mjs", "cjs", "ts", "rb", "pl", "swift", "go", "applescript", "command"]

    public static func hashFolder(_ root: String, excluding excluded: Set<String> = [], forUpdate: Bool = false) -> (String, Int, Bool) {
        let fm = FileManager.default
        // Resolve first so file paths and the root agree (e.g. /var vs /private/var).
        let rootURL = URL(fileURLWithPath: Paths.realpath(root) ?? root)
        if (try? rootURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
           let hash = hashFile(rootURL.path) {
            return (hash, 1, false)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var files: [(relative: String, url: URL, link: Bool, size: Int)] = []
        let prefixLength = rootURL.path.count + 1
        if let walker = fm.enumerator(at: rootURL, includingPropertiesForKeys: Array(keys),
                                      options: [], errorHandler: { _, _ in true }) {
            for case let url as URL in walker {
                let rel = String(url.path.dropFirst(prefixLength))
                if isIgnored(url.lastPathComponent) || excluded.contains(rel) {
                    walker.skipDescendants()
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true || values.isSymbolicLink == true else { continue }
                files.append((rel, url, values.isSymbolicLink == true, values.fileSize ?? 0))
            }
        }
        files.sort { $0.relative < $1.relative }
        let scripts = files.contains { _, url, _, _ in
            scriptExtensions.contains(url.pathExtension.lowercased()) || fm.isExecutableFile(atPath: url.path)
        }
        var hasher = SHA256()
        for (rel, url, link, size) in files {
            if forUpdate, !link, Differ.executable(rootURL.path, rel) == true {
                // Git tracks the owner execute bit independently of file bytes.
                hasher.update(data: Data([0, 0x78, 0]))
            }
            hasher.update(data: Data(rel.utf8))
            hasher.update(data: Data([0]))
            if link {
                if let target = try? fm.destinationOfSymbolicLink(atPath: url.path) {
                    hasher.update(data: Data(("link:" + target).utf8))
                }
            } else if !forUpdate, size > maxHashedFileSize {
                hasher.update(data: Data("size:\(size)".utf8))
            } else if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                hasher.update(data: data)
            }
            hasher.update(data: Data([0]))
        }
        return ("sha256:" + hasher.finalize().map { String(format: "%02x", $0) }.joined(), files.count, scripts)
    }

    enum FingerprintContents: Hashable {
        case directory, link(Data), file(SHA256.Digest)
    }

    /// 恢復會移走整個目錄，連平常掃描略過的檔案、空目錄與權限都必須核對。
    static func removalFingerprint(at path: String, forInstall: Bool = false,
                                   observe: ((String, Int, FingerprintContents) -> Void)? = nil) throws -> String? {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: path)
        var digest = SHA256()
        func field(_ value: String) {
            digest.update(data: Data(value.utf8))
            digest.update(data: Data([0]))
        }
        func visit(_ url: URL, relative: String, attributes: [FileAttributeKey: Any]) throws {
            let type = attributes[.type] as? FileAttributeType
            field(relative)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            field(String(mode))
            field(type?.rawValue ?? "")
            switch type {
            case .typeDirectory:
                observe?(relative, mode, .directory)
                for name in try fm.contentsOfDirectory(atPath: url.path).sorted() {
                    let child = url.appendingPathComponent(name)
                    try visit(child, relative: relative + "/" + name, attributes: fm.attributesOfItem(atPath: child.path))
                }
            case .typeSymbolicLink:
                let target = try fm.destinationOfSymbolicLink(atPath: url.path)
                if forInstall {
                    guard !relative.isEmpty, !Differ.pointsOutside(target, from: relative),
                          let rootPath = Paths.realpath(path), let destination = Paths.realpath(url.path),
                          destination == rootPath || destination.hasPrefix(rootPath + "/") else {
                        throw TackroomError.invalid(L("「\(url.lastPathComponent)」內有指向 skill 以外的捷徑（\(target)），基於安全考量不予安裝。"))
                    }
                }
                field(target)
                observe?(relative, mode, .link(Data(target.utf8)))
            case .typeRegular:
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var bytes = SHA256()
                while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    bytes.update(data: chunk)
                }
                let hash = bytes.finalize()
                digest.update(data: Data(hash))
                observe?(relative, mode, .file(hash))
            default:
                throw TackroomError.invalid(L("無法核對檔案：\(url.path)"))
            }
        }
        let attributes: [FileAttributeKey: Any]
        do { attributes = try fm.attributesOfItem(atPath: path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
        try visit(root, relative: "", attributes: attributes)
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func hashFile(_ path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// During one scan, the same skill folder is reached through many agents'
/// folders (links, shared folders); its contents are hashed once.
final class FolderHashMemo: @unchecked Sendable {
    @TaskLocal static var current: FolderHashMemo?
    private var hashes: [String: (String, Int, Bool)] = [:]
    /// Folders being hashed right now; others asking for the same one wait.
    private var running: Set<String> = []
    private let condition = NSCondition()

    func hash(_ folder: String) -> (String, Int, Bool) {
        condition.lock()
        while running.contains(folder) { condition.wait() }
        if let hit = hashes[folder] { condition.unlock(); return hit }
        running.insert(folder)
        condition.unlock()
        let value = Scanner.hashFolder(folder)
        condition.lock()
        hashes[folder] = value
        running.remove(folder)
        condition.broadcast()
        condition.unlock()
        return value
    }
}
