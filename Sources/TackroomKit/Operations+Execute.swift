import Foundation
import Darwin

extension Operations {
    // MARK: Execute

    /// Runs a plan. Progress is saved after every step, so an interrupted
    /// plan can be finished with `resumePending()`.
    public func execute(_ plan: Plan) throws {
        try execute(plan, validating: {})
    }

    public func execute(_ plan: Plan, mcpLaunches: [String: MCPLaunch]) throws {
        do { try execute(plan, mcpLaunches: mcpLaunches, validating: {}) }
        catch { throw TackroomError.conflict(mcpMessage(error)) }
    }

    func execute(_ plan: Plan, mcpLaunches: [String: MCPLaunch] = [:], validating: () throws -> Void) throws {
        if let blocker = plan.blocker { throw TackroomError.invalid(blocker) }
        try withWriter {
            guard !FileManager.default.fileExists(atPath: pendingURL.path) else {
                throw TackroomError.conflict(L("請先處理上次未完成的操作。"))
            }
            defer {
                if !FileManager.default.fileExists(atPath: pendingURL.path) {
                    try? FileManager.default.removeItem(at: installInputs)
                }
            }
            try plan.withProjectAccess {
                try verifyRegisteredProject(plan)
                try validating()
                try verifyExclusive(plan)
                for step in plan.steps {
                    if case .editProposalTag(let change) = step { try readTagBook().verify(change) }
                }
                if let cursor = plan.projectUpdateResumeAt {
                    guard case .projectUpdate(_, let project, _, _, _) = plan.op,
                          let archived = try store.readAbandonedProjectUpdate(project, installation: plan.projectUpdateInstallation),
                          archived.done == cursor, archived.plan.op == plan.op,
                          archived.plan.steps == plan.steps, archived.plan.projectBinding == plan.projectBinding,
                          archived.plan.projectUpdateTargets == plan.projectUpdateTargets else { throw FoundSkill.changed }
                    try run(archived, resuming: true)
                } else {
                    if case .projectUpdate(_, let project, _, _, _) = plan.op,
                       try store.readAbandonedProjectUpdate(project, installation: plan.projectUpdateInstallation) != nil { throw FoundSkill.changed }
                    let bound = plan.isInstall || plan.steps.contains(where: \.publishesUpdate) ? try stageInstallInputs(plan) : plan
                    let pending = Pending(plan: bound, done: 0)
                    if !mcpLaunches.isEmpty {
                        try preflight(pending, resuming: false, plugins: PluginLocations(home: home, resolvingInstallations: true), mcpLaunches: mcpLaunches)
                        let references = pending.plan.steps.flatMap { step -> [MCPSecretReference] in
                            if case .verifyMCPSecrets(let references) = step { return references }
                            return []
                        }
                        for id in Set(references.map(\.id)).sorted() {
                            if let launch = mcpLaunches[id] {
                                try mcp.secrets.put(id, launch)
                            }
                        }
                    }
                    try run(pending, resuming: false)
                }
            }
        }
    }

    func completionURL(_ token: UUID) -> URL { store.stateDir.appendingPathComponent("approved-" + token.uuidString) }

    var installInputs: URL { store.stateDir.appendingPathComponent("install-inputs", isDirectory: true) }

    /// 核准後先備齊整批，驗過才建立任何入口；中斷續作也沿用當次核准的資料。
    private func stageInstallInputs(_ original: Plan) throws -> Plan {
        let fm = FileManager.default
        if fm.fileExists(atPath: installInputs.path) { try fm.removeItem(at: installInputs) }
        try fm.createDirectory(at: installInputs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var plan = original
        var outputs = Set<String>()
        var published: [String: String] = [:]
        for i in plan.steps.indices {
            if case .publishUpdate(let from, let to, let previous, let reviewed) = plan.steps[i] {
                if published[from] != reviewed {
                    let copy = installInputs.appendingPathComponent(String(i))
                    try fm.copyItem(atPath: from, toPath: copy.path)
                    guard try Scanner.removalFingerprint(at: copy.path) == reviewed else { throw FoundSkill.changed }
                    plan.steps[i] = .publishUpdate(from: copy.path, to: to, previous: previous, reviewed: reviewed)
                }
                published[to] = reviewed
                continue
            }
            guard case .copyDir(let from, let to) = plan.steps[i] else { continue }
            guard let expected = plan.installFingerprints?[to] else { throw FoundSkill.changed }
            if !outputs.contains(from) {
                let copy = installInputs.appendingPathComponent(String(i))
                try fm.copyItem(atPath: from, toPath: copy.path)
                guard try Scanner.removalFingerprint(at: copy.path, forInstall: true) == expected else { throw FoundSkill.changed }
                plan.steps[i] = .copyDir(from: copy.path, to: to)
            }
            outputs.insert(to)
        }
        return plan
    }

    /// 同一個保管區的 GUI、第二個程序與恢復操作共用作業系統的寫入鎖。
    func withWriter(_ work: () throws -> Void) throws {
        try FileLock.withDirectory(at: store.stateDir, work)
    }

    func run(_ start: Pending, resuming: Bool) throws {
        let plugins = PluginLocations(home: home, resolvingInstallations: true)
        try preflight(start, resuming: resuming, plugins: plugins)
        var pending = start
        WorkProgress.report(pending.done, of: pending.plan.steps.count)
        // 審閱後過期的更新可直接重試，只有開始寫入才需要中斷復原紀錄。
        verification: while pending.done < pending.plan.steps.count {
            switch pending.plan.steps[pending.done] {
            case .verifyLocal, .verifyHash, .verifyUpdateSource, .verifyEntry, .verifyProjectRoot, .verifyInstallation,
                 .verifyRemovedInstallation, .verifyRemovalFingerprint, .verifyText, .verifyMCPSecrets,
                 .verifyNotLink, .verifyUnchanged:
                try perform(pending.plan.steps[pending.done], plan: pending.plan, at: pending.done, plugins: plugins, replay: false)
                pending.done += 1
                WorkProgress.report(pending.done, of: pending.plan.steps.count)
            default: break verification
            }
        }
        try store.ensureExists()
        try save(pending)
        while pending.done < pending.plan.steps.count {
            try perform(pending.plan.steps[pending.done], plan: pending.plan, at: pending.done, plugins: plugins,
                        replay: resuming && pending.done == start.done)
            pending.done += 1
            try save(pending)
            WorkProgress.report(pending.done, of: pending.plan.steps.count)
        }
        if let token = pending.plan.approvalToken {
            try Data().write(to: completionURL(token), options: .atomic)
        }
        if let installation = pending.plan.projectUpdateInstallation, let project = pending.plan.op.project {
            let archive = store.abandonedProjectUpdate(project, installation: installation)
            if FileManager.default.fileExists(atPath: archive.path) { try FileManager.default.removeItem(at: archive) }
        }
        try FileManager.default.removeItem(at: pendingURL)
    }

    private func preflight(_ start: Pending, resuming: Bool, plugins: PluginLocations, mcpLaunches: [String: MCPLaunch] = [:]) throws {
        // 批次中的後續步驟依賴前面預計寫入的版本，先在記憶體裡驗完整批。
        guard (0...start.plan.steps.count).contains(start.done) else {
            throw TackroomError.invalid(L("未完成的操作紀錄無法讀取。"))
        }
        try verifyPlanProjectLocation(start.plan)
        if let why = sharedLinkBlocker(start.plan.steps[start.done...]) {
            throw TackroomError.conflict(why)
        }
        for (path, root) in start.plan.projectUpdateTargets ?? [:] {
            try ProjectInstallationLocation.checkTarget(path, under: root)
        }
        var projected = store.readLock()
        if !resuming, let expected = start.plan.packAuthorization {
            let index = SkillPack.indexed(in: projected)
            guard let first = expected.keys.first, let pack = index[first], Set(pack.members) == Set(expected.keys),
                  expected.allSatisfy({ projected.skills[$0.key] == $0.value }) else { throw FoundSkill.changed }
        }
        var projects: [Project: Lockfile] = [:]
        if !resuming, case .mcpUndo(let original, let changes) = start.plan.op,
           try !Activity.mcpUndoTransactions(of: original, store: store).isDisjoint(with: changes.map(\.transaction)) {
            throw MCPWriteIssue.externalUndo
        }
        var preparedTargets = Set<String>()
        var scheduledStaging = Set<String>()
        let installing = start.plan.isInstall
        if resuming { try verifyCompletedSteps(start, lock: projected) }
        try verifyScopeSwitches(start, resuming: resuming)
        for index in start.done..<start.plan.steps.count {
            let step = start.plan.steps[index]
            try checkEntryParent(step, plugins: plugins)
            if installing, case .patchLock(let base, let next, let project) = step {
                for (name, entry) in next.skills where base.skills[name] == nil && (!entry.harnesses.isEmpty || project != nil) {
                    if let problem = installTargetProblem(entry.harnesses, inProject: project != nil) {
                        throw TackroomError.conflict(problem)
                    }
                }
            }
            switch step {
            case .projectScope(let change):
                let preparingSource = start.plan.steps[start.done..<index].contains { earlier in
                    switch earlier {
                    case .restoreFromGit(_, let path), .createFromGit(_, let path):
                        return store.root.appendingPathComponent(path).path == change.source
                    default: return earlier.writtenPaths.contains(change.source)
                    }
                }
                try verifyProjectScope(change, replay: resuming && index == start.done, preparingSource: preparingSource)
            case .applyMCP(let change):
                try mcp.check(change, replay: resuming && index == start.done)
                try mcp.verifyDefinition(change, supplied: mcpLaunches)
            case .verifyRemovedInstallation, .verifyRemovalFingerprint:
                try verifyRemovalProgress(step)
            case .patchLock(let base, let new, let project?):
                // 還原原地管理的版本不改收據，仍須核對同一份安裝。
                for name in start.plan.reviewedSkillNames where base.skills[name]?.managedInPlace == true && base.skills[name] == new.skills[name] {
                    guard store.readProjectLock(project).skills[name] == base.skills[name] else { throw FoundSkill.changed }
                }
                try applyPatch(base: base, new: new, to: &projects[project, default: store.readProjectLock(project)],
                               replay: resuming && index == start.done)
            case .patchLock(let base, let new, nil):
                // A comparison can replace only a shortcut, leaving its lock
                // entry identical. The receipt still belongs to that install.
                if !resuming {
                    switch start.plan.op {
                    case .packImport, .versionChange:
                        for name in start.plan.op.skillNames where base.skills[name] == new.skills[name] && projected.skills[name] != base.skills[name] {
                            throw FoundSkill.changed
                        }
                    default: break
                    }
                }
                try applyPatch(base: base, new: new, to: &projected, replay: resuming)
            case .publishUpdate(_, let to, let previous, let reviewed):
                if previous == nil && start.plan.op.project == nil && start.plan.undoProject == nil { break }
                let current = try Scanner.removalFingerprint(at: to)
                guard current == previous || (resuming && index == start.done && current == reviewed) else { throw FoundSkill.changed }
            case .copyDir(let from, let to) where installing:
                guard let fingerprint = start.plan.installFingerprints?[to] else { throw FoundSkill.changed }
                if !preparedTargets.contains(from) {
                    guard try Scanner.removalFingerprint(at: from, forInstall: true) == fingerprint else { throw FoundSkill.changed }
                }
                preparedTargets.insert(to)
                _ = try alreadyInstalled(from: from, to: to, replay: resuming && index == start.done)
            case .link(let at, _) where installing && !(resuming && index == start.done):
                try requireVacant(at)
            case .writeLock(let legacy):
                projected = legacy
            case .replaceText(let path, let expected, let main, let mainText, let text):
                try verifyText(main, expected: mainText)
                try verifyText(path, expected: expected, replaced: resuming && index == start.done ? text : nil)
            case .trashReviewed(let name, let entry, let expected), .stageForCaseRename(let name, let entry, let expected, _):
                guard projected.skills[name] == entry else {
                    throw TackroomError.conflict(L("「\(name)」在預覽後已有變更，請重新檢視復原內容。"))
                }
                try checkReviewedFolder(store.skillDir(name).path, expected: expected, mayAlreadyBeRemoved: resuming && index == start.done)
                if case .stageForCaseRename(_, _, _, let path) = step { scheduledStaging.insert(path) }
            case .trashPath(let path, let expected) where !scheduledStaging.contains(path):
                try checkReviewedFolder(path, expected: expected, mayAlreadyBeRemoved: resuming && index == start.done)
            case .trash where resuming:
                if case .undo = start.plan.op {
                    throw TackroomError.conflict(L("這筆未完成的恢復沒有保存檔案指紋，請重新檢視。"))
                }
            // Checked for the whole batch before anything is written (the
            // record before this plan's own update, as it stands now).
            case .verifyEnabled(let name, let harness):
                try verifySwitch(name, harness: harness, on: true)
            case .verifySwitch(let name, let harness, let on):
                try verifySwitch(name, harness: harness, on: on)
            default: break
            }
        }
    }

    private func verifyCompletedSteps(_ start: Pending, lock: Lockfile) throws {
        if let notice = start.legacyUpdateNotice { throw TackroomError.conflict(notice) }
        for step in start.plan.steps.prefix(start.done) {
            switch step {
            case .projectScope(let change):
                try verifyProjectScope(change, completed: true)
            case .applyMCP(let change):
                try mcp.check(change, replay: false, complete: true)
                try mcp.verifyDefinition(change)
            case .publishUpdate(_, let target, _, let reviewed):
                try checkReviewedFolder(target, expected: reviewed, mayAlreadyBeRemoved: false)
            case .verifyInstallation(let name, let id, let commit):
                try verifyInstallation(name, id: id, recordedIn: commit, lock: lock)
            case .verifyRemovedInstallation, .verifyRemovalFingerprint:
                try verifyRemovalProgress(step)
            case .patchLock(_, let next, let project?) where start.plan.requiresRegisteredProject == true:
                for name in start.plan.reviewedSkillNames {
                    guard store.readProjectLock(project).skills[name] == next.skills[name] else { throw FoundSkill.changed }
                }
            default: break
            }
        }
        if start.plan.isInstall, let reviewed = start.plan.installFingerprints {
            for step in start.plan.steps.prefix(start.done) {
                if case .copyDir(_, let target) = step {
                    guard let expected = reviewed[target],
                          try Scanner.removalFingerprint(at: target, forInstall: true) == expected else { throw FoundSkill.changed }
                }
            }
        }
    }

    private func save(_ pending: Pending) throws {
        try JSONEncoder().encode(pending).write(to: pendingURL, options: .atomic)
    }

    func applyPatch(base: Lockfile, new: Lockfile, to current: inout Lockfile, replay: Bool) throws {
        for name in Set(base.skills.keys).union(new.skills.keys) where base.skills[name] != new.skills[name] {
            guard current.skills[name] == base.skills[name] || (replay && current.skills[name] == new.skills[name]) else {
                throw TackroomError.conflict(L("「\(name)」在確認前已被另一項操作修改，請重新操作。"))
            }
            current.skills[name] = new.skills[name]
        }
    }

    func checkReviewedFolder(_ path: String, expected: String?, mayAlreadyBeRemoved: Bool) throws {
        let current = try Scanner.removalFingerprint(at: path)
        guard current == expected || (mayAlreadyBeRemoved && current == nil) else {
            throw TackroomError.conflict(L("預覽後本機檔案已有變更，請重新檢視復原內容。"))
        }
    }

    private func requireVacant(_ path: String) throws {
        if FileManager.default.fileExists(atPath: path) || isSymlink(path) {
            throw TackroomError.conflict(L("安裝位置已存在：\(short(path))。請重新檢視。"))
        }
    }

    func verifyEntry(_ path: String, expected: String?) throws {
        guard let expected else { return try requireVacant(path) }
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == expected else {
            throw TackroomError.conflict(L("入口已變更：\(short(path))"))
        }
    }

    private func verifyRegisteredProject(_ plan: Plan) throws {
        guard plan.requiresRegisteredProject == true else { return }
        guard let project = plan.accessProject, let binding = plan.projectBinding else {
            throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation)
        }
        try projectList.verifyRegisteredProject(project.id, binding: binding)
    }

    private func verifyPlanProjectLocation(_ plan: Plan) throws {
        try verifyRegisteredProject(plan)
        if let binding = plan.projectBinding, plan.projectUpdateTargets != nil, !binding.matches(binding.path) {
            throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation)
        }
        for case .verifyProjectRoot(let project, let expected, let identity, let gitDirectory) in plan.steps {
            try ProjectGitLocation.verify(project: project, expected: expected, identity: identity, gitDirectory: gitDirectory)
        }
    }

    private func verifySwitch(_ name: String, harness: String, on: Bool) throws {
        guard let entry = store.readLock().skills[name], entry.harnesses.contains(harness) == on else {
            throw TackroomError.conflict(L("預覽之後 \(name) 的開關有變動，請重新檢視。"))
        }
    }

    @discardableResult
    private func verifyText(_ path: String, expected: String?, replaced: String? = nil) throws -> Bool {
        let exists = FileManager.default.fileExists(atPath: path) || isSymlink(path)
        let now = exists ? try? String(contentsOfFile: path, encoding: .utf8) : nil
        if let replaced, now == replaced { return true }
        guard exists == (expected != nil), now == expected else {
            throw TackroomError.conflict(L("預覽之後 \(short(path)) 有變動，請重新檢視。"))
        }
        return false
    }

    private func alreadyInstalled(from: String, to: String, replay: Bool) throws -> Bool {
        if replay, let saved = try Scanner.removalFingerprint(at: to),
           saved == (try Scanner.removalFingerprint(at: from)) { return true }
        try requireVacant(to)
        return false
    }

    /// 在同一磁碟準備完整副本，發布時由檔案系統保證不會取代其他程序剛建立的目錄。
    func installDirectory(from: String, to: String, replay: Bool, reviewed: String? = nil, previous: String? = nil, forInstall: Bool = false) throws {
        let fm = FileManager.default
        if let previous {
            let current = try Scanner.removalFingerprint(at: to)
            if replay, current == reviewed { return }
            guard current == previous else { throw FoundSkill.changed }
        } else if try alreadyInstalled(from: from, to: to, replay: replay) { return }
        let parent = URL(fileURLWithPath: to).deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: parent, create: true)
        defer { try? fm.removeItem(at: staging) }
        let copy = staging.appendingPathComponent("skill")
        try fm.copyItem(atPath: from, toPath: copy.path)
        if let reviewed, try Scanner.removalFingerprint(at: copy.path, forInstall: forInstall) != reviewed { throw FoundSkill.changed }
        if let previous { try checkReviewedFolder(to, expected: previous, mayAlreadyBeRemoved: false) }
        let mode: AtomicRename = previous == nil ? .exclusive : .swap
        let code = mode.move(copy.path, to: to)
        guard code == 0 else {
            if code == EEXIST { throw TackroomError.conflict(L("安裝位置已存在：\(short(to))。請重新檢視。")) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// 預覽後，分類資料夾可能已換成通往別處的捷徑。
    private func checkEntryParent(_ step: Step, plugins: PluginLocations) throws {
        // A custom write directory or its parent may now point into a plugin.
        // Check again immediately before the write, including replay.
        var writes = step.writtenPaths
        switch step {
        case .trashReviewed(let name, _, _), .stageForCaseRename(let name, _, _, _):
            writes.append(store.skillDir(name).path)
        case .createFromGit(_, let relative), .restoreFromGit(_, let relative):
            writes = [store.root.appendingPathComponent(relative).path]
        default: break
        }
        if !writes.isEmpty {
            for path in writes {
                if path.hasPrefix(SharedSkills.path(in: home) + "/") {
                    try ProjectInstallationLocation.checkTarget(path, under: home.path)
                    if Paths.gitRoot(above: (path as NSString).deletingLastPathComponent) != nil {
                        throw TackroomError.conflict(L("無法接管 Git 工作區、巢狀技能或外掛的檔案：\(short(path))"))
                    }
                }
                if path.hasPrefix(store.root.path + "/") {
                    try ProjectInstallationLocation.checkTarget(path, under: store.root.path)
                }
                let url = URL(fileURLWithPath: path)
                let parent = Paths.resolveAllowingMissing(url.deletingLastPathComponent()).path
                let resolved = Paths.resolveAllowingMissing(url).path
                if plugins.contains(path) || plugins.contains(parent) || plugins.contains(resolved) || plugins.linkedHeaderOwner(in: resolved) != nil {
                    throw TackroomError.conflict(L("此外掛的檔案由 agent 管理，請建立獨立副本。"))
                }
            }
        }
        let path: String
        switch step {
        case .verifyEntry(let at, _), .unlinkMatching(let at, _), .link(let at, _),
             .unlink(let at), .trash(let at), .trashPath(let at, _), .createCopy(_, let at):
            path = at
        default: return
        }
        for root in globalTargets.compactMap(writeDir) where path.hasPrefix(root + "/") {
            guard relativeEntry(path, root: root) != nil else {
                throw TackroomError.conflict(L("入口已變更：\(short(path))"))
            }
        }
    }

    private func perform(_ step: Step, plan: Plan, at index: Int, plugins: PluginLocations, replay: Bool) throws {
        let fm = FileManager.default
        try checkEntryParent(step, plugins: plugins)
        if let targets = plan.projectUpdateTargets {
            var paths = step.writtenPaths
            if case .createCopy(let from, _) = step { paths.append(from) }
            for path in paths {
                if let root = targets[path] { try ProjectInstallationLocation.checkTarget(path, under: root) }
            }
        }
        try verifyPlanProjectLocation(plan)
        switch step {
        case .projectScope(let change):
            try applyProjectScope(change, replay: replay)
        case .verifyMCPSecrets(let references):
            for reference in references { _ = try mcp.verify(reference) }
        case .applyMCP(let change):
            try mcp.apply(change, replay: replay)
        case .cleanMCPSecrets:
            // Earlier pending plans can still contain this step.
            break
        case .ensureFlatDocument(let folder, let target):
            let parent = URL(fileURLWithPath: folder, isDirectory: true)
            let file = parent.appendingPathComponent("SKILL.md").path
            let source = URL(fileURLWithPath: target, relativeTo: parent).standardizedFileURL.path
            guard isRegularFile(source), !isSymlink(parent.deletingLastPathComponent().path), !isSymlink(folder) else {
                throw TackroomError.conflict(L("入口已變更：\(short(folder))"))
            }
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let contents = try fm.contentsOfDirectory(atPath: folder)
            if contents == ["SKILL.md"], (try? fm.destinationOfSymbolicLink(atPath: file)) == target { return }
            guard contents.isEmpty else { throw TackroomError.conflict(L("入口已變更：\(short(folder))")) }
            try fm.createSymbolicLink(atPath: file, withDestinationPath: target)
        case .verifyProjectRoot:
            break  // Verified together with the project folder before every step.
        case .verifyEntry(let path, let expected):
            try verifyEntry(path, expected: expected)
        case .unlinkMatching(let path, let expected):
            if replay, !fm.fileExists(atPath: path), !isSymlink(path) { return }
            guard (try? fm.destinationOfSymbolicLink(atPath: path)) == expected else {
                throw TackroomError.conflict(L("入口已變更：\(short(path))"))
            }
            try fm.removeItem(atPath: path)
        case .renamePreferences(let old, let new):
            let base = store.root.deletingLastPathComponent()
            var tags = readTagBook()
            try tags.renameSkill(old, to: new)
            var pins = Pins(url: base.appendingPathComponent("pins.json"))
            try pins.renameSkill(old, to: new)
            var notes = SkillNotes(url: base.appendingPathComponent("notes.json"))
            try notes.renameSkill(old, to: new)
        case .createFromGit(let commit, let path):
            let temp = fm.temporaryDirectory.appendingPathComponent("tackroom-restore-" + UUID().uuidString)
            defer { try? fm.removeItem(at: temp) }
            try store.git.export(tree: "\(commit):\(path)", to: temp)
            try installDirectory(from: temp.path, to: store.root.appendingPathComponent(path).path, replay: replay)
        case .publishUpdate(let from, let to, let previous, let reviewed):
            try installDirectory(from: from, to: to, replay: replay, reviewed: reviewed, previous: previous)
        case .createCopy(let from, let to):
            try installDirectory(from: from, to: to, replay: replay)
        case .copyDir(let from, let to) where plan.isInstall:
            guard let fingerprint = plan.installFingerprints?[to] else { throw FoundSkill.changed }
            try installDirectory(from: from, to: to, replay: replay, reviewed: fingerprint, forInstall: true)
        case .copyDir(let from, let to):
            if fm.fileExists(atPath: to) || isSymlink(to) {
                // A half-finished copy from an earlier attempt: start it over.
                if Scanner.hashFolder(to).0 == Scanner.hashFolder(from).0 { return }
                try fm.removeItem(atPath: to)
            }
            try fm.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try fm.copyItem(atPath: from, toPath: to)
        case .stageForCaseRename(let name, _, let fingerprint, let staging):
            let path = store.skillDir(name).path
            try checkReviewedFolder(path, expected: fingerprint, mayAlreadyBeRemoved: replay)
            if replay && !fm.fileExists(atPath: path) {
                guard let fingerprint, try Scanner.removalFingerprint(at: staging) == fingerprint else {
                    throw TackroomError.conflict(L("找不到符合紀錄的暫存原件。"))
                }
            } else {
                guard renamex_np(path, staging, UInt32(RENAME_EXCL)) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            // Git 在不區分大小寫的磁碟會沿用索引中的舊拼法；先移除舊路徑再登記新名稱。
            try store.git.run(["--literal-pathspecs", "rm", "--cached", "-qr", "--ignore-unmatch", "--", "skills/\(name)"])
        case .trashReviewed(let name, _, let fingerprint):
            let path = store.skillDir(name).path
            try checkReviewedFolder(path, expected: fingerprint, mayAlreadyBeRemoved: replay)
            if fm.fileExists(atPath: path) || isSymlink(path) { try trash(URL(fileURLWithPath: path)) }
        case .trash(let path), .trashPath(let path, _):
            if case .trashPath(_, let fingerprint) = step {
                try checkReviewedFolder(path, expected: fingerprint, mayAlreadyBeRemoved: replay)
            }
            guard fm.fileExists(atPath: path) || isSymlink(path) else { return }
            if isSymlink(path) { try fm.removeItem(atPath: path) } else { try trash(URL(fileURLWithPath: path)) }
        case .link(let at, let to):
            if isSymlink(at) {
                if (try? fm.destinationOfSymbolicLink(atPath: at)) == to { return }
                throw TackroomError.conflict(L("\(short(at)) 已經是指向別處的捷徑。"))
            }
            if fm.fileExists(atPath: at) { throw TackroomError.conflict(L("\(short(at)) 已經存在。")) }
            try fm.createDirectory(atPath: (at as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: at, withDestinationPath: to)
        case .unlink(let path):
            guard isSymlink(path) else { return }
            try fm.removeItem(atPath: path)
        case .restoreFromGit(let commit, let path):
            try store.git.run(["checkout", commit, "--", path])
        case .writeLock(let lock):
            try store.writeLock(lock)
        case .patchLock(let base, let new, let project?):
            var current = store.readProjectLock(project)
            try applyPatch(base: base, new: new, to: &current, replay: replay)
            try projectLockText(current, project).write(to: store.projectLockURL(project), atomically: true, encoding: .utf8)
        case .patchLock(let base, let new, nil):
            var current = store.readLock()
            try applyPatch(base: base, new: new, to: &current, replay: true)
            try store.writeLock(current)
        case .include:
            break
        case .verifyText(let path, let expected):
            try verifyText(path, expected: expected)
        case .replaceText(let path, let expected, let main, let mainText, let text):
            try verifyText(main, expected: mainText)
            if try !verifyText(path, expected: expected, replaced: replay ? text : nil) {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        case .verifyUpdateSource(let path, let fingerprint):
            guard (try? Scanner.removalFingerprint(at: path)) == fingerprint else {
                if case .repair = plan.op {
                    throw TackroomError.conflict(L("預覽之後 \(short(path)) 的內容有變動，請重新檢視。"))
                }
                throw TackroomError.conflict(L("審閱後新版本的檔案又有變更，請重新檢查更新後再審閱。"))
            }
        case .verifyHash(let path, let hash):
            guard Scanner.hashFolder(path).0 == hash else {
                throw TackroomError.conflict(L("審閱後新版本的檔案又有變更，請重新檢查更新後再審閱。"))
            }
        case .verifyEnabled(let name, let harness):
            try verifySwitch(name, harness: harness, on: true)
        case .verifySwitch(let name, let harness, let on):
            try verifySwitch(name, harness: harness, on: on)
        case .verifyInstallation(let name, let id, let commit):
            try verifyInstallation(name, id: id, recordedIn: commit, lock: store.readLock())
        case .verifyRemovedInstallation, .verifyRemovalFingerprint:
            try verifyRemovalProgress(step)
        case .verifyGone(let path):
            if FileManager.default.fileExists(atPath: path) {
                throw TackroomError.conflict(L("預覽後 \(short(path)) 再次出現，請重新檢視。"))
            }
        case .verifyNotLink, .verifyUnchanged:
            try checkEntry(step)
        case .verifyLocal(let path, let hash):
            guard Scanner.hashFolder(path).0 == hash else {
                throw TackroomError.conflict(L("檢查更新之後，本機的檔案又有變更。請重新檢查更新，再審閱一次。"))
            }
        case .writeFile(let path, let contents):
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try contents.write(toFile: path, atomically: true, encoding: .utf8)
        case .editProposalTag(let change):
            var book = readTagBook()
            try book.apply(change, replay: replay)
        case .commit(let title):
            let tagEdit = plan.steps.contains { if case .editProposalTag = $0 { return true }; return false }
            let previousReceipt = try saveProjectUpdateReceipt(plan)
            let paths = touched(plan, before: index) + (previousReceipt.map { [$0] } ?? [])
            try commit(title, op: plan.op, actor: plan.actor, paths: paths,
                       batch: plan.batch, tagEdit: tagEdit,
                       allowEmpty: previousReceipt != nil || plan.batch != nil || plan.recordEmptyCommit == true)
        case .commitAs(let title, let op):
            try commit(title, op: op, actor: plan.actor, paths: touched(plan, before: index), batch: plan.batch)
        }
    }

    /// Store paths written by the steps since the previous commit in this
    /// plan. Only these are committed, so changes made elsewhere in the
    /// store (another skill edited outside Tackroom) stay out of this entry.
    private func touched(_ plan: Plan, before index: Int) -> [String] {
        var start = index
        while start > 0 {
            if case .commit = plan.steps[start - 1] { break }
            if case .commitAs = plan.steps[start - 1] { break }
            start -= 1
        }
        return touched(plan.steps[start..<index])
    }

    func touched(_ steps: ArraySlice<Step>) -> [String] {
        var paths: [String] = []
        for step in steps {
            switch step {
            case .copyDir(_, let to), .createCopy(_, let to), .publishUpdate(_, let to, _, _): if let r = storeRelativePath(to) { paths.append(r) }
            case .trashReviewed(let name, _, _): paths.append("skills/\(SkillName.folder(name))")
            case .trash(let p), .trashPath(let p, _), .link(let p, _), .unlink(let p), .unlinkMatching(let p, _):
                if let r = storeRelativePath(p) { paths.append(r) }
            case .ensureFlatDocument(let folder, _): if let r = storeRelativePath(folder + "/SKILL.md") { paths.append(r) }
            case .writeFile(let p, _), .replaceText(let p, _, _, _, _): if let r = storeRelativePath(p) { paths.append(r) }
            case .restoreFromGit(_, let p), .createFromGit(_, let p), .include(let p): paths.append(p)
            case .patchLock(_, _, let project?):
                if let r = storeRelativePath(store.projectLockURL(project).path) { paths.append(r) }
            case .writeLock, .patchLock(_, _, nil): paths.append("tackroom.lock")
            default: break
            }
        }
        return Array(Set(paths)).sorted()
    }

    func storeRelativePath(_ path: String) -> String? {
        store.relativePath(of: path)
    }

    func commit(_ title: String, op: JournalOp, actor: String, paths: [String],
                        batch: String?, tagEdit: Bool = false, allowEmpty: Bool = false) throws {
        let message = ActivityEntry.message(title: title, actor: actor, op: op, batch: batch)
        func commitWithoutFiles() throws {
            // Recognize a commit made just before an interruption.
            let last = (try? store.git.run(["log", "-1", Activity.format])).flatMap { Activity.parse($0).first }
            if last?.op != op || last?.batch != batch || last?.actor != actor || last?.title != title {
                try store.git.run(["commit", "-q", "--allow-empty", "--only", "-m", message])
            }
        }
        // Tags and some repairs only change files outside Git.
        if tagEdit { try commitWithoutFiles(); return }
        guard !paths.isEmpty else {
            if allowEmpty { try commitWithoutFiles() }
            return
        }
        // A path that neither exists nor was ever recorded can't be added.
        let tracked = try store.git.run(["--literal-pathspecs", "ls-files", "-z", "--"] + paths).split(separator: "\0")
        let present = paths.filter { p in
            let path = store.root.appendingPathComponent(p).path
            return FileManager.default.fileExists(atPath: path) || isSymlink(path)
                || tracked.contains { $0 == p || $0.hasPrefix(p + "/") }
        }
        guard !present.isEmpty else {
            if allowEmpty { try commitWithoutFiles() }
            return
        }
        // These are explicit store paths from the plan. A skill's ignore rules must not leave files out of history.
        try store.git.run(["--literal-pathspecs", "add", "-A", "-f", "--"] + present)
        let staged = try store.git.run(["--literal-pathspecs", "diff", "--cached", "--name-only", "--"] + present)
        if staged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if allowEmpty { try commitWithoutFiles() }
            return
        }
        try store.git.run(["commit", "-q", "-m", message])
    }

    /// The checks a repair or delete opens with: the entry is still the
    /// folder the preview saw.
    private func checkEntry(_ step: Step) throws {
        switch step {
        case .verifyNotLink(let path):
            guard !isSymlink(path), FileManager.default.fileExists(atPath: path) else {
                throw TackroomError.conflict(L("入口已變更：\(short(path))"))
            }
        case .verifyUnchanged(let path, let hash):
            guard Scanner.hashFolder(path).0 == hash else {
                throw TackroomError.conflict(L("預覽之後 \(short(path)) 的內容有變動，請重新檢視。"))
            }
        default: break
        }
    }

    func isSymlink(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}

private extension Step {
    var publishesUpdate: Bool {
        if case .publishUpdate = self { return true }
        return false
    }
}

private extension Plan {
    var isInstall: Bool {
        switch op {
        case .add, .projectAdd, .installMany: return true
        default: return false
        }
    }
}
