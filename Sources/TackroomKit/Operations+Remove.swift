import Foundation
import Darwin

extension Operations {
    // MARK: Remove

    public func planRemove(_ name: String) -> Plan {
        let original = store.readLock()
        var lock = original
        let title = L("移除 \(name)")
        guard let entry = lock.skills[name] else {
            return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [],
                        blocker: L("「\(name)」不是由 Tackroom 管理的。"))
        }
        let target = store.location(of: name, entry: entry)
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        for adapter in writable {
            for link in entryPaths(adapter, name: name, entry: entry) where store.isManagedLink(link, name: name, source: target) {
                if let child = nestedDependent(in: link, adapter: adapter, lock: original) {
                    return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [],
                                blocker: L("這個入口仍由子 skill「\(child)」使用。"))
                }
                guard let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { continue }
                steps.append(.unlinkMatching(path: link, link: raw))
                preview.append(PreviewLine(kind: .remove, text: L("\(adapter.name)：移除捷徑 \(short(link))")))
            }
            if entry.harnesses.contains(adapter.id) { preview += otherCopyLines(adapter, name: name, on: false) }
        }
        steps += removeFlatDocument(name: name, entry: entry)
        if entry.linkedPath == nil {
            steps.append(.trash(target))
            preview.append(PreviewLine(kind: .remove, text: L("Tackroom 保管的檔案移到垃圾桶：\(short(target))")))
        } else {
            preview.append(PreviewLine(kind: .keep, text: L("自訂資料夾中的檔案保持不變：\(short(target))")))
        }
        lock.skills[name] = nil
        steps += [.patchLock(base: original, new: lock), .commit(title)]
        return Plan(title: title, op: .remove(name: name), actor: actor, preview: preview, steps: steps, blocker: nil)
    }
}
