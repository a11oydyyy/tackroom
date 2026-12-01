import Foundation
import CryptoKit
import Darwin

struct MCPConfigFile {
    let url: URL
    let data: Data?
    let mode: NSNumber

    init(url logical: URL, home: URL) throws {
        let fm = FileManager.default
        let logicalPath = logical.path
        let resolvedParent = Paths.resolveAllowingMissing(logical.deletingLastPathComponent())
        let exists = fm.fileExists(atPath: logicalPath)
        if !exists, (try? fm.destinationOfSymbolicLink(atPath: logicalPath)) != nil { throw MCPWriteIssue.io }
        url = exists ? Paths.resolveAllowingMissing(logical) : resolvedParent.appendingPathComponent(logical.lastPathComponent)
        if Paths.standInHome() != nil {
            let base = Paths.resolveAllowingMissing(home).path
            let target = url.path
            guard target.hasPrefix(base + "/") else { throw MCPWriteIssue.io }
        }
        if exists {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { throw MCPWriteIssue.io }
            data = try Data(contentsOf: url)
            mode = attrs[.posixPermissions] as? NSNumber ?? 0o600
        } else {
            data = nil
            mode = 0o600
        }
    }

    var text: String {
        get throws {
            guard let data else { return "" }
            guard let text = String(data: data, encoding: .utf8) else { throw MCPWriteIssue.io }
            return text
        }
    }

    func save(_ replacement: String, logical: URL, home: URL,
              simulateExternalWriteBeforeSwap: (() throws -> Void)? = nil,
              simulateExternalWriteBeforeRollback: (() throws -> Void)? = nil) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(".tackroom-" + UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MCPWriteIssue.io }
        var removeTemp = true
        defer {
            close(fd)
            if removeTemp { try? fm.removeItem(at: temp) }
        }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let writtenData = Data(replacement.utf8)
        try output.write(contentsOf: writtenData)
        guard fchmod(fd, mode.uint16Value) == 0, fsync(fd) == 0 else { throw MCPWriteIssue.io }
        let expected = data.map { SHA256.hash(data: $0) }
        let current = try Self(url: logical, home: home)
        guard current.url.path == url.path, current.mode == mode,
              current.data.map({ SHA256.hash(data: $0) }) == expected else { throw MCPWriteIssue.changed }
        try simulateExternalWriteBeforeSwap?()
        if data == nil {
            let error = AtomicRename.exclusive.move(temp.path, to: url.path)
            guard error == 0 else {
                throw error == EEXIST ? MCPWriteIssue.changed : MCPWriteIssue.io
            }
            return
        }
        let error = AtomicRename.swap.move(temp.path, to: url.path)
        guard error == 0 else {
            throw error == ENOENT ? MCPWriteIssue.changed : MCPWriteIssue.io
        }

        // Verify the file actually displaced by the swap, including saves after the hash check.
        let displaced = try? Self(url: temp, home: home)
        if Paths.resolveAllowingMissing(logical).path == url.path, displaced?.url.path == temp.path, displaced?.mode == mode,
           displaced?.data.map({ SHA256.hash(data: $0) }) == expected { return }

        removeTemp = false
        var installed = stat(), written = stat()
        if lstat(url.path, &installed) == 0, fstat(fd, &written) == 0,
           installed.st_dev == written.st_dev, installed.st_ino == written.st_ino,
           (try? Data(contentsOf: url)) == writtenData {
            try simulateExternalWriteBeforeRollback?()
            if AtomicRename.swap.move(temp.path, to: url.path) == 0 {
                var rolledBack = stat()
                if lstat(temp.path, &rolledBack) == 0, rolledBack.st_mode & S_IFMT == S_IFREG,
                   (try? Data(contentsOf: temp)) == writtenData {
                    removeTemp = true
                    throw MCPWriteIssue.changed
                }
            }
        }
        let saved = (try? Self.saveConflict(temp, configName: logical.lastPathComponent)) ?? temp
        throw MCPWriteIssue.rollbackConflict(saved.path)
    }

    private static func saveConflict(_ temp: URL, configName: String) throws -> URL {
        let fd = open(temp.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw MCPWriteIssue.io }
        defer { close(fd) }
        var file = stat()
        guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG, fchmod(fd, 0o600) == 0 else {
            throw MCPWriteIssue.io
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let date = Date()
        let parent = temp.deletingLastPathComponent()
        for offset in 0..<4096 {
            let stamp = formatter.string(from: date.addingTimeInterval(Double(offset)))
            let destination = parent.appendingPathComponent(configName + ".tackroom-conflict-" + stamp)
            let error = AtomicRename.exclusive.move(temp.path, to: destination.path)
            if error == 0 { return destination }
            if error != EEXIST { break }
        }
        throw MCPWriteIssue.io
    }
}
