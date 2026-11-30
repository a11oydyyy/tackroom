import Foundation

public struct ExplainRequest: Codable, Identifiable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case skill, update }
    public enum Status: String, Codable, Sendable { case waiting, answered, expired }

    public enum Comparison: Codable, Sendable, Hashable {
        case upstream(String)
        case installed(String)
    }

    public enum Subject: Sendable, Hashable {
        case skill(name: String, source: SkillReader.Source, hash: String)
        case update(name: String, newHash: String, fromCommit: String?, toCommit: String, comparison: Comparison?)

        public init(update: UpdateCandidate) {
            let comparison: Comparison? = update.basePath == nil
                ? .installed(update.reviewedLocal)
                : update.baseFingerprint.map(Comparison.upstream)
            self = .update(name: update.name, newHash: update.newHash, fromCommit: update.fromCommit,
                           toCommit: update.toCommit, comparison: comparison)
        }
    }

    public let id: String
    public let kind: Kind
    public let name: String
    public let skillSource: SkillReader.Source?
    public let skillHash: String?
    public let newHash: String?
    public let fromCommit: String?
    public let toCommit: String?
    public let comparison: Comparison?
    public let createdAt: Date
    public internal(set) var status: Status = .waiting
    public internal(set) var answer: String?
    public internal(set) var answeredBy: String?
    public internal(set) var answeredAt: Date?

    init(id: String, subject: Subject, createdAt: Date) {
        self.id = id
        self.createdAt = createdAt
        switch subject {
        case .skill(let name, let source, let hash):
            kind = .skill
            self.name = name
            skillSource = source
            skillHash = hash
            newHash = nil
            fromCommit = nil
            toCommit = nil
            comparison = nil
        case .update(let name, let hash, let from, let to, let comparison):
            kind = .update
            self.name = name
            skillSource = nil
            skillHash = nil
            newHash = hash
            fromCommit = from
            toCommit = to
            self.comparison = comparison
        }
    }

    public var deadline: Date { createdAt.addingTimeInterval(24 * 60 * 60) }

    public func matches(_ subject: Subject) -> Bool {
        switch subject {
        case .skill(let name, let source, let hash):
            return kind == .skill && self.name == name && skillHash == hash && (skillSource == nil || skillSource == source)
        case .update(let name, let hash, let from, _, let comparison):
            // HEAD can move when an unrelated skill in the same repo changes.
            return kind == .update && self.name == name && newHash == hash && fromCommit == from
                && comparison != nil && self.comparison == comparison
        }
    }

    public static func validID(_ id: String) -> Bool {
        id.utf8.count == 8 && id.utf8.allSatisfy { "0123456789abcdef".utf8.contains($0) }
    }

    public static let answerByteLimit = 16 * 1024

    public static func validateAnswerSize(_ size: Int) throws {
        guard size <= answerByteLimit else {
            throw TackroomError.invalid(L("說明的 UTF-8 大小不得超過 16 KB。"))
        }
    }

    public static func validatedText(_ raw: String) throws -> String {
        try validateAnswerSize(raw.utf8.count)
        guard !raw.unicodeScalars.contains(where: { $0.properties.isBidiControl }) else {
            throw TackroomError.invalid(L("說明不能含有雙向文字控制字元。"))
        }
        let text = String(raw.unicodeScalars.filter { $0 == "\n" || $0.properties.generalCategory != .control })
        guard (1...4000).contains(text.count), text.contains(where: { !$0.isWhitespace }) else {
            throw TackroomError.invalid(L("說明須為 1 到 4000 個字元，且不能只有空白。"))
        }
        return text
    }

    public struct Summary: Encodable, Sendable {
        public let id: String
        public let kind: Kind
        public let name: String
        public let from: String?
        public let to: String?
    }

    public var summary: Summary { Summary(id: id, kind: kind, name: name, from: fromCommit, to: toCommit) }
}

/// Local exchange with MCP clients, next to the store and outside its Git history.
public struct ExplainQueue: Sendable {
    private static let capacity = 50
    public let dir: URL

    public init(store: Store = Store()) {
        dir = store.root.deletingLastPathComponent().appendingPathComponent("explain", isDirectory: true)
    }

    private static var expired: TackroomError { .conflict(L("這筆解釋請求已過期。")) }
    private static var answered: TackroomError { .conflict(L("這筆解釋請求已有回答。")) }
    private static var missing: TackroomError { .notFound(L("找不到這筆解釋請求。")) }

    public func create(_ subject: ExplainRequest.Subject, now: Date = Date()) throws -> ExplainRequest {
        try withLock {
            let requests = try load(now: now)
            let oldest = requests.reversed()
            let evictionOrder = oldest.filter { $0.status != .waiting } + oldest.filter { $0.status == .waiting }
            var id: String
            var info = stat()
            repeat { id = String(UUID().uuidString.prefix(8)).lowercased() }
            while lstat(url(id).path, &info) == 0
            for old in evictionOrder.prefix(max(0, requests.count + 1 - Self.capacity)) {
                try FileManager.default.removeItem(at: url(old.id))
            }

            let createdAt = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            let request = ExplainRequest(id: id, subject: subject, createdAt: createdAt)
            try save(request)
            return request
        }
    }

    public func all(now: Date = Date()) throws -> [ExplainRequest] {
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try withLock { try load(now: now) }
    }

    public func cancel(_ id: String, now: Date = Date()) throws {
        let request = try waiting(id, now: now)
        try expire(request, now: now)
    }

    func waiting(_ id: String, now: Date = Date()) throws -> ExplainRequest {
        guard ExplainRequest.validID(id), FileManager.default.fileExists(atPath: dir.path) else { throw Self.missing }
        return try withLock { try waitingLocked(id, now: now) }
    }

    func confirmWaiting(_ expected: ExplainRequest) throws {
        try withLock { _ = try waitingLocked(expected.id, now: Date(), expected: expected) }
    }

    func expire(_ expected: ExplainRequest, now: Date = Date()) throws {
        try withLock {
            var request = try waitingLocked(expected.id, now: now, expected: expected)
            request.status = .expired
            try save(request)
        }
    }

    func answer(_ expected: ExplainRequest, text: String, agent: String, now: () -> Date = Date.init) throws -> ExplainRequest {
        try withLock {
            let now = now()
            var request = try waitingLocked(expected.id, now: now, expected: expected)
            request.status = .answered
            request.answer = text
            request.answeredBy = agent
            request.answeredAt = now
            try save(request)
            return request
        }
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileLock.withDirectory(at: dir, privatePermissions: 0o700, body)
    }

    private func load(now: Date) throws -> [ExplainRequest] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).compactMap { file in
            guard file.pathExtension == "json", let request = read(file.deletingPathExtension().lastPathComponent) else { return nil }
            return try expireIfDue(request, now: now)
        }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    private func waitingLocked(_ id: String, now: Date, expected: ExplainRequest? = nil) throws -> ExplainRequest {
        guard let stored = read(id) else { throw Self.missing }
        let request = try expireIfDue(stored, now: now)
        switch request.status {
        case .waiting:
            guard expected == nil || request == expected else { throw Self.missing }
            return request
        case .answered: throw Self.answered
        case .expired: throw Self.expired
        }
    }

    private func expireIfDue(_ request: ExplainRequest, now: Date) throws -> ExplainRequest {
        guard request.status == .waiting, now >= request.deadline else { return request }
        var request = request
        request.status = .expired
        try save(request)
        return request
    }

    private func url(_ id: String) -> URL { dir.appendingPathComponent(id + ".json") }

    private func read(_ id: String) -> ExplainRequest? {
        guard ExplainRequest.validID(id) else { return nil }
        let file = url(id)
        guard let attributes = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let request = try? decoder.decode(ExplainRequest.self, from: data), request.id == id else { return nil }
        return request
    }

    private func save(_ request: ExplainRequest) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(request).write(to: url(request.id), options: .atomic)
    }
}
