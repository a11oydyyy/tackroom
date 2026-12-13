import Foundation

public struct AdoptionReview: Codable, Sendable, Hashable {
    public struct Difference: Codable, Sendable, Hashable {
        public let relativePath: String
        public let modes: [String?]
        public let contentDiffers: Bool
    }

    public let name: String
    public let paths: [String]
    public let differences: [Difference]
    public var canChooseSource: Bool { !differences.isEmpty && !differences.contains(where: \.contentDiffers) }
    let fingerprints: [String: String]

    init(name: String, paths: [String]) throws {
        self.name = name
        self.paths = paths.sorted()
        if paths.count == 1, let path = paths.first {
            guard let fingerprint = try Scanner.removalFingerprint(at: path, forInstall: true) else { throw FoundSkill.changed }
            fingerprints = [path: fingerprint]
            differences = []
            return
        }
        var fingerprints: [String: String] = [:]
        var files: [[Data: (mode: Int, contents: Scanner.FingerprintContents)]] = []
        for path in self.paths {
            var items: [Data: (Int, Scanner.FingerprintContents)] = [:]
            let fingerprint = try Scanner.removalFingerprint(at: path, forInstall: true) { relative, mode, contents in
                items[Data(relative.utf8)] = (mode, contents)
            }
            guard let fingerprint else { throw FoundSkill.changed }
            fingerprints[path] = fingerprint
            files.append(items)
        }
        self.fingerprints = fingerprints
        let entries = Set(files.flatMap(\.keys)).sorted { $0.lexicographicallyPrecedes($1) }
        differences = entries.compactMap { key in
            let items = files.map { $0[key] }
            let contentDiffers = Set(items.map { $0?.contents }).count > 1
            guard contentDiffers || Set(items.map { $0?.mode }).count > 1 else { return nil }
            let modes = items.map { $0.map { String(format: "%03o", $0.mode) } }
            let relative = key.isEmpty ? "." : String(decoding: key.dropFirst(), as: UTF8.self)
            return Difference(relativePath: relative, modes: modes, contentDiffers: contentDiffers)
        }
    }
}

extension Operations {
    public func planAdopt(_ group: SkillGroup, reviewing review: AdoptionReview, sourcePath: String) -> Plan {
        let name = group.name
        let original = store.readLock()
        let current = planAdopt(group, base: original)
        if current.adoptionAccessPath != nil { return current }
        let id = UUID()
        var plan = Plan(title: L("納入 Tackroom 管理 \(name)"), op: .packImport(names: [name], receipt: id),
                        actor: actor, preview: [], steps: [], blocker: nil)
        do {
            guard review.canChooseSource, current.adoptionReview == review,
                  let index = review.paths.firstIndex(of: sourcePath),
                  let fingerprint = review.fingerprints[sourcePath] else { throw FoundSkill.changed }
            let target = store.skillDir(name).path
            var builder = PackImportBuilder(ops: self, id: id, receipt: .init(previous: Lockfile()))
            try builder.protect(target)
            try builder.record(target, before: nil, after: fingerprint)
            builder.writes.append(.publishUpdate(from: sourcePath, to: target, previous: nil, reviewed: fingerprint))
            plan.preview = [.init(kind: .warning, text: L("採用 \(short(sourcePath)) 的檔案權限"))]
            for difference in review.differences {
                guard let mode = difference.modes[index] else { throw FoundSkill.changed }
                plan.preview.append(.init(kind: .change, text: "\(difference.relativePath)  \(mode)"))
            }

            let placements = adoptionPlacements(group.placements)
            guard let selected = placements.first(where: { $0.copy.entryPath == sourcePath }),
                  let hash = selected.copy.contentHash else { throw FoundSkill.changed }
            var moving: [String: String] = [:]
            for path in review.paths {
                guard let folder = Paths.realpath(path) else { throw FoundSkill.changed }
                moving[folder] = review.fingerprints[path]
            }
            var paths: [String: [String]] = [:]
            for p in placements {
                let path = p.copy.entryPath
                if let prior = p.copy.linkTarget, let folder = p.copy.resolvedPath, let before = moving[folder] {
                    guard Paths.realpath(path) == folder else { throw FoundSkill.changed }
                    try builder.protect(path, root: p.rootPath)
                    try builder.record(path, before: nil, link: target, priorLink: prior, priorFingerprint: before)
                    builder.writes += [.unlinkMatching(path: path, link: prior), .link(at: path, to: target)]
                    builder.preview.append(.init(kind: .change, text: L("捷徑改指向 Tackroom：\(short(path))")))
                    paths[p.harnessID, default: []].append(path)
                    continue
                }
                guard let before = review.fingerprints[path] else {
                    builder.preview.append(.init(kind: .keep, text: L("保留 \(short(path))")))
                    continue
                }
                try builder.protect(path, root: p.rootPath)
                let local = try builder.checkedCopy(path, name: name)
                guard local.fingerprint == before, local.contentHash == hash else { throw FoundSkill.changed }
                try builder.record(path, before: before, link: target)
                builder.writes += [.trashPath(path: path, fingerprint: before), .link(at: path, to: target)]
                builder.preview.append(.init(kind: .change, text: L("原資料夾移到垃圾桶，改成捷徑：\(short(path))（Tackroom 另存一份，可以恢復）")))
                paths[p.harnessID, default: []].append(path)
            }
            var entry = adoptedEntry(name: name, hash: hash, flat: false, harnesses: paths.keys.sorted())
            entry.installationID = UUID().uuidString
            for (agent, entries) in paths { rememberPaths(entries, agent: agent, name: name, entry: &entry) }
            var next = original
            next.skills[name] = entry
            try builder.finish(&plan, original: original, next: next)
        } catch { plan.blocker = error.localizedDescription }
        return plan
    }
}
