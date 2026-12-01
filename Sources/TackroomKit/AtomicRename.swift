import Darwin

enum AtomicRename {
    case replace, exclusive, swap

    /// Returns zero on success or the captured errno.
    func move(_ source: String, to destination: String) -> Int32 {
        let result: Int32
        switch self {
        case .replace: result = rename(source, destination)
        case .exclusive: result = renamex_np(source, destination, UInt32(RENAME_EXCL))
        case .swap: result = renamex_np(source, destination, UInt32(RENAME_SWAP))
        }
        return result == 0 ? 0 : errno
    }
}
