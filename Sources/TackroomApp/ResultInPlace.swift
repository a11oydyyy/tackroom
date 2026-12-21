import SwiftUI
import TackroomKit

// A change's result shows on the thing it changed, never in a box
// (docs/operation-progress.md, "Where a result shows"): the skill's line in its
// detail, the update's row, or the page's own subtitle. It swaps in, stays for
// the toast's time with its 復原, and swaps back out.

/// What a result is about, and so where it shows.
enum ResultSubject: Hashable {
    /// The particulars line of this skill's detail, in place of 「已管理」.
    case skill(String)
    /// This update's row on the Updates page, kept for a moment after it leaves.
    case update(String) // UpdateCandidate.id
    case document(String)
    /// A page's subtitle (「5 個 skill」, 「技能包有變更」).
    case page(ResultPage)
}

enum ResultPage: Hashable {
    case skills, updates, proposals, activity, mcp, docs

    var sidebarItem: SidebarItem {
        switch self {
        case .skills: .overview
        case .updates: .updates
        case .proposals: .proposals
        case .activity: .activity
        case .mcp: .mcp
        case .docs: .docs
        }
    }
}

struct ShownResult: Equatable {
    let id = UUID()
    let subject: ResultSubject
    let text: String
    enum Kind { case success, note, incomplete }
    let kind: Kind
    var remaining: [DeleteReview.Reader] = []
}

/// An update just applied, skipped or pinned: its row stays where it was,
/// saying so, while the result shows.
struct AppliedUpdate: Equatable {
    let candidate: UpdateCandidate
    let index: Int
    static func == (a: AppliedUpdate, b: AppliedUpdate) -> Bool { a.candidate.id == b.candidate.id && a.index == b.index }
}

extension AppModel.ChangeFeedback {
    func visibleUpdates(_ rows: [UpdateCandidate]) -> [UpdateCandidate] {
        guard let retained = handoff ?? applied, !rows.contains(where: { $0.id == retained.candidate.id }) else { return rows }
        var shown = rows
        shown.insert(retained.candidate, at: min(retained.index, rows.count))
        return shown
    }

    func host(_ subject: ResultSubject) { hosts[subject, default: 0] += 1 }
    func unhost(_ subject: ResultSubject) {
        guard let n = hosts[subject] else { return }
        hosts[subject] = n > 1 ? n - 1 : nil
    }
    func isHosted(_ subject: ResultSubject) -> Bool {
        if case .update = subject { return hosts[.page(.updates)] != nil }
        return hosts[subject] != nil
    }
}

extension AppModel {
    var resultPage: ResultPage {
        switch selection ?? .overview {
        case .updates: .updates
        case .proposals: .proposals
        case .activity: .activity
        case .mcp: .mcp
        case .docs: .docs
        default: .skills
        }
    }

    /// Where a result about `subject` shows: there if it is on screen, else on
    /// the page's subtitle if that page is about the same thing, else nowhere.
    func resultPlace(for subject: ResultSubject?) -> ResultSubject? {
        guard let subject else { return nil }
        switch subject {
        case .skill:
            guard resultPage == .skills else { return nil }
            if feedback.isHosted(subject) { return subject }
            return feedback.isHosted(.page(.skills)) ? .page(.skills) : nil
        case .update: guard resultPage == .updates else { return nil }
        case .page(let page): guard page == resultPage else { return nil }
        case .document: break
        }
        return feedback.isHosted(subject) ? subject : nil
    }

    /// The result of a confirmed plan: what it is about and its words there.
    func changeResult(of plan: Plan, approving: Bool) -> (ResultSubject?, String) {
        if approving { return (.page(.proposals), L("已同意請求")) }
        if plan.isPackSync { return (.page(.updates), L("已同步技能包")) }
        let onUpdates = selection == .updates
        func skill(_ name: String, _ text: String) -> (ResultSubject?, String) { (.skill(name), text) }
        func update(_ name: String, project: Project? = nil, renamed: String? = nil, _ text: String) -> (ResultSubject?, String) {
            let key = UpdateScopeKey(name: name, project: project)
            guard onUpdates else { return skill(renamed ?? name, text) }
            let candidates = updateRows.filter { $0.key == key }
            guard let row = candidates.count == 1 ? candidates.first : candidates.first(where: { $0.id == currentUpdate?.id })
            else { return (.page(.updates), key.label + " · " + text) }
            return (.update(row.id), text)
        }
        switch plan.op {
        case .adopt(let name, _, _): return skill(name, L("已管理"))
        case .add(let name): return skill(name, L("已加入"))
        case .installMany(let names, _):
            return names.count == 1 ? skill(names[0], L("已安裝")) : (.page(.skills), L("已安裝 \(names.count) 個 skill"))
        case .packImport(let names, _):
            return (.page(onUpdates ? .updates : .skills), L("已同步技能包（\(names.count) 個）"))
        case .versionChange(let name, _): return skill(name, L("已切換版本"))
        case .pin(let name, let wasPinned): return update(name, wasPinned ? L("已恢復檢查更新") : L("已固定目前版本"))
        case .proposalTag: return (.page(.proposals), L("已同意請求"))
        case .toggle(let name, let harness, let on):
            let agent = adapters.first { $0.id == harness }?.name ?? harness
            return skill(name, on ? L("已對 \(agent) 開啟") : L("已對 \(agent) 關閉"))
        case .toggleMany(let changes, _):
            let names = Set(changes.map(\.name))
            if names.count == 1, let name = names.first { return skill(name, L("已變更 \(changes.count) 個開關")) }
            return (.page(.skills), L("已變更 \(changes.count) 個開關"))
        case .scope(let names):
            return names.count == 1 ? skill(names[0], L("已變更範圍")) : (.page(.skills), L("已變更 \(names.count) 個 skill 的範圍"))
        case .remove(let name): return (.page(.skills), L("已刪除 \(name)"))
        case .projectAdd(let name, _): return skill(name, L("已加入專案"))
        case .projectRemove(let name, _): return skill(name, L("已從專案移除"))
        case .projectUpdate(let name, let project, _, _, _): return update(name, project: project, L("已更新"))
        case .projectSetting(let name, let project): return update(name, project: project, settingResult(plan))
        case .setting(let name): return update(name, settingResult(plan))
        case .update(let name, let renamed): return update(name, renamed: renamed, L("已更新"))
        case .undo: return (.page(resultPage), L("已復原"))
        case .mcp: return (.page(.mcp), L("已套用 MCP 變更"))
        case .mcpUndo: return (.page(.mcp), L("已復原 MCP 設定"))
        case .editDoc(let path, _): return (.document(path), L("已儲存"))
        case .repair(let name, _, _): return skill(name, L("已修復"))
        }
    }

    /// What undoing `plan` brings back, named the way Apple asks for undo
    /// (「復原加入」, not a bare 「復原」), so it reads as a command and says
    /// what will happen. nil: the plain 「復原」.
    func undoName(of plan: Plan, approving: Bool) -> String? {
        if approving { return L("復原同意") }
        if plan.isPackSync { return L("復原同步") }
        switch plan.op {
        case .adopt: return L("復原管理")
        case .add, .projectAdd: return L("復原加入")
        case .installMany: return L("復原安裝")
        case .packImport: return L("復原同步")
        case .versionChange: return L("復原切換")
        case .pin(_, let wasPinned): return wasPinned ? L("改回固定") : L("取消固定")
        case .proposalTag: return L("復原同意")
        case .toggle(_, _, let on): return on ? L("改回關閉") : L("改回開啟")
        case .toggleMany: return L("復原開關")
        case .scope: return L("復原範圍")
        case .remove: return L("復原刪除")
        case .projectRemove: return L("復原移除")
        case .update, .projectUpdate: return L("復原更新")
        case .mcp: return L("復原 MCP 變更")
        case .editDoc: return L("復原儲存")
        case .repair: return L("復原修復")
        case .setting, .projectSetting, .undo, .mcpUndo: return nil
        }
    }

    private func settingResult(_ plan: Plan) -> String {
        switch plan.updatePreference {
        case .pin: L("已固定目前版本")
        case .unpin: L("已恢復檢查更新")
        case .skip: L("已略過這一版")
        case nil: L("已儲存")
        }
    }
}

/// The result about `subject` while it shows, in place of `content`.
struct ResultSlot<Content: View>: View {
    @ObservedObject var feedback: AppModel.ChangeFeedback
    let subject: ResultSubject
    @ViewBuilder var content: Content

    var body: some View {
        let shown = feedback.result?.subject == subject ? feedback.result : nil
        Swaps(on: shown?.id) {
            if case .document = subject, let issue = feedback.failures[subject] {
                FailureLine(issue: issue)
            } else if let shown { ResultMark(result: shown) } else { content }
        }
        .onAppear { feedback.host(subject) }
        .onDisappear { feedback.unhost(subject) }
    }
}

/// Holds a wrapping line to the height it had while a result shows on it. The
/// result is wider than the badge it replaces: what no longer fits (「＋ 新增標籤」
/// first) steps aside until it leaves, so nothing below the line moves.
struct ResultLineHeight: ViewModifier {
    @ObservedObject var feedback: AppModel.ChangeFeedback
    let subject: ResultSubject
    @State private var usual: (subject: ResultSubject, height: CGFloat)?

    func body(content: Content) -> some View {
        let showing = feedback.result?.subject == subject
        let height = usual?.subject == subject ? usual?.height : nil
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { new in
                if feedback.result?.subject != subject { usual = (subject, new) }
            }
            .frame(height: showing ? height ?? 22 : nil, alignment: .top)
            // Hover tints reach a little past the line; a wrapped row starts 6pt below it.
            .clipShape(Rectangle().inset(by: showing ? -4 : -400))
    }
}

/// 「✓ 已更新　復原更新 ⌘Z」: the result's words in green with its undo, or a note in ink.
struct ResultMark: View {
    @EnvironmentObject private var model: AppModel
    let result: ShownResult
    /// On a page's 22pt subtitle the undo is a size up.
    var large = false

    var body: some View {
        HStack(spacing: 5) {
            if result.kind != .note {
                Image(systemName: result.kind == .incomplete ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .imageScale(.small)
            }
            Text(result.text).lineLimit(2)
            if result.kind != .note { ResultUndo(large: large).padding(.leading, large ? 6 : 3) }
        }
        .foregroundStyle(result.kind == .incomplete ? Theme.amber : result.kind == .note ? Theme.ink2 : Theme.green)
        .fontWeight(.semibold)
        .accessibilityElement(children: .contain)
    }
}

/// A page's two-tone title whose subtitle gives way to a result about the page.
struct PageTitle: View {
    @EnvironmentObject private var model: AppModel
    let strong: String
    let rest: String
    var hint: String?
    let page: ResultPage

    var body: some View {
        ResultTitleBody(feedback: model.feedback, strong: strong, rest: rest, hint: hint, page: page)
    }
}

private struct ResultTitleBody: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var feedback: AppModel.ChangeFeedback
    let strong: String
    let rest: String
    let hint: String?
    let page: ResultPage

    var body: some View {
        let shown = feedback.result?.subject == .page(page) ? feedback.result : nil
        VStack(alignment: .leading, spacing: 2) {
            TwoTone(strong: strong, rest: "", hint: hint)
            Swaps(on: shown?.id) {
                if let shown, !shown.remaining.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(shown.text, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.green)
                        FlowRow {
                            let ids = Set(shown.remaining.map(\.id)).sorted()
                            let names = ids.map { model.adapter($0)?.shortName ?? $0 }.joined(separator: L("、"))
                            Label(L("\(names) 仍保留"), systemImage: "lock.fill")
                                .foregroundStyle(Theme.amber).font(.system(size: 12))
                            RevealDeleteCopies(readers: shown.remaining)
                            ResultUndo(large: true)
                        }
                    }
                } else if let shown { ResultMark(result: shown, large: true) }
                else if !rest.isEmpty {
                    if page == .skills && !Theme.reduceMotion {
                        Text(TwoTone.bare(rest)).foregroundStyle(Theme.ink3)
                            .contentTransition(.numericText(countsDown: true))
                            .animation(.easeOut(duration: 0.18).delay(0.21), value: rest)
                    } else { SwapText(TwoTone.bare(rest)).foregroundStyle(Theme.ink3) }
                }
            }
            .font(.system(size: 22, weight: .semibold))
            .tracking(-0.012 * 22)
            .fixedSize(horizontal: false, vertical: true)
            ForEach(model.pageFailures(page)) { issue in
                FailureLine(issue: issue).padding(.top, 4)
            }
        }
        .onAppear { feedback.host(.page(page)) }
        .onDisappear { feedback.unhost(.page(page)) }
    }
}

/// The undo of the result on screen, when it can be undone: it names what it
/// brings back (「復原加入」) in ink at the regular weight, so it reads as a
/// command beside the green semibold result, with ⌘Z beside it as a keycap.
struct ResultUndo: View {
    @EnvironmentObject private var model: AppModel
    /// On a page's 22pt subtitle.
    var large = false
    /// In an update row's 19pt name line.
    var compact = false
    @State private var hovering = false

    var body: some View {
        let size: CGFloat = large ? 13 : compact ? 11.5 : 12.5
        if let label = model.toastUndoLabel {
            Button { model.undoToast() } label: {
                HStack(spacing: 6) {
                    Text(label)
                    Text(verbatim: "⌘Z")
                        .font(.system(size: size - 2, design: .monospaced))
                        .foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 4)
                        .frame(height: size + (large ? 5.5 : 4))
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Theme.ink3.opacity(0.45), lineWidth: 0.5))
                        .accessibilityHidden(true)
                }
                .font(.system(size: size))
                .fontWeight(.regular)
                .tracking(0)
                .lineLimit(1).fixedSize()
                .foregroundStyle(hovering ? Theme.ink : Theme.ink2)
                .padding(.horizontal, 6)
                .frame(height: compact ? 19 : 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverTint(radius: 7))
            .padding(.horizontal, -3)
            .onHover { hovering = $0 }
            .animation(Theme.hoverFade, value: hovering)
            .controlHint(model.toastUndo == nil || model.toastUndoReviews ? L("先顯示復原內容，確認後才執行") : L("復原這次變更"))
            .accessibilityHint(Text(verbatim: "⌘Z"))
        }
    }
}

/// The pending updates, with the row of one just applied kept where it was,
/// saying so, while its result shows.
struct PendingUpdateRows<Header: View, Row: View>: View {
    @ObservedObject var feedback: AppModel.ChangeFeedback
    let rows: [UpdateCandidate]
    @ViewBuilder let header: Header
    let row: (UpdateCandidate, ShownResult?, InlineFailure?) -> Row

    var body: some View {
        let result = feedback.result
        let shown = feedback.visibleUpdates(rows)
        return Group {
            if !shown.isEmpty {
                header
                ForEach(shown) { u in
                    row(u, result?.subject == .update(u.id) ? result : nil, feedback.failures[.update(u.id)])
                }
            }
        }
    }
}
