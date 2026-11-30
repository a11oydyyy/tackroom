import Foundation
import Darwin

extension Operations {
    // MARK: Tags

    public func planSetTag(_ tag: String?, for name: String) -> Plan {
        let original = store.readLock()
        var lock = original
        let title = tag.map { L("把 \(name) 歸到「\($0)」") } ?? L("取消 \(name) 的標籤")
        guard lock.skills[name] != nil else {
            return Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [], blocker: L("只有交由 Tackroom 管理的 skill 能加標籤。"))
        }
        lock.skills[name]?.tags = tag.map { [$0] } ?? []
        return Plan(title: title, op: .setting(name: name), actor: actor, preview: [], steps: [.patchLock(base: original, new: lock), .commit(title)], blocker: nil)
    }
}
