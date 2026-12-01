import Foundation

/// One line of Activity: one commit in the store.
public struct ActivityEntry: Sendable, Hashable, Identifiable {
    public var id: String          // commit hash
    public var date: Date
    /// `gui`, `cli:<agent>`, or `external`.
    public var actor: String
    public var title: String
    public var op: JournalOp?
    /// A later commit undid this one.
    public var undone: Bool
    /// For an undo: the operation it reversed, even when that entry is
    /// older than the ones loaded.
    public var undid: JournalOp?
    public var batch: String?

    public var skillNames: [String] {
        if case .undo? = op { return undid?.skillNames ?? [] }
        return op?.skillNames ?? []
    }

    public func isAbout(_ skill: String) -> Bool { skillNames.contains(skill) }

    public var canUndo: Bool {
        guard let op, !undone else { return false }
        switch op {
        case .undo, .mcpUndo, .setting, .projectSetting: return false
        case .toggleMany(let changes, _) where changes.isEmpty: return false
        case .mcp(let changes) where changes.isEmpty: return false
        default: return true
        }
    }

    static let batchTrailer = "Tackroom-Batch: "
    static let opTrailer = "Tackroom-Op: "

    /// Commit message: `[actor] title`, then the operation for undo.
    static func message(title: String, actor: String, op: JournalOp, batch: String? = nil) -> String {
        let json = (try? JSONEncoder().encode(op)).map { $0.base64EncodedString() } ?? ""
        return "[\(actor)] \(title)\n\n\(opTrailer)\(json)" + (batch.map { "\n\(batchTrailer)\($0)" } ?? "")
    }
}

public enum Activity {
    static let format = "--format=%H%x1f%aI%x1f%B%x1e"

    static func mcpUndoTransactions(of id: String, store: Store) throws -> Set<UUID> {
        guard (7...64).contains(id.count), id.allSatisfy(\.isHexDigit) else { throw MCPWriteIssue.externalUndo }
        let log = try store.git.run(["log", format, "--fixed-strings", "--grep=" + ActivityEntry.opTrailer, "\(id)..HEAD", "--"])
        return Set(parse(log).flatMap { entry -> [UUID] in
            guard case .mcpUndo(let original, let changes) = entry.op, original == id else { return [] }
            return changes.map(\.transaction)
        })
    }

    /// Batches in the visible activity that still have an undoable entry anywhere in history.
    public static func undoableBatches(in entries: [ActivityEntry], store: Store) -> Set<String> {
        var batches = Set(entries.filter(\.canUndo).compactMap(\.batch))
        for batch in Set(entries.compactMap(\.batch)).subtracting(batches) {
            if let history = try? batchEntries(batch, store: store), history.contains(where: \.canUndo) {
                batches.insert(batch)
            }
        }
        return batches
    }

    static func batchEntries(_ batch: String, store: Store) throws -> [ActivityEntry] {
        let log = try store.git.run(["log", format, "--fixed-strings", "--grep=" + ActivityEntry.batchTrailer + batch])
        let ids = Set(parse(log).filter { $0.batch == batch && $0.canUndo }.map(\.id))
        return try batchEntries(batch, ids: ids, store: store)
    }

    /// Read the confirmed commits and their later undo records in history order.
    static func batchEntries(_ batch: String, ids: Set<String>, store: Store) throws -> [ActivityEntry] {
        guard !ids.isEmpty else { return [] }
        let undoMatches = try ids.sorted().map { id in
            "--grep=" + ActivityEntry.opTrailer + (try JSONEncoder().encode(JournalOp.undo(of: id))).base64EncodedString()
        }
        let log = try store.git.run(["log", "--topo-order", format, "--fixed-strings",
                                     "--grep=" + ActivityEntry.batchTrailer + batch] + undoMatches)
        var undone = Set<String>()
        var entries: [ActivityEntry] = []
        for var entry in parse(log) {
            if case .undo(let id)? = entry.op { undone.insert(id) }
            if entry.batch == batch, ids.contains(entry.id) {
                entry.undone = undone.contains(entry.id)
                entries.append(entry)
            }
        }
        return entries
    }

    public static func recent(store: Store = Store(), skill: String? = nil, limit: Int = 30) -> [ActivityEntry] {
        let entries = load(store: store)
        let matches = skill.map { name in entries.filter { $0.isAbout(name) } } ?? entries
        return Array(matches.prefix(min(max(limit, 1), 200)))
    }

    public static func load(store: Store = Store(), limit: Int = 200) -> [ActivityEntry] {
        guard store.exists, let log = try? store.git.run(["log", "-n", "\(limit)", format]) else { return [] }
        var entries = parse(log)
        // Mark entries that a later undo reversed.
        let undoneIDs = Set(entries.compactMap { e -> String? in
            if case .undo(let of) = e.op { return of } else { return nil }
        })
        for i in entries.indices where undoneIDs.contains(entries[i].id) { entries[i].undone = true }
        // What each undo reversed; entries past the limit are read one by one.
        var byID = Dictionary(entries.map { ($0.id, $0.op) }, uniquingKeysWith: { a, _ in a })
        let missing = Set(entries.compactMap { e -> String? in
            if case .undo(let of)? = e.op, byID[of] == nil, of.count >= 7, of.allSatisfy(\.isHexDigit) { return of }
            return nil
        })
        // One git call for all of them, without walking the history; if one
        // is gone, each on its own. Short ids map to the full ones git gives.
        if !missing.isEmpty {
            var found: [ActivityEntry] = []
            if let log = try? store.git.run(["log", "--no-walk=unsorted", format] + missing.sorted()) {
                found = parse(log)
            } else {
                for id in missing.sorted() {
                    if let log = try? store.git.run(["log", "--no-walk", format, id]) { found += parse(log) }
                }
            }
            for id in missing {
                if let e = found.first(where: { $0.id.hasPrefix(id) }) { byID[id] = e.op }
            }
        }
        for i in entries.indices {
            if case .mcpUndo(_, let changes)? = entries[i].op {
                entries[i].undid = .mcp(changes: changes)
                continue
            }
            guard case .undo(let of)? = entries[i].op else { continue }
            // What the undo really reversed: a batch's switches, not entries it only tidied.
            if case .toggleMany(let changes, _)?? = byID[of] {
                entries[i].undid = .toggleMany(changes: changes, tidied: nil)
            } else {
                entries[i].undid = byID[of] ?? nil
            }
        }
        return entries
    }

    static func parse(_ log: String) -> [ActivityEntry] {
        let iso = ISO8601DateFormatter()
        var entries: [ActivityEntry] = []
        for record in log.components(separatedBy: "\u{1e}") {
            let fields = record.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\u{1f}")
            guard fields.count >= 3 else { continue }
            let body = fields[2]
            let subject = body.components(separatedBy: "\n").first ?? ""
            var actor = "external"
            var title = subject
            if subject.hasPrefix("["), let close = subject.firstIndex(of: "]") {
                actor = String(subject[subject.index(after: subject.startIndex)..<close])
                title = String(subject[subject.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            let lines = body.components(separatedBy: "\n").dropFirst()
            var op: JournalOp?
            var batch: String?
            if let index = lines.lastIndex(where: { $0.hasPrefix(ActivityEntry.opTrailer) }),
               let data = Data(base64Encoded: String(lines[index].dropFirst(ActivityEntry.opTrailer.count))) {
                op = try? JSONDecoder().decode(JournalOp.self, from: data)
                if let trailer = lines.suffix(from: lines.index(after: index)).first(where: { $0.hasPrefix(ActivityEntry.batchTrailer) }) {
                    let id = String(trailer.dropFirst(ActivityEntry.batchTrailer.count))
                    if UUID(uuidString: id) != nil { batch = id }
                }
            }
            entries.append(ActivityEntry(id: fields[0], date: iso.date(from: fields[1]) ?? Date(),
                                         actor: actor, title: title, op: op, undone: false, batch: batch))
        }
        return entries
    }
}
