import Foundation

extension Operations {
    /// 內容定址的共同祖先可供紀錄復原與後續三方合併，不能再從可變的共用原件推測。
    private func ancestor(_ hash: String) throws -> String {
        guard hash.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw FoundSkill.changed }
        let path = store.root.appendingPathComponent("variant-bases/" + hash).path
        try ProjectInstallationLocation.checkTarget(path, under: store.root.path)
        return path
    }

    func saveAncestor(_ source: String, fingerprint: String, checks: inout [Step], writes: inout [Step]) throws {
        let path = try ancestor(fingerprint)
        if let existing = try Scanner.removalFingerprint(at: path, forInstall: true) {
            guard existing == fingerprint else { throw FoundSkill.changed }
            checks.append(.verifyUpdateSource(path: path, fingerprint: fingerprint))
        } else {
            checks.append(.verifyEntry(path: path, link: nil))
            writes.append(.publishUpdate(from: source, to: path, previous: nil, reviewed: fingerprint))
        }
    }

    public func planIndependentVersion(_ name: String, harness: String) -> Plan {
        variantPlan(name, harness: harness, source: nil, reset: false, original: store.readLock(), independent: true)
    }

    /// 只發布獨立版自上次分開以來的差異。保留獨立版，復原時一併回到先前的合併基準。
    public func planMergeIndependentVersion(_ name: String, harness: String) -> Plan {
        let original = store.readLock()
        let id = UUID()
        let label = adapters.first { $0.id == harness }?.shortName ?? harness
        var plan = Plan(title: L("將 \(label) 的修改合併至共用版"), op: .versionChange(name: name, receipt: id),
                        actor: actor, preview: [], steps: [], blocker: nil)
        let output = home.appendingPathComponent("Library/Caches/Tackroom/merges/\(UUID().uuidString)")
        var generated = false
        do {
            guard SkillName.isSafe(name), let entry = original.skills[name], entry.removedUpstreamAt == nil,
                  entry.variants?[harness] != nil, let hash = entry.independentBases?[harness] else { throw FoundSkill.changed }
            guard entry.linkedPath == nil else { throw TackroomError.conflict(L("原件由外部資料夾保管，請在原處合併。")) }
            let base = try ancestor(hash)
            let shared = store.skillDir(name).path
            let fork = store.variantDir(name, harness: harness).path
            var builder = PackImportBuilder(ops: self, id: id, receipt: .init(previous: Lockfile(skills: [name: entry])))
            for path in [shared, fork, base] { try builder.protect(path) }
            guard try Scanner.removalFingerprint(at: base, forInstall: true) == hash else { throw FoundSkill.changed }
            let local = try builder.checkedCopy(shared, name: name)
            let branch = try builder.checkedCopy(fork, name: name)
            guard branch.fingerprint != hash else { throw TackroomError.conflict(L("獨立版沒有新的修改。")) }
            let merged = try Merger.$assistant.withValue(nil) {
                try Merger.merge(base: base, local: shared, new: fork, into: output, preserveLocalFiles: true)
            }
            guard merged.conflicts.isEmpty else {
                plan.preview = merged.conflicts.map { PreviewLine(kind: .warning, text: $0) }
                throw TackroomError.conflict(L("兩邊修改了相同內容，請先比較版本。"))
            }
            generated = true
            let result = try builder.checkedCopy(output.path, name: name)
            guard result.fingerprint == merged.reviewed, local.fingerprint == merged.localFingerprint,
                  try Scanner.removalFingerprint(at: fork) == branch.fingerprint,
                  merged.baseFingerprint == hash, merged.newFingerprint == branch.fingerprint,
                  let copy = Scanner.readEntry(output.path, name: name, acceptFlatMarkdown: false),
                  copy.problem == nil, copy.name == name
            else { throw FoundSkill.changed }
            builder.checks += [.verifyUpdateSource(path: base, fingerprint: hash),
                               .verifyUpdateSource(path: fork, fingerprint: branch.fingerprint),
                               .verifyUpdateSource(path: shared, fingerprint: local.fingerprint)]
            try saveAncestor(fork, fingerprint: branch.fingerprint, checks: &builder.checks, writes: &builder.writes)
            try builder.updateComparedFolder(shared, name: name, chosen: result)
            var next = original
            if entry.upstreamHash == nil, entry.commit != nil, entry.remoteURL != nil {
                next.skills[name]?.upstreamHash = entry.contentHash
            }
            next.skills[name]?.contentHash = result.contentHash
            next.skills[name]?.independentBases?[harness] = branch.fingerprint
            next.skills[name]?.variants?[harness] = branch.contentHash
            let readers = Paths.$scopedHome.withValue(home) { Inventory.scan(adapters: adapters, forReading: true) }.filter { r in
                r.placements.contains { $0.copy.name == name && ($0.state.isActive || $0.state == .runtimeCandidate)
                    && $0.copy.resolvedPath == Paths.realpath(shared) }
            }.map { $0.adapter.shortName }
            if !readers.isEmpty { plan.preview.append(.init(kind: .change, text: L("會影響：\(readers.joined(separator: L("、")))"))) }
            plan.preview.append(.init(kind: .keep, text: L("保留 \(label) 的獨立版")))
            for file in Differ.compare(old: shared, new: output.path) {
                let kind: PreviewLine.Kind = file.kind == .removed ? .remove : file.kind == .added ? .add : .change
                plan.preview.append(.init(kind: file.risks.isEmpty ? kind : .warning, text: file.path))
            }
            try builder.finish(&plan, original: original, next: next)
            if local.fingerprint == result.fingerprint { try? FileManager.default.removeItem(at: output) }
        } catch {
            if generated { try? FileManager.default.removeItem(at: output) }
            plan.blocker = error.localizedDescription
        }
        return plan
    }
}
