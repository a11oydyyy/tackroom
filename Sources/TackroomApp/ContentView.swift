import SwiftUI
import UniformTypeIdentifiers
import TackroomKit

/// Three columns as in the round-9 mockup: a floating sidebar, the list, and
/// the detail pane. Each column draws its own top, so dividers run to the top.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        WindowContent(columns: model.columns)
            .environmentObject(model.columns)
            .environmentObject(model.skillQuery)
    }
}

private struct WindowContent: View {
    @ObservedObject var columns: ColumnLayout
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
            // 保留側欄的捲動位置，連點開關時只需反轉動畫。
            SidebarView()
                .frame(width: columns.sidebarWidth)
                .overlay(alignment: .trailing) {
                    ColumnResizer(width: $columns.sidebarWidth,
                                  range: AppModel.sidebarRange.lowerBound...max(AppModel.sidebarRange.lowerBound,
                                         min(AppModel.sidebarRange.upperBound, columns.windowWidth - 8 - AppModel.listRange.lowerBound - AppModel.detailMin)),
                                  reset: 216, showsLine: false)
                        .offset(x: 4.5)
                }
                .padding([.leading, .vertical], 8)
                .zIndex(2)
                .frame(width: columns.sidebarShown ? columns.sidebarWidth + 8 : 0,
                       alignment: Theme.reduceMotion ? .leading : .trailing)
                .opacity(columns.sidebarShown ? 1 : 0)
                .allowsHitTesting(columns.sidebarShown)
                .accessibilityHidden(!columns.sidebarShown)
            // The sidebar answers the click before the page is built.
            NextFrame(fade: true) {
                switch model.selection ?? .overview {
                case .updates: UpdatesView()
                case .proposals: ProposalsView()
                case .activity: ActivityView()
                case .mcp: MCPView()
                case .docs: DocsView()
                default: SkillsPage(item: model.selection ?? .overview)
                }
            }
            // 舊頁立即讓出焦點與快捷鍵，新頁準備好後才淡入。
            .id(model.selection ?? .overview)
            .transition(.identity)
            // With the sidebar hidden, leave room for the traffic lights.
            .padding(.top, columns.sidebarShown ? 0 : 34)
        }
        .overlay(alignment: .topLeading) {
            // 讓同一個標題列按鈕留在原位，連點時可以直接反轉進行中的動畫。
            SidebarToggleButton(progress: columns.sidebarShown ? nil : model.progress, help: columns.sidebarShown ? L("收起側欄") : L("顯示側欄")) {
                withAnimation(Theme.spring) { columns.sidebarShown.toggle() }
            }
            .frame(width: columns.sidebarWidth, alignment: .trailing)
            .padding(.top, 15)
        }
        .background(Theme.win)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { columns.windowWidth = g.size.width }
                .whenChanged(of: g.size.width) { columns.windowWidth = g.size.width }
        })
        .ignoresSafeArea()
        .overlay { if dropTargeted { DropOverlay() } }
        .disabled(model.paletteShown && model.paletteAvailable)
        .accessibilityHidden(model.paletteShown && model.paletteAvailable)
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if model.paletteShown && model.paletteAvailable {
                    Color.black.opacity(0.12).ignoresSafeArea()
                        .onTapGesture { model.paletteShown = false }
                        .transition(.opacity)
                    CommandPalette()
                        .transition(Motion.float(from: .top, lift: -5))
                        .padding(.top, 72)
                        .zIndex(1)
                }
            }
            .animation(model.paletteShown ? Theme.selection : Theme.exit, value: model.paletteShown)
        }
        .whenChanged(of: model.paletteAvailable, initial: true) {
            if !model.paletteAvailable { model.paletteShown = false }
        }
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
            if model.selection != .activity { model.activitySearch = ""; model.activitySkill = nil }
        }
        .sheet(item: $model.packConflictReview) { review in
            PackConflictSheet(review: review).environmentObject(model).environment(\.operationProgress, model.progress)
        }
        .sheet(item: Binding(get: { model.tagPrompt }, set: { model.tagPrompt = $0 })) { prompt in
            TagPromptSheet(action: prompt.action).environmentObject(model).environment(\.operationProgress, model.progress)
        }
        // Space (or 快速查看) shows the SKILL.md in Quick Look.
        .quickLookPreview(Binding(get: { model.previewURL }, set: { if $0 == nil { model.previewedSkill = nil } }))
        // Confirmations rise from the bottom right, inside the window: no pop-up.
        .overlay(alignment: .bottomTrailing) {
            ConfirmationCards(feedback: model.feedback)
        }
        .sheet(item: Binding(get: { model.adaptation }, set: { model.adaptation = $0 })) { request in
            AdaptationSheet(request: request)
        }
        .sheet(isPresented: Binding(get: { model.showingInstall }, set: { model.showingInstall = $0 }), onDismiss: { model.bindingPack = nil }) {
            InstallSheet().environmentObject(model).environment(\.operationProgress, model.progress)
        }
        .sheet(isPresented: Binding(get: { model.showingCreate }, set: { model.showingCreate = $0 })) {
            CreateSkillSheet().environmentObject(model).environment(\.operationProgress, model.progress)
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
                Text(L("無法完成")).font(Typeface.heading)
                ScrollView {
                    let messages = (model.errorMessage ?? "").components(separatedBy: .newlines).filter { !$0.isEmpty }
                    ReviewPages(items: messages, limit: 6) { page in
                        ForEach(Array(page.enumerated()), id: \.offset) { _, line in
                            Text(line).font(Typeface.body).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    PillButton(title: L("確定"), primary: true) { model.errorMessage = nil }.keyboardShortcut(.defaultAction)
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

struct TagPromptSheet: View {
    @EnvironmentObject private var model: AppModel
    let action: TagPrompt.Action

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch action {
            case .create(let names):
                Text(L("新增標籤")).font(Typeface.heading)
                nameField(L("標籤名稱"))
                if names.count == 1 { Text(L("新增後會套用到此 skill。")) }
                else if !names.isEmpty { Text(L("新增後會套用到選取的 \(names.count) 個 skill。")) }
            case .rename:
                Text(L("重新命名標籤")).font(Typeface.heading)
                nameField(L("新名稱"))
            case .delete(let name):
                Text(L("刪除標籤「\(name)」？")).font(Typeface.heading)
                let n = model.tagBook.count(of: name)
                Text(n == 0 ? L("僅刪除標籤，skill 本身不受影響。") : L("將從 \(n) 個 skill 移除此標籤，skill 本身不受影響。"))
            }
            if let error = model.tagPrompt?.error {
                Text(error).foregroundStyle(Theme.red)
            }
            HStack {
                Spacer()
                PillButton(title: L("取消")) { model.tagPrompt = nil }
                    .keyboardShortcut(.cancelAction)
                switch action {
                case .create:
                    PillButton(title: L("新增"), primary: true) { model.saveTagPrompt() }.keyboardShortcut(.defaultAction)
                case .rename:
                    PillButton(title: L("改名"), primary: true) { model.saveTagPrompt() }.keyboardShortcut(.defaultAction)
                case .delete:
                    PillButton(title: L("刪除"), primary: true, destructive: true) { model.saveTagPrompt() }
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

private struct ConfirmationCards: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var feedback: AppModel.ChangeFeedback

    var body: some View {
        // A confirmed card stays while its change is written (`AppModel.parting`).
        let parting = feedback.parting
        let shownPlan = model.proposal ?? parting?.plan
        let shownBatch = model.updateBatch ?? parting?.batch
        ZStack(alignment: .bottomTrailing) {
            if let plan = shownPlan {
                Group {
                    if plan.mcpFiles != nil { MCPPreviewSheet(plan: plan) }
                    else if let review = feedback.deleteReview, review.confirmation == plan { DeleteSheet(review: review) }
                    else { PlanSheet(plan: plan) }
                }
                .modifier(PartingCard(id: model.proposal == nil ? parting?.id : nil, deleting: feedback.deleteReview?.confirmation == plan))
                .id(IdentifiedPlan(plan: plan).id)
                .transition(parting == nil ? Motion.float(from: .bottomTrailing, lift: 6) : .identity)
            } else if let review = shownBatch {
                UpdateBatchSheet(review: review)
                    .modifier(PartingCard(id: model.updateBatch == nil ? parting?.id : nil))
                    .id(review.id)
                    .transition(parting == nil ? Motion.float(from: .bottomTrailing, lift: 6) : .identity)
            }
        }
        .padding(20)
        .animation(shownPlan == nil ? Theme.exit : Theme.ease, value: shownPlan.map { IdentifiedPlan(plan: $0).id })
        .animation(shownBatch == nil ? Theme.exit : Theme.ease, value: shownBatch?.id)
    }
}

/// A card whose change is being written: it takes no more clicks, its confirm
/// button turns and checks, and the card leaves when the button settles, at
/// once if the write failed or ended before anything showed.
private struct PartingCard: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let id: UUID?
    var deleting = false
    @State private var deleteStart: ContinuousClock.Instant?
    @State private var checked = false
    @State private var showed: UUID?
    @State private var fading: UUID?

    // 讓勾號跟著卡片一起消失。淡出完成後才釋出同一張卡片的提示與復原動作。
    private func leave(_ id: UUID) {
        guard model.parting?.id == id, fading != id else { return }
        if #available(macOS 14, *) {
            withAnimation(Theme.exit, completionCriteria: .removed) {
                fading = id
            } completion: {
                model.endParting(id)
            }
        } else {
            withAnimation(Theme.exit) { fading = id }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(170))
                model.endParting(id)
            }
        }
    }

    private var settling: (@MainActor (WorkPhase) -> Void)? {
        guard let id else { return nil }
        return { phase in
            if case .working = phase { showed = id }
            else if phase == .idle, showed == id { leave(id) }
        }
    }

    private struct Key: Equatable {
        let id: UUID?
        let writing: Bool
    }

    // One structure whether parting or not, so the button keeps its state at confirm.
    func body(content: Content) -> some View {
        content
            .disabled(id != nil)
            .environment(\.workSettling, deleting ? nil : settling)
            .environment(\.deletePhase, deleting && id != nil ? (checked ? .done : .working(nil)) : nil)
            .opacity(id != nil && fading == id ? 0 : 1)
            .onAppear { model.cardsOnScreen += 1 }
            .onDisappear {
                model.cardsOnScreen -= 1
                if model.cardsOnScreen == 0, let id { model.endParting(id) }
            }
            .task(id: Key(id: id, writing: model.isWriting)) {
                guard let id else { return }
                // 即使磁碟寫入在兩幀之間完成，仍由這張卡片依序播放，不延長寫入鎖。
                if deleting {
                    let start = deleteStart ?? .now
                    deleteStart = start
                    guard !model.isWriting else { return }
                    if model.completedDeletion == id {
                        do {
                            try await Task.sleep(until: start + .milliseconds(300), clock: .continuous)
                            guard model.parting?.id == id else { return }
                            checked = true
                            try await Task.sleep(for: .milliseconds(300))
                        } catch { return }
                    }
                    leave(id)
                    return
                }
                guard !model.isWriting else { return }
                if showed == id {
                    // 按鈕被移除而沒有回報結束時，卡片仍會退場。
                    do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                leave(id)
            }
    }
}
