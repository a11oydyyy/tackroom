import Foundation

/// Notices the user marked 「不用處理」. Each is remembered by a fingerprint of
/// the situation, so it comes back by itself when the situation changes
/// (for example a copy's content changes again).
/// Kept in `~/.tackroom/dismissed.json`, outside the store's git history.
public struct DismissedNotices: Sendable {
    public var url: URL
    public private(set) var keys: Set<String> = []

    public init(url: URL = Paths.home.appendingPathComponent(".tackroom/dismissed.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([String].self, from: data) {
            keys = Set(list)
        }
    }

    /// The fingerprint of one issue on one skill.
    public static func key(skill group: SkillGroup, issue: SkillIssue) -> String {
        let hashes = Set(group.placements.compactMap(\.copy.contentHash)).sorted().joined(separator: ",")
        switch issue {
        case .versionsDiffer: return "\(group.name)|differ|\(hashes)"
        case .drifted: return "\(group.name)|drifted|\(hashes)"
        // Set aside for 30 days from the day it was ignored (`set` adds the date).
        case .unused: return "\(group.name)|unused"
        case .duplicate(let id):
            let entries = group.placements.filter { $0.harnessID == id }.map(\.copy.entryPath).sorted().joined(separator: ",")
            return "\(group.name)|duplicate|\(id)|\(entries)"
        case .brokenLink(let entry): return "\(group.name)|broken|\(entry)"
        case .problem(let text): return "\(group.name)|problem|\(text)|\(hashes)"
        }
    }

    public func contains(_ group: SkillGroup, _ issue: SkillIssue, now: Date = Date()) -> Bool {
        let k = Self.key(skill: group, issue: issue)
        if case .unused = issue {
            return keys.contains { key in
                guard key.hasPrefix(k + "|") else { return false }
                let stamp = String(key.dropFirst(k.count + 1))
                if let day = Self.day.date(from: stamp) { return now.timeIntervalSince(day) < 30 * 86400 }
                // Written by an earlier version as year-month: lasts to that month's end.
                let parts = stamp.split(separator: "-").compactMap { Int($0) }
                let month = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
                return parts.count == 2 && parts[0] == month.year && parts[1] == month.month
            }
        }
        return keys.contains(k)
    }

    static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Issues still worth showing.
    public func open(_ group: SkillGroup) -> [SkillIssue] {
        group.issues.filter { !contains(group, $0) }
    }

    public mutating func set(_ group: SkillGroup, _ issue: SkillIssue, dismissed: Bool, now: Date = Date()) throws {
        let k = Self.key(skill: group, issue: issue)
        if case .unused = issue {
            keys = keys.filter { !$0.hasPrefix(k + "|") }
            if dismissed { keys.insert(k + "|" + Self.day.string(from: now)) }
        } else if dismissed { keys.insert(k) } else { keys.remove(k) }
        try save()
    }

    public mutating func removeAll() throws {
        keys = []
        try save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(keys.sorted()).write(to: url, options: .atomic)
    }
}
