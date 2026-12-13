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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DiffColumns {
                Text(left)
            } right: {
                Text(right)
            }
            .font(Typeface.aux).foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 2)
            ReceiptRule(double: true)
            ReviewPages(items: changes, limit: 4) { page in
                ForEach(Array(page.enumerated()), id: \.element.id) { i, change in
                    if i > 0 { ReceiptRule() }
                    DiffReceiptFile(change: change)
                }
            }
            if changes.isEmpty, let empty {
                Text(empty).font(Typeface.aux).foregroundStyle(Theme.ink2)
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
