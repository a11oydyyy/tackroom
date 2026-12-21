import SwiftUI
import TackroomKit

/// Deleting skills and removing them from one agent. Both go through a
/// preview; deleting moves files to the Trash and can be restored from the toast or Activity.
extension AppModel {
    /// Skills that ship with an agent, and copies inside a project, are not deleted from here.
    func canDelete(_ group: SkillGroup, in item: SidebarItem) -> Bool {
        guard !group.isHarnessOwned, !item.isProject else { return false }
        return isManaged(group.name) || group.placements.contains { $0.scope == .global && !$0.isHarnessOwned }
    }

    func deletableGroups(_ names: [String], in item: SidebarItem) -> [SkillGroup] {
        names.compactMap { detailGroup(named: $0, in: item) }.filter { canDelete($0, in: item) }
    }

    @discardableResult
    func proposeDelete(_ names: [String], in item: SidebarItem, at place: String? = nil, pack: SkillPack? = nil) -> Task<Void, Never>? {
        guard !item.isProject else { return nil }
        let groups = deletableGroups(pack?.members ?? names, in: pack == nil ? item : .overview)
        guard !groups.isEmpty || pack != nil, let request = claimPreview() else { return nil }
        recordInteraction()
        let ops = operations, place = place ?? progress.takePressed()
            ?? (groups.count == 1 ? WorkPlace.row(groups[0].name, item) : nil)
        return Task {
            let review = await tracked(L("正在準備刪除預覽…"), at: place, quiet: true) { ops.prepareDelete(groups, pack: pack) }.value
            if let place { progress.endWithoutCheck(at: place) }
            guard finishPreview(request) else { return }
            proposal = review.confirmation
            deleteReview = review
        }
    }

    struct DeleteHandoff {
        let review: DeleteReview
        let page: SidebarItem
        let interaction: UInt64
        let original: Picks.Now
        let next: Picks.Now
        let staged: Bool
        let action: UInt64
    }

    func runDelete(_ review: DeleteReview) {
        guard review.confirmation.blocker == nil, proposal == review.confirmation else { return }
        let place = progress.takePressed() ?? WorkPlace.preview("pill:" + (review.confirmation.confirmTitle ?? L("確認")))
        guard beginWrite([review.confirmation]) else { return }
        let cardID = parting?.id
        let page = selection ?? .overview
        let removed = Set(review.sections.filter { $0.keeping.isEmpty }.map(\.name))
        let handoff = DeleteHandoff(review: review, page: page, interaction: interactionStamp, original: picks.now,
                                    next: neighbor(after: removed, pack: review.pack?.id, in: page), staged: feedback.isHosted(.page(.skills)), action: skillActionStamp)
        let ops = operations
        Task {
            let result = await tracked(L("正在刪除技能…"), writing: true, at: place) {
                Result { try ops.delete(review) }
            }.value
            if case .success = result { completedDeletion = cardID }
            isWriting = false
            if case .failure(let error) = result {
                reportFailure(error.localizedDescription, on: .page(.skills), title: review.confirmation.title)
            } else {
                resolveFailure(on: .page(.skills))
                selectionAfterDelete = handoff
                if !handoff.staged { presentDeletion(handoff) }
            }
            await refresh()
        }
    }

    func presentDeletion(_ handoff: DeleteHandoff) {
        let review = handoff.review
        guard let first = review.sections.first else { return }
        let text: String
        if let pack = review.pack {
            text = L("已刪除技能包 \(pack.title)（\(review.names.count) 個）")
        } else if review.partial && review.sections.count == 1 {
            text = first.losing.isEmpty ? L("已移除可刪除的副本和入口")
                : L("已從 \(first.losing.count) 個 agent 移除 \(first.name)")
        } else {
            text = review.names.count == 1 ? L("已刪除 \(first.name)") : review.partial
                ? L("已移除可刪除的副本和入口") : L("已刪除 \(review.names.count) 個 skill")
        }
        let target: ResultSubject? = selection == handoff.page ? .page(.skills) : nil
        if let batch = review.batch {
            showToast(text, undo: { [weak self] in self?.proposeUndoBatch(batch) }, undoReviews: true,
                      on: target, undoName: L("復原刪除"))
        } else {
            showChangeWithUndo(text, activityTitle: L("刪除 \(first.name)"), on: target, undoName: L("復原刪除"))
        }
        if review.partial, feedback.result?.subject == target, target != nil {
            feedback.result?.remaining = review.sections.flatMap(\.keeping)
        }
    }

    func stageDeletion(_ handoff: DeleteHandoff, surviving: Set<String>) async {
        guard handoff.staged else { return }
        while parting?.plan == handoff.review.confirmation && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard selection == handoff.page, interactionStamp == handoff.interaction, !isWriting, proposal == nil else { return }
        let review = handoff.review
        deleteMotion.start(review, surviving: surviving)
        try? await Task.sleep(for: .milliseconds(Theme.reduceMotion ? 120 : review.pack == nil && !review.partial ? 150 : 280))
        if let pack = review.pack, !Theme.reduceMotion, interactionStamp == handoff.interaction {
            deleteMotion.folding = pack.id
            try? await Task.sleep(for: .milliseconds(180))
        }
    }

    func finishDeletion(_ handoff: DeleteHandoff) {
        guard handoff.staged else { return }
        let current = deleteMotion.token
        Task {
            try? await Task.sleep(for: .milliseconds(Theme.reduceMotion ? 120 : 240))
            guard current == deleteMotion.token else { return }
            deleteMotion.reset()
            if !Theme.reduceMotion { try? await Task.sleep(for: .milliseconds(200)) }
            guard current == deleteMotion.token, handoff.action == skillActionStamp, selection == handoff.page,
                  !isWriting, proposal == nil else { return }
            presentDeletion(handoff)
        }
    }

    /// Ways to take the skill from some agents and not others. A managed skill
    /// is switched off per agent (Tackroom keeps it). Another skill is removed
    /// one folder at a time, named by the agents reading that folder, since
    /// agents sharing a folder can't be separated.
    func removalChoices(_ group: SkillGroup, in item: SidebarItem) -> [(id: String, label: String, run: () -> Void)] {
        guard canDelete(group, in: item) else { return [] }
        if let entry = group.managementEntry {
            let targets = installedAdapters + [sharedTarget].compactMap { $0 }
            return targets.filter { $0.writeDir != nil && entry.harnesses.contains($0.id) }.map { adapter in
                // Previewed first: other agents may read the same link.
                (adapter.id, adapter.name, { let name = group.name; self.propose { $0.planToggle(name, harness: adapter.id, on: false) } })
            }
        }
        let active = group.placements.filter { $0.scope == .global && !$0.isHarnessOwned && $0.state.isActive }
        var paths: [String] = []
        for p in active where !paths.contains(p.copy.entryPath) {
            // Only entries directly in a folder Tackroom may write to.
            let writable = p.rootPath == sharedTarget?.writeDir || adapters.contains { a in
                guard let dir = a.writeDir.map(Paths.expand) else { return false }
                return samePlace(p.rootPath, dir)
            }
            if writable { paths.append(p.copy.entryPath) }
        }
        return paths.map { path in
            let readers = Set(active.filter { $0.copy.entryPath == path }.map(\.harnessID))
            let label = installedAdapters.filter { readers.contains($0.id) }.map(\.name).joined(separator: L("、"))
            return (path, label, { let g = group; self.propose { $0.planRemoveCopies(g, entry: path) } })
        }
    }

    /// The row to select once these are gone: the next one down, else the one above.
    private func neighbor(after removed: Set<String>, pack: String?, in page: SidebarItem) -> Picks.Now {
        let order = deleteMotion.page == page ? deleteMotion.order :
            visibleGroups(in: page).filter { !$0.isHarnessOwned }.map { Picks.Now(skill: $0.name) }
        func leaving(_ pick: Picks.Now) -> Bool {
            if let name = pick.skill { return removed.contains(name) }
            return pack != nil && pick.pack == pack
        }
        guard let first = order.firstIndex(where: leaving) else { return picks.now }
        return order[first...].first { !leaving($0) } ?? order[..<first].last { !leaving($0) } ?? Picks.Now()
    }
}

/// 「從 agent 移除」, shown only when there is a choice to make (two or more
/// items); with one, 「刪除…」 covers it.
struct RemoveFromAgentMenu: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let item: SidebarItem

    var body: some View {
        let choices = model.removalChoices(group, in: item)
        if choices.count > 1 {
            Menu {
                ForEach(choices, id: \.id) { choice in Button(choice.label, action: choice.run) }
            } label: {
                Label(L("從 agent 移除"), systemImage: "minus.circle")
            }
        }
    }
}

/// Screen check in a stand-in home only (`-mockRowMenu <skill>`): the row's
/// right-click menu drawn in place, with 「從 agent 移除」 open, since a real
/// menu can't be captured off screen.
struct MockRowMenu: View {
    let agents: [String]

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            panel(width: 184) {
                item(L("標籤"), submenu: true)
                item(L("釘選"))
                separator
                item(L("納入 Tackroom 管理…"))
                separator
                item(L("從 agent 移除"), submenu: true, lit: true)
                item(L("刪除…"), red: true)
            }
            panel(width: nil) { ForEach(agents, id: \.self) { item($0) } }
                .padding(.top, 5 + 24 * 3 + 11)
        }
    }

    private func panel<C: View>(width: CGFloat?, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(5)
            .frame(width: width, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
    }

    private var separator: some View { Theme.hair.frame(height: 1).padding(.vertical, 5).padding(.horizontal, 8) }

    private func item(_ text: String, submenu: Bool = false, lit: Bool = false, red: Bool = false) -> some View {
        HStack {
            Text(text).font(.system(size: 13))
            Spacer(minLength: 16)
            if submenu { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
        }
        .foregroundStyle(lit ? Color.white : red ? Theme.red : Theme.ink)
        .padding(.horizontal, 9).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 5).fill(lit ? Color.accentColor : .clear))
    }
}

/// 每輪只通知畫面上已展開的列，避免每個圖示、每一步都重算側欄與詳情。
@MainActor final class DeleteMotion: ObservableObject {
    var page: SidebarItem?
    var order: [Picks.Now] = []
    var token = UUID()
    @Published var folding: String?
    @Published private(set) var rows: [String: Double] = [:]
    @Published private(set) var icons: [String: Set<String>] = [:]

    func start(_ review: DeleteReview, surviving: Set<String>) {
        token = UUID()
        let names = review.names.filter { !surviving.contains($0) }
        var delays: [String: Double] = [:]
        for (i, name) in names.reversed().enumerated() {
            delays[name] = review.pack == nil || Theme.reduceMotion ? 0 : 0.15 * Double(i) / Double(max(1, names.count - 1))
        }
        rows = delays
        icons = Dictionary(uniqueKeysWithValues: review.sections.filter { !$0.keeping.isEmpty }.map {
            ($0.name, Set($0.losing.map(\.id)))
        })
    }

    func reset() {
        rows = [:]
        icons = [:]
        folding = nil
    }
}

struct DeleteFade: ViewModifier {
    @ObservedObject var motion: DeleteMotion
    let skill: String
    var agent: String?
    var index = 0

    func body(content: Content) -> some View {
        let fading = agent.map { motion.icons[skill]?.contains($0) == true } ?? (motion.rows[skill] != nil)
        let delay = agent == nil ? motion.rows[skill] ?? 0 : Double(min(3, index)) * 0.045
        content.opacity(fading ? 0 : 1)
            .animation(.easeOut(duration: 0.12).delay(fading && !Theme.reduceMotion ? delay : 0), value: fading)
    }
}
