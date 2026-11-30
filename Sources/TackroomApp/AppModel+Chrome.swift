import Foundation
import SwiftUI
import TackroomKit

extension AppModel {
    // MARK: Column widths (dragged by the user, remembered)


    /// The list column as drawn: the chosen width, narrowed when the window is small.
    var listColumnWidth: CGFloat {
        let sidebar = sidebarShown ? sidebarWidth + 8 : 0
        let room = windowWidth - sidebar - Self.detailMin
        return max(Self.listRange.lowerBound, min(listWidth, room))
    }

    static func storedWidth(_ key: String, _ fallback: CGFloat, _ range: ClosedRange<CGFloat>, defaults: UserDefaults?) -> CGFloat {
        guard let v = defaults?.object(forKey: key) as? Double else { return fallback }
        return min(max(CGFloat(v), range.lowerBound), range.upperBound)
    }

    // MARK: Menu bar icon (off unless turned on in Settings)


    var menuBarOn: Bool {
        get { access(keyPath: \.menuBarOn); return UserDefaults.standard.bool(forKey: "menuBarIcon") || Self.menuBarTestFlags }
        set { withMutation(keyPath: \.menuBarOn) { UserDefaults.standard.set(newValue, forKey: "menuBarIcon") }; applyMenuBarSetting() }
    }

    static var menuBarTestFlags: Bool {
        ProcessInfo.processInfo.environment["TACKROOM_HOME"] != nil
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

    var mcpGroups: [MCPGroup] { MCPInventory.groups(mcpServers) }

    /// `plain`: a note only, with nothing to restore.
    func showToast(_ text: String, plain: Bool = false) {
        toastPlain = plain
        withAnimation(Theme.spring) { toast = text }
        let current = text
        Task {
            // Long enough to notice a mistake and press 復原.
            try? await Task.sleep(for: .seconds(6))
            if toast == current { withAnimation(Theme.exit) { toast = nil } }
        }
    }

    /// The Activity entry the toast is about, when it can be undone.
    var toastEntry: ActivityEntry? {
        guard let toast, let first = activity.first, first.title == toast, first.canUndo else { return nil }
        return first
    }

    /// Opens the undo preview for what the toast just reported.
    func undoToast() {
        guard let entry = toastEntry else { return }
        withAnimation(Theme.exit) { toast = nil }
        propose { $0.planUndo(entry) }
    }

    // MARK: Diagnostics

    /// Writes the diagnostics summary to a text file and opens it, so the user
    /// reads exactly what they would send before attaching it anywhere.
    func exportDiagnostics() {
        let text = Diagnostics.report(
            results: globalResults, managed: lock.skills.count, updates: updates.count, drifted: drifted.count,
            projects: projects.count, mcp: mcpServers.filter { $0.scope == .global }, pendingRequests: pendingProposals.count,
            appVersion: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") + ")")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(L("Tackroom 診斷資料.txt"))
        do {
            try (L("以下內容只有數量與資料夾位置，不含 skill 名稱、檔案內容或金鑰。確認後可以把這個檔案附在問題回報裡。") + "\n\n" + text)
                .write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: First launch

    func closeWelcome() {
        withAnimation(Theme.ease) { welcomeShown = false }
        UserDefaults.standard.set(true, forKey: "welcomeSeen")
    }

    /// Counts come from the same lists the pages show.
    var skillCount: Int { groups(for: .overview, search: false).filter { !$0.isHarnessOwned }.count }
}
