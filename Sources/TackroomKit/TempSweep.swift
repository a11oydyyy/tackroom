import Foundation

/// Removes Tackroom's own leftovers: downloads and unpacked archives in the
/// temporary folder, and old merge previews in the caches folder.
public enum TempSweep {
    static let prefixes = ["tackroom-gh-", "tackroom-source-", "tackroom-zip-", "tackroom-restore-", "tackroom-export-", "tackroom-new-", "tackroom-member-"]

    /// Deletes only folders whose names Tackroom chose and that nobody touched
    /// for `age` (a day for downloads, a week for merge previews).
    @discardableResult
    public static func run(temporary: URL? = nil,
                           caches: URL = Paths.home.appendingPathComponent("Library/Caches/Tackroom", isDirectory: true),
                           now: Date = Date()) -> Int {
        // 替身家目錄仍可能共用 macOS 暫存區。除非明確傳入隔離位置，否則不清理。
        guard temporary != nil || !Paths.isStandInHome(Paths.home) else { return 0 }
        var removed = sweep(temporary ?? FileManager.default.temporaryDirectory, olderThan: 86_400, now: now) { name in
            prefixes.contains { name.hasPrefix($0) && UUID(uuidString: String(name.dropFirst($0.count))) != nil }
        }
        removed += sweep(caches.appendingPathComponent("merges"), olderThan: 7 * 86_400, now: now) { UUID(uuidString: $0) != nil }
        return removed
    }

    private static func sweep(_ folder: URL, olderThan age: TimeInterval, now: Date, matches: (String) -> Bool) -> Int {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return 0 }
        var removed = 0
        for name in names where matches(name) {
            let url = folder.appendingPathComponent(name)
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey, .isDirectoryKey]),
                  values.isSymbolicLink != true, values.isDirectory == true,
                  let modified = values.contentModificationDate, now.timeIntervalSince(modified) > age else { continue }
            if (try? fm.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }
}
