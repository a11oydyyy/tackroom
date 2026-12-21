import Foundation
import Darwin

extension Operations {
    // MARK: Remove

    public func planRemove(_ name: String, base: Lockfile? = nil) -> Plan {
        planRemove(name, original: base ?? store.readLock(), includingProjects: false)
    }

    // 只有刪除預覽可連同專案入口移除。自動清理、請求及一般移除保留原本的限制。
    func planRemove(_ name: String, original: Lockfile, includingProjects: Bool) -> Plan {
        var lock = original
        let title = L("移除 \(name)")
        if !includingProjects, lock.skills[name]?.projectDeployments?.isEmpty == false {
            return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [],
                        blocker: L("請先關閉此 skill 的專案入口。"))
        }
        guard let entry = lock.skills[name] else {
            return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [],
                        blocker: L("「\(name)」不是由 Tackroom 管理的。"))
        }
        let target = store.location(of: name, entry: entry)
        var steps: [Step] = []
        var preview: [PreviewLine] = []
        if let deployments = entry.projectDeployments, !deployments.isEmpty {
            var detached = entry
            detached.projectDeployments = nil
            do {
                steps = try projectChanges(name: name, from: entry, to: detached, preview: &preview, deleting: true)
            } catch {
                return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
            }
        }
        for adapter in writable {
            let deployed = store.location(of: name, entry: entry, harness: adapter.id)
            for link in entryPaths(adapter, name: name, entry: entry) where store.isManagedLink(link, name: name, source: deployed) {
                if let child = nestedDependent(in: link, adapter: adapter, lock: original) {
                    return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [],
                                blocker: L("這個入口仍由子 skill「\(child)」使用。"))
                }
                guard let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { continue }
                steps.append(.unlinkMatching(path: link, link: raw))
                preview.append(PreviewLine(kind: .remove, text: L("\(adapter.name)：移除捷徑 \(short(link))")))
                if adapter.id == SharedSkills.id { preview.append(sharedImpact(on: false)) }
            }
            if entry.harnesses.contains(adapter.id) { preview += otherCopyLines(adapter, name: name, on: false, entry: entry, removingAll: true) }
        }
        steps += removeFlatDocument(name: name, entry: entry)
        if let variants = entry.variants, !variants.isEmpty {
            do {
                let snapshot = variantSnapshots(name, entry: entry)
                steps = snapshot + [.commitAs(title: L("保存 \(name) 的適配版"), op: .setting(name: name))] + steps
                steps += try retireVariants(name, entry: entry, preview: &preview)
                var retiring = entry
                for id in variants.keys.sorted() {
                    try clearAdaptation(name, harness: id, entry: &retiring, steps: &steps, preview: &preview)
                }
            } catch {
                return Plan(title: title, op: .remove(name: name), actor: actor, preview: [], steps: [], blocker: error.localizedDescription)
            }
        }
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
