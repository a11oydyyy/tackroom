import SwiftUI
import TackroomKit

/// Two versions of a skill's files side by side, printed on the same paper
/// as the skill's own text above them, so the detail pane keeps one look.
/// The column titles head the receipt; each file follows under a dashed
/// rule with a dotted head row (its name and how much differs). A dashed
/// seam runs down the middle. Unchanged lines are in the third ink; lines
/// that differ are in full ink with a short mark in the margin, red on the
/// left and green on the right. Read only.
struct DiffReceipt: View {
    let changes: [FileChange]
    let left: String
    let right: String
    /// Said on the paper when no file's text differs.
    var empty: String? = nil
    var entries: (left: SkillCopy, right: SkillCopy)? = nil
    var readers: (left: [String], right: [String])? = nil
    var retention: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DiffColumns {
                heading(left, copy: entries?.left, agents: readers?.left)
            } right: {
                heading(right, copy: entries?.right, agents: readers?.right)
            }
            .font(Typeface.aux).foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 2)
            ReceiptRule(double: true)
            if changes.isEmpty, let empty {
                Text(empty).font(Typeface.aux).foregroundStyle(Theme.ink)
            }
            if let retention {
                Text(retention).font(Typeface.aux).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(changes.isEmpty ? .top : .bottom, changes.isEmpty ? 4 : 8)
            }
            ReviewPages(items: changes, limit: 4) { page in
                ForEach(Array(page.enumerated()), id: \.element.id) { i, change in
                    if i > 0 { ReceiptRule() }
                    DiffReceiptFile(change: change)
                }
            }
        }
        .padding(EdgeInsets(top: 26, leading: 24, bottom: 28, trailing: 24))
        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background {
            ReceiptShape().fill(Theme.paper)
                .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
                .shadow(color: .black.opacity(0.06), radius: 14, y: 6)
        }
    }

    @ViewBuilder private func heading(_ title: String, copy: SkillCopy?, agents: [String]?) -> some View {
        if let copy {
            let path = Paths.abbreviate(copy.entryPath)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: copy.entryPath)])
                    } label: {
                        Image(systemName: "folder").frame(width: 24, height: 22)
                    }
                    .buttonStyle(HoverTint(radius: 6, base: Theme.soft))
                    .controlHint(L("在 Finder 顯示"), wash: false)
                    .accessibilityLabel(L("在 Finder 顯示") + " " + path)
                }
                Text(path).foregroundStyle(Theme.ink).textSelection(.enabled)
                if copy.isSymlink, let target = copy.resolvedPath {
                    Text("→ " + Paths.abbreviate(target)).textSelection(.enabled)
                }
                if let agents, !agents.isEmpty {
                    Text(agents.joined(separator: L("、")))
                        .foregroundStyle(Theme.ink2).padding(.top, 2)
                        .accessibilityLabel(L("使用的 agent") + L("：") + agents.joined(separator: L("、")))
                }
            }
        } else {
            Text(title)
        }
    }
}

/// Duplicate entries can share a target or belong to a plugin. This view only
/// compares them. The existing global shortcut repair has its own confirmation.
struct DuplicateComparison: View {
    @EnvironmentObject private var model: AppModel
    let load: DuplicateLoad
    let item: SidebarItem
    let reasons: [String: String]
    @State private var left: String?
    @State private var right: String?
    var body: some View {
        let pair = load.pair(left: left, right: right)
        if load.entries.count > 2 {
            DiffColumns {
                chooser(L("左側副本"), entries: load.entries, selected: pair.left) { left = $0 }
            } right: {
                chooser(L("右側副本"), entries: load.alternatives(to: pair.left), selected: pair.right) { right = $0 }
            }
            .padding(.bottom, 10)
        }
        ReadOnlyComparison(left: pair.left.copy, right: pair.right.copy,
                           leftTitle: title(pair.left), rightTitle: title(pair.right),
                           readers: (model.readers(of: pair.left, in: item), model.readers(of: pair.right, in: item)),
                           retention: Self.retention(pair.left, pair.right, reasons: reasons))
    }

    static func retention(_ a: Placement, _ b: Placement, reasons: [String: String]) -> String? {
        if a.isHarnessOwned || b.isHarnessOwned { return L("外掛和內建入口為唯讀。") }
        if a.scope == .project || b.scope == .project { return L("專案入口由專案管理。") }
        if !a.copy.isSymlink && !b.copy.isSymlink { return L("兩側都是原件，沒有捷徑可移除。") }
        if a.copy.contentHash != b.copy.contentHash { return L("只可移除內容相同的捷徑。") }
        return reasons[a.copy.entryPath] ?? reasons[b.copy.entryPath]
    }

    private func chooser(_ label: String, entries: [Placement], selected: Placement, select: @escaping @MainActor @Sendable (String) -> Void) -> some View {
        Picker(label, selection: Binding(get: { selected.id }, set: select)) {
            ForEach(entries) { entry in
                Text(Paths.abbreviate(entry.copy.entryPath)).tag(entry.id)
            }
        }
        .labelsHidden().controlSize(.small).lineLimit(1).truncationMode(.middle)
        .disabled(entries.count < 2)
    }

    private func title(_ entry: Placement) -> String {
        if let plugin = entry.plugin { return plugin.name + " · " + L("外掛") + " · " + L("唯讀") }
        if entry.isHarnessOwned { return L("內建") + " · " + L("唯讀") }
        let scope = entry.projectID.map { model.project($0)?.name ?? L("專案") } ?? L("全域")
        let kind = entry.copy.isSymlink ? L("捷徑") : entry.copy.isFlatFile ? L("檔案") : L("資料夾")
        return scope + " · " + kind
    }
}

struct SharedComparison: View {
    let stored: SkillCopy
    let copies: [SkillCopy]
    @State private var selected: String?

    var body: some View {
        if let current = copies.first(where: { $0.entryPath == selected }) ?? copies.first {
            if copies.count > 1 {
                Picker(L("共用目錄"), selection: Binding(get: { current.entryPath }, set: { selected = $0 })) {
                    ForEach(copies, id: \.entryPath) { Text(Paths.abbreviate($0.entryPath)).tag($0.entryPath) }
                }.controlSize(.small)
            }
            ReadOnlyComparison(left: stored, right: current, leftTitle: "Tackroom", rightTitle: L("共用目錄"))
        }
    }
}

private struct ReadOnlyComparison: View {
    @EnvironmentObject private var model: AppModel
    let left: SkillCopy
    let right: SkillCopy
    let leftTitle: String
    let rightTitle: String
    var readers: (left: [String], right: [String])? = nil
    var retention: String? = nil
    private struct Input: Hashable, Sendable {
        let old: String
        let new: String
        let scan: Date?
    }
    @StateObject private var preview = ReviewLoader<Input, [FileChange]>()

    var body: some View {
        if let old = left.resolvedPath, let new = right.resolvedPath {
            let input = Input(old: old, new: new, scan: model.lastScan)
            VStack(alignment: .leading, spacing: 0) {
                if let changes = preview.value(for: input) {
                    DiffReceipt(changes: changes, left: leftTitle, right: rightTitle,
                                empty: old == new ? L("這兩個入口指向同一份副本。") : L("兩份檔案內容相同，載入路徑不同。"),
                                entries: (left, right), readers: readers, retention: retention)
                        .id(input)
                } else {
                    ProgressLine(title: L("正在比較檔案…")).padding(20)
                }
            }
            .task(id: input) {
                await preview.load(input) { query in
                    if query.old == query.new { return [] }
                    return Differ.compare(old: query.old, new: query.new)
                }
            }
        }
    }
}

/// Two halves of equal width with room for the seam between them.
private struct DiffColumns<Left: View, Right: View>: View {
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right
    static var gap: CGFloat { 24 }

    var body: some View {
        HStack(alignment: .top, spacing: Self.gap) {
            // Each half takes exactly its share; a long line wraps inside it and never widens the pane.
            left.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            right.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// One file on the receipt: its head row, then its lines in two columns.
private struct DiffReceiptFile: View {
    let change: FileChange
    @State private var expanded: Bool

    init(change: FileChange) {
        self.change = change
        _expanded = State(initialValue: !change.isInIgnoredPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Theme.ease) { expanded.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(change.path).foregroundStyle(Theme.ink)
                        .lineLimit(1).truncationMode(.middle)
                        .layoutPriority(1)
                    RuleLine()
                        .stroke(Theme.selStroke, style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [0.5, 3]))
                        .frame(minWidth: 10).frame(height: 1)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                    if change.isUnanalysed {
                        Text(L("未分析")).foregroundStyle(Theme.amber)
                    }
                    Text(DiffCard.summary(change)).foregroundStyle(change.severity == .high ? Theme.red : Theme.ink3)
                        .layoutPriority(1)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5)).foregroundStyle(Theme.ink3)
                }
                .font(Typeface.data()).monospacedDigit()
                .padding(.horizontal, 6).frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverTint(radius: 6))
            .padding(.horizontal, -6)

            if expanded {
                Group {
                    if let lines = change.lines {
                        rows(lines)
                    } else {
                        Text(L("二進位檔或檔案過大，無法顯示")).font(Typeface.aux).foregroundStyle(Theme.ink3)
                            .padding(.top, 8)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private func rows(_ lines: [LineDiff]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(DiffCard.rows(lines).enumerated()), id: \.offset) { _, row in
                if let row {
                    DiffColumns {
                        cell(row.0, left: true)
                    } right: {
                        cell(row.1, left: false)
                    }
                } else {
                    DiffColumns { gap } right: { gap }
                }
            }
        }
        .padding(.top, 8)
        // One seam for the whole file, so its dashes run unbroken past every row.
        .background {
            RuleLine(vertical: true)
                .stroke(Theme.selStroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: 1)
                .padding(.top, 8)
        }
        .font(Typeface.data())
        .textSelection(.enabled)
    }

    private var gap: some View {
        Text("⋯").foregroundStyle(Theme.ink3).frame(width: 24, alignment: .trailing).padding(.vertical, 1)
    }

    private func cell(_ line: LineDiff?, left: Bool) -> some View {
        let changed = line.map { $0.kind != .same } ?? false
        let tint = left ? Theme.red : Theme.green
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text((left ? line?.oldNumber : line?.newNumber).map(String.init) ?? "")
                .font(Typeface.data(10.5))
                .foregroundStyle(changed ? tint : Theme.ink3)
                .frame(width: 24, alignment: .trailing)
            Text(line?.text ?? "")
                .foregroundStyle(changed ? Theme.ink : Theme.ink3)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A short mark in the margin: the line differs on this side.
        .overlay(alignment: .leading) {
            if changed {
                Capsule().fill(tint).frame(width: 2).padding(.vertical, 4).offset(x: -8)
            }
        }
    }
}
