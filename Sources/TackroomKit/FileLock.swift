import Darwin
import Foundation

enum FileLock {
    enum Wait {
        case blocking
        case bounded(Duration, onTimeout: any Error)
    }

    static func withDirectory<T>(at url: URL, privatePermissions: Int? = nil, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: privatePermissions.map { [.posixPermissions: $0] })
        let flags = O_RDONLY | O_DIRECTORY | O_EXLOCK | (privatePermissions == nil ? 0 : O_NOFOLLOW)
        return try withDescriptor(at: url, flags: flags) { _ in try body() }
    }

    static func withFile<T>(at url: URL, followSymlinks: Bool, wait: Wait = .blocking, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let flags = O_CREAT | O_RDWR | (followSymlinks ? 0 : O_NOFOLLOW)
        return try withDescriptor(at: url, flags: flags) { fd in
            try acquire(fd, wait: wait)
            return try body()
        }
    }

    private static func withDescriptor<T>(at url: URL, flags: Int32, _ body: (Int32) throws -> T) throws -> T {
        let fd = open(url.path, flags | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        return try body(fd)
    }

    private static func acquire(_ fd: Int32, wait: Wait) throws {
        let mode: Int32
        let retry: (Int32) throws -> Void
        switch wait {
        case .blocking:
            mode = LOCK_EX
            retry = { code in
                if code != EINTR { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            }
        case .bounded(let duration, let timeout):
            mode = LOCK_EX | LOCK_NB
            let deadline = ContinuousClock.now + duration
            retry = { code in
                guard code == EWOULDBLOCK || code == EINTR else {
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
                guard ContinuousClock.now < deadline else { throw timeout }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        while flock(fd, mode) != 0 { try retry(errno) }
    }
}
