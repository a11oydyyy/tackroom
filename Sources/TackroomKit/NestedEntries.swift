import Foundation

extension Operations {
    func hasSkillAncestor(_ path: String, root: String) -> Bool {
        var dir = (path as NSString).deletingLastPathComponent
        while dir.hasPrefix(root + "/") {
            if FileManager.default.fileExists(atPath: dir + "/SKILL.md") { return true }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return false
    }

    /// 入口可能已存在，也可能是另一個停用中的 skill 預留的位置。
    func independentFolder(for name: String, adapter: String, root: String, lock: Lockfile) -> String {
        let reserved = Set(lock.skills.flatMap { key, value in value.entryFolders?[adapter] ?? [SkillName.folder(key)] })
        let base = SkillName.folder(name)
        var candidate = base
        var suffix = 1
        while reserved.contains(candidate)
                || FileManager.default.fileExists(atPath: root + "/" + candidate) || isSymlink(root + "/" + candidate) {
            candidate = base + "-tackroom-" + String(suffix)
            suffix += 1
        }
        return candidate
    }

    func nestedDependent(in path: String, adapter: HarnessAdapter, lock: Lockfile) -> String? {
        guard [DefaultAdapters.opencode.id, DefaultAdapters.codex.id, SharedSkills.id].contains(adapter.id), let root = writeDir(adapter) else { return nil }
        return lock.skills.keys.sorted().first { name in
            guard let entry = lock.skills[name], entry.harnesses.contains(adapter.id) else { return false }
            return (entry.entryFolders?[adapter.id] ?? []).contains { (root + "/" + $0).hasPrefix(path + "/") }
        }
    }

    /// 舊版收編父層後，子入口會隨父層捷徑消失。從兩份收據找回真正的捷徑，
    /// 只搬 Tackroom 自己建立且目的地仍相符的入口，保留兩個 skill 的啟停狀態。
    public func repairNestedOpenCodeEntries() throws {
        let id = DefaultAdapters.opencode.id
        guard let adapter = adapters.first(where: { $0.id == id }), let root = writeDir(adapter) else { return }
        func candidates(_ lock: Lockfile) -> [(child: String, folder: String)] {
            lock.skills.flatMap { child, entry in
                (entry.entryFolders?[id] ?? []).filter { $0.contains("/") }.map { (child, $0) }
            }.sorted { $0.1.count > $1.1.count }
        }
        guard !candidates(store.readLock()).isEmpty else { return }
        try withWriter {
            guard !FileManager.default.fileExists(atPath: pendingURL.path) else { return }
            for (child, folder) in candidates(store.readLock()) {
                let base = store.readLock()
                guard var entry = base.skills[child], entry.linkedPath == nil,
                      let folders = entry.entryFolders?[id], folders.contains(folder) else { continue }
                // 只接受相對路徑。舊入口只可能在實體分類目錄或已收編父層的保管區。
                let parts = folder.components(separatedBy: "/")
                guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { continue }
                let old = root + "/" + folder
                var physical = old
                var next = base
                var parentInfo: (name: String, source: String, suffix: String)?
                for end in (1..<parts.count).reversed() {
                    let prefix = parts[..<end].joined(separator: "/")
                    if let parent = base.skills.first(where: { name, parent in
                        (parent.entryFolders?[id] ?? [SkillName.folder(name)]).contains(prefix)
                            && parent.linkedPath == nil && name != child
                    }) {
                        let source = store.skillDir(parent.key).path
                        let at = root + "/" + prefix
                        // 停用的父層可以沒有入口；已有其他檔案占用時仍不可碰。
                        if FileManager.default.fileExists(atPath: at) || isSymlink(at) {
                            guard isSymlink(at), Paths.pointsTo(at, source) else { break }
                        }
                        let suffix = parts[end...].joined(separator: "/")
                        parentInfo = (parent.key, source, suffix)
                        physical = source + "/" + suffix
                        break
                    }
                }
                if parentInfo == nil {
                    guard relativeEntry(old, root: root) != nil, hasSkillAncestor(old, root: root) else { continue }
                } else if let parentInfo, relativeEntry(physical, root: parentInfo.source) == nil { continue }
                let target = store.skillDir(child).path
                let newFolder = independentFolder(for: child, adapter: id, root: root, lock: base)
                let new = root + "/" + newFolder
                let enabled = entry.harnesses.contains(id)
                let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: physical)
                guard raw == nil ? !FileManager.default.fileExists(atPath: physical) && !enabled : Paths.pointsTo(physical, target)
                else { throw TackroomError.conflict(L("入口已變更：\(short(physical))")) }
                guard !FileManager.default.fileExists(atPath: new), !isSymlink(new) else {
                    throw TackroomError.conflict(L("獨立入口已被占用：\(short(new))"))
                }
                var steps: [Step] = [.verifyEntry(path: new, link: nil), .verifyEntry(path: physical, link: raw)]
                if enabled { steps.append(.link(at: new, to: target)) }
                if let raw {
                    steps.append(.unlinkMatching(path: physical, link: raw))
                    if let parentInfo, var parent = base.skills[parentInfo.name],
                       Scanner.hashFolder(parentInfo.source).0 == parent.contentHash {
                        parent.contentHash = Scanner.hashFolder(parentInfo.source, excluding: [parentInfo.suffix]).0
                        next.skills[parentInfo.name] = parent
                    }
                }
                let saved = folders.map { $0 == folder ? newFolder : $0 }
                entry.entryFolders?[id] = saved == [child] ? nil : saved
                if entry.entryFolders?.isEmpty == true { entry.entryFolders = nil }
                next.skills[child] = entry
                let title = L("子 skill 使用獨立入口：\(short(new))")
                steps += [.patchLock(base: base, new: next), .commit(title)]
                try run(Pending(plan: Plan(title: title, op: .setting(name: child), actor: actor,
                                           preview: [], steps: steps, blocker: nil), done: 0), resuming: false)
            }
        }
    }
}
