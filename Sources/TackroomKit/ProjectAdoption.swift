import Foundation

/// 同一個專案目錄可能同時被多個 agent 讀取，只記錄一次。
public struct ProjectSkillFolder: Hashable, Sendable, Identifiable {
    public var id: String { project.id.uuidString + path }
    public let project: Project
    public let name: String
    public let path: String
    public let relativePath: String

    public init?(project: Project, placement: Placement) {
        let copy = placement.copy
        guard placement.projectID == project.id, placement.scope == .project,
              !placement.isHarnessOwned, !copy.isSymlink, !copy.isFlatFile, !copy.isBrokenLink,
              SkillName.isSafe(copy.name), (copy.entryPath as NSString).lastPathComponent == SkillName.folder(copy.name)
        else { return nil }
        relativePath = placement.root.path + "/" + SkillName.folder(copy.name)
        guard copy.entryPath.hasSuffix("/" + relativePath) else { return nil }
        self.project = project
        name = copy.name
        path = copy.entryPath
    }

    public var gitTracked: Bool {
        (try? project.withResolvedAccess { current in
            guard let root = Paths.gitRoot(above: current.path).flatMap(Paths.realpath),
                  let folder = Paths.realpath(path), folder.hasPrefix(root + "/") else { return false }
            let git = Git(directory: URL(fileURLWithPath: root), offline: true, processTimeout: .seconds(3))
            let header = String(folder.dropFirst(root.count + 1)) + "/SKILL.md"
            return try git.runStatus(["--literal-pathspecs", "ls-files", "--error-unmatch", "--", header],
                                     allowFailure: true).status == 0
        }) == true
    }
}

public enum ProjectVersionAction: Sendable { case record, restore, stop }

public struct ProjectVersion: Sendable {
    public let snapshot: String
    public let path: String
    public let changed: Bool
}

extension Operations {
    public func planManageProjectSkill(_ folder: ProjectSkillFolder, globalCopy: Bool = false) -> Plan {
        let name = folder.name
        let title = globalCopy ? L("建立全域副本") : L("在原處管理 \(name)")
        let op = JournalOp.projectSetting(name: name, project: folder.project)
        do {
            return try folder.project.withResolvedAccess { selected in
                let location = try ProjectInstallationLocation(selected.path)
                return try projectList.withRegisteredProject(selected.id, identity: location.project.identity) { project in
                    let base = location.git.root.path
                    let targets = project.targets(adapters: adapters, harnesses: adapters.map(\.id), name: name, gitBase: base)
                    // 只容許專案根目錄的別名，例如 /var 與 /private/var。入口仍須吻合原本選取的相對位置。
                    let intended = location.project.path + "/" + folder.relativePath
                    guard let target = targets.first(where: { $0.dir == intended }),
                          Paths.realpath(folder.path) == intended else {
                        throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation)
                    }
                    let path = target.dir
                    try ProjectInstallationLocation.checkTarget(path, under: base)
                    guard Paths.realpath(path) == path, !FileManager.default.fileExists(atPath: path + "/.git"),
                          let skill = SkillFinder.find(in: path).first, skill.path == path, skill.name == name,
                          let fingerprint = skill.fingerprint else { throw FoundSkill.changed }
                    try skill.validateReview()
                    let checks: [Step] = [location.rootCheck, .verifyUpdateSource(path: path, fingerprint: fingerprint)]
                    let kept = PreviewLine(kind: .keep, text: L("保留原件：\(short(path))"))
                    var plan: Plan
                    if globalCopy {
                        plan = planAdd([skill], harnesses: [], source: "local:" + path)
                        plan.title = title
                        plan.preview.insert(kept, at: 0)
                        plan.preview.append(.init(kind: .keep, text: L("暫不為任何 agent 啟用")))
                        plan.steps.insert(contentsOf: checks, at: 0)
                        plan.undoProject = project
                    } else {
                        let original = store.readProjectLock(project)
                        guard original.skills[name] == nil,
                              store.readLock().skills[name]?.projectDeployments?.contains(where: { $0.projectID == project.id }) != true
                        else { throw FoundSkill.changed }
                        var entry = LockEntry(source: "project:in-place", contentHash: skill.contentHash, harnesses: target.agents)
                        entry.installationID = UUID().uuidString
                        entry.projectSnapshotFingerprint = fingerprint
                        var paths: [String: String] = [:]
                        for id in target.agents {
                            guard let record = project.copyPathRecord(path, agent: id, adapters: adapters, gitBase: base) else {
                                throw FoundSkill.changed
                            }
                            paths[id] = record
                        }
                        location.record(in: &entry, project: project, paths: paths)
                        var next = original
                        next.skills[name] = entry
                        let snapshot = store.projectSnapshot(project, name).path
                        plan = Plan(title: title, op: .projectSetting(name: name, project: project), actor: actor,
                                    preview: [kept, .init(kind: .add, text: L("在 Tackroom 保存目前版本"))],
                                    steps: checks + [.publishUpdate(from: path, to: snapshot, previous: nil, reviewed: fingerprint),
                                                     .patchLock(base: original, new: next, project: project), .commit(title)], blocker: nil)
                    }
                    plan.projectBinding = location.project
                    plan.projectUpdateTargets = [path: base]
                    plan.requiresRegisteredProject = true
                    return plan
                }
            }
        } catch {
            return Plan(title: title, op: op, actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
    }

    private func reviewedProjectVersion(_ name: String, project: Project, entry: LockEntry) throws -> ProjectUpdateReview {
        guard entry.managedInPlace, store.readProjectLock(project).skills[name] == entry else { throw FoundSkill.changed }
        let review = try ProjectUpdateReview(project: project, name: name, entry: entry, store: store, adapters: adapters)
        guard review.copies.count == 1, review.snapshotHash == entry.projectSnapshotFingerprint else { throw FoundSkill.changed }
        return review
    }

    public func projectVersion(_ name: String, project: Project, entry: LockEntry) throws -> ProjectVersion {
        try project.withResolvedAccess { current in
            let review = try reviewedProjectVersion(name, project: current, entry: entry)
            return ProjectVersion(snapshot: review.snapshot, path: review.copies[0].path, changed: review.hasEditedCopies)
        }
    }

    public func planProjectVersion(_ name: String, project: Project, entry: LockEntry, action: ProjectVersionAction) -> Plan {
        let title = switch action {
        case .record: L("記錄目前版本")
        case .restore: L("復原到上次記錄")
        case .stop: L("停止管理")
        }
        let op = JournalOp.projectSetting(name: name, project: project)
        do {
            return try projectList.withRegisteredProject(project.id, identity: entry.projectIdentity) { current in
                let original = store.readProjectLock(current)
                guard original.skills[name] == entry else { throw FoundSkill.changed }
                let review = try reviewedProjectVersion(name, project: current, entry: entry)
                let copy = review.copies[0]
                var next = original
                var steps: [Step] = [review.rootCheck]
                let path = short(copy.path)
                var preview = [PreviewLine(kind: .keep, text: L("保留原件：\(path)"))]
                if action != .stop, FileManager.default.fileExists(atPath: copy.path + "/.git") {
                    throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation)
                }
                switch action {
                case .stop:
                    if let fingerprint = copy.fingerprint {
                        steps.append(.verifyUpdateSource(path: copy.path, fingerprint: fingerprint))
                    } else {
                        steps.append(.verifyEntry(path: copy.path, link: nil))
                    }
                    next.skills[name] = nil
                    steps.append(.trashPath(path: review.snapshot, fingerprint: review.snapshotHash))
                    preview.append(.init(kind: .remove, text: L("移除 Tackroom 保存的版本")))
                case .record:
                    guard review.hasEditedCopies, let fingerprint = copy.fingerprint,
                          let skill = SkillFinder.find(in: copy.path).first, skill.path == copy.path,
                          skill.name == name, skill.fingerprint == fingerprint else { throw FoundSkill.changed }
                    try skill.validateReview()
                    next.skills[name]?.contentHash = skill.contentHash
                    next.skills[name]?.projectSnapshotFingerprint = fingerprint
                    steps += [.verifyUpdateSource(path: copy.path, fingerprint: fingerprint),
                              .publishUpdate(from: copy.path, to: review.snapshot, previous: review.snapshotHash, reviewed: fingerprint)]
                    preview.append(.init(kind: .change, text: L("更新 Tackroom 保存的版本")))
                case .restore:
                    guard review.hasEditedCopies, copy.fingerprint != nil,
                          try Scanner.removalFingerprint(at: copy.path, forInstall: true) == copy.fingerprint
                    else { throw FoundSkill.changed }
                    return publishProjectUpdate(name, project: current, review: review, title: title,
                        preview: [.init(kind: .warning, text: L("將取代 \(path)，目前內容可從紀錄復原。"))],
                        original: original, entry: entry, files: review.snapshot, fingerprint: review.snapshotHash, checks: [])
                }
                var plan = Plan(title: title + " · " + name, op: .projectSetting(name: name, project: current), actor: actor,
                                preview: preview, steps: steps + [.patchLock(base: original, new: next, project: current), .commit(title + " · " + name)], blocker: nil)
                plan.projectUpdateTargets = review.targets
                plan.requiresRegisteredProject = true
                return plan
            }
        } catch {
            return Plan(title: title, op: op, actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
    }
}
