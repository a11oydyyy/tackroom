import Foundation

public enum ExplainMaterial: Encodable, Sendable {
    case skill(SkillReader.Contents)
    case update(UpdateExplainMaterial)

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .skill(let contents): try contents.encode(to: encoder)
        case .update(let material): try material.encode(to: encoder)
        }
    }
}

public struct UpdateExplainMaterial: Encodable, Sendable {
    public struct File: Encodable, Sendable {
        public let path: String
        public let kind: FileChange.Kind
        public let withheld: Bool
        public let hasLineDiff: Bool
    }

    public struct Finding: Encodable, Sendable {
        public let path: String
        public let severity: String
        public let topic: String
        public let text: String
    }

    public let name: String
    public let newHash: String
    public let from: String?
    public let to: String
    public let comparison: String
    public private(set) var files: [File] = []
    public private(set) var risks: [Finding] = []
    public private(set) var diff = ""
    public private(set) var note: String?

    static let byteLimit = 200 * 1024

    init(request: ExplainRequest, candidate: UpdateCandidate, store: Store) throws {
        name = candidate.name
        newHash = candidate.newHash
        from = request.fromCommit
        to = request.toCommit ?? candidate.toCommit
        comparison = candidate.basePath == nil ? "installed-to-new" : "base-to-new"
        let fallback = candidate.basePath == nil ? L("找不到上游原版，以下比較目前安裝的版本與新版。") : nil
        let truncated = L("解釋資料超過 200 KB，部分檔案、風險或差異已省略。")
        let changes = try Differ.compareForExplanation(old: candidate.authorChangesFrom, new: candidate.newPath,
                                                       oldStoreRoot: candidate.basePath == nil ? store.root : nil)
        if candidate.basePath == nil, !candidate.hasCurrentExplanationBaseline() {
            throw FoundSkill.changed
        }
        let unavailable = changes.contains { !$0.withheld && $0.lines == nil }
            ? L("有些檔案是二進位檔或太大，無法顯示逐行差異。") : nil
        let notes = [fallback, unavailable].compactMap { $0 }
        note = (notes + [truncated]).joined(separator: "\n")

        // Count JSON bytes, including escaping and the truncation note.
        let encoder = JSONEncoder()
        var remaining = Self.byteLimit - (try encoder.encode(self).count)
        var omitted = false
        func include<T: Encodable>(_ value: T, overhead: Int) throws -> Bool {
            let size = try encoder.encode(value).count + overhead
            guard size <= remaining else { omitted = true; return false }
            remaining -= size
            return true
        }

        let findings = changes.flatMap { change in change.risks.map { (change.path, $0) } }
        for (path, finding) in findings.sorted(by: { $0.1.severity > $1.1.severity }) {
            let row = Finding(path: path, severity: String(describing: finding.severity),
                              topic: String(describing: finding.topic), text: finding.text)
            guard try include(row, overhead: 1) else { break }
            risks.append(row)
        }

        // Several changed files can share the same withheld parent directory.
        let groups = Dictionary(grouping: changes, by: \.path)
        var listed: Set<String> = []
        for change in changes {
            guard !listed.contains(change.path) else { continue }
            let mixed = groups[change.path]?.contains { $0.kind != change.kind } == true
            let row = File(path: change.path, kind: mixed ? .modified : change.kind,
                           withheld: change.withheld, hasLineDiff: change.lines != nil)
            guard try include(row, overhead: 1) else { break }
            listed.insert(change.path)
            files.append(row)
        }

        diffFiles: for change in changes {
            guard listed.contains(change.path), let lines = change.lines else { continue }
            let header = "\n--- \(change.path)\n"
            var hasHeader = false
            for line in lines where line.kind != .same {
                let sign = line.kind == .removed ? "-" : "+"
                let row = (hasHeader ? "" : header) + sign + line.text + "\n"
                guard try include(row, overhead: -2) else {
                    // A single long line need not hide shorter changes in other files.
                    if remaining < 64 { break diffFiles }
                    continue
                }
                diff.append(row)
                hasHeader = true
            }
        }
        if !omitted { note = notes.isEmpty ? nil : notes.joined(separator: "\n") }
    }
}

/// Agent operations on the exchange. Only the app creates or cancels requests.
public struct ExplainService: Sendable {
    public let queue: ExplainQueue
    private let checker: UpdateChecker

    public init(checker: UpdateChecker = UpdateChecker()) {
        self.checker = checker
        queue = ExplainQueue(store: checker.store)
    }

    public func list() throws -> [ExplainRequest.Summary] {
        try queue.all().filter { $0.status == .waiting }.map(\.summary)
    }

    public func material(_ id: String) throws -> ExplainMaterial {
        let request = try queue.waiting(id)
        let material: ExplainMaterial
        switch request.kind {
        case .skill:
            material = .skill(try skill(for: request, listFiles: true))
        case .update:
            material = try withUpdate(for: request) { candidate in
                .update(try UpdateExplainMaterial(request: request, candidate: candidate, store: checker.store))
            }
        }
        try queue.confirmWaiting(request)
        return material
    }

    public func answer(_ id: String, text: String, agent: String) throws -> ExplainRequest {
        let text = try ExplainRequest.validatedText(text)
        let request = try queue.waiting(id)
        switch request.kind {
        case .skill:
            _ = try skill(for: request, listFiles: false)
            return try queue.answer(request, text: text, agent: agent)
        case .update:
            return try withUpdate(for: request) { _ in
                try queue.answer(request, text: text, agent: agent)
            }
        }
    }

    private func skill(for request: ExplainRequest, listFiles: Bool) throws -> SkillReader.Contents {
        if let source = request.skillSource,
           let snapshot = try? source.snapshot(for: request.name, store: checker.store, listFiles: listFiles),
           snapshot.hash == request.skillHash {
            return snapshot.contents
        }
        try queue.expire(request)
        throw TackroomError.conflict(L("這個 skill 的內容已變更，解釋請求已過期。"))
    }

    private func withUpdate<T>(for request: ExplainRequest, _ use: (UpdateCandidate) throws -> T) throws -> T {
        try checker.withCachedCheck(for: request.name) { result in
            if let failure = result.verificationFailure(for: request.name) {
                throw TackroomError.invalid(failure)
            }
            guard let candidate = result.updates.first, request.matches(.init(update: candidate)) else {
                try queue.expire(request)
                throw TackroomError.conflict(L("這個更新版本已變更，解釋請求已過期。"))
            }
            return try use(candidate)
        }
    }
}
