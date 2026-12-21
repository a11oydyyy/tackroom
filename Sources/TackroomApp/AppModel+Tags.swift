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
        var counts: [String: Int] = [:]
        for group in inventoryGroups(for: .overview) {
            for tag in Set(tagBook.tags(of: group.name)) { counts[tag, default: 0] += 1 }
        }
        return tagBook.tags.map { ($0.name, counts[$0.name, default: 0]) }
    }

    private var untaggedGroups: [SkillGroup] {
        groups(for: .untagged, search: false).filter { !$0.isHarnessOwned }
    }

    /// Skills that 自動分類 would look at.
    var untaggedCount: Int {
        inventoryGroups(for: .overview).count { !$0.isHarnessOwned && tag(of: $0.name) == nil }
    }

    /// Zero keeps the current page available after its last skill is tagged.
    var untaggedPageCount: Int? {
        let count = untaggedCount
        return count > 0 || selection == .untagged ? count : nil
    }

    func openAutoTag() {
        // Use the latest tags both to identify candidates and to find their peers.
        tagBook = TagBook(url: tagBook.url)
        let inventory = untaggedGroups + groups(for: .overview, search: false).filter {
            !$0.isHarnessOwned && !tagBook.tags(of: $0.name).isEmpty
        }
        let skills: [AutoTagger.Skill] = inventory.map { group in
            let source = group.managementEntry?.source
            return .init(name: group.name, description: group.description, source: source == "adopted" ? nil : source)
        }
        let suggestions = AutoTagger.suggest(for: skills, tags: tagBook.tags, skills: tagBook.skills)
        withAnimation(Theme.reduceMotion ? nil : Theme.spring) {
            selection = .untagged
            autoTagDraft = AutoTagDraft(suggestions: suggestions)
        }
    }

    func closeAutoTag() {
        withAnimation(Theme.reduceMotion ? nil : Theme.exit) { autoTagDraft = nil }
    }

    func applyAutoTag() {
        guard let draft = autoTagDraft, !draft.selected.isEmpty else { return }
        do {
            let receipt = try saveTagEdit { try $0.apply(draft.suggestions.filter { draft.selected.contains($0.skill) }) }
            closeAutoTag()
            showToast(L("已為 \(receipt.assignments.count) 個 skill 加上標籤"), plain: true,
                      undo: receipt.assignments.isEmpty ? nil : { [weak self] in
                          _ = self?.tagEdit { try $0.undo(receipt) }
                      }, on: .page(.skills), undoName: L("復原自動分類"))
        } catch {
            fail(error.localizedDescription)
        }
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
        if item.isProject || (group.hasProjectCopy && !group.placements.contains { $0.scope == .global }) {
            if group.placements.contains(where: { $0.copy.isBrokenLink }) { return L("捷徑失效") }
            if group.placements.contains(where: { $0.copy.isSymlink }) { return L("專案捷徑，請管理原件") }
            return L("此專案位置僅供檢視")
        }
        if isManaged(group.name) { return L("已由 Tackroom 管理") }
        if group.plugin != nil { return L("外掛更新會替換原件。建立獨立副本後即可自行修改。") }
        if group.isHarnessOwned { return L("隨 agent 附帶") }
        if !SkillName.isSafe(group.name) { return SkillName.problem }
        let usable = group.placements.contains { p in
            guard p.scope == .global, !p.isHarnessOwned, !p.copy.isBrokenLink else { return false }
            if p.rootPath == sharedTarget?.writeDir { return true }
            guard let dir = adapter(p.harnessID)?.writeDir.map(Paths.expand) else { return false }
            return samePlace(p.rootPath, dir)
        }
        if usable { return nil }
        if group.placements.contains(where: { $0.scope == .project }) {
            return L("此專案位置僅供檢視")
        }
        if group.placements.contains(where: { $0.copy.isBrokenLink }) { return L("捷徑失效") }
        if group.placements.contains(where: { adapter($0.harnessID)?.writeDir != nil }) {
            return L("此副本不在可納管的個人技能資料夾中。")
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
            fail(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    private func saveTagEdit<T>(_ change: (inout TagBook) throws -> T) throws -> T {
        var book = tagBook
        let result = try change(&book)
        withAnimation(Theme.reduceMotion ? nil : Theme.spring) { tagBook = book }
        return result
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
        return updatedDate(file: copy?.skillFile)
    }

    /// When one instruction file last changed (cached until the next scan).
    func updatedDate(file: String?) -> Date? {
        guard let file else { return nil }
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
