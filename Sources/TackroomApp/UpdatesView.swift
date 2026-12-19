import SwiftUI
import TackroomKit

/// Left column used by Updates, Agent 提案 and Activity: two-tone heading,
/// then the page's own rows.
struct ListColumn<Content: View, Footer: View>: View {
    let strong: String
    let rest: String
    var hint: String? = nil
    /// The page whose results take the subtitle's place (`PageTitle`).
    var page: ResultPage? = nil
    /// Shown under the title (a search field, say).
    var accessory: AnyView? = nil
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                if let page {
                    PageTitle(strong: strong, rest: rest, hint: hint, page: page)
                } else {
                    TwoTone(strong: strong, rest: rest, hint: hint)
                }
                if let accessory { accessory }
            }
                .padding(EdgeInsets(top: 24, leading: 22, bottom: 12, trailing: 22))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .dragsWindow()
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 4) { content }
                    .padding(.horizontal, 10)
            }
            footer
        }
        .listColumnFrame()
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.win)
    }
}

struct GroupHeader: View {
    let title: String
    let n: Int
    var trailing: AnyView? = nil

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            Text(title).fontWeight(.semibold)
            Text("\(n)").monospacedDigit()
            Spacer()
            if let trailing { trailing }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.ink3)
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 8, trailing: 12))
        .frame(height: 34, alignment: .bottom)
    }
}

/// A 72 pt selectable row with a tinted tile, like the skill rows.
struct TileRow<Lines: View>: View {
    let icon: String
    let color: Color
    let isSelected: Bool
    let namespace: Namespace.ID
    @ViewBuilder var lines: Lines
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            PathIcon(d: icon, box: 16, size: 18, lineWidth: 1.5)
                .foregroundStyle(color)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.opacity(0.12)))
            VStack(alignment: .leading, spacing: 0) { lines }
            Spacer(minLength: 0)
        }
        .standsStill()
        .padding(.horizontal, 12)
        .frame(height: 72)
        .background {
            RowSurface(selected: isSelected, hovering: hovering, namespace: namespace)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Floating pill of buttons at the bottom of a detail pane.
struct ActionDock<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .padding(5)
            .background(Capsule().fill(Theme.card).shadow(color: .black.opacity(0.10), radius: 14, y: 8)
                .overlay(Capsule().strokeBorder(Theme.hair, lineWidth: 0.5)))
            .contentShape(Capsule())
            // A plain arrow over the dock, even when text being edited sits underneath.
            .arrowPointer()
            .padding(.bottom, 18)
    }
}

struct PillButton: View {
    let title: String
    var primary = false
    /// Red: a red fill when primary (the button that confirms a deletion), else red text.
    var destructive = false
    /// Work this button starts: its title gives way to the working glyph while it runs.
    var work: WorkSource?
    let action: () -> Void
    @Environment(\.operationProgress) private var progress

    /// Without work of its own, a preview it starts is shown on it.
    private var previewPlace: String { WorkPlace.preview("pill:" + title) }

    var body: some View {
        let shown = work ?? progress.map { WorkSource.place($0, previewPlace) }
        Button {
            if work == nil, let progress { progress.pressing(previewPlace, action) } else { action() }
        } label: {
            Group {
                if let shown {
                    WorkLabel(shown) { SwapText(title) }
                        .environment(\.confirmationLabel, primary ? ConfirmationLabel(title: title, destructive: destructive) : nil)
                } else {
                    SwapText(title)
                }
            }
            .lineLimit(1).fixedSize()
            .font(.system(size: 12.5, weight: primary ? .semibold : .regular))
            .foregroundStyle(primary ? (destructive ? Color.white : Theme.onSolid) : (destructive ? Theme.red : Theme.ink))
            .padding(.horizontal, primary ? 18 : 14).frame(height: 32)
        }
        .buttonStyle(CapsuleButtonStyle(primary: primary, destructive: destructive))
        .marksWork(shown)
    }
}

// MARK: - Updates

struct UpdatesView: View {
    @EnvironmentObject private var model: AppModel
    @Namespace private var ns

    private var listSummary: String {
        if !model.packChecks.isEmpty { return L("技能包有變更") }
        if !model.updateRows.isEmpty { return L("\(model.updateRows.count) 個新版本待審。") }
        return ""
    }

    private var batchButton: some View {
        Button(L("全部更新…")) {
            model.proposeUpdateBatch()
        }
        .buttonStyle(HoverTint(radius: 12, base: Theme.soft, hPad: 9, height: 24))
        .foregroundStyle(Theme.ink)
        .controlHint(L("一次審閱並套用可批次更新的項目。"), wash: false)
        .disabled(model.updateBatch != nil)
        .waitsWhile(model.isWriting || model.proposal != nil) { model.waitReason }
    }

    @State private var showingFailures = false

    private func updateRow(_ u: UpdateCandidate, current: UpdateCandidate?, result: ShownResult?, failure: InlineFailure?) -> some View {
        let sev = model.severity(of: u)
        let tint = failure != nil || sev == .high ? Theme.red : model.tagStyle(for: u.name).color
        return TileRow(icon: result == nil ? "M8 2a6 6 0 1 0 .01 0M8 5v6M5.5 8.5 8 11l2.5-2.5" : "M3.5 8.5 6.5 11.5 12.5 4.5",
                color: result == nil ? tint : Theme.green,
                isSelected: u.id == current?.id, namespace: ns) {
            HStack {
                Text(u.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                Spacer()
                Swaps(on: result?.id) {
                    if result != nil {
                        ResultUndo().font(.system(size: 11.5, weight: .semibold))
                    } else {
                        Text(When.text(commitDate(u))).font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    }
                }
            }
            .frame(height: 19)
            if let failure {
                FailureLine(issue: failure, inRow: true).id(failure.id).frame(height: 16)
            } else {
                versionLine(u, result: result)
            }
            if let project = u.project {
                Text(L("專案 \(project.name)")).font(.system(size: 11)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            Text(result != nil ? L("剛剛") : model.riskSummary(of: u))
                .font(.system(size: 11, weight: result == nil && sev >= .medium ? .semibold : .regular))
                .foregroundStyle(result != nil ? Theme.ink3 : sev == .high ? Theme.red : sev == .medium ? Theme.amber : Theme.ink3)
                .frame(height: 16).padding(.top, 2)
        }
        .onTapGesture { if model.updateRows.contains(where: { $0.id == u.id }) { withAnimation(Theme.selection) { model.selectUpdate(u) } } }
    }

    private func versionLine(_ u: UpdateCandidate, result: ShownResult?) -> some View {
            HStack(spacing: 0) {
                if let result {
                    Text(result.text + " · ").foregroundStyle(Theme.green).fontWeight(.semibold)
                } else {
                    Text(sourceLabel(u)).truncationMode(.middle)
                    Text(" · ")
                }
                Text(L("\(u.fromCommit.map(Words.shortCommit) ?? L("本機版")) → \(Words.shortCommit(u.toCommit))"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(result == nil ? Theme.ink2 : Theme.green)
                    .layoutPriority(1)
                if result == nil, u.hasLocalEdits || u.local == .unknown {
                    Text(u.hasLocalEdits ? L(" · 本機已修改") : L(" · 無法比對"))
                        .foregroundStyle(Theme.amber).layoutPriority(2)
                }
            }
            .font(.system(size: 11)).foregroundStyle(Theme.ink2).lineLimit(1)
            .frame(height: 16)
            .hint(sourceLabel(u) + " · " + L("\(u.fromCommit ?? L("本機版")) → \(u.toCommit)"))
    }

    var body: some View {
        let current = model.currentUpdate
        let rows = model.updateRows
        HStack(spacing: 0) {
            ListColumn(strong: L("更新"), rest: listSummary, page: .updates) {
                ForEach(model.packChecks) { check in
                    Button { model.previewSync(check) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label { Text(check.pack.title) } icon: {
                                WorkLabel(.place(model.progress, WorkPlace.pack(check.id))) { Image(systemName: "shippingbox") }
                            }.font(Typeface.heading)
                                .lineLimit(2).truncationMode(.middle)
                            Text(L("新增 \(check.added.count) · 更新 \(check.updates.count) · 下架 \(check.removed.count)"))
                                .font(.caption).foregroundStyle(Theme.ink2)
                            if !check.returned.isEmpty || check.hasExpired {
                                Text(L("恢復 \(check.returned.count) · 待清理 \(check.expiredCount)"))
                                    .font(.caption).foregroundStyle(Theme.ink2)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.soft))
                    }.buttonStyle(.plain)
                    if let message = model.packIssues[check.id] {
                        HStack {
                            Label(message, systemImage: "exclamationmark.circle.fill")
                                .foregroundStyle(Theme.red).textSelection(.enabled)
                            Spacer(minLength: 0)
                            Button(L("重試")) { model.previewSync(check) }
                                .disabled(!model.canReviewPack)
                            Button { model.packIssues[check.id] = nil } label: { Image(systemName: "xmark") }
                                .accessibilityLabel(L("關閉提示"))
                        }
                        .font(.caption).buttonStyle(.plain).padding(.horizontal, 12)
                    }
                }
                PendingUpdateRows(feedback: model.feedback, rows: rows) {
                    GroupHeader(title: L("待審"), n: rows.count, trailing: rows.count >= 2 ? AnyView(batchButton) : nil)
                } row: { u, result, failure in
                    updateRow(u, current: current, result: result, failure: failure)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.lastCheckProblem.map { L("無法檢查：") + $0 }
                         ?? model.lastUpdateCheck.map { L("上次檢查：") + When.text($0) + " " + $0.formatted(date: .omitted, time: .shortened) } ?? L("尚未檢查"))
                        .font(.system(size: 11.5)).foregroundStyle(model.lastCheckProblem == nil ? Theme.ink3 : Theme.amber)
                        .hint(L("啟動時檢查一次，之後每 6 小時檢查一次。僅比對上游作者發布的內容，本機修改不會視為新版本。"))
                    let checking = WorkSource.place(model.progress, WorkPlace.updateCheck)
                    Button { model.checkUpdates() } label: { WorkLabel(checking) { Text(L("立即檢查")) } }
                        .buttonStyle(HoverTint(radius: 14, base: Theme.soft, hPad: 12, height: 28))
                        .font(.system(size: 12, weight: .semibold))
                        .disabled(model.isCheckingUpdates)
                        .marksWork(checking)
                    if !model.updateFailures.isEmpty {
                        Button(L("\(model.updateFailures.count) 個無法檢查")) { showingFailures = true }
                            .buttonStyle(.link).font(.system(size: 12)).foregroundStyle(Theme.amber)
                            .popover(isPresented: $showingFailures) {
                                let lines = model.updateFailures.map { failure in
                                    failure.key.name == nil ? failure.value : L("\(failure.key.label)：\(failure.value)")
                                }.sorted()
                                ScrollView {
                                    ReviewPages(items: lines, limit: 6) { page in
                                        ForEach(Array(page.enumerated()), id: \.offset) { _, line in
                                            Text(line).font(Typeface.aux).textSelection(.enabled)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }.padding(14)
                                }.frame(width: 360).frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true)
                            }
                    }
                }
                .padding(EdgeInsets(top: 16, leading: 22, bottom: 22, trailing: 22))
            }

            DetailPane {
                if let current {
                    UpdateReview(update: current).id(current.id)
                } else if let request = model.updateRequest {
                    if case .blocked(let reason) = request.state {
                        EmptyDetail(title: L("無法開啟請求中的更新"), hint: reason)
                    } else {
                        EmptyDetail(title: L("檢查中…"))
                    }
                } else if model.updateSelectionPinned, model.updateSelection != nil {
                    EmptyDetail(title: L("這個更新已不在待審清單"))
                } else if model.isCheckingUpdates && model.packChecks.isEmpty {
                    // The check button already shows the work; an empty list has no conclusion yet.
                    Color.clear.dragsWindow()
                } else if let check = model.packChecks.first {
                    EmptyDetail(title: check.pack.title, hint: L("技能包有變更"),
                                action: (L("檢視變更"), { model.previewSync(check) }))
                } else if !model.updateFailures.isEmpty {
                    EmptyDetail(title: L("更新檢查未完成"), hint: L("確認來源可存取後，再檢查一次。"),
                                action: (L("重新檢查"), { model.checkUpdates() }))
                } else {
                    EmptyDetail(title: L("沒有待審的更新"),
                                action: (L("開啟紀錄"), { model.selection = .activity }))
                }
            }
        }
        .task(id: rows.count >= 2) {
            if Paths.isIsolatedStandInHome(model.home), UserDefaults.standard.bool(forKey: "showUpdateBatch"),
               !model.openedUpdateBatchForScreenCheck, model.proposeUpdateBatch() {
                model.openedUpdateBatchForScreenCheck = true
            }
        }
    }

    private func sourceLabel(_ u: UpdateCandidate) -> String {
        guard let e = model.updateEntry(u) else { return "" }
        return UpdateSource(e).label
    }

    private func commitDate(_ u: UpdateCandidate) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: u.newPath + "/SKILL.md"))?[.modificationDate] as? Date
    }
}
