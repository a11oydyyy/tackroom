import Foundation

extension Operations {
    /// Serialize a project list edit with scope changes made by this app or a
    /// second process. Removing a project must never strand its installed files.
    public func saveProjects(_ next: [Project], replacing prior: [Project]) throws {
        try withWriter {
            guard projectList.load() == prior else { throw FoundSkill.changed }
            let changes = prior.filter { !next.contains($0) }.map(\.id)
            if !changes.isEmpty {
                let pending = pendingPlan()?.steps.compactMap { step -> ProjectDeployment? in
                    if case .projectScope(let change) = step { return change.deployment }
                    return nil
                } ?? []
                let active = store.readLock().skills.values.flatMap { $0.projectDeployments ?? [] }
                for record in active + pending where changes.contains(record.projectID) {
                    guard let updated = next.first(where: { $0.id == record.projectID }) else {
                        throw TackroomError.conflict(L("請先關閉這個專案的 skill 入口，再移除專案。"))
                    }
                    try updated.withResolvedAccess { _ = try record.location($0) }
                }
            }
            try projectList.save(next)
        }
    }

    /// Scope changes always go through one preview, including any global switches
    /// that need to be turned off. A nil mode keeps existing copies as they are.
    public func planProjectToggle(_ changes: [ToggleChange], project selected: Project, excludeFromGit: Bool? = nil,
                                  base: Lockfile? = nil, plannedSources: [String: String] = [:],
                                  replacingSharedOwner: Bool = false) -> Plan {
        let original = base ?? store.readLock()
        var lock = original
        let title = L("管理專案「\(selected.name)」的 skill")
        let names = Set(changes.map(\.name)).sorted()
        var plan = Plan(title: title, op: .scope(names: names), actor: actor, preview: [], steps: [], blocker: nil)
        do {
            try selected.withResolvedAccess { project in
                let location = try ProjectInstallationLocation(project.path)
                try projectList.verifyRegisteredProject(project.id, binding: location.project)
                let projectLock = store.readProjectLock(project)
                var targets = Set<String>()
                let cache = ProjectScanCache()
                for change in changes {
                    let name = change.name, id = change.harness
                    guard SkillName.isSafe(name), let old = lock.skills[name] else {
                        throw TackroomError.invalid(L("「\(name)」尚未納入 Tackroom 管理。"))
                    }
                    var entry = old
                    if change.on, entry.removedUpstreamAt != nil {
                        throw TackroomError.invalid(L("請先將已下架的 skill 保留為本機副本。"))
                    }
                    let existing = entry.projectDeployments?.first { $0.projectID == project.id && $0.harness == id }
                    if !change.on && existing == nil { continue }
                    if change.on && entry.harnesses.contains(id) {
                        let off = planToggle(name, harness: id, on: false, base: lock, projectCache: cache)
                        if let reason = off.blocker { throw TackroomError.conflict(reason) }
                        guard case .patchLock(_, let next, _)? = off.steps.dropLast().last, let updated = next.skills[name] else {
                            throw FoundSkill.changed
                        }
                        plan.steps += off.steps.dropLast(2)
                        plan.preview += off.preview
                        entry = updated
                    }
                    var deployments = entry.projectDeployments ?? []
                    deployments.removeAll { $0.projectID == project.id && $0.harness == id }
                    if change.on {
                        guard projectLock.skills[name] == nil else {
                            throw TackroomError.conflict(L("這個專案已經有 Tackroom 裝的「\(name)」。"))
                        }
                        let target = project.targets(adapters: adapters, harnesses: [id], name: name, gitBase: location.git.root.path)
                        guard let path = target.first?.dir,
                              let relative = project.copyPathRecord(path, agent: id, adapters: adapters, gitBase: location.git.root.path) else {
                            throw TackroomError.invalid(L("這個 agent 目前唯讀。"))
                        }
                        guard existing == nil || existing?.relativePath == relative else { throw FoundSkill.changed }
                        if let index = deployments.firstIndex(where: { $0.projectID == project.id && $0.relativePath == relative }) {
                            let prior = deployments[index]
                            let ownerName = adapters.first { $0.id == prior.harness }?.name ?? prior.harness
                            guard replacingSharedOwner else {
                                throw TackroomError.conflict(L("此專案入口由 \(ownerName) 共用，請先關閉該入口再切換。"))
                            }
                            guard prior.excludeFromGit else {
                                throw TackroomError.conflict(L("請先將專案副本切換為捷徑，再變更適配版。"))
                            }
                            deployments.remove(at: index)
                        }
                        var deployment = ProjectDeployment(project: project, agent: id, path: relative, location: location)
                        let excluded = excludeFromGit ?? existing?.excludeFromGit ?? true
                        let source = plannedSources[name] ?? store.location(of: name, entry: entry, harness: id)
                        if !excluded {
                            if let existing, !existing.excludeFromGit { deployment = existing }
                            else {
                                try withCopySource(source) { folder in
                                    guard let fingerprint = try Scanner.removalFingerprint(at: folder, forInstall: true) else {
                                        throw FoundSkill.changed
                                    }
                                    deployment.contentHash = Scanner.hashFolder(folder).0
                                    deployment.fingerprint = fingerprint
                                }
                                plan.preview.append(.init(kind: .warning, text: L("專案中的獨立副本可隨 Git 提交。")))
                            }
                        } else if base == nil && !FileManager.default.fileExists(atPath: source) { throw FoundSkill.changed }
                        if existing == deployment { continue }
                        deployments.append(deployment)
                    }
                    entry.projectDeployments = deployments.isEmpty ? nil : deployments
                    let writes = try projectChanges(name: name, from: old, to: entry, preview: &plan.preview)
                    for step in writes {
                        if case .projectScope(let operation) = step,
                           !targets.insert(Self.clashKey(operation.target)).inserted {
                            throw TackroomError.conflict(L("多個 agent 共用同一個專案入口，請選擇其中一個。"))
                        }
                    }
                    plan.steps += writes
                    lock.skills[name] = entry
                }
            }
            guard original != lock else { throw TackroomError.invalid(L("沒有需要切換的開關。")) }
            var seen = Set<String>()
            plan.preview = plan.preview.filter { seen.insert($0.id).inserted }
            plan.steps += [.patchLock(base: original, new: lock), .commit(title)]
        } catch {
            plan.blocker = error.localizedDescription
            plan.steps = []
        }
        return plan
    }

    func planUndoScope(_ names: [String], entry: ActivityEntry, lock: Lockfile) throws -> Plan {
        let previous = Lockfile.parse(try store.git.run(["show", "\(entry.id)^:tackroom.lock"]))
        let applied = Lockfile.parse(try store.git.run(["show", "\(entry.id):tackroom.lock"]))
        let title = L("復原：\(entry.title)")
        var plan = Plan(title: title, op: .undo(of: entry.id), actor: actor, preview: [], steps: [], blocker: nil)
        var restored = lock
        for name in names {
            guard let before = previous.skills[name], let current = lock.skills[name],
                  applied.skills[name] == current else { throw FoundSkill.changed }
            let switches = Set(current.harnesses).symmetricDifference(before.harnesses)
            // The project diff below owns the project writes. The global
            // planner only handles each agent's global entrance here.
            var globals = lock
            globals.skills[name]?.projectDeployments = nil
            // Undoing an upstream retirement restores the active receipt
            // together with the switches. Ordinary toggles still refuse it.
            globals.skills[name]?.removedUpstreamAt = before.removedUpstreamAt
            for id in switches.sorted() {
                let toggle = planToggle(name, harness: id, on: before.harnesses.contains(id), base: globals)
                if let blocker = toggle.blocker { throw TackroomError.conflict(blocker) }
                plan.steps += toggle.steps.dropLast(2)
                plan.preview += toggle.preview
            }
            let changes = try projectChanges(name: name, from: current, to: before, preview: &plan.preview, restoring: true)
            plan.steps += changes
            restored.skills[name] = before
        }
        plan.steps += [.patchLock(base: lock, new: restored), .commit(title)]
        return plan
    }

    func retargetProjectDeployments(name: String, from old: LockEntry, to new: inout LockEntry,
                                    steps: inout [Step], preview: inout [PreviewLine]) throws {
        steps += try projectChanges(name: name, from: old, to: new, preview: &preview)
    }

    func projectChanges(name: String, from old: LockEntry, to new: LockEntry,
                                preview: inout [PreviewLine], restoring: Bool = false,
                                deleting: Bool = false, restoredFlat: Bool = false) throws -> [Step] {
        let previous = old.projectDeployments ?? []
        let next = new.projectDeployments ?? []
        var steps: [Step] = []
        func sameEntrance(_ a: ProjectDeployment, _ b: ProjectDeployment) -> Bool {
            a.projectID == b.projectID && a.relativePath == b.relativePath
        }
        let added = next.filter { item in !previous.contains { sameEntrance($0, item) } }
        for record in previous + added {
            let before = previous.first { sameEntrance($0, record) }
            let after = next.first { sameEntrance($0, record) }
            let id = after?.harness ?? record.harness
            let oldSource = store.location(of: name, entry: old, harness: record.harness)
            let newSource = store.location(of: name, entry: new, harness: id)
            if before == after && oldSource == newSource { continue }
            if oldSource != newSource && before?.excludeFromGit == false {
                throw TackroomError.conflict(L("請先將專案副本切換為捷徑，再變更適配版。"))
            }
            try projectList.withRegisteredProject(record.projectID, identity: record.projectIdentity) { project in
                let location = try record.location(project)
                let path = try location.target(record.relativePath, name: name)
                if let after {
                    guard try after.location(project) == location, after.relativePath == record.relativePath else {
                        throw FoundSkill.changed
                    }
                }
                let agent = adapters.first { $0.id == id }?.name ?? id
                let parent = (path as NSString).deletingLastPathComponent
                let others = alsoReads(parent, project: project, besides: [id])
                let current = try ProjectScopeChange.Entrance.read(path)
                if deleting && current == nil { throw FoundSkill.changed }
                if before == nil && current != nil {
                    throw TackroomError.conflict(L("專案裡已經有「\(name)」：\(short(path))"))
                }
                if let before, let after, before.harness != after.harness {
                    let prior = adapters.first { $0.id == before.harness }?.name ?? before.harness
                    preview.append(.init(kind: .warning, text: L("共用入口改由 \(agent) 管理，\(prior) 也會讀取新版本。")))
                }
                let wasFlat = restoredFlat || isRegularFile(oldSource)
                func state(_ deployment: ProjectDeployment?, source: String) -> ProjectScopeChange.Entrance? {
                    guard let deployment else { return nil }
                    if let fingerprint = deployment.fingerprint { return .copy(fingerprint) }
                    return .link((restoredFlat || isRegularFile(source)) ? store.flatFolder(name) : source)
                }
                let from = state(before, source: oldSource)
                let to = state(after, source: newSource)
                if after?.excludeFromGit == true && wasFlat { steps.append(flatFolderStep(name: name, entry: new)) }
                // A vendored copy stays at its original version across base updates.
                // Preserve that exact version for undo if it cannot be rebuilt.
                func archive(_ fingerprint: String) throws -> String {
                    guard fingerprint.count == 64, fingerprint.allSatisfy(\.isHexDigit) else { throw FoundSkill.changed }
                    let url = store.stateDir.appendingPathComponent("project-copies/\(record.projectID.uuidString)")
                        .appendingPathComponent(SkillName.folder(name)).appendingPathComponent(SkillName.folder(record.harness))
                        .appendingPathComponent(fingerprint)
                    try ProjectInstallationLocation.checkTarget(url.path, under: store.root.path)
                    return url.path
                }
                var copySource = newSource
                if case .copy(let fingerprint) = from, current == from, from != to,
                   try (deleting || Scanner.removalFingerprint(at: oldSource) != fingerprint) {
                    let backup = try archive(fingerprint)
                    if let kept = try Scanner.removalFingerprint(at: backup) {
                        guard kept == fingerprint else { throw FoundSkill.changed }
                    } else {
                        steps += [.verifyEntry(path: backup, link: nil),
                                  .publishUpdate(from: path, to: backup, previous: nil, reviewed: fingerprint)]
                    }
                    preview.append(.init(kind: .keep, text: L("保留專案副本供復原：\(short(path))")))
                }
                if restoring, case .copy(let fingerprint) = to {
                    let backup = try archive(fingerprint)
                    if try Scanner.removalFingerprint(at: backup) == fingerprint { copySource = backup }
                }
                let change = ProjectScopeChange(name: name, deployment: record, target: path, source: copySource,
                                                before: current == nil ? nil : from, after: to)
                try change.check(current, replay: false)
                let exclude = try ProjectExclude(location: location, target: path)
                _ = try exclude?.contents()
                steps.append(.projectScope(change))
                let summary = "\(project.name) · \(agent) · \(short(path))"
                if after == nil { preview.append(.init(kind: .remove, text: L("移除專案入口：\(summary)"))) }
                else if change.excludes { preview.append(.init(kind: .add, text: L("建立專案捷徑：\(summary)"), installDetail: .shortcut(agent))) }
                else { preview.append(.init(kind: .add, text: L("建立專案副本：\(summary)"))) }
                if let exclude, before?.excludeFromGit != after?.excludeFromGit {
                    let file = short(exclude.url.path)
                    if change.excludes { preview.append(.init(kind: .change, text: L("加入 Git 排除規則：\(file)"))) }
                    else if before?.excludeFromGit == true { preview.append(.init(kind: .change, text: L("移除 Git 排除規則：\(file)"))) }
                    if exclude.shared {
                        preview.append(.init(kind: .warning, text: L("同一個 Git 倉庫的所有工作樹共用排除規則。")))
                    }
                }
                if !deleting && !others.isEmpty {
                    let readers = others.joined(separator: L("、"))
                    preview.append(.init(kind: .warning, text: after == nil ? L("\(readers) 也將無法讀取此份") : L("\(readers) 也會讀取此份")))
                }
            }
        }
        return steps
    }

    /// Independent copies of single-file skills use the same directory layout
    /// an agent would read through the store's flat-file wrapper.
    private func withCopySource<T>(_ source: String, _ body: (String) throws -> T) throws -> T {
        guard isRegularFile(source) else { return try body(source) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tackroom-document-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.copyItem(atPath: source, toPath: folder.appendingPathComponent("SKILL.md").path)
        return try body(folder.path)
    }

    private func withProjectScope(_ change: ProjectScopeChange,
                                  body: (ProjectScopeChange.Entrance?, ProjectExclude?) throws -> Void) throws {
        let record = change.deployment
        try projectList.withRegisteredProject(record.projectID, identity: record.projectIdentity) { project in
            let location = try record.location(project)
            guard try location.target(record.relativePath, name: change.name) == change.target else { throw FoundSkill.changed }
            let exclude = try ProjectExclude(location: location, target: change.target)
            try body(ProjectScopeChange.Entrance.read(change.target), exclude)
        }
    }

    func verifyProjectScope(_ change: ProjectScopeChange, replay: Bool = false, completed: Bool = false,
                            preparingSource: Bool = false) throws {
        try withProjectScope(change) { current, exclude in
            let contents = try exclude?.contents()
            if completed {
                guard current == change.after else { throw FoundSkill.changed }
                if let contents, let exclude, contents.contains(exclude.block) != change.excludes { throw FoundSkill.changed }
            } else {
                try change.check(current, replay: replay)
                guard !preparingSource, change.after != current, change.after != nil else { return }
                guard FileManager.default.fileExists(atPath: change.source) else { throw FoundSkill.changed }
                if case .copy(let reviewed) = change.after {
                    try withCopySource(change.source) { folder in
                        guard try Scanner.removalFingerprint(at: folder, forInstall: true) == reviewed else {
                            throw FoundSkill.changed
                        }
                    }
                }
            }
        }
    }

    /// A late collision at a global entrance must be found before the first
    /// project is disabled, including when undoing a switch or applying a pack.
    func verifyScopeSwitches(_ pending: Pending, resuming: Bool) throws {
        let steps = pending.plan.steps
        // Pack sync wraps installation and retirement in one .setting operation.
        // Its global changes need the same checks even for a global-only pack.
        guard pending.plan.packAuthorization != nil || pending.plan.exclusiveTarget != nil ||
              steps.contains(where: { step in
                  switch step {
                  case .projectScope, .commitAs(_, .adopt): return true
                  default: return false
                  }
              }) else { return }
        var written = Set<String>()
        for index in pending.done..<steps.count {
            let replay = resuming && index == pending.done
            let step = steps[index]
            switch step {
            case .verifyEntry(let path, let expected) where !written.contains(path):
                try verifyEntry(path, expected: expected)
            case .link(let path, let target) where !written.contains(path):
                if replay && (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == target { break }
                try verifyEntry(path, expected: nil)
            case .unlinkMatching(let path, let expected) where !written.contains(path):
                if replay && !FileManager.default.fileExists(atPath: path) && !isSymlink(path) { break }
                try verifyEntry(path, expected: expected)
            default: break
            }
            written.formUnion(step.writtenPaths)
        }
    }

    func applyProjectScope(_ change: ProjectScopeChange, replay: Bool) throws {
        try withProjectScope(change) { current, exclude in
            try change.check(current, replay: replay)
            if current != change.after {
                func clearOld() throws {
                    if current == nil { return }
                    guard try ProjectScopeChange.Entrance.read(change.target) == current else { throw FoundSkill.changed }
                    if case .link = current { try FileManager.default.removeItem(atPath: change.target) }
                    else { try trash(URL(fileURLWithPath: change.target)) }
                }
                switch change.after {
                case .link(let source):
                    guard FileManager.default.fileExists(atPath: source) else { throw FoundSkill.changed }
                    try clearOld()
                    let target = URL(fileURLWithPath: change.target)
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.createSymbolicLink(atPath: change.target, withDestinationPath: source)
                case .copy(let reviewed):
                    try withCopySource(change.source) { source in
                        guard try Scanner.removalFingerprint(at: source, forInstall: true) == reviewed else { throw FoundSkill.changed }
                        try clearOld()
                        try installDirectory(from: source, to: change.target, replay: false, reviewed: reviewed, forInstall: true)
                    }
                case nil: try clearOld()
                }
            }
            try exclude?.reconcile(excluding: change.excludes)
        }
    }
}
