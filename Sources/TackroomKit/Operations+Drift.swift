import Foundation
import Darwin

extension Operations {
    // MARK: Changes made outside Tackroom

    /// Puts back the version recorded in the lockfile (the last commit).
    public func planRestoreDrift(_ name: String) -> Plan {
        let title = L("把 \(name) 恢復成記錄的版本")
        guard let entry = store.readLock().skills[name], entry.linkedPath == nil else {
            return Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [],
                        blocker: L("此 skill 的檔案位於自訂資料夾，Tackroom 沒有備份；可選擇「接受目前的內容」。"))
        }
        return Plan(title: title, op: .setting(name: name), actor: actor,
                    preview: [PreviewLine(kind: .change, text: L("捨棄 Tackroom 之外的修改，換回記錄的版本"))],
                    // Trash the changed folder first, so files added outside Tackroom go too.
                    steps: [.trash(store.skillDir(name).path), .restoreFromGit(commit: "HEAD", path: "skills/\(name)"),
                            .commit(title)], blocker: nil)
    }

    /// Keeps the files as they are now and records them as approved.
    public func planAcceptDrift(_ name: String) -> Plan {
        let original = store.readLock()
        var lock = original
        let title = L("保留 \(name) 在 Tackroom 之外的修改")
        guard let entry = lock.skills[name] else {
            return Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [], blocker: L("「\(name)」不是由 Tackroom 管理的。"))
        }
        // Older records kept only one hash, written when the files came from
        // upstream at `commit`: keep it as the base before it is replaced,
        // so the kept edits are never mistaken for a new upstream version.
        if entry.upstreamHash == nil, entry.commit != nil, entry.remoteURL != nil {
            lock.skills[name]?.upstreamHash = entry.contentHash
        }
        lock.skills[name]?.contentHash = Scanner.hashFolder(store.location(of: name, entry: entry)).0
        return Plan(title: title, op: .update(name: name), actor: actor,
                    preview: [PreviewLine(kind: .keep, text: L("保留目前的檔案，記為本機版本"))]
                        + (entry.remoteURL != nil ? [PreviewLine(kind: .keep, text: L("日後上游發布新版本時，將分別列出本機修改與作者修改"))] : []),
                    steps: [.include("skills/\(SkillName.folder(name))"), .patchLock(base: original, new: lock), .commit(title)], blocker: nil)
    }
}
