import CryptoKit
import Foundation

struct VariantAdaptation {
    let assistant: SkillAssistant
    let instructions: String
    let automatic: Bool

    /// A lock copied across agents, commands, or source installations must not
    /// silently authorize another recipient of the private instructions.
    func approval(_ name: String, harness: String, entry: LockEntry) throws -> String {
        let fields = [assistant.rawValue, name, harness, entry.source, entry.path ?? "", entry.ref ?? "",
                      entry.installationID ?? entry.installedAt, instructions]
        let digest = SHA256.hash(data: try JSONEncoder().encode(fields))
        return assistant.rawValue + ":" + Data(digest).base64EncodedString()
    }
}

extension Store {
    func adaptationFile(_ name: String, harness: String) -> URL {
        stateDir.appendingPathComponent("adaptations")
            .appendingPathComponent(SkillName.folder(name))
            .appendingPathComponent(SkillName.folder(harness) + ".txt")
    }

    public func adaptationInstructions(_ name: String, harness: String) throws -> String? {
        let url = adaptationFile(name, harness: harness)
        try ProjectInstallationLocation.checkTarget(url.path, under: root.path)
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw FoundSkill.changed }
            return try String(contentsOf: url, encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }
}

extension LockEntry {
    public func approvedAssistant(_ name: String, harness: String, instructions: String) -> SkillAssistant? {
        guard let approval = readaptations?[harness], let command = approval.split(separator: ":").first,
              let assistant = SkillAssistant(rawValue: String(command)) else { return nil }
        let rule = VariantAdaptation(assistant: assistant, instructions: instructions, automatic: true)
        return (try? rule.approval(name, harness: harness, entry: self)) == approval ? assistant : nil
    }

    mutating func setReadaptation(_ approval: String?, harness: String) {
        var rules = readaptations ?? [:]
        rules[harness] = approval
        readaptations = rules.isEmpty ? nil : rules
    }
}

extension Operations {
    func recordAdaptation(_ rule: VariantAdaptation, name: String, harness: String, entry: inout LockEntry,
                          checks: inout [Step], steps: inout [Step], preview: inout [PreviewLine]) throws {
        let prior = try store.adaptationInstructions(name, harness: harness)
        let path = store.adaptationFile(name, harness: harness).path
        checks.append(.verifyText(path: path, text: prior))
        if prior != rule.instructions {
            steps.append(.writeFile(path: path, contents: rule.instructions))
            preview.append(.init(kind: .change, text: L("在本機儲存適配說明")))
        }
        if rule.automatic {
            preview.append(.init(kind: .warning, text: L("授權每次更新時將合併後的 SKILL.md 和適配說明交給 \(rule.assistant.label) 重新適配。")))
        } else if entry.readaptations?[harness] != nil {
            preview.append(.init(kind: .remove, text: L("停用自動適配")))
        }
        let approval = rule.automatic ? try rule.approval(name, harness: harness, entry: entry) : nil
        entry.setReadaptation(approval, harness: harness)
    }

    func clearAdaptation(_ name: String, harness: String, entry: inout LockEntry,
                         steps: inout [Step], preview: inout [PreviewLine]) throws {
        if entry.readaptations?[harness] != nil {
            entry.setReadaptation(nil, harness: harness)
            preview.append(.init(kind: .remove, text: L("停用自動適配")))
        }
        let file = store.adaptationFile(name, harness: harness)
        try ProjectInstallationLocation.checkTarget(file.path, under: store.root.path)
        if let fingerprint = try Scanner.removalFingerprint(at: file.path) {
            guard isRegularFile(file.path), !isSymlink(file.path) else { throw FoundSkill.changed }
            steps.append(.trashPath(path: file.path, fingerprint: fingerprint))
            preview.append(.init(kind: .remove, text: L("清除本機適配說明")))
        }
    }

    /// This control remains usable even when the CLI is missing or a saved
    /// instruction no longer matches the digest the user approved.
    public func planClearAdaptation(_ name: String, harness: String, keepingInstructions: Bool = false) -> Plan {
        let lock = store.readLock()
        var next = lock
        let title = keepingInstructions
            ? name + " · " + harness + " · " + L("停用自動適配")
            : L("清除 \(name) 的 \(harness) 適配說明")
        var plan = Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [], blocker: nil)
        do {
            guard var entry = lock.skills[name], entry.variants?[harness] != nil else { throw FoundSkill.changed }
            if keepingInstructions {
                guard entry.readaptations?[harness] != nil else { throw FoundSkill.changed }
                entry.setReadaptation(nil, harness: harness)
                plan.preview.append(.init(kind: .remove, text: L("停用自動適配")))
            } else {
                try clearAdaptation(name, harness: harness, entry: &entry, steps: &plan.steps, preview: &plan.preview)
            }
            guard !plan.preview.isEmpty else { throw FoundSkill.changed }
            next.skills[name] = entry
            plan.steps += [.patchLock(base: lock, new: next), .commit(title)]
        } catch { plan.blocker = error.localizedDescription }
        return plan
    }

    /// A preview reuses the exact CLI and instructions last authorized for
    /// this variant. Changing defaults cannot redirect an existing permission.
    func readapt(_ name: String, harness: String, approval: String, folder: URL, reviewed: String,
                 preview: inout [PreviewLine]) throws {
        guard permitsReadaptation, let instructions = try store.adaptationInstructions(name, harness: harness),
              let entry = store.readLock().skills[name], entry.readaptations?[harness] == approval,
              let assistant = entry.approvedAssistant(name, harness: harness, instructions: instructions) else {
            throw TackroomError.conflict(L("請在 Tackroom 核對 \(harness) 的自動適配授權和說明。"))
        }
        let url = folder.appendingPathComponent("SKILL.md")
        guard !isSymlink(url.path), try Scanner.removalFingerprint(at: folder.path, forInstall: true) == reviewed else {
            throw FoundSkill.changed
        }
        let document = try String(contentsOf: url, encoding: .utf8)
        guard SkillAssistant.accepts(document, name: name) else { throw FoundSkill.changed }
        let result = try assistant.generate(["document": document, "agent": harness, "adaptation": instructions], name: name)
        guard try Scanner.removalFingerprint(at: folder.path) == reviewed,
              store.readLock().skills[name] == entry,
              try store.adaptationInstructions(name, harness: harness) == instructions else { throw FoundSkill.changed }
        try result.write(to: url, atomically: true, encoding: .utf8)
        preview.append(.init(kind: .change, text: L("由 \(assistant.label) 重新適配 \(harness) 的 SKILL.md")))
        for line in Differ.diffLines(document, result) ?? [] where line.kind != .same {
            preview.append(.init(kind: line.kind == .added ? .add : .remove, text: line.text))
        }
    }
}
