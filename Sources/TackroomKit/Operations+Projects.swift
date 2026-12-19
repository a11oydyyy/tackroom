import CryptoKit
import Foundation
import Darwin

extension Operations {
    // MARK: Projects (copies)

    private func projectDisplayPath(_ path: String, project: Project) -> String {
        let prefix = project.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : short(path)
    }

    func projectCopyKey(_ path: String, project: Project, base: String) -> String {
        let parts = (path as NSString).pathComponents
        let root = (base as NSString).pathComponents
        // Project-root agents can use a different spelling of the same prefix
        // (for example /private/tmp vs /tmp). The target itself may be absent.
        let depth = project.relativeGitRoot(base)?.split(separator: "/").count ?? 0
        let prefix = parts.starts(with: root) ? root.count : (project.path as NSString).pathComponents.count - depth
        let relative = parts.dropFirst(prefix).joined(separator: "/")
        return "v2-" + SHA256.hash(data: Data(relative.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func alsoReads(_ directory: String, project: Project, besides chosen: [String]) -> [String] {
        let target = URL(fileURLWithPath: directory).standardizedFileURL
        return adapters.filter { adapter in
            !chosen.contains(adapter.id) && adapter.projectRoots.contains {
                Inventory.absolutePaths(for: $0, adapter: adapter, project: project).contains {
                    URL(fileURLWithPath: $0).standardizedFileURL.path == target.path
                }
            }
        }.map(\.name)
    }

    /// Copies skills into one project. Copies (not links) so the project still
    /// works on another computer after a git push.
    public func planProjectAdd(_ found: [FoundSkill], project selected: Project, harnesses: [String], source: String,
                               commit: String? = nil) -> Plan {
        if let problem = installTargetProblem(harnesses, inProject: true) {
            return Plan(title: L("安裝"), op: .projectAdd(name: found.first?.name ?? "", project: selected),
                        actor: actor, preview: [], steps: [], blocker: problem)
        }
        let usesGitRoot = adapters.contains { harnesses.contains($0.id) && $0.projectRoot == .nearestGitRoot }
        guard let location = try? ProjectInstallationLocation(selected.path) else {
            return Plan(title: L("安裝"), op: .projectAdd(name: found.first?.name ?? "", project: selected),
                        actor: actor, preview: [], steps: [], blocker: ProjectUpdateReview.unverifiedLocation)
        }
        var project = selected
        project.path = location.project.path
        let base = location.git.root.path
        let original = store.readProjectLock(project)
        var lock = original
        var preview: [PreviewLine] = []
        var steps: [Step] = [location.rootCheck]
        var blocker: String?
        if usesGitRoot, project.relativeGitRoot(base) != nil {
            preview.append(PreviewLine(kind: .warning, text: L("安裝到 Git 根目錄 \(short(base))，同一倉庫的其他子目錄也會生效。")))
        }
        var fileCount = 0
        var fingerprints: [String: String] = [:]
        var projectTargets: [String: String] = [:]
        for skill in found {
            do { try skill.validateReview() } catch { blocker = error.localizedDescription; break }
            if !SkillName.isSafe(skill.name) { blocker = L("「\(skill.name)」") + SkillName.problem; break }
            if lock.skills[skill.name] != nil { blocker = L("這個專案已經有 Tackroom 裝的「\(skill.name)」。"); break }
            let snapshot = store.projectSnapshot(project, skill.name).path
            fingerprints[snapshot] = skill.fingerprint
            steps.append(.copyDir(from: skill.path, to: snapshot))
            let hash = skill.contentHash
            let count = skill.fileCount
            var agents: [String] = []
            var copyPaths: [String: String] = [:]
            for target in project.targets(adapters: adapters, harnesses: harnesses, name: skill.name, gitBase: base) {
                do { try ProjectInstallationLocation.checkTarget(target.dir, under: base) }
                catch { blocker = error.localizedDescription; break }
                if FileManager.default.fileExists(atPath: target.dir) || isSymlink(target.dir) {
                    blocker = L("專案裡已經有「\(skill.name)」：\(short(target.dir))")
                    break
                }
                projectTargets[target.dir] = base
                fingerprints[target.dir] = skill.fingerprint
                steps.append(.copyDir(from: snapshot, to: target.dir))
                let rel = projectDisplayPath(target.dir, project: project)
                let names = target.agents.compactMap { id in adapters.first { $0.id == id }?.name }
                preview.append(PreviewLine(kind: .add, text: L("新增 \(rel)（\(names.joined(separator: L("、")))）")))
                let others = alsoReads((target.dir as NSString).deletingLastPathComponent, project: project, besides: harnesses)
                if !others.isEmpty {
                    preview.append(PreviewLine(kind: .warning, text: L("\(others.joined(separator: L("、"))) 也會讀取此份")))
                }
                agents += target.agents
                for id in target.agents {
                    guard let path = project.copyPathRecord(target.dir, agent: id, adapters: adapters, gitBase: base) else {
                        blocker = ProjectUpdateReview.unverifiedLocation
                        break
                    }
                    copyPaths[id] = path
                }
                fileCount += count
            }
            var entry = LockEntry(source: source, path: skill.pathInSource, contentHash: hash, harnesses: agents)
            entry.commit = commit
            entry.installationID = UUID().uuidString
            location.record(in: &entry, project: project, paths: copyPaths)
            if entry.remoteURL != nil { entry.upstreamHash = hash }
            let previous = lock
            lock.skills[skill.name] = entry
            if skill.hasScripts { preview.append(PreviewLine(kind: .warning, text: L("\(skill.name) 含有可以執行的程式"))) }
            if found.count > 1 {
                steps.append(.patchLock(base: previous, new: lock, project: project))
                steps.append(.commitAs(title: L("安裝 \(skill.name) 到專案「\(project.name)」"), op: .projectAdd(name: skill.name, project: project)))
            }
        }
        if blocker == nil {
            preview.insert(PreviewLine(kind: .keep, text: L("會在專案資料夾新增 \(fileCount) 個檔案，可能隨 git commit 一起分享出去")), at: 0)
        }
        let title = L("安裝 \(found.map(\.name).joined(separator: L("、"))) 到專案「\(project.name)」")
        if found.count <= 1 {
            steps.append(.patchLock(base: original, new: lock, project: project))
            steps.append(.commit(title))
        }
        var plan = Plan(title: title, op: .projectAdd(name: found.first?.name ?? "", project: project), actor: actor,
                    preview: preview, steps: steps,
                    blocker: found.isEmpty ? L("沒有找到 skill。") : blocker)
        plan.projectBinding = location.project
        plan.installFingerprints = fingerprints
        plan.projectUpdateTargets = projectTargets
        return plan
    }

    /// Removes the project's copies (only the ones Tackroom put there).
    public func planProjectRemove(_ name: String, project: Project) -> Plan {
        planProjectRemove(name, project: project, keepingAs: UUID())
    }

    func planProjectRemove(_ name: String, project selected: Project, keepingAs removalID: UUID) -> Plan {
        let title = L("從專案「\(selected.name)」移除 \(name)")
        let op = JournalOp.projectRemove(name: name, project: selected)
        do {
            return try selected.withResolvedAccess { project in
                let original = store.readProjectLock(project)
                guard let entry = original.skills[name] else {
                    throw TackroomError.conflict(L("這個專案裡的「\(name)」不是 Tackroom 裝的。"))
                }
                if entry.managedInPlace {
                    return planProjectVersion(name, project: project, entry: entry, action: .stop)
                }
                let location = try ProjectInstallationLocation(project, entry: entry, recordedPath: store.recordedProjectPath(project))
                let saved = try location.entrances(entry, name: name, current: project, adapters: adapters)
                let paths = try Set(saved.values.map { try location.target($0, name: name) })
                let base = location.git.root.path
                // Keep the key compatible with older removals of this receipt.
                let backupBase = entry.projectGitRoot == nil && entry.projectGitIdentity == nil ? project.path : base
                let kept = store.projectRemovedCopies(project, name).appendingPathComponent(removalID.uuidString.lowercased())
                let abandoned = abandonedRemovals(for: op)
                var checks = [location.rootCheck]
                var steps: [Step] = []
                var preview: [PreviewLine] = []
                for path in paths.sorted() {
                    guard let fingerprint = try Scanner.removalFingerprint(at: path) else {
                        checks.append(.verifyEntry(path: path, link: nil))
                        steps += try recoveredProjectCopy(path, name: name, project: project, entry: entry, abandoned: abandoned)
                        continue
                    }
                    guard (try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory else {
                        throw TackroomError.conflict(L("入口已變更：\(short(path))"))
                    }
                    let rel = projectDisplayPath(path, project: project)
                    if Scanner.hashFolder(path).0 != entry.contentHash {
                        preview.append(PreviewLine(kind: .warning, text: L("\(rel) 在安裝後被改過，修改會一起保存，恢復時會放回")))
                    }
                    let backup = kept.appendingPathComponent(projectCopyKey(path, project: project, base: backupBase)).path
                    steps.append(.createCopy(from: path, to: backup))
                    steps.append(.trashPath(path: path, fingerprint: fingerprint))
                    preview.append(PreviewLine(kind: .remove, text: L("移到垃圾桶：\(rel)")))
                }
                let snapshot = store.projectSnapshot(project, name).path
                steps.append(.trashPath(path: snapshot, fingerprint: try Scanner.removalFingerprint(at: snapshot)))
                if entry.projectCopyPaths == nil {
                    var removed = entry
                    location.record(in: &removed, project: project, paths: saved)
                    steps.append(.writeFile(path: kept.appendingPathComponent("receipt.lock").path,
                                            contents: Lockfile(skills: [name: removed]).serialized()))
                }
                var lock = original
                lock.skills[name] = nil
                steps += [.patchLock(base: original, new: lock, project: project), .commit(title)]
                let removalProject = selected.bookmark == nil ? selected : project
                var plan = Plan(title: title, op: .projectRemove(name: name, project: removalProject), actor: actor,
                                preview: preview, steps: checks + steps, blocker: nil)
                plan.projectUpdateTargets = Dictionary(uniqueKeysWithValues: paths.map { ($0, base) })
                return plan
            }
        } catch {
            return Plan(title: title, op: op, actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
        }
    }

    func planProjectRestore(_ name: String, project: Project, recordedProject: Project, removedIn commit: String) -> Plan {
        let original = store.readProjectLock(project)
        let title = L("恢復專案「\(project.name)」的 \(name)")
        let op = JournalOp.projectRemove(name: name, project: project)
        let lockRel = String(store.projectLockURL(project).path.dropFirst(store.root.path.count + 1))
        let snapRel = String(store.projectSnapshot(project, name).path.dropFirst(store.root.path.count + 1))
        func blocked(_ message: String) -> Plan {
            Plan(title: title, op: op, actor: actor, preview: [], steps: [], blocker: message)
        }
        guard let files = try? store.git.run(["show", "--no-renames", "--name-only", "-z", "--format=", commit]),
              let text = try? store.git.run(["show", "\(commit)^:\(lockRel)"]),
              var entry = Lockfile.parse(text).skills[name] else {
            return blocked(L("找不到移除前的紀錄。"))
        }
        do {
            let removedRoot = String(store.projectRemovedCopies(project, name).path.dropFirst(store.root.path.count + 1)) + "/"
            var removedCopies: [String: String] = [:]
            var removedEntry = entry
            for line in files.split(separator: "\0") where line.hasPrefix(removedRoot) {
                let parts = line.dropFirst(removedRoot.count).split(separator: "/")
                guard parts.count >= 2 else { continue }
                if parts.count == 2, parts[1] == "receipt.lock" {
                    let text = try store.git.run(["show", "\(commit):\(line)"])
                    guard let recorded = Lockfile.parse(text).skills[name], recorded.installationID == entry.installationID,
                          recorded.projectCopyPaths != nil else { throw FoundSkill.changed }
                    removedEntry = recorded
                } else {
                    removedCopies[String(parts[1])] = removedRoot + parts[0] + "/" + parts[1]
                }
            }
            let location = try ProjectInstallationLocation(project, entry: removedEntry, recordedPath: recordedProject.path)
            let base = location.git.root.path
            let saved = try location.entrances(removedEntry, name: name, current: project, adapters: adapters)
            var restored = saved
            for target in project.targets(adapters: adapters, harnesses: entry.harnesses, name: name, gitBase: base) {
                for agent in target.agents {
                    guard let path = project.copyPathRecord(target.dir, agent: agent, adapters: adapters, gitBase: base) else {
                        throw TackroomError.conflict(ProjectUpdateReview.unverifiedLocation)
                    }
                    restored[agent] = path
                }
            }

            // Resolve backup keys using the entrances at removal time, even if the
            // current adapters write somewhere else or the project has moved.
            let oldBase = (entry.projectGitRoot ?? "").split(separator: "/").reduce(recordedProject.path) { path, _ in
                (path as NSString).deletingLastPathComponent
            }
            var agentsByTarget: [String: [String]] = [:]
            for (agent, path) in restored {
                agentsByTarget[try location.target(path, name: name), default: []].append(agent)
            }
            var checks = [location.rootCheck]
            var steps: [Step] = [.restoreFromGit(commit: commit + "^", path: snapRel)]
            var preview: [PreviewLine] = []
            var usedBackups = Set<String>()
            for (target, agents) in agentsByTarget.sorted(by: { $0.key < $1.key }) {
                if FileManager.default.fileExists(atPath: target) || isSymlink(target) || original.skills[name] != nil {
                    return blocked(L("專案裡已經有「\(name)」：\(short(target))"))
                }
                checks.append(.verifyEntry(path: target, link: nil))
                let rel = projectDisplayPath(target, project: project)
                let keptCopies = try Set(agents.compactMap { agent -> String? in
                    guard let path = saved[agent] else { throw FoundSkill.changed }
                    let oldTarget = try ProjectInstallationLocation.target(path, name: name, project: recordedProject.path, gitBase: oldBase)
                    return removedCopies[projectCopyKey(oldTarget, project: recordedProject, base: oldBase)]
                        ?? removedCopies[Store.removedCopyKey(projectDisplayPath(oldTarget, project: recordedProject))]
                })
                guard keptCopies.count <= 1 else {
                    return blocked(L("有多份移除前的備份對應到同一個入口，請重新檢視復原內容。"))
                }
                if let keptRel = keptCopies.first {
                    usedBackups.insert(keptRel)
                    steps.append(.restoreFromGit(commit: commit, path: keptRel))
                    steps.append(.createCopy(from: store.root.appendingPathComponent(keptRel).path, to: target))
                    preview.append(PreviewLine(kind: .add, text: L("放回 \(rel)（移除前的樣子）")))
                } else {
                    steps.append(.createCopy(from: store.projectSnapshot(project, name).path, to: target))
                    preview.append(PreviewLine(kind: .add, text: L("放回 \(rel)")))
                }
            }
            guard usedBackups == Set(removedCopies.values) else {
                return blocked(ProjectUpdateReview.unverifiedLocation)
            }
            location.record(in: &entry, project: project, paths: restored)
            var lock = original
            lock.skills[name] = entry
            steps += [.patchLock(base: original, new: lock, project: project), .commit(title)]
            var plan = Plan(title: title, op: op, actor: actor, preview: preview, steps: checks + steps, blocker: nil)
            plan.projectUpdateTargets = agentsByTarget.mapValues { _ in base }
            return plan
        } catch { return blocked(error.localizedDescription) }
    }

    func projectLockText(_ lock: Lockfile, _ project: Project) -> String {
        "# Project: \(project.path)\n# Project-ID: \(project.id.uuidString)\n" + lock.serialized()
    }
}
