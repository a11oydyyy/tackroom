import SwiftUI
import UniformTypeIdentifiers
import TackroomKit

/// Three columns as in the round-9 mockup: a floating sidebar, the list, and
/// the detail pane. Each column draws its own top, so dividers run to the top.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var dropTargeted = false
    private var longError: Bool {
        guard let message = model.errorMessage else { return false }
        return message.count > 650 || message.split(whereSeparator: \.isNewline).count > 6
    }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.tackroomSettings) private var openSettings

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebarShown {
                SidebarView()
                    .frame(width: model.sidebarWidth)
                    .overlay(alignment: .trailing) {
                        ColumnResizer(width: $model.sidebarWidth,
                                      range: AppModel.sidebarRange.lowerBound...max(AppModel.sidebarRange.lowerBound,
                                             min(AppModel.sidebarRange.upperBound, model.windowWidth - 8 - AppModel.listRange.lowerBound - AppModel.detailMin)),
                                      reset: 216, showsLine: false)
                            .offset(x: 4.5)
                    }
                    .padding([.leading, .vertical], 8)
                    .zIndex(2)
                    .transition(Theme.reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
            // The sidebar answers the click before the page is built.
            NextFrame {
                switch model.selection ?? .overview {
                case .updates: UpdatesView()
                case .proposals: ProposalsView()
                case .activity: ActivityView()
                case .mcp: MCPView()
                case .docs: DocsView()
                default: SkillsPage(item: model.selection ?? .overview)
                }
            }
            // Pages cross-fade instead of snapping.
            .id(model.selection ?? .overview)
            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2)),
                                    removal: .opacity.animation(.easeOut(duration: 0.1))))
            // With the sidebar hidden, leave room for the traffic lights.
            .padding(.top, model.sidebarShown ? 0 : 34)
        }
        .overlay(alignment: .topLeading) {
            if !model.sidebarShown {
                SidebarToggleButton(help: L("顯示側欄")) { withAnimation(Theme.spring) { model.sidebarShown = true } }
                    .padding(.leading, 96).padding(.top, 15)
            }
        }
        .background(Theme.win)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { model.windowWidth = g.size.width }
                .whenChanged(of: g.size.width) { model.windowWidth = g.size.width }
        })
        .ignoresSafeArea()
        .overlay { if dropTargeted { DropOverlay() } }
        // On skill pages the toast centres under the detail pane, clear of the list's filter capsule.
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                if !model.showingInstall && !model.showingCreate && model.adaptation == nil { OperationIndicator() }
                ToastView()
            }.padding(.leading, toastInset)
        }
        // ⌘K, over everything; a click outside closes it.
        .overlay(alignment: .top) {
            if model.paletteShown {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.12).ignoresSafeArea()
                        .onTapGesture { model.paletteShown = false }
                        .transition(.opacity)
                    CommandPalette().padding(.top, 90)
                        .transition(Motion.float(from: .top, lift: -6))
                }
            }
        }
        .animation(model.paletteShown ? Theme.ease : Theme.exit, value: model.paletteShown)
        .onDrop(of: [.fileURL, .url], isTargeted: $dropTargeted.animation(Theme.ease)) { providers in
            guard let provider = providers.first,
                  !provider.hasItemConformingToTypeIdentifier(SkillRowDrag.type) else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    model.installSource = url
                    model.showingInstall = true
                }
            }
            return true
        }
        .onAppear {
            model.openMain = { [openWindow] in openWindow(id: "main") }
            model.openSettings = { [openSettings] in openSettings() }
            // Screen check of Settings (stand-in home only).
            if Paths.standInHome() != nil,
               UserDefaults.standard.string(forKey: "snapshotWindow") == "settings" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { openSettings() }
            }
        }
        .whenChanged(of: model.selection) {
            model.pickOnly(model.revealName); model.listFilter = .all
            if model.selection != .activity { model.activitySearch = ""; model.activitySkill = nil }
            if let name = model.pendingOpen { model.pendingOpen = nil; model.showSkill(name) }
        }
        .sheet(item: Binding(get: { model.tagPrompt }, set: { model.tagPrompt = $0 })) { prompt in
            TagPromptSheet(action: prompt.action).environmentObject(model)
        }
        // Space (or 快速查看) shows the SKILL.md in Quick Look.
        .quickLookPreview(Binding(get: { model.previewURL }, set: { if $0 == nil { model.previewedSkill = nil } }))
        // Confirmations rise from the bottom right, inside the window: no pop-up.
        .overlay(alignment: .bottomTrailing) {
            Group {
                if let plan = model.proposal {
                    Group {
                        if plan.mcpFiles != nil { MCPPreviewSheet(plan: plan) }
                        else if let review = model.deleteReview, review.confirmation == plan { DeleteSheet(review: review) }
                        else { PlanSheet(plan: plan) }
                    }
                    .id(IdentifiedPlan(plan: plan).id)
                } else if let review = model.updateBatch {
                    UpdateBatchSheet(review: review).id(review.id)
                }
            }
            .padding(20)
            .transition(Motion.float(from: .bottomTrailing))
        }
        .animation(Theme.spring, value: model.proposal.map { IdentifiedPlan(plan: $0).id })
        .animation(Theme.spring, value: model.updateBatch?.id)
        .sheet(item: Binding(get: { model.adaptation }, set: { model.adaptation = $0 })) { request in
            AdaptationSheet(request: request)
        }
        .sheet(isPresented: Binding(get: { model.showingInstall }, set: { model.showingInstall = $0 }), onDismiss: { model.bindingPack = nil }) {
            InstallSheet().environmentObject(model)
        }
        .sheet(isPresented: Binding(get: { model.showingCreate }, set: { model.showingCreate = $0 })) {
            CreateSkillSheet().environmentObject(model).overlay(alignment: .top) { OperationIndicator() }
        }
        .alert("上次的操作未完成", isPresented: Binding(get: { model.recoveryToShow != nil }, set: { _ in })) {
            if model.recoveryToShow?.blocker != nil {
                Button("封存操作紀錄") { model.discardInterrupted(archiveOnly: true) }
                Button("稍後處理", role: .cancel) { model.deferRecovery() }
            } else {
                Button("繼續執行") { model.resumeInterrupted() }
                Button("放棄", role: .destructive) { model.discardInterrupted() }
            }
        } message: {
            if let plan = model.recoveryToShow {
                Text(verbatim: plan.blocker.map { plan.title + "\n" + $0 } ?? plan.title)
            }
        }
        .sheet(isPresented: Binding(get: { longError }, set: { if !$0 { model.errorMessage = nil } })) {
            VStack(alignment: .leading, spacing: 16) {
                Text(L("無法完成")).font(.headline)
                ScrollView {
                    let messages = (model.errorMessage ?? "").components(separatedBy: .newlines).filter { !$0.isEmpty }
                    ReviewPages(items: messages, limit: 6) { page in
                        ForEach(Array(page.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.callout).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(L("確定")) { model.errorMessage = nil }.keyboardShortcut(.defaultAction)
                }
            }.padding(22).frame(width: 510)
        }
        .alert("無法完成", isPresented: Binding(get: { model.errorMessage != nil && !longError }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("確定") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

extension ContentView {
    private var toastInset: CGFloat {
        switch model.selection ?? .overview {
        case .updates, .proposals, .activity, .mcp, .docs: return 0
        default: return (model.sidebarShown ? model.sidebarWidth + 8 : 0) + model.listColumnWidth
        }
    }
}

/// Lets a plan drive `.sheet(item:)`.
struct IdentifiedPlan: Identifiable {
    let plan: Plan
    var id: String { plan.title + String(plan.steps.count) }
}

/// Shown while something is dragged over the window: a dashed brand frame.
struct DropOverlay: View {
    var body: some View {
        ZStack {
            Theme.win.opacity(0.86)
            VStack(spacing: 6) {
                PathIcon(d: "M8 2v8M5 7l3 3 3-3M2.5 11v2.5h11V11", box: 16, size: 26, lineWidth: 1.4)
                Text("放開以安裝").font(.system(size: 15, weight: .semibold))
                Text("安裝前會先顯示內容與風險").font(.system(size: 12)).foregroundStyle(Theme.ink2)
            }
            .foregroundStyle(Theme.brand)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.brand, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])).padding(8))
        .transition(.opacity)
        .allowsHitTesting(false)
    }
}

/// "已套用 X · 可以在 Activity 恢復": slides up, stays 2.5 s.
struct ToastView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 10) {
                Text(toast)
                if model.toastUndo != nil {
                    Button { model.undoToast() } label: {
                        Text(model.toastUndoReviews ? "復原…" : "復原").foregroundStyle(Color(hex: "#F0B38F")).fontWeight(.semibold)
                    }
                    .buttonStyle(.plain)
                } else if model.toastEntry != nil {
                    Button { model.undoToast() } label: {
                        Text("復原…").foregroundStyle(Color(hex: "#F0B38F")).fontWeight(.semibold)
                    }
                    .buttonStyle(.plain)
                    .controlHint(L("先顯示恢復內容，確認後才執行"))
                } else if !model.toastPlain {
                    Text("可在「紀錄」中恢復").foregroundStyle(Color(hex: "#F0B38F")).fontWeight(.semibold)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Color(hex: "#F4F3EF"))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().fill(Color(hex: "#1C1B19")).shadow(color: .black.opacity(0.2), radius: 11, y: 8))
            .padding(.bottom, 22)
            .transition(Motion.float(from: .bottom, lift: 8))
            .id(toast)
        }
    }
}

struct TagPromptSheet: View {
    @EnvironmentObject private var model: AppModel
    let action: TagPrompt.Action

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch action {
            case .create(let names):
                Text(L("新增標籤")).font(.headline)
                nameField(L("標籤名稱"))
                if names.count == 1 { Text(L("新增後會套用到此 skill。")) }
                else if !names.isEmpty { Text(L("新增後會套用到選取的 \(names.count) 個 skill。")) }
            case .rename:
                Text(L("重新命名標籤")).font(.headline)
                nameField(L("新名稱"))
            case .delete(let name):
                Text(L("刪除標籤「\(name)」？")).font(.headline)
                let n = model.tagBook.count(of: name)
                Text(n == 0 ? L("僅刪除標籤，skill 本身不受影響。") : L("將從 \(n) 個 skill 移除此標籤，skill 本身不受影響。"))
            }
            if let error = model.tagPrompt?.error {
                Text(error).foregroundStyle(Theme.red)
            }
            HStack {
                Spacer()
                Button(L("取消"), role: .cancel) { model.tagPrompt = nil }
                    .keyboardShortcut(.cancelAction)
                switch action {
                case .create:
                    Button(L("新增")) { model.saveTagPrompt() }.keyboardShortcut(.defaultAction)
                case .rename:
                    Button(L("改名")) { model.saveTagPrompt() }.keyboardShortcut(.defaultAction)
                case .delete:
                    Button(L("刪除"), role: .destructive) { model.saveTagPrompt() }
                }
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func nameField(_ title: String) -> some View {
        TextField(title, text: Binding(get: { model.tagPrompt?.text ?? "" }, set: {
            model.tagPrompt?.text = $0
            model.tagPrompt?.error = nil
        }))
    }
}
