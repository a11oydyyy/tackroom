import Foundation
import SwiftUI
import TackroomKit

/// 拖曳分隔線、縮放視窗與收合側欄只需更新欄位佈局。
@MainActor final class ColumnLayout: ObservableObject {
    @Changing var sidebarShown = true
    @Changing var windowWidth: CGFloat = 1180
    @Changing var sidebarWidth: CGFloat {
        didSet { defaults?.set(Double(sidebarWidth), forKey: "sidebarWidth") }
    }
    @Changing var listWidth: CGFloat {
        didSet { defaults?.set(Double(listWidth), forKey: "listWidth") }
    }
    private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        sidebarWidth = AppModel.storedWidth("sidebarWidth", 216, AppModel.sidebarRange, defaults: defaults)
        listWidth = AppModel.storedWidth("listWidth", 392, AppModel.listRange, defaults: defaults)
    }

    /// The list column as drawn: the chosen width, narrowed when the window is small.
    var listColumnWidth: CGFloat {
        let sidebar = sidebarShown ? sidebarWidth + 8 : 0
        let room = windowWidth - sidebar - AppModel.detailMin
        return max(AppModel.listRange.lowerBound, min(listWidth, room))
    }

}

extension AppModel {
    static func storedWidth(_ key: String, _ fallback: CGFloat, _ range: ClosedRange<CGFloat>, defaults: UserDefaults?) -> CGFloat {
        guard let v = defaults?.object(forKey: key) as? Double else { return fallback }
        return min(max(CGFloat(v), range.lowerBound), range.upperBound)
    }

    func toggleSidebarSection(_ section: SidebarSection, all: Bool) {
        let collapse = !sidebarCollapsed.contains(section)
        let sections = Set(all ? SidebarSection.allCases : [section])
        withAnimation(Theme.reduceMotion ? nil : Theme.settle) {
            sidebarCollapsed = collapse ? sidebarCollapsed.union(sections) : sidebarCollapsed.subtracting(sections)
        }
        defaults?.set(sidebarCollapsed.map(\.rawValue).sorted(), forKey: "sidebarCollapsed")
    }

    // MARK: Menu bar icon (off unless turned on in Settings)


    var menuBarOn: Bool {
        get { UserDefaults.standard.bool(forKey: "menuBarIcon") || Self.menuBarTestFlags }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: "menuBarIcon")
            applyMenuBarSetting()
        }
    }

    static var menuBarTestFlags: Bool {
        Paths.standInHome() != nil
            && (UserDefaults.standard.bool(forKey: "showMenuPanel") || UserDefaults.standard.string(forKey: "testReopen") != nil)
    }

    func applyMenuBarSetting() {
        if menuBarOn, statusController == nil { statusController = StatusController(model: self) }
        if !menuBarOn, let s = statusController { s.remove(); statusController = nil }
    }


    /// Brings the main window forward, opening a new one if the last was closed.
    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMain?()
        }
    }

    var mcpGroups: [MCPGroup] { MCPInventory.groups(mcpServers.filter { agentVisibility[$0.harnessID] != false }) }

    /// `plain`: a note only, with nothing to restore. `subject`: what the
    /// result is about, so it shows there (`ResultSubject`); `words`: what it
    /// says there, where the thing itself is named already. `note`: no change
    /// was made, so no checkmark.
    func showToast(_ text: String, plain: Bool = false, undo: (() -> Void)? = nil, undoReviews: Bool = false,
                   matching operation: JournalOp? = nil, on subject: ResultSubject? = nil, saying words: String? = nil,
                   kind: ShownResult.Kind = .success, retained: AppliedUpdate? = nil, undoName: String? = nil) {
        // The confirmed card says it first; its toast comes once the card has gone.
        if parting != nil {
            let origin = selection
            feedback.handoff = retained
            toastAfterParting = { [weak self] in
                self?.showToast(text, plain: plain, undo: undo, undoReviews: undoReviews, matching: operation,
                                on: self?.selection == origin ? subject : nil, saying: words, kind: kind, retained: retained,
                                undoName: undoName)
            }
            return
        }
        toastOperation = operation
        toastPlain = plain
        toastUndo = undo
        toastUndoReviews = undoReviews
        toastUndoName = undoName
        toast = text
        let place = resultPlace(for: subject)
        feedback.applied = retained.flatMap { place == .update($0.candidate.id) ? $0 : nil }
        var display = words ?? text
        if case .skill(let name) = subject, place == .page(.skills), words != nil { display = name + " · " + display }
        feedback.result = place.map { ShownResult(subject: $0, text: display, kind: kind) }
        toastDismissal?.cancel()
        toastDismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.dismissToast()
        }
    }

    /// 卡片退場時就提供復原，不讓提示在紀錄載入後又換一次字和寬度。
    func showChangeWithUndo(_ text: String, activityTitle: String, on subject: ResultSubject? = nil, saying words: String? = nil,
                            operation: JournalOp? = nil, retained: AppliedUpdate? = nil, undoName: String? = nil) {
        showToast(text, undo: { [weak self] in self?.proposeUndoLatest(titled: activityTitle, operation: operation) }, undoReviews: true,
                  on: subject, saying: words, retained: retained, undoName: undoName)
    }

    /// 清單可能尚在掃描。按下復原才讀取剛寫入的紀錄，不依賴畫面上的舊副本。
    private func proposeUndoLatest(titled title: String, operation: JournalOp?) {
        guard !isWriting, proposal == nil else { return }
        let request = UUID(), store = operations.store
        previewID = request
        Task {
            let entry = await detachedInHome(priority: .userInitiated) {
                Activity.load(store: store, limit: 1).first
            }.value
            guard previewID == request else { return }
            previewID = nil
            guard let entry, entry.title == title, entry.canUndo, operation == nil || entry.op == operation else {
                fail(L("此紀錄無法復原。"))
                return
            }
            propose { $0.planUndo(entry) }
        }
    }

    /// The Activity entry the toast is about, when it can be undone.
    var toastEntry: ActivityEntry? {
        guard !toastPlain, toastUndo == nil, let toast, let first = activity.first, first.title == toast,
              first.canUndo, toastOperation == nil || first.op == toastOperation else { return nil }
        return first
    }

    /// The words of the undo on screen and in the Edit menu, while there is one:
    /// 「復原加入」, or 「復原加入…」 when it shows what it will do first.
    var toastUndoLabel: String? {
        guard let subject = feedback.result?.subject, resultPlace(for: subject) == subject,
              toastUndo != nil || toastEntry != nil else { return nil }
        let name = toastUndoName ?? L("復原")
        return toastUndo != nil && !toastUndoReviews ? name : name + "…"
    }

    /// ⌘Z: typing being edited comes first; then the change just made; then
    /// whatever else in the window can undo.
    func performUndo() {
        let typing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager?.canUndo == true
        if !typing, toastUndoLabel != nil { undoToast() } else { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
    }

    func undoToast() {
        if let action = toastUndo {
            dismissToast()
            action()
        } else if let entry = toastEntry {
            dismissToast()
            propose { $0.planUndo(entry) }
        }
    }

    func dismissToast() {
        toastDismissal?.cancel()
        toastDismissal = nil
        toastUndo = nil
        toastUndoName = nil
        toastOperation = nil
        toast = nil
        if feedback.result != nil { feedback.result = nil }
        if feedback.applied != nil { feedback.applied = nil }
    }

    // MARK: Diagnostics

    /// Writes the diagnostics summary to a text file and opens it, so the user
    /// reads exactly what they would send before attaching it anywhere.
    func exportDiagnostics() {
        let text = Diagnostics.report(
            results: globalResults, managed: lock.skills.count, updates: pendingUpdateCount, drifted: drifted.count,
            projects: projects.count, mcp: mcpServers.filter { $0.scope == .global }, pendingRequests: pendingProposals.count,
            appVersion: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") + ")")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(L("Tackroom 診斷資料.txt"))
        do {
            try (L("以下內容只有數量與資料夾位置，不含 skill 名稱、檔案內容或金鑰。確認後可以把這個檔案附在問題回報裡。") + "\n\n" + text)
                .write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        } catch {
            fail(error.localizedDescription)
        }
    }

    // MARK: First launch

    func closeWelcome() {
        withAnimation(Theme.ease) { welcomeShown = false }
        defaults?.set(true, forKey: "welcomeSeen")
    }

    /// Counts come from the same lists the pages show.
    var skillCount: Int { inventoryGroups(for: .overview).count { !$0.isHarnessOwned } }
}
