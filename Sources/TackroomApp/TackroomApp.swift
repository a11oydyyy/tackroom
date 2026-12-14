import SwiftUI
import TackroomKit
import AppKit

@main
private enum TackroomEntry {
    @MainActor
    static func main() {
        if let path = AppDelegate.snapshotPath {
            guard AppDelegate.prepareSnapshot(at: path) else { exit(EXIT_FAILURE) }
            _ = NSApplication.shared
            if NSScreen.screens.isEmpty {
                let defaults = UserDefaults.standard
                if defaults.bool(forKey: "snapshotRequireDisplay")
                    || ["settings", "sheet"].contains(defaults.string(forKey: "snapshotWindow") ?? "") {
                    NSLog("Snapshot requires a display")
                    exit(EXIT_FAILURE)
                }
                // Without a display SwiftUI cannot open a WindowGroup. Render
                // the main content without traffic lights for headless checks.
                Task {
                    let written = await AppDelegate.captureOffscreen(to: path)
                    exit(written ? EXIT_SUCCESS : EXIT_FAILURE)
                }
                CFRunLoopRun()
                exit(EXIT_FAILURE)
            }
        }
        TackroomApp.main()
    }
}

struct TackroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Held, not observed: observing it here worked out every window and menu
    /// again at each change. The parts that depend on it observe it themselves.
    @State private var model = AppModel()
    @StateObject private var updates = AppUpdates()

    var body: some Scene {
        WindowGroup("Tackroom", id: "main") {
            MainWindowContent(model: model)
                .task {
                    updates.start(model: model)
                    model.refreshMCPLauncher()
                    model.applyMenuBarSetting()
                    await model.refresh()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshExplanations()
                }
        }
        .defaultSize(width: MainWindowContent.size.width, height: MainWindowContent.size.height)
        // No shared title bar: each column draws its own top, so the column
        // dividers run all the way up.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                if updates.available { UpdateCommand(model: model, updates: updates) }
            }
            CommandGroup(before: .sidebar) {
                AppearanceMenu()
                Divider()
            }
            CommandGroup(after: .newItem) {
                Button(L("重新掃描")) {
                    model.revisitRecovery()
                    Task { await model.refresh(forceUsage: true) }
                }
                    .keyboardShortcut("r")
                Button("檢查 Skill 更新") { model.checkUpdates() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                Button("安裝 skill…") { model.installSource = nil; model.showingInstall = true }
                    .keyboardShortcut("n")
                Button("建立新 skill…") { model.showingCreate = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("快速指令…") { model.paletteShown.toggle() }
                    .keyboardShortcut("k")
            }
            CommandMenu("前往") {
                Button("Skill 總覽") { model.selection = .overview }.keyboardShortcut("1")
                Button("更新") { model.selection = .updates }.keyboardShortcut("2")
                Button("Agent 請求") { model.selection = .proposals }.keyboardShortcut("3")
                Button("紀錄") { model.selection = .activity }.keyboardShortcut("4")
                Button("文件") { model.selection = .docs }.keyboardShortcut("5")
                Button("MCP") { model.selection = .mcp }.keyboardShortcut("6")
                Divider()
                AutoTagCommand(model: model)
            }
            CommandGroup(replacing: .help) {
                // Every shortcut in one place, as a menu (no extra window).
                Menu("鍵盤快捷鍵") {
                    ForEach(KeyboardHelp.lines, id: \.self) { Text($0) }
                }
                Divider()
                Button("匯出診斷資料…") { model.exportDiagnostics() }
            }
        }

        Settings {
            SettingsView(updates: updates)
                .environmentObject(model)
                .environment(\.locale, AppLanguage.locale)
        }
    }
}

private struct UpdateCommand: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updates: AppUpdates

    var body: some View {
        Button(L("檢查更新…")) { updates.check() }
            .disabled(!updates.canCheck || model.isWriting)
    }
}

private struct AutoTagCommand: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button("自動分類…") { model.openAutoTag() }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!model.hasScanned)
    }
}

private struct MainWindowContent: View {
    static let size = NSSize(width: 1180, height: 760)
    let model: AppModel

    var body: some View {
        ContentView()
            .environmentObject(model)
            .environmentObject(model.picks)
            .environment(\.locale, AppLanguage.locale)
            .frame(minWidth: 900, minHeight: 540)
            .background(WindowHook())
    }
}

private struct WindowHook: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HookView() }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class HookView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { AppDelegate.configureWindow(window) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var snapshotPath: String? {
        guard let home = ProcessInfo.processInfo.environment["TACKROOM_HOME"], !home.isEmpty else { return nil }
        return UserDefaults.standard.string(forKey: "snapshot")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running from `swift run` has no bundle; make it a normal app with a Dock icon.
        NSApp.setActivationPolicy(.regular)
        let defaults = UserDefaults.standard
        let snapshot = Self.snapshotPath
        Self.applyLaunchAppearance(snapshot: snapshot != nil)
        // A screen check (`-snapshot`) stays in the background, so typing
        // meant for another app never lands in this one.
        // So does a tour in a stand-in home.
        if snapshot == nil, !MotionTour.asked { NSApp.activate(ignoringOtherApps: true) }
        // Set the Settings title as its window opens and back up the main window hook.
        for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didEndLiveResizeNotification,
                     NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                // Delivered on the main queue, so the window can be used there.
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    if let window { Self.configureWindow(window) }
                }
            }
        }
        // Screen check in a stand-in home: `-snapshot <file.png>` saves the main
        // window as drawn, even when it is not on screen.
        if let out = snapshot {
            let delay = max(defaults.double(forKey: "snapshotDelay"), 6)
            let hintID = defaults.string(forKey: "showHint")
            // `-offscreen YES`: keep the window away from the pointer, so no row
            // shows a hover state and repeated shots compare equal.
            if UserDefaults.standard.bool(forKey: "offscreen") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("main") == true }
                        .forEach { $0.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)) }
                }
            }
            // `-snapshotWindow settings`: open Settings and save that window instead.
            let wantsSettings = UserDefaults.standard.string(forKey: "snapshotWindow") == "settings"
            // `-snapshotWindow sheet`: the sheet open on the main window.
            let wantsSheet = UserDefaults.standard.string(forKey: "snapshotWindow") == "sheet"
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSApp.windows.forEach(Self.configureWindow)
                let main = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
                let window: NSWindow?
                if wantsSettings {
                    window = NSApp.windows.first {
                        $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true
                            || $0.title == L("Tackroom 設定") || $0.title.contains("Settings")
                    }
                } else {
                    window = wantsSheet ? main?.attachedSheet : main
                }
                guard let window else {
                    NSLog("Snapshot window unavailable")
                    exit(EXIT_FAILURE)
                }
                exit(Self.capture(window, to: out, hintID: hintID) ? EXIT_SUCCESS : EXIT_FAILURE)
            }
        }
    }

    @MainActor
    private static func applyLaunchAppearance(snapshot: Bool) {
        let defaults = UserDefaults.standard
        let style = defaults.volatileDomain(forName: UserDefaults.argumentDomain)["AppleInterfaceStyle"] as? String
        if snapshot, let style, style.caseInsensitiveCompare("Dark") == .orderedSame {
            Appearance.apply("dark")
        } else {
            Appearance.apply(defaults.string(forKey: "appearance"))
        }
    }

    static func prepareSnapshot(at path: String) -> Bool {
        let files = FileManager.default
        do {
            let attributes = try files.attributesOfItem(atPath: path)
            guard attributes[.type] as? FileAttributeType != .typeDirectory else {
                NSLog("Snapshot output is a directory: %@", path)
                return false
            }
            try files.removeItem(atPath: path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // A fresh output path needs no cleanup.
        } catch {
            NSLog("Cannot remove stale snapshot at %@: %@", path, error.localizedDescription)
            return false
        }
        return true
    }

    static let offscreenSnapshotID = NSUserInterfaceItemIdentifier("tackroom.offscreen-snapshot")

    @MainActor
    static func captureOffscreen(to path: String) async -> Bool {
        applyLaunchAppearance(snapshot: true)
        let model = AppModel()
        let bounds = NSRect(origin: .zero, size: MainWindowContent.size)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.identifier = offscreenSnapshotID
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSApp.appearance
        let view = NSHostingView(rootView: MainWindowContent(model: model))
        view.frame = bounds
        window.contentView = view
        await model.refresh()
        let defaults = UserDefaults.standard
        try? await Task.sleep(for: .seconds(max(defaults.double(forKey: "snapshotDelay"), 6)))
        return capture(window, to: path, hintID: defaults.string(forKey: "showHint"))
    }

    @MainActor
    private static func capture(_ window: NSWindow, to path: String, hintID: String?) -> Bool {
        // The system settings frame can cache just its title bar on newer
        // macOS versions. Capture the scroll document to include every row.
        func settingsDocument(in view: NSView) -> NSView? {
            if let scroll = view as? NSScrollView { return scroll.documentView }
            for child in view.subviews {
                if let document = settingsDocument(in: child) { return document }
            }
            return nil
        }
        guard let content = window.contentView else {
            NSLog("Snapshot window content unavailable")
            return false
        }
        let settings = UserDefaults.standard.string(forKey: "snapshotWindow") == "settings"
        let document = settings ? settingsDocument(in: content) : nil
        let view = document ?? content.superview ?? content
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            NSLog("Snapshot bitmap unavailable")
            return false
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        if document != nil, let bitmap = NSGraphicsContext(bitmapImageRep: rep) {
            let context = bitmap.cgContext
            context.setBlendMode(.destinationOver)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                context.setFillColor(NSColor.windowBackgroundColor.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
            }
        }
        if let hintID, !HoverHints.shared.compositeSnapshot(id: hintID, in: window, view: view, onto: rep) {
            NSLog("Snapshot hint anchor unavailable: %@", hintID)
            return false
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            NSLog("Cannot encode snapshot PNG")
            return false
        }
        do {
            try png.write(to: URL(fileURLWithPath: path), options: .atomic)
            return true
        } catch {
            NSLog("Cannot write snapshot to %@: %@", path, error.localizedDescription)
            return false
        }
    }

    @MainActor
    static func configureWindow(_ window: NSWindow) {
        // The settings window keeps the system title bar; give it a spaced title.
        if window.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true
            || ["設定", "设置", "Settings"].contains(where: window.title.hasSuffix) {
            let title = L("Tackroom 設定")
            if window.title != title { window.title = title }
            return
        }
        // An empty toolbar gives AppKit room to lay out the native traffic lights.
        guard window.identifier?.rawValue.hasPrefix("main") == true, window.toolbar == nil else { return }
        let toolbar = NSToolbar(identifier: "tackroom.main")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        SkillRowDrag.withdraw()
        return .terminateNow
    }

    // Keep running in the menu bar after the window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

enum KeyboardHelp {
    static var lines: [String] {
        [L("⌘K　快速指令：搜尋 skill、前往頁面、執行動作"),
         L("⌘1 – ⌘6　前往總覽、更新、Agent 請求、紀錄、文件、MCP"),
         L("⇧⌘T　自動分類"), L("⌘F　搜尋"), L("↑ ↓　在清單中移動"), L("空白鍵　快速查看 SKILL.md"),
         L("⌘ 點按 / ⇧ 點按　選取多個 skill"), L("Esc　取消多選或清除搜尋"),
         L("Return　確認預覽（同意變更）"), L("⌘N　安裝 skill"), L("⇧⌘N　建立新 skill"), L("⌘R　重新掃描"), L("⇧⌘U　檢查 Skill 更新"),
         L("⌘S　儲存正在編輯的文件")]
    }
}
