import Foundation

extension Operations {
    var pendingURL: URL { store.stateDir.appendingPathComponent("pending.json") }

    struct Pending: Codable {
        var plan: Plan
        var done: Int

        var legacyUpdateNotice: String? {
            if case .projectUpdate = plan.op, plan.projectUpdateTargets != nil, plan.requiresRegisteredProject != true {
                return ProjectUpdateReview.unverifiedLocation
            }
            let copiesWithoutSnapshot = plan.steps.contains {
                switch $0 {
                case .copyDir, .createCopy: return true
                default: return false
                }
            }
            guard copiesWithoutSnapshot else { return nil }
            switch plan.op {
            case .update: break
            case .setting where plan.steps.contains(where: { if case .renamePreferences = $0 { return true }; return false }): break
            default: return nil
            }
            // The previous app saved the last cursor only after the Git commit returned.
            if done == plan.steps.count, case .commit? = plan.steps.last { return nil }
            return L("舊版更新沒有保存可核對的審閱副本，已停止續作。檔案與管理紀錄已保留。封存後可在保管區找到原始操作紀錄：.tackroom/abandoned-updates；請先核對目前的檔案與紀錄，再重新審閱更新。")
        }
    }

    private var unreadableJournal: String {
        L("無法辨識上次未完成的操作紀錄，已停止續作。封存後可在保管區找到原始操作紀錄：.tackroom/abandoned-updates，保留現有檔案供核對。")
    }

    /// The plan that was interrupted last time, if any.
    public func pendingPlan() -> Plan? {
        guard FileManager.default.fileExists(atPath: pendingURL.path) else { return nil }
        guard let data = try? Data(contentsOf: pendingURL),
              let pending = try? JSONDecoder().decode(Pending.self, from: data) else {
            return Plan(title: L("無法辨識操作紀錄"), op: .setting(name: ""), actor: actor, preview: [], steps: [], blocker: unreadableJournal)
        }
        var plan = pending.plan
        if let notice = pending.legacyUpdateNotice { plan.blocker = notice }
        return plan
    }

    public func resumePending() throws {
        try withWriter {
            guard FileManager.default.fileExists(atPath: pendingURL.path) else { return }
            let data = try Data(contentsOf: pendingURL)
            guard var pending = try? JSONDecoder().decode(Pending.self, from: data) else {
                throw TackroomError.invalid(unreadableJournal)
            }
            if pending.done < pending.plan.steps.count, pending.plan.projectBinding == nil,
               let project = pending.plan.accessProject, project.bookmark == nil {
                throw TackroomError.conflict(L("這筆未完成的操作無法核對原專案，請重新檢視。"))
            }
            try upgradeProjectInstall(&pending)
            upgradeDocSync(&pending)
            try pending.plan.withProjectAccess {
                try upgradeProjectRemoval(&pending)
                do { try run(pending, resuming: true) }
                catch {
                    if pending.plan.mcpFiles != nil { throw TackroomError.conflict(mcpMessage(error)) }
                    throw error
                }
            }
            try? FileManager.default.removeItem(at: installInputs)
        }
    }

    /// 舊版專案安裝把整份登記存成 writeFile，續作時只取回該筆安裝的 skill。
    private func upgradeProjectInstall(_ pending: inout Pending) throws {
        guard case .projectAdd(var name, let project) = pending.plan.op else { return }
        let path = store.projectLockURL(project).path
        for i in pending.plan.steps.indices.reversed() where i >= pending.done {
            switch pending.plan.steps[i] {
            case .commitAs(_, .projectAdd(let next, _)):
                name = next
            case .writeFile(let target, let contents) where target == path:
                guard let entry = Lockfile.parse(contents).skills[name] else {
                    throw TackroomError.invalid(L("未完成的專案安裝缺少 skill 登記。"))
                }
                pending.plan.steps[i] = .patchLock(base: Lockfile(), new: Lockfile(skills: [name: entry]), project: project)
            default: break
            }
        }
    }

    // Older sync plans saved the text checks separately from the write.
    private func upgradeDocSync(_ pending: inout Pending) {
        guard pending.plan.op == .setting(name: "") else { return }
        let steps = pending.plan.steps
        for index in steps.indices where index >= pending.done && index >= 4 && index + 1 < steps.count {
            guard case .writeFile(let path, let text) = steps[index],
                  case .commitAs(_, .editDoc(let target, nil)) = steps[index + 1], path == target,
                  case .verifyText(let main, let mainText?) = steps[index - 4], mainText == text,
                  case .verifyText(let follower, let expected) = steps[index - 3], follower == path else { continue }
            pending.plan.steps[index] = .replaceText(path: path, expected: expected, main: main, mainText: mainText, text: text)
        }
    }

    @discardableResult
    public func discardPending(archiveOnly: Bool = false) -> Result<Void, Error> {
        Result {
            try withWriter {
                guard FileManager.default.fileExists(atPath: pendingURL.path) else { return }
                let data = try Data(contentsOf: pendingURL)
                let pending = try? JSONDecoder().decode(Pending.self, from: data)
                if pending == nil || pending?.legacyUpdateNotice != nil {
                    let archive = store.stateDir.appendingPathComponent("abandoned-updates", isDirectory: true)
                    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: pendingURL, to: archive.appendingPathComponent(UUID().uuidString + ".json"))
                    return
                }
                if archiveOnly { throw TackroomError.conflict(L("未完成的操作已變更，請重新查看。")) }
                if let pending, pending.plan.mcpFiles != nil {
                    do { try discardMCPPending(pending) }
                    catch { throw TackroomError.conflict(mcpMessage(error)) }
                } else if let pending, case .projectUpdate(let name, let project, _, _, _) = pending.plan.op,
                   let installation = pending.plan.projectUpdateInstallation,
                   pending.hasPublishedProjectSnapshot(store: store, project: project, name: name) {
                    _ = try saveProjectUpdateReceipt(pending.plan)
                    let archive = store.abandonedProjectUpdate(project, installation: installation)
                    try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: archive, options: .atomic)
                    try FileManager.default.removeItem(at: pendingURL)
                } else if let pending, let archive = removalArchive(for: pending.plan.op), pending.done > 0 {
                    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: pendingURL, to: archive.appendingPathComponent(UUID().uuidString + ".json"))
                } else {
                    try FileManager.default.removeItem(at: pendingURL)
                }
                try? FileManager.default.removeItem(at: installInputs)
            }
        }
    }
}
