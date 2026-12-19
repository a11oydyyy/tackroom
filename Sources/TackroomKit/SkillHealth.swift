import Foundation

/// How much of an agent's opening context a skill takes: the name and
/// description every turned-on skill puts in front of the AI at the start of
/// each conversation. Counted in characters, since agents differ in how they
/// count; shown as an estimate.
public enum ContextBudget {
    /// Characters one skill adds to every conversation (0 when the AI is not
    /// told about it, e.g. a skill only you can call by name).
    public static func characters(of copy: SkillCopy, harnessID: String) -> Int {
        let aiSeesIt = copy.modelInvocable && !(harnessID == DefaultAdapters.codex.id && copy.codexImplicitOff)
        guard aiSeesIt else { return 0 }
        // "- name: description" plus a line break, roughly what agents list.
        return copy.name.count + copy.description.count + 4
    }

    /// Per agent: the total and the skills taking the most, largest first.
    /// Copies of one name the agent picks between at start (OpenCode) count
    /// once, at the largest of them.
    public static func byAgent(_ placements: [Placement]) -> [String: (total: Int, skills: [(name: String, characters: Int)])] {
        var out: [String: (Int, [(String, Int)])] = [:]
        let loaded = placements.filter { ($0.state.isActive || $0.state == .runtimeCandidate) && !$0.isHarnessOwned }
        for (harness, list) in Dictionary(grouping: loaded, by: \.harnessID) {
            var seen = Set<String>()
            var sizes = list.filter { $0.state.isActive }.compactMap { p -> (String, Int)? in
                guard seen.insert(p.copy.name + "|" + p.copy.entryPath).inserted else { return nil }
                return (p.copy.name, characters(of: p.copy, harnessID: harness))
            }
            let candidates = Dictionary(grouping: list.filter { $0.state == .runtimeCandidate }, by: \.copy.name)
            for (name, copies) in candidates.sorted(by: { $0.key < $1.key }) {
                sizes.append((name, copies.map { characters(of: $0.copy, harnessID: harness) }.max() ?? 0))
            }
            sizes = sizes.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
            out[harness] = (sizes.reduce(0) { $0 + $1.1 }, sizes)
        }
        return out
    }
}

/// Plain checks on a skill's files: things that make agents skip it, or that
/// should not be shared. Kept conservative so ordinary skills stay quiet.
public struct HealthFinding: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable { case noDescription, shortDescription, longDescription, nameMismatch, largeFiles, privateFiles, longInstructions }
    public var id: String { kind.rawValue }
    public var kind: Kind
    public var text: String
}

public enum SkillHealth {
    public enum Report: Sendable, Equatable {
        case unavailable
        case checked([HealthFinding])

        public var findings: [HealthFinding] {
            if case .checked(let items) = self { return items }
            return []
        }
    }

    public static func check(_ copy: SkillCopy) -> [HealthFinding] {
        report(copy).findings
    }

    /// A missing or unreadable instruction file is not a successful check.
    public static func report(_ copy: SkillCopy?) -> Report {
        guard let copy, !copy.isBrokenLink, let file = copy.skillFile,
              let text = try? String(contentsOfFile: file, encoding: .utf8), !text.utf8.prefix(4096).contains(0)
        else { return .unavailable }
        var out: [HealthFinding] = []
        let description = copy.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if description.isEmpty {
            out.append(.init(kind: .noDescription, text: L("缺少說明：AI 無法判斷使用時機，通常不會主動使用。")))
        } else if description.count < 12 {
            out.append(.init(kind: .shortDescription, text: L("說明很短（\(description.count) 個字元）：寫清楚用途和使用時機，AI 才會在對的時候用它。")))
        } else if description.count > 1024 {
            out.append(.init(kind: .longDescription, text: L("說明超過 1,024 個字元；部分 agent 會截斷或拒絕載入，且每次對話都會佔用上下文空間。")))
        }
        if let folder = copy.folderName, !copy.isFlatFile, folder != copy.name {
            out.append(.init(kind: .nameMismatch, text: L("名稱「\(copy.name)」與資料夾「\(folder)」不同；部分 agent 以資料夾名稱為準。")))
        }
        guard let root = copy.isFlatFile ? nil : copy.resolvedPath else {
            return .checked(out + instructionLength(text))
        }
        var total: Int64 = 0
        var largest: (String, Int64)?
        var privates: [String] = []
        guard let walker = FileManager.default.enumerator(atPath: root) else { return .unavailable }
        while let rel = walker.nextObject() as? String {
            let last = (rel as NSString).lastPathComponent
            if Scanner.isIgnored(last) { walker.skipDescendants(); continue }
            if SkillPrivacy.isPrivate(last) { privates.append(rel); walker.skipDescendants(); continue }
            let attrs = walker.fileAttributes
            guard attrs?[.type] as? FileAttributeType == .typeRegular, let size = (attrs?[.size] as? NSNumber)?.int64Value else { continue }
            total += size
            if size > (largest?.1 ?? 0) { largest = (rel, size) }
        }
        if !privates.isEmpty {
            out.append(.init(kind: .privateFiles, text: L("含有可能存放密碼或個人資料的檔案：\(privates.prefix(3).joined(separator: L("、")))。分享此 skill 前請先確認。")))
        }
        if total > 20 * 1024 * 1024, let largest {
            let size = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            out.append(.init(kind: .largeFiles, text: L("檔案合計 \(size)，最大為 \(largest.0)；一般 skill 約數十 KB，請確認是否誤放檔案。")))
        }
        return .checked(out + instructionLength(text))
    }

    private static func instructionLength(_ text: String) -> [HealthFinding] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        guard lines > 800 else { return [] }
        return [.init(kind: .longInstructions, text: L("SKILL.md 有 \(lines) 行：內容很長時，可以把細節拆到其他檔案，只在需要時讀取。"))]
    }
}

/// Skills that are on but were not used lately, for agents whose conversation
/// logs Tackroom can count (Claude Code and Codex). Agents without logs are
/// never judged.
public enum UnusedSkills {
    public static let countedAgents: Set<String> = [DefaultAdapters.claudeCode.id, DefaultAdapters.codex.id]

    /// Whether a skill looks unused: on only for counted agents, the AI may use
    /// it, nothing in the last 30 days, and its files are older than that.
    /// `readable`: agents whose logs were read in full this time; others can't be judged.
    public static func isUnused(_ group: SkillGroup, uses: Int, lastChanged: Date?, now: Date = Date(),
                                readable: Set<String> = countedAgents) -> Bool {
        let active = group.placements.filter { ($0.state.isActive || $0.state == .runtimeCandidate) && !$0.isHarnessOwned }
        let judged = countedAgents.intersection(readable)
        guard !active.isEmpty, uses == 0, active.allSatisfy({ judged.contains($0.harnessID) && $0.modelCanUse }) else { return false }
        guard let lastChanged, now.timeIntervalSince(lastChanged) > 30 * 86400 else { return false }
        return true
    }
}
