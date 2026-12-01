import CArchive
import Darwin
import Foundation

enum SkillArchive {
    static let byteLimit = 200 * 1024 * 1024
    static let entryLimit = 5_000

    static func extract(_ zip: URL, into parent: URL = FileManager.default.temporaryDirectory,
                        byteLimit: Int = SkillArchive.byteLimit, entryLimit: Int = SkillArchive.entryLimit) throws -> URL {
        let fm = FileManager.default
        let invalid = TackroomError.invalid(L("無法解開 \(zip.lastPathComponent)"))
        let tooLarge = TackroomError.invalid(L("\(zip.lastPathComponent) 解壓縮後超過 200 MB，超出 skill 的合理範圍。"))
        let file = try FileHandle(forReadingFrom: zip)
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw invalid }
        // Bound the compressed input as well as what can be written to disk.
        guard info.st_size <= 256 * 1024 * 1024 else {
            throw TackroomError.invalid(L("ZIP 檔案本身超過 256 MB，請分成較小的檔案再安裝。"))
        }
        guard let reader = archive_read_new() else { throw invalid }
        defer { archive_read_free(reader) }
        guard archive_read_support_format_zip(reader) == TACKROOM_ARCHIVE_OK,
              archive_read_set_format_option(reader, "zip", "mac-ext", nil) == TACKROOM_ARCHIVE_OK,
              archive_read_open_fd(reader, file.fileDescriptor, 64 * 1024) == TACKROOM_ARCHIVE_OK else { throw invalid }

        let output = parent.appendingPathComponent("tackroom-zip-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var finished = false
        defer { if !finished { try? fm.removeItem(at: output) } }
        var links: [(name: String, target: String)] = []
        var remaining = byteLimit
        var count = 0
        var buffer = Data(count: 64 * 1024)
        while true {
            var entry: OpaquePointer?
            let status = archive_read_next_header(reader, &entry)
            if status == TACKROOM_ARCHIVE_EOF { break }
            guard status == TACKROOM_ARCHIVE_OK, let entry, let raw = archive_entry_pathname(entry),
                  let name = String(validatingCString: raw), archive_entry_hardlink(entry) == nil else { throw invalid }
            count += 1
            guard count <= entryLimit else {
                throw TackroomError.invalid(L("\(zip.lastPathComponent) 內的檔案超過 5000 個，超出 skill 的合理範圍。"))
            }
            let parts = name.split(separator: "/").filter { $0 != "." }
            guard !name.hasPrefix("/"), !parts.contains("..") else {
                throw TackroomError.invalid(L("\(zip.lastPathComponent) 內有檔案會解壓縮至資料夾以外，基於安全考量不予解開。"))
            }
            let relative = parts.joined(separator: "/")
            let path = output.appendingPathComponent(relative)
            let mode = archive_entry_mode(entry)
            guard !relative.isEmpty || mode & S_IFMT == S_IFDIR else { throw invalid }
            // Finder stores resource-fork metadata in a separate tree. Account for
            // those entries and their bytes without publishing them as skill files.
            let metadata = parts.first == "__MACOSX"
            switch mode & S_IFMT {
            case S_IFDIR:
                if !metadata { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
            case S_IFLNK:
                guard let raw = archive_entry_symlink(entry), let target = String(validatingCString: raw) else { throw invalid }
                guard !Differ.pointsOutside(target, from: relative) else {
                    throw TackroomError.invalid(L("\(zip.lastPathComponent) 內有指向外部的捷徑（\(relative) → \(target)），基於安全考量不予安裝。"))
                }
                guard target.utf8.count <= remaining else { throw tooLarge }
                remaining -= target.utf8.count
                if !metadata { links.append((relative, target)) }
            case S_IFREG:
                if archive_entry_size_is_set(entry) != 0, archive_entry_size(entry) > Int64(remaining) { throw tooLarge }
                var handle: FileHandle?
                if !metadata {
                    try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let fd = open(path.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode & 0o777)
                    guard fd >= 0 else { throw invalid }
                    handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                }
                do {
                    while true {
                        let readCount = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                        guard readCount >= 0 else { throw invalid }
                        if readCount == 0 { break }
                        guard readCount <= remaining else { throw tooLarge }
                        remaining -= readCount
                        try handle?.write(contentsOf: buffer.prefix(readCount))
                    }
                    try handle?.close()
                } catch { try? handle?.close(); throw error }
            default: throw invalid
            }
        }
        // No file is ever written through an archived symlink. Resolve the full
        // chain only after all internal targets have been created.
        for link in links {
            let path = output.appendingPathComponent(link.name)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        for link in links {
            try fm.createSymbolicLink(atPath: output.appendingPathComponent(link.name).path, withDestinationPath: link.target)
        }
        guard let root = Paths.realpath(output.path) else { throw invalid }
        for link in links {
            guard let target = Paths.realpath(output.appendingPathComponent(link.name).path),
                  target == root || target.hasPrefix(root + "/") else { throw invalid }
        }
        finished = true
        return output
    }
}

/// Packs a skill into a .zip to hand to someone else, leaving out files that
/// may hold secrets or personal data, and leftovers that are not the skill's own.
public enum SkillExport {
    /// Writes `<name>.zip` into a fresh temporary folder and returns it, with
    /// the names of files that were left out.
    /// `recordedFile`: the source is Tackroom's own kept single file (checked
    /// against the lockfile by the caller), which has no .md ending.
    /// `parent`: where the temporary folder goes (tests use their own).
    public static func zip(_ source: String, name: String, recordedFile: Bool = false,
                           parent: URL = FileManager.default.temporaryDirectory) throws -> (url: URL, skipped: [String]) {
        let fm = FileManager.default
        let work = parent.appendingPathComponent("tackroom-export-" + UUID().uuidString, isDirectory: true)
        let staging = work.appendingPathComponent("stage/\(SkillName.folder(name))", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        // Nothing half-made is left behind when packing stops part way.
        var finished = false
        defer { if !finished { try? fm.removeItem(at: work) } }
        var skipped: [String] = []
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source, isDirectory: &isDir) else { throw TackroomError.invalid(L("找不到這個 skill 的檔案。")) }
        if !isDir.boolValue {
            // A single-file skill becomes a folder with its SKILL.md. The file it
            // really is must be a Markdown file that is not private.
            // A kept file is taken only when it is a plain file itself, not a link.
            let real = Paths.realpath(source) ?? source
            let plain = (try? fm.attributesOfItem(atPath: source)[.type] as? FileAttributeType) == .typeRegular
            guard recordedFile ? plain : real.lowercased().hasSuffix(".md"), SkillPrivacy.privatePrefix(in: real + "/" + source) == nil else {
                throw TackroomError.invalid(L("這個 skill 指向的檔案不適合分享，已停止打包。"))
            }
            let size = (try fm.attributesOfItem(atPath: real)[.size] as? NSNumber)?.intValue ?? 0
            if size > SkillArchive.byteLimit {
                throw TackroomError.invalid(L("這個 skill 的檔案超過 200 MB，打包後無法安裝，已停止。"))
            }
            try fm.copyItem(atPath: real, toPath: staging.appendingPathComponent("SKILL.md").path)
        } else {
            let base = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
            guard let walker = fm.enumerator(atPath: base) else { throw TackroomError.invalid(L("找不到這個 skill 的檔案。")) }
            // Same limits as installing, so whoever receives it can install it.
            // Counted the way installing counts: every item written, the
            // skill's own folder included, and link targets as bytes.
            var bytes = 0
            var entries = 1
            func add(entry: Int = 1, bytes more: Int) throws {
                entries += entry
                bytes += more
                if entries > SkillArchive.entryLimit {
                    throw TackroomError.invalid(L("這個 skill 有超過 5000 個檔案，打包後無法安裝，已停止。"))
                }
                if bytes > SkillArchive.byteLimit {
                    throw TackroomError.invalid(L("這個 skill 的檔案超過 200 MB，打包後無法安裝，已停止。"))
                }
            }
            while let rel = walker.nextObject() as? String {
                let path = (base as NSString).appendingPathComponent(rel)
                // Leftovers that are not the skill's own (.DS_Store, editor swap files).
                if Scanner.isIgnored((rel as NSString).lastPathComponent) {
                    walker.skipDescendants()
                    continue
                }
                if SkillPrivacy.isPrivate((rel as NSString).lastPathComponent) {
                    skipped.append(rel)
                    walker.skipDescendants()
                    continue
                }
                let target = staging.appendingPathComponent(rel).path
                let type = (try fm.attributesOfItem(atPath: path))[.type] as? FileAttributeType
                if type == .typeSymbolicLink {
                    // Links are kept only when they stay inside the skill, and are
                    // written relative so they work on the other Mac.
                    let dest = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                    let exists = FileManager.default.fileExists(atPath: dest)
                    let destRel = exists && dest.hasPrefix(base + "/") ? String(dest.dropFirst(base.count + 1)) : nil
                    // Kept only when its target is packed too (not private, not a leftover).
                    if let destRel, SkillPrivacy.privatePrefix(in: destRel) == nil,
                       !destRel.split(separator: "/").contains(where: { Scanner.isIgnored(String($0)) }) {
                        let depth = rel.split(separator: "/").count - 1
                        let relative = String(repeating: "../", count: depth) + destRel
                        try add(bytes: relative.utf8.count)
                        try fm.createSymbolicLink(atPath: target, withDestinationPath: relative)
                    } else {
                        skipped.append(rel)
                    }
                } else if type == .typeDirectory {
                    try add(bytes: 0)
                    try fm.createDirectory(atPath: target, withIntermediateDirectories: true)
                } else {
                    try add(bytes: (try fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0)
                    try fm.copyItem(atPath: path, toPath: target)
                }
            }
        }
        guard fm.fileExists(atPath: staging.appendingPathComponent("SKILL.md").path) else {
            throw TackroomError.invalid(L("無法打包這個 skill。"))
        }
        let out = work.appendingPathComponent("\(SkillName.folder(name)).zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        // Only the files: no extended attributes (download source, Finder
        // comments), resource forks, quarantine flags or access lists.
        ditto.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", "--keepParent", staging.path, out.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw TackroomError.invalid(L("無法打包這個 skill。")) }
        try? fm.removeItem(at: staging.deletingLastPathComponent())
        finished = true
        return (out, skipped.sorted())
    }
}
