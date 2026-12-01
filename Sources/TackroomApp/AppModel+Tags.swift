import Foundation
import SwiftUI
import TackroomKit

struct TagPrompt: Identifiable {
    enum Action: Hashable {
        case create([String])
        case rename(String)
        case delete(String)
    }

    let action: Action
    let managedNames: Set<String>
    var text = ""
    var error: String?
    var id: Action { action }

    init(_ action: Action, managedNames: Set<String> = []) {
        self.action = action
        self.managedNames = managedNames
        if case .rename(let name) = action { text = name }
    }
}

extension AppModel {
    // MARK: Tags (any skill, many per skill; ~/.tackroom/tags.json)

    /// Every tag in the user's list, with how many skills carry it.
    var tagCounts: [(name: String, count: Int)] {
        tagBook.tags.map { ($0.name, groups(for: .tag($0.name), search: false).count) }
    }

    /// Zero keeps the current page available after its last skill is tagged.
    var untaggedPageCount: Int? {
        let count = groups(for: .untagged, search: false).filter { !$0.isHarnessOwned }.count
        return count > 0 || selection == .untagged ? count : nil
    }

    func tags(of name: String) -> [String] { tagBook.tags(of: name) }
    func tag(of name: String) -> String? { tagBook.tags(of: name).first }

    func style(ofTag tag: String?) -> TagStyle {
        TagStyle.of(tag, colorKey: tag.flatMap { tagBook.tag(named: $0)?.color })
    }

    /// The style a skill shows: its first tag's.
    func tagStyle(for skill: String) -> TagStyle { style(ofTag: tag(of: skill)) }

    /// Selected skills that 「交由 Tackroom 管理」 applies to.
    func adoptableGroups(_ names: [String], in item: SidebarItem) -> [SkillGroup] {
        names.compactMap { detailGroup(named: $0, in: item) }.filter { adoptBlock($0, in: item) == nil }
    }

    /// Why 「納入管理」 can't apply to this skill, using the same rule the
    /// operation does (a copy in a global folder Tackroom may write to);
    /// nil when it can.
    func adoptBlock(_ group: SkillGroup, in item: SidebarItem = .global) -> String? {
        if item.isProject { return L("收編只適用於全域 skill。") }
        if isManaged(group.name) { return L("已由 Tackroom 管理") }
        if group.isHarnessOwned { return L("隨 agent 附帶") }
        if !SkillName.isSafe(group.name) { return SkillName.problem }
        let usable = group.placements.contains { p in
            guard p.scope == .global, !p.isHarnessOwned, !p.copy.isBrokenLink,
                  let dir = adapter(p.harnessID)?.writeDir.map(Paths.expand) else { return false }
            return (Paths.realpath(p.rootPath) ?? p.rootPath) == (Paths.realpath(dir) ?? dir)
        }
        if usable { return nil }
        if group.placements.contains(where: { $0.scope == .project }) {
            return L("這份 skill 放在專案資料夾裡，跟著專案一起保管與分享；Tackroom 目前只把全域的 skill 納入管理。")
        }
        let names = Set(group.placements.compactMap { adapter($0.harnessID)?.name }).sorted().joined(separator: L("、"))
        return L("僅存在於 \(names) 的資料夾；這些 agent 目前為唯讀，Tackroom 不會修改。")
    }

    func makePrimaryTag(_ tag: String, for name: String) { tagEdit { try $0.makePrimary(tag, for: name) } }

    func setTag(_ tag: String, on: Bool, for names: [String]) {
        tagEdit { try $0.set(tag, on: on, for: names) }
    }

    @discardableResult
    func createTag(_ raw: String, for names: [String]) -> Bool {
        tagEdit { try $0.create(raw, assigningTo: names) }
    }

    func recolorTag(_ name: String, to color: String) { tagEdit { try $0.recolor(name, to: color) } }

    func openCreateTagPrompt(for names: [String]) {
        tagPrompt = TagPrompt(.create(names), managedNames: Set(names.filter { isManaged($0) }))
    }

    func saveTagPrompt() {
        guard let prompt = tagPrompt else { return }
        do {
            switch prompt.action {
            case .create(let names):
                let store = operations.store
                try saveTagEdit { book in
                    try book.create(prompt.text, assigningTo: names) {
                        guard !prompt.managedNames.isEmpty else { return }
                        // A rename publishes the lockfile before moving tags under this same tag lock.
                        let current = store.readLock()
                        guard prompt.managedNames.allSatisfy({ current.skills[$0] != nil }) else {
                            throw TackroomError.conflict(L("這個 skill 剛改名或已移除，請重新選擇。"))
                        }
                    }
                }
            case .rename(let old):
                let new = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
                try saveTagEdit { try $0.rename(old, to: new) }
                if selection == .tag(old), tagBook.tag(named: new) != nil { selection = .tag(new) }
            case .delete(let name):
                try saveTagEdit { try $0.delete(name) }
                if selection == .tag(name) { selection = .overview }
            }
            tagPrompt = nil
        } catch {
            tagPrompt?.error = error.localizedDescription
        }
    }

    @discardableResult
    private func tagEdit<T>(_ change: (inout TagBook) throws -> T) -> Bool {
        do {
            try saveTagEdit(change)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func saveTagEdit<T>(_ change: (inout TagBook) throws -> T) throws {
        var book = tagBook
        _ = try change(&book)
        withAnimation(Theme.spring) { tagBook = book }
    }

    /// Tags older versions kept in the lockfile move to tags.json once.
    func moveLegacyTags() {
        guard !tagBook.migrated else { return }
        var legacy: [String: [String]] = [:]
        for (name, entry) in lock.skills where !entry.tags.isEmpty { legacy[name] = entry.tags }
        var book = tagBook
        if (try? book.adoptLegacy(legacy)) != nil { tagBook = book }
    }

    /// When the skill's instructions last changed (the copy agents load).
    func updatedDate(of group: SkillGroup) -> Date? {
        let copy = group.placements.first(where: { $0.state.isActive })?.copy ?? group.distinctCopies.first
        guard let file = copy?.skillFile else { return nil }
        if let hit = dateCache[file] { return hit }
        let date = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date
        dateCache[file] = .some(date)
        return date
    }


    /// Programs inside a skill folder (leftovers like __pycache__ not counted).
    func scriptCount(_ path: String) -> Int {
        if let hit = scriptCache[path] { return hit }
        var n = 0
        if let walker = FileManager.default.enumerator(atPath: path) {
            for case let rel as String in walker {
                if Scanner.isIgnored((rel as NSString).lastPathComponent) { walker.skipDescendants(); continue }
                if Scanner.scriptExtensions.contains((rel as NSString).pathExtension.lowercased()) { n += 1 }
            }
        }
        scriptCache[path] = n
        return n
    }

    func isManualOnly(_ group: SkillGroup, agent: String?) -> Bool {
        let active = group.placements.filter { $0.state.isActive && (agent == nil || $0.harnessID == agent) }
        return !active.isEmpty && active.allSatisfy { !$0.modelCanUse }
    }

    func needsAttention(_ group: SkillGroup, in item: SidebarItem) -> Bool {
        !openIssues(group).isEmpty || update(for: group, in: item) != nil
    }
}
