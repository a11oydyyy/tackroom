import Foundation

extension LockEntry {
    /// Only unbound, local store copies may opt in to a new pack source.
    public var canJoinImportedPack: Bool {
        linkedPath == nil && pack == nil && (source == "adopted" || source.hasPrefix("local:"))
    }
}

/// Import is one reversible operation. All inputs are checked and staged first,
/// then originals are backed up, store copies published, and agent links switched.
/// The commit identifies an immutable receipt. Undo checks that commit's lock
/// and every affected path before restoring the original (possibly edited) bytes.
struct PackImportReceipt: Codable {
    struct Change: Codable {
        let path: String
        let before: String?
        let after: String?
        let link: String?
        /// Exact destination of an existing shortcut, including relative paths.
        var priorLink: String?
        var priorFingerprint: String?
    }
    let previous: Lockfile
    var changes: [Change] = []
    var variantReset: VariantResetReceipt?

    static func folder(_ id: UUID) -> String { "imports/" + id.uuidString }
}

extension Operations {
    func rejectGitMetadata(_ path: String) throws {
        guard !isSymlink(path), !isRegularFile(path),
              let files = FileManager.default.enumerator(atPath: path),
              !files.contains(where: { ($0 as? String).map { ($0 as NSString).lastPathComponent.lowercased() == ".git" } ?? false }) else {
            throw TackroomError.conflict(L("無法安全接管：\(short(path))"))
        }
    }

    public func planPackImport(_ skills: [FoundSkill], harnesses: [String], source: String,
                               commit: String?, ref: String? = nil, sourceFolder: String? = nil,
                               binding: SkillPack?, keepEdits: Bool) -> Plan {
        let names = skills.map(\.name)
        let original = store.readLock()
        let receiptID = UUID()
        let title = L("接管技能包 \(binding?.title ?? source)")
        var plan = Plan(title: title, op: .packImport(names: names, receipt: receiptID),
                        actor: actor, preview: [], steps: [], blocker: nil)
        do {
            guard !names.isEmpty, Set(names.map { $0.lowercased() }).count == names.count,
                  names.allSatisfy(SkillName.isSafe) else { throw FoundSkill.changed }
            let remote = SkillFamily.key(source: source)
            guard remote != nil || (source.hasPrefix("local:") && binding == nil) else { throw FoundSkill.changed }
            if let binding {
                guard binding.id.hasPrefix("local:"), let first = binding.members.first,
                      SkillPack.indexed(in: original)[first] == binding,
                      Set(binding.members).isSubset(of: names) else {
                    throw TackroomError.conflict(L("請確認來源包含本機技能包的全部成員。"))
                }
                plan.packAuthorization = original.skills.filter { binding.members.contains($0.key) }
            }
            let id = remote ?? "local:" + UUID().uuidString
            let alias = remote == nil ? URL(fileURLWithPath: String(source.dropFirst(6))).deletingPathExtension().lastPathComponent
                : binding?.settings.alias
            let settings = SkillPackSettings.subscription(id: id, ref: ref, sourceFolder: sourceFolder, alias: alias)
            let placements = Paths.$scopedHome.withValue(home) {
                Inventory.scan(adapters: adapters, codexDisabled: [], forReading: true).flatMap(\.placements)
            }
            var builder = PackImportBuilder(ops: self, id: receiptID, receipt: .init(
                previous: Lockfile(skills: original.skills.filter { names.contains($0.key) })))
            var lock = original
            for skill in skills {
                let old = original.skills[skill.name]
                if let old {
                    guard old.linkedPath == nil,
                          binding?.members.contains(skill.name) == true
                          || old.canJoinImportedPack else {
                        throw TackroomError.conflict(L("「\(skill.name)」已經由 Tackroom 管理。"))
                    }
                }
                lock.skills[skill.name] = try builder.add(skill, old: old, harnesses: harnesses, source: source,
                    commit: commit, ref: ref, settings: settings, keepEdits: keepEdits,
                    placements: placements.filter { $0.declaredName == skill.name && $0.scope == .global })
            }
            plan.preview = [.init(kind: .change, text: L("來源：\(source)")),
                            .init(kind: .keep, text: L("現有成員保留原本的啟用範圍，所選 agent 只套用於新成員。"))]
            try builder.finish(&plan, original: original, next: lock)
        } catch { plan.blocker = error.localizedDescription }
        return plan
    }

    /// Older subscriptions could leave a separate original in ~/.agents/skills.
    /// Attach only the reviewed entries, without reinstalling the subscription,
    /// changing its upstream identity, or turning on additional agent switches.
    public func planAdoptSharedCopies(_ copies: [SkillCopy], pack: SkillPack? = nil) -> Plan {
        let original = store.readLock()
        let names = Set(copies.map(\.name)).sorted()
        let id = UUID()
        var plan = Plan(title: L("納管共用目錄的副本"), op: .packImport(names: names, receipt: id),
                        actor: actor, preview: [], steps: [], blocker: nil)
        do {
            guard let target = sharedTarget, let root = writeDir(target), !names.isEmpty else { throw FoundSkill.changed }
            if let pack {
                guard let first = names.first, SkillPack.indexed(in: original)[first] == pack,
                      Set(names).isSubset(of: pack.members) else { throw FoundSkill.changed }
                plan.packAuthorization = original.skills.filter { pack.members.contains($0.key) }
            }
            var next = original
            var builder = PackImportBuilder(ops: self, id: id, receipt: .init(
                previous: Lockfile(skills: original.skills.filter { names.contains($0.key) })))
            for name in names {
                guard var entry = original.skills[name], !entry.harnesses.contains(target.id),
                      entry.linkedPath == nil, entry.removedUpstreamAt == nil else { throw FoundSkill.changed }
                let source = store.location(of: name, entry: entry, harness: target.id)
                try builder.protect(source)
                let base = try builder.checkedCopy(source, name: name)
                builder.checks.append(.verifyUpdateSource(path: source, fingerprint: base.fingerprint))
                var paths: [String] = []
                for copy in copies where copy.name == name {
                    let path = copy.entryPath
                    guard relativeEntry(path, root: root) != nil, !paths.contains(path) else { throw FoundSkill.changed }
                    try builder.protect(path, root: root)
                    if let link = copy.linkTarget {
                        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
                        guard URL(fileURLWithPath: link, relativeTo: parent).standardizedFileURL.path == source,
                              Paths.pointsTo(path, source) else {
                            throw TackroomError.conflict(L("保留外部捷徑，無法接管：\(short(path))"))
                        }
                        builder.checks.append(.verifyEntry(path: path, link: link))
                        builder.preview.append(.init(kind: .keep, text: L("保留已納管的捷徑：\(short(path))")))
                    } else {
                        let local = try builder.checkedCopy(path, name: name)
                        guard local.fingerprint == base.fingerprint, local.contentHash == copy.contentHash else {
                            throw TackroomError.conflict(L("副本內容或權限不同，請先比較：\(short(path))"))
                        }
                        try builder.record(path, before: local.fingerprint, link: source)
                        builder.writes += [.trashPath(path: path, fingerprint: local.fingerprint), .link(at: path, to: source)]
                        builder.preview.append(.init(kind: .change, text: L("原資料夾移到垃圾桶，改成捷徑：\(short(path))")))
                    }
                    paths.append(path)
                }
                rememberPaths(paths, agent: target.id, name: name, entry: &entry)
                entry.harnesses.append(target.id)
                next.skills[name] = entry
            }
            try builder.finish(&plan, original: original, next: next)
        } catch { plan.blocker = error.localizedDescription }
        return plan
    }

    func planUndoPackImport(_ names: [String], receipt id: UUID, entry: ActivityEntry, lock: Lockfile) throws -> Plan {
        let relative = PackImportReceipt.folder(id)
        let data = try store.git.run(["show", "\(entry.id):\(relative)/receipt.json"])
        let receipt = try JSONDecoder().decode(PackImportReceipt.self, from: Data(data.utf8))
        let applied = Lockfile.parse(try store.git.run(["show", "\(entry.id):tackroom.lock"]))
        var restored = lock
        var allowed = Set<String>()
        var linkedOriginals = Set<String>()
        for name in names {
            guard let current = lock.skills[name], current == applied.skills[name] else { throw FoundSkill.changed }
            allowed.insert(store.skillDir(name).path)
            if let linked = current.linkedPath { linkedOriginals.insert(linked) }
            for agent in current.variants?.keys.sorted() ?? [] { allowed.insert(store.variantDir(name, harness: agent).path) }
            restored.skills[name] = receipt.previous.skills[name]
        }
        var builder = PackImportBuilder(ops: self, id: id, receipt: receipt)
        if let reset = receipt.variantReset {
            guard names.count == 1, let name = names.first, receipt.changes.isEmpty,
                  let current = lock.skills[name], let prior = restored.skills[name] else { throw FoundSkill.changed }
            try restoreVariantReset(reset, name: name, current: current, prior: prior, lock: lock, builder: &builder)
        }
        for (index, change) in receipt.changes.enumerated().reversed() {
            let path = change.path
            if let after = change.after {
                guard allowed.contains(path), change.link == nil else { throw FoundSkill.changed }
                try builder.protect(path)
                try checkReviewedFolder(path, expected: after, mayAlreadyBeRemoved: false)
                builder.checks.append(.verifyUpdateSource(path: path, fingerprint: after))
                if change.before == nil { builder.writes.append(.trashPath(path: path, fingerprint: after)) }
            } else {
                guard let root = writable.compactMap(writeDir).first(where: { relativeEntry(path, root: $0) != nil }),
                      change.link.map({ allowed.contains($0) || linkedOriginals.contains($0) }) ?? true else { throw FoundSkill.changed }
                try builder.protect(path, root: root)
                guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == change.link,
                      change.link != nil || !FileManager.default.fileExists(atPath: path) else { throw FoundSkill.changed }
                builder.checks.append(.verifyEntry(path: path, link: change.link))
                if let link = change.link { builder.writes.append(.unlinkMatching(path: path, link: link)) }
            }
            if let prior = change.priorLink {
                guard change.link != nil, change.before == nil, change.after == nil,
                      let expected = change.priorFingerprint else { throw FoundSkill.changed }
                try builder.verifyPriorDestination(prior, at: path, expected: expected)
                builder.writes.append(.link(at: path, to: prior))
                builder.preview.append(.init(kind: .change, text: L("放回捷徑 \(short(path))")))
            } else if let before = change.before {
                let backup = builder.folder + "/\(index)"
                try builder.protect(backup)
                guard try Scanner.removalFingerprint(at: backup, forInstall: true) == before else { throw FoundSkill.changed }
                builder.checks.append(.verifyUpdateSource(path: backup, fingerprint: before))
                builder.writes.append(.publishUpdate(from: backup, to: path, previous: change.after, reviewed: before))
                builder.preview.append(.init(kind: .change, text: L("把檔案放回原處：\(short(path))")))
            } else {
                builder.preview.append(.init(kind: .remove, text: L("移除：\(short(path))")))
            }
        }
        let title = L("復原：\(entry.title)")
        var plan = Plan(title: title, op: .undo(of: entry.id), actor: actor,
            preview: builder.preview + names.map { .init(kind: .change, text: $0) },
            steps: builder.checks + builder.writes + [.patchLock(base: lock, new: restored), .commit(title)], blocker: nil)
        plan.projectUpdateTargets = builder.roots
        return plan
    }
}

struct PackImportBuilder {
    let ops: Operations
    let id: UUID
    var receipt: PackImportReceipt
    var roots: [String: String] = [:]
    var checkedGitFolders = Set<String>()
    var preview: [PreviewLine] = []
    var checks: [Step] = []
    var backups: [Step] = []
    var writes: [Step] = []
    var folder: String { ops.store.root.appendingPathComponent(PackImportReceipt.folder(id)).path }

    mutating func finish(_ plan: inout Plan, original: Lockfile, next: Lockfile) throws {
        let path = folder + "/receipt.json"
        try protect(path)
        checks.append(.verifyEntry(path: path, link: nil))
        let json = try JSONEncoder().encode(receipt)
        if next.skills.contains(where: { original.skills[$0.key] != $0.value && $0.value.harnesses.contains(SharedSkills.id) }) {
            plan.preview.append(ops.sharedImpact(on: true))
        }
        plan.preview += preview
        plan.steps = checks + backups + writes + [
            .writeFile(path: path, contents: String(decoding: json, as: UTF8.self)),
            .patchLock(base: original, new: next), .commit(plan.title)]
        plan.projectUpdateTargets = roots
    }

    mutating func protect(_ path: String, root: String? = nil) throws {
        let anchor = root.map { $0.hasPrefix(ops.home.path + "/") ? ops.home.path : ($0 as NSString).deletingLastPathComponent }
            ?? ops.store.root.path
        try ProjectInstallationLocation.checkTarget(path, under: anchor)
        if let root {
            let plugins = PluginLocations(home: ops.home)
            guard !plugins.contains(path), !plugins.contains(Paths.resolveAllowingMissing(URL(fileURLWithPath: path)).path),
                  root != SharedSkills.path(in: ops.home) || ops.isSymlink(path) || ops.nestedSkill(in: path) == nil,
                  !ops.hasSkillAncestor(path, root: root), Paths.gitRoot(above: (path as NSString).deletingLastPathComponent) == nil else {
                throw TackroomError.conflict(L("無法接管 Git 工作區、巢狀技能或外掛的檔案：\(ops.short(path))"))
            }
            var parent = (path as NSString).deletingLastPathComponent
            while parent != "/" && !parent.isEmpty && checkedGitFolders.insert(parent).inserted {
                checks.append(.verifyEntry(path: parent + "/.git", link: nil))
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        roots[path] = anchor
    }

    /// A prior shortcut can point either to a folder restored by this same
    /// receipt or to an independent checkout. Never recreate a dangling link.
    mutating func verifyPriorDestination(_ prior: String, at path: String, expected: String) throws {
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        let destination = URL(fileURLWithPath: prior, relativeTo: parent).standardizedFileURL.path
        let chain = ops.linkChain(destination)
        for via in chain {
            if receipt.changes.contains(where: { ops.physical($0.path) == ops.physical(via) && $0.link != nil }) { return }
            if let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: via) {
                checks.append(.verifyEntry(path: via, link: raw))
            }
        }
        // Keep the original parent components. Resolving them here would
        // miss a parent shortcut moved between preview and confirmation.
        guard let folder = chain.last, !ops.isSymlink(folder), try Scanner.removalFingerprint(at: folder) == expected else {
            throw TackroomError.conflict(L("原捷徑的目標已移動或變更，無法復原：\(ops.short(destination))"))
        }
        checks.append(.verifyUpdateSource(path: folder, fingerprint: expected))
    }

    mutating func record(_ path: String, before: String?, after: String? = nil, link: String? = nil,
                         priorLink: String? = nil, priorFingerprint: String? = nil) throws {
        guard !receipt.changes.contains(where: { $0.path.caseInsensitiveCompare(path) == .orderedSame
            || path.hasPrefix($0.path + "/") || $0.path.hasPrefix(path + "/") }) else { throw FoundSkill.changed }
        if let priorLink {
            guard before == nil, after == nil, link != nil, priorFingerprint != nil else { throw FoundSkill.changed }
            try ops.verifyEntry(path, expected: priorLink)
            checks.append(.verifyEntry(path: path, link: priorLink))
        } else if let before {
            let backup = folder + "/\(receipt.changes.count)"
            try protect(backup)
            checks.append(.verifyUpdateSource(path: path, fingerprint: before))
            checks.append(.verifyEntry(path: backup, link: nil))
            backups.append(.publishUpdate(from: path, to: backup, previous: nil, reviewed: before))
        } else {
            guard !FileManager.default.fileExists(atPath: path), !ops.isSymlink(path) else {
                throw TackroomError.conflict(L("入口已變更：\(ops.short(path))"))
            }
            checks.append(.verifyEntry(path: path, link: nil))
        }
        receipt.changes.append(.init(path: path, before: before, after: after, link: link,
                                     priorLink: priorLink, priorFingerprint: priorFingerprint))
    }

    mutating func add(_ skill: FoundSkill, old: LockEntry?, harnesses: [String], source: String, commit: String?, ref: String?,
                      settings: SkillPackSettings, keepEdits: Bool, placements: [Placement]) throws -> LockEntry {
        try skill.validateReview()
        try ops.rejectGitMetadata(skill.path)
        guard let reviewed = skill.fingerprint else { throw FoundSkill.changed }
        let name = skill.name
        let target = ops.store.skillDir(name).path
        try protect(target)
        checks.append(.verifyUpdateSource(path: skill.path, fingerprint: reviewed))
        var entry = old ?? LockEntry(source: source, contentHash: skill.contentHash, harnesses: [])
        if old == nil { entry.installationID = UUID().uuidString }
        entry.source = source
        entry.path = skill.pathInSource
        entry.commit = commit
        entry.ref = ref
        entry.upstreamName = skill.upstreamName
        entry.pack = settings
        entry.skipped = []
        entry.pinned = false
        entry.removedUpstreamAt = nil
        entry.retirementFingerprints = nil
        entry.upstreamHash = entry.remoteURL == nil ? nil : skill.contentHash
        let original = try old.map { _ in try checkedCopy(target, name: name) }
        if entry.readaptations != nil {
            entry.readaptations = nil
            preview.append(.init(kind: .warning, text: L("\(name) 已更換來源，請重新授權自動適配。")))
        }
        if let original, keepEdits || original.fingerprint == reviewed {
            entry.contentHash = original.contentHash
            checks.append(.verifyUpdateSource(path: target, fingerprint: original.fingerprint))
            preview.append(.init(kind: .keep, text: L("保留本機通用版：\(name)")))
            writes.append(.include("skills/\(SkillName.folder(name))"))
        } else {
            entry.contentHash = skill.contentHash
            try record(target, before: original?.fingerprint, after: reviewed)
            writes.append(.publishUpdate(from: skill.path, to: target, previous: original?.fingerprint, reviewed: reviewed))
            preview.append(.init(kind: old == nil ? .add : .warning, text: L("採用來源版本：\(name)")))
        }
        for agent in entry.variants?.keys.sorted() ?? [] {
            let path = ops.store.variantDir(name, harness: agent).path
            try protect(path)
            let copy = try checkedCopy(path, name: name)
            if entry.independentBases?[agent] != nil || keepEdits || copy.fingerprint == reviewed {
                checks.append(.verifyUpdateSource(path: path, fingerprint: copy.fingerprint))
                preview.append(.init(kind: .keep, text: entry.independentBases?[agent] != nil ? L("保留 \(agent) 的獨立版") : L("保留既有適配版：\(ops.short(path))")))
            } else {
                try record(path, before: copy.fingerprint, after: reviewed)
                writes.append(.publishUpdate(from: skill.path, to: path, previous: copy.fingerprint, reviewed: reviewed))
                entry.variants?[agent] = skill.contentHash
                preview.append(.init(kind: .warning, text: L("以來源版本取代適配版：\(ops.short(path))")))
            }
        }
        if skill.hasScripts { preview.append(.init(kind: .warning, text: L("\(name) 含有可以執行的程式"))) }
        var handled = Set<String>()
        for agent in ops.writable {
            guard let root = ops.writeDir(agent) else { continue }
            let paths = Set(placements.filter {
                !$0.isHarnessOwned && ($0.harnessID == agent.id || agent.id == SharedSkills.id) && $0.rootPath == root
            }.map(\.copy.entryPath)).sorted()
            guard !paths.isEmpty else { continue }
            handled.formUnion(paths)
            let existing = ops.store.location(of: name, entry: entry, harness: agent.id)
            let links = paths.filter { ops.isSymlink($0) }
            for link in links {
                guard entry.harnesses.contains(agent.id), Paths.pointsTo(link, existing) else {
                    throw TackroomError.conflict(L("保留外部捷徑，無法接管：\(ops.short(link))"))
                }
                let raw = try FileManager.default.destinationOfSymbolicLink(atPath: link)
                checks.append(.verifyEntry(path: link, link: raw))
            }
            let copies = try paths.filter { !links.contains($0) }.map { path in
                try protect(path, root: root)
                return try checkedCopy(path, name: name)
            }
            guard let first = copies.first else { continue }
            guard !(entry.projectDeployments ?? []).contains(where: { $0.harness == agent.id }) else {
                throw TackroomError.conflict(L("\(agent.name) 已在專案啟用 \(name)，請先處理同名的全域副本。"))
            }
            let base = keepEdits ? original?.fingerprint ?? reviewed : reviewed
            let differs = first.fingerprint != base
            if keepEdits {
                guard copies.allSatisfy({ $0.fingerprint == first.fingerprint }),
                      entry.variants?[agent.id] == nil, !differs || links.isEmpty else {
                    throw TackroomError.conflict(L("\(agent.name) 有多份不同的 \(name)，請先選定要保留的副本。"))
                }
                if differs {
                    let variant = ops.store.variantDir(name, harness: agent.id).path
                    try protect(variant)
                    try record(variant, before: nil, after: first.fingerprint)
                    writes.append(.publishUpdate(from: first.path, to: variant, previous: nil, reviewed: first.fingerprint))
                    var variants = entry.variants ?? [:]
                    variants[agent.id] = first.contentHash
                    entry.variants = variants
                    preview.append(.init(kind: .keep, text: L("為 \(agent.name) 保留 \(name) 的本機適配版")))
                }
            }
            let destination = ops.store.location(of: name, entry: entry, harness: agent.id)
            for copy in copies {
                let link = links.isEmpty && copy.path == first.path ? destination : nil
                try record(copy.path, before: copy.fingerprint, link: link)
                writes.append(.trashPath(path: copy.path, fingerprint: copy.fingerprint))
                if let link { writes.append(.link(at: copy.path, to: link)) }
                let text = link == nil ? L("移除重複副本：\(ops.short(copy.path))") : L("原資料夾移到垃圾桶，改成捷徑：\(ops.short(copy.path))")
                preview.append(.init(kind: keepEdits || copy.contentHash == entry.contentHash ? .change : .warning, text: text))
            }
            if !entry.harnesses.contains(agent.id) { entry.harnesses.append(agent.id) }
            ops.rememberPaths(links.isEmpty ? [first.path] : links, agent: agent.id, name: name, entry: &entry)
        }
        for path in Set(placements.map(\.copy.entryPath)).subtracting(handled).sorted() {
            preview.append(.init(kind: .keep, text: L("唯讀副本保持原樣：\(ops.short(path))")))
        }
        if old == nil && handled.isEmpty {
            if !harnesses.isEmpty, let problem = ops.installTargetProblem(harnesses, inProject: false) {
                throw TackroomError.invalid(problem)
            }
            for agent in ops.writable where harnesses.contains(agent.id) {
                guard let root = ops.writeDir(agent), let path = ops.linkPath(agent, name) else { throw FoundSkill.changed }
                try protect(path, root: root)
                try record(path, before: nil, link: target)
                writes.append(.link(at: path, to: target))
                entry.harnesses.append(agent.id)
                preview.append(.init(kind: .add, text: L("\(agent.name)：新增捷徑 \(ops.short(path))"), installDetail: .shortcut(agent.name)))
            }
        }
        return entry
    }

    struct Copy {
        var path: String
        var contentHash: String
        var fingerprint: String
    }

    func checkedCopy(_ path: String, name: String) throws -> Copy {
        try ops.rejectGitMetadata(path)
        guard let fingerprint = try Scanner.removalFingerprint(at: path, forInstall: true),
              let copy = Scanner.readEntry(path, name: name, acceptFlatMarkdown: false), copy.name == name,
              let hash = copy.contentHash, try Scanner.removalFingerprint(at: path) == fingerprint else {
            throw TackroomError.conflict(L("無法安全接管：\(ops.short(path))"))
        }
        return Copy(path: path, contentHash: hash, fingerprint: fingerprint)
    }
}
