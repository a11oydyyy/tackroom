import Foundation

public struct AssistantModel: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let efforts: [String]
    // Some Antigravity models expose a separate ID for each effort.
    var variants: [String: String] = [:]

    public var requiresEffort: Bool { !variants.isEmpty && variants[""] == nil }

    public func matches(_ model: String) -> Bool {
        variants.isEmpty ? id == model : variants.values.contains(model)
    }

    public func selecting(_ tool: SkillAssistant.Tool, effort: String) -> SkillAssistant {
        let level = efforts.contains(effort) ? effort : (requiresEffort ? efforts.first ?? "" : "")
        return SkillAssistant(tool: tool, model: variants[level] ?? id, effort: level)
    }
}

extension SkillAssistant.Tool {
    public var efforts: [String] {
        switch self {
        case .codex: ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
        case .claude: ["low", "medium", "high", "xhigh", "max"]
        case .agy: ["none", "low", "medium", "high", "xhigh", "max"]
        }
    }

    public func boundEffort(_ model: String) -> String? {
        guard self == .agy else { return nil }
        return efforts.first { model.hasSuffix("-" + $0) }
    }

    private static let limit = 12 * 1024 * 1024

    /// Opening the picker never invokes the CLI or initiates a network request.
    public func localModels() -> [AssistantModel] {
        switch self {
        case .claude:
            return ["opus", "sonnet", "haiku", "fable"].map {
                AssistantModel(id: $0, title: $0.capitalized, efforts: $0 == "haiku" ? [] : efforts)
            }
        case .codex:
            let url = Paths.home.appendingPathComponent(".codex/models_cache.json")
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, (info.fileSize ?? .max) < Self.limit,
                  let data = try? Data(contentsOf: url) else { return [] }
            return parseModels(data)
        case .agy: return []
        }
    }

    public func refreshModels() throws -> [AssistantModel] {
        guard self != .claude else { return localModels() }
        let error = TackroomError.invalid(L("無法取得模型清單。可使用 CLI 預設值或輸入模型 ID。"))
        let data = try run(self == .codex ? ["debug", "models"] : ["models"], input: Data(),
                           timeout: 20, limit: Self.limit, failure: error)
        let models = parseModels(data)
        guard !models.isEmpty else { throw error }
        return models
    }

    private struct Catalog: Decodable {
        struct Item: Decodable {
            struct Level: Decodable { let effort: String }
            let slug: String
            let display_name: String?
            let visibility: String?
            let supported_reasoning_levels: [Level]?
        }
        let models: [Item]
    }

    func parseModels(_ data: Data) -> [AssistantModel] {
        var seen = Set<String>()
        if self == .codex {
            let decoder = JSONDecoder()
            let rows = (try? decoder.decode(Catalog.self, from: data).models)
                ?? (try? decoder.decode([Catalog.Item].self, from: data)) ?? []
            return rows.compactMap { row in
                guard row.visibility == nil || row.visibility == "list",
                      SkillAssistant.validModel(row.slug), seen.insert(row.slug).inserted else { return nil }
                let levels = row.supported_reasoning_levels?.map(\.effort) ?? efforts
                return AssistantModel(id: row.slug, title: row.display_name ?? row.slug, efforts: efforts.filter(levels.contains))
            }
        }
        var models: [AssistantModel] = []
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, SkillAssistant.validModel(pair[0]), seen.insert(pair[0]).inserted else { continue }
            let id = pair[0], title = pair[1]
            if let effort = boundEffort(id) {
                let group = String(id.dropLast(effort.count + 1))
                let suffix = " (\(effort))"
                let label = title.lowercased().hasSuffix(suffix) ? String(title.dropLast(suffix.count)) : title
                if let index = models.firstIndex(where: { $0.id == group && $0.requiresEffort }) {
                    var variants = models[index].variants
                    variants[effort] = id
                    models[index] = AssistantModel(id: group, title: label, efforts: efforts.filter { variants[$0] != nil }, variants: variants)
                } else {
                    models.append(AssistantModel(id: group, title: label, efforts: [effort], variants: [effort: id]))
                }
            } else {
                models.append(AssistantModel(id: id, title: title, efforts: efforts))
            }
        }
        // A plain ID and its effort-specific siblings share one row. The
        // plain ID supplies the CLI default when the user clears the effort.
        let groups = Set(models.filter(\.requiresEffort).map(\.id))
        let plain = Set(models.filter { !$0.requiresEffort }.map(\.id))
        let combined = groups.intersection(plain)
        models.removeAll { combined.contains($0.id) && !$0.requiresEffort }
        for i in models.indices where combined.contains(models[i].id) {
            let id = models[i].id
            models[i].variants[""] = id
        }
        return models
    }
}
