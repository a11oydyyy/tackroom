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
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: "snapshotHeadless") || ["versionPlan", "install", "create", "packConflicts", "packSynced"].contains(defaults.string(forKey: "snapshotWindow") ?? "") || NSScreen.screens.isEmpty {
                if defaults.bool(forKey: "snapshotRequireDisplay")
                    || ["settings", "sheet"].contains(defaults.string(forKey: "snapshotWindow") ?? "") {
                    NSLog("Snapshot requires a display")
                    exit(EXIT_FAILURE)
                }
                // Never create a WindowGroup or activate the app for headless checks.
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
        }
        .defaultSize(width: MainWindowContent.size.width, height: MainWindowContent.size.height)
        // No shared title bar: each column draws its own top, so the column
        // dividers run all the way up.
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                if updates.available { UpdateCommand(model: model, updates: updates) }
            }
            // ⌘Z also undoes the change just made, named as on screen (「復原加入」).
            CommandGroup(replacing: .undoRedo) { UndoCommands(model: model, feedback: model.feedback) }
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
                    .disabled(!model.paletteAvailable)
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
                .environment(\.operationProgress, model.progress)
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

private struct UndoCommands: View {
    @ObservedObject var model: AppModel
    @ObservedObject var feedback: AppModel.ChangeFeedback

    var body: some View {
        Button(model.toastUndoLabel ?? L("復原")) { model.performUndo() }
            .keyboardShortcut("z")
        Button(L("重做")) { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
            .keyboardShortcut("z", modifiers: [.command, .shift])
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
    static let minimum = NSSize(width: 900, height: 540)
    let model: AppModel

    var body: some View {
        ContentView()
            .environmentObject(model)
            .environmentObject(model.picks)
            .environment(\.operationProgress, model.progress)
            .environment(\.locale, AppLanguage.locale)
            .frame(minWidth: Self.minimum.width, minHeight: Self.minimum.height)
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
        let compact = Paths.isIsolatedStandInHome(model.home) && UserDefaults.standard.bool(forKey: "snapshotCompact")
        let bounds = NSRect(origin: .zero, size: compact ? MainWindowContent.minimum : MainWindowContent.size)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.identifier = offscreenSnapshotID
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSApp.appearance
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "snapshotWindow") == "menuBarIcon" {
            guard Paths.isIsolatedStandInHome(model.home), model.demoConfirmAfter == 0 else { return false }
            // 選單列在視窗外，直接取用正式圖示驗證一般及拖入狀態，不改動使用者的選單列。
            let icons = NSHostingView(rootView: HStack(spacing: 12) {
                Image(nsImage: MenuBarIcon.image(attention: false))
                Image(nsImage: MenuBarIcon.image(attention: false, hot: true))
            }.foregroundStyle(Theme.ink).padding(12).background(Theme.side))
            window.contentView = icons
            window.setContentSize(icons.fittingSize)
            return capture(window, to: path, hintID: nil)
        }
        if defaults.string(forKey: "snapshotWindow") == "create" {
            guard Paths.isIsolatedStandInHome(model.home), model.demoConfirmAfter == 0 else { return false }
            await model.refresh()
            if let name = defaults.string(forKey: "createName") {
                let purpose = defaults.string(forKey: "createPurpose") ?? ""
                let body = defaults.string(forKey: "createBody")
                model.createDraft = .returned(CreateDraft(
                    name: name, purpose: purpose,
                    instructions: body ?? NewSkill.starterBody(name: name, description: purpose),
                    edited: body != nil, agents: model.installTargets(inProject: false).initial))
            }
            let feedback = defaults.string(forKey: "previewFeedback").flatMap(ControlFeedback.init(rawValue:))
            let sheet = NSHostingView(rootView: CreateSkillSheet()
                .environment(\.previewFeedback, feedback)
                .environmentObject(model).environment(\.locale, AppLanguage.locale))
            window.contentView = sheet
            window.setContentSize(sheet.fittingSize)
            try? await Task.sleep(for: .milliseconds(350))
            window.setContentSize(sheet.fittingSize)
            return capture(window, to: path, hintID: nil)
        }
        if defaults.string(forKey: "snapshotWindow") == "install" {
            guard Paths.isIsolatedStandInHome(model.home), model.demoConfirmAfter == 0 else { return false }
            let source = defaults.string(forKey: "showInstall")
            if let source {
                guard source.hasPrefix("/"), URL(fileURLWithPath: source).pathExtension != SkillSet.fileExtension else { return false }
            }
            await model.refresh()
            guard model.installSource == source.map({ URL(fileURLWithPath: $0) }) else { return false }
            let content = InstallSheet(snapshot: defaults.string(forKey: "installView") ?? "skills")
                .environmentObject(model).environment(\.locale, AppLanguage.locale)
            let sheet = NSHostingView(rootView: content)
            window.contentView = sheet
            window.setContentSize(sheet.fittingSize)
            try? await Task.sleep(for: .seconds(max(defaults.double(forKey: "snapshotDelay"), 3)))
            window.setContentSize(sheet.fittingSize)
            return capture(window, to: path, hintID: nil)
        }
        let verifySynced = defaults.string(forKey: "snapshotWindow") == "packSynced"
        if verifySynced || defaults.string(forKey: "snapshotWindow") == "packConflicts" {
            guard Paths.isIsolatedStandInHome(model.home),
                  verifySynced ? model.demoConfirmAfter > 0 : model.demoConfirmAfter == 0,
                  defaults.bool(forKey: "snapshotHeadless"), model.selection == .updates else { return false }
            await model.refresh()
            for _ in 0..<160 where model.isCheckingUpdates { try? await Task.sleep(for: .milliseconds(100)) }
            guard let check = model.packChecks.first, check.pack.settings.policy == .manual else { return false }
            model.previewSync(check)
            for _ in 0..<80 where model.packPreviewID != nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let review = model.packConflictReview else { return false }
            if verifySynced {
                // 僅在指定的本機測試倉庫，驗證保留三份同名技能後的實際更新頁。
                guard let root = ProcessInfo.processInfo.environment["TACKROOM_VERIFY_DIR"],
                      model.home.path == root + "/home",
                      let first = check.pack.members.first,
                      let remote = check.pack.remote.flatMap({ URL(string: $0) }), remote.isFileURL,
                      remote.path == root + "/fixtures/update-upstream",
                      check.added.count == 33, model.pendingUpdateCount == 1,
                      Set(review.conflicts.map(\.id)) == ["alpha-skill", "beta-skill", "shared-diff"] else { return false }
                model.reviewChoices(Dictionary(uniqueKeysWithValues: review.conflicts.map { ($0, .keep) }), for: review)
                for _ in 0..<80 where model.packPreviewID != nil { try? await Task.sleep(for: .milliseconds(100)) }
                guard let plan = model.proposal, plan.blocker == nil else { return false }
                try? await Task.sleep(for: .seconds(model.demoConfirmAfter))
                model.confirmProposal(plan)
                for _ in 0..<800 where model.isWriting { try? await Task.sleep(for: .milliseconds(50)) }
                guard !model.isWriting, model.errorMessage == nil, model.pendingUpdateCount == 0 else { return false }
                model.previewSync(check)
                guard model.packPreviewID == nil else { return false }
                for _ in 0..<1200 where model.isScanning || model.updateCheckInFlight {
                    guard model.pendingUpdateCount == 0 else { return false }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !model.isScanning, !model.updateCheckInFlight, model.packChecks.isEmpty,
                      model.pendingUpdateCount == 0, model.proposal == nil, model.updateFailures.isEmpty,
                      model.packs[first]?.members.count == check.pack.members.count + 30,
                      model.packs[first]?.settings.skippedMembers?.count == 3 else { return false }
                let view = NSHostingView(rootView: MainWindowContent(model: model))
                view.frame = bounds
                window.contentView = view
                try? await Task.sleep(for: .milliseconds(300))
            } else if defaults.string(forKey: "packChoice") == "compare" {
                guard let conflict = review.conflicts.first, let old = conflict.paths.first else { return false }
                let sheet = NSHostingView(rootView: PackConflictSheet.compare(conflict, with: old, source: check.pack.title)
                    .environmentObject(model).environment(\.locale, AppLanguage.locale))
                window.contentView = sheet
                window.setContentSize(sheet.fittingSize)
                try? await Task.sleep(for: .milliseconds(500))
            } else if let choice = defaults.string(forKey: "packChoice") {
                guard ["keep", "separate"].contains(choice), review.conflicts.count == 1,
                      let conflict = review.conflicts.first else { return false }
                model.reviewChoices([conflict: choice == "keep" ? .keep : .separate], for: review)
                for _ in 0..<80 where model.packPreviewID != nil { try? await Task.sleep(for: .milliseconds(100)) }
                guard let plan = model.proposal, plan.blocker == nil else { return false }
                let sheet = NSHostingView(rootView: PlanSheet(plan: plan).environmentObject(model)
                    .environment(\.locale, AppLanguage.locale).padding(28).background(Theme.pane))
                window.contentView = sheet
                window.setContentSize(sheet.fittingSize)
            } else {
                let sheet = NSHostingView(rootView: PackConflictSheet(review: review).environmentObject(model)
                    .environment(\.locale, AppLanguage.locale))
                window.contentView = sheet
                window.setContentSize(sheet.fittingSize)
            }
            return capture(window, to: path, hintID: nil)
        }
        if defaults.string(forKey: "snapshotWindow") == "versionPlan" {
            // 只繪製預覽內容，不建立主視窗或掛上可確認的工作表。
            guard Paths.isIsolatedStandInHome(model.home), model.demoConfirmAfter == 0,
                  ["left", "right"].contains(defaults.string(forKey: "proposeVersion") ?? "")
                    || defaults.string(forKey: "proposeProjectSkill") != nil
                    || defaults.string(forKey: "proposeDistribution") != nil else { return false }
            await model.refresh()
            guard let plan = model.proposal else { return false }
            let sheet = NSHostingView(rootView: PlanSheet(plan: plan).environmentObject(model)
                .environment(\.locale, AppLanguage.locale).padding(28).background(Theme.pane))
            window.contentView = sheet
            window.setContentSize(sheet.fittingSize)
            return capture(window, to: path, hintID: nil)
        }
        let view = NSHostingView(rootView: MainWindowContent(model: model))
        view.frame = bounds
        window.contentView = view
        await model.refresh()
        // 只操作 seed-updates 的本機測試版本。失敗後的重試一律停在新預覽。
        if defaults.string(forKey: "snapshotWindow") == "reviewedUpdate" {
            guard Paths.isIsolatedStandInHome(model.home), defaults.bool(forKey: "snapshotHeadless"),
                  let root = ProcessInfo.processInfo.environment["TACKROOM_VERIFY_DIR"],
                  model.home.path == root + "/home", model.selection == .updates,
                  model.demoConfirmAfter > 0, model.demoConfirmAfter <= 10 else { return false }
            for _ in 0..<300 where model.isCheckingUpdates { try? await Task.sleep(for: .milliseconds(50)) }
            guard let candidate = model.currentUpdate, candidate.name == "batch-direct", candidate.project == nil,
                  candidate.local == .none, model.severity(of: candidate) == .none,
                  let source = model.updateEntry(candidate)?.remoteURL, let remote = URL(string: source),
                  remote.isFileURL, remote.path == root + "/fixtures/update-upstream" else { return false }
            model.propose { $0.planApplyUpdate(candidate) }
            for _ in 0..<100 where model.previewID != nil { try? await Task.sleep(for: .milliseconds(50)) }
            guard let plan = model.proposal, plan.blocker == nil else { return false }
            try? await Task.sleep(for: .seconds(model.demoConfirmAfter))
            model.confirmProposal(plan)
            for _ in 0..<300 where model.isWriting || model.parting != nil || model.isScanning {
                try? await Task.sleep(for: .milliseconds(50))
            }
            let subject = ResultSubject.update(candidate.id)
            guard !model.isWriting, model.interrupted == nil else { return false }
            if defaults.bool(forKey: "verifyRetry") {
                guard let failure = model.feedback.failures[subject] else { return false }
                model.retryUpdate(failure)
                for _ in 0..<100 where model.previewID != nil { try? await Task.sleep(for: .milliseconds(50)) }
                guard let retry = model.proposal, retry.blocker == nil, retry.op == plan.op, !model.isWriting else { return false }
            } else if model.feedback.result?.subject != subject && model.feedback.failures[subject] == nil { return false }
            try? await Task.sleep(for: .milliseconds(700))
            return capture(window, to: path, hintID: nil)
        }
        // `-mockWork <title> [-mockWorkAt <place>]`: work that never ends, to see
        // where it shows (on its control, or on the corresponding sidebar icon).
        if let title = defaults.string(forKey: "mockWork") {
            model.progress.begin(title, at: defaults.string(forKey: "mockWorkAt"))
        }
        // `-mockReason <text> -mockReasonAt <place>`: the reason beside a control;
        // `-mockParting YES` (with a `-propose…` card): the card confirmed and still writing.
        if let reason = defaults.string(forKey: "mockReason"), let place = defaults.string(forKey: "mockReasonAt") {
            model.progress.problem(reason, at: place, for: .seconds(600))
        }
        // `-mockResult <words> -mockResultOn skill:<name>|update:<name>|page:<page>
        // [-mockUndoName <words>]`: a change's result on the thing it changed, with its
        // undo (named, e.g. 「復原加入」), held on screen.
        if let words = defaults.string(forKey: "mockResult"), let on = defaults.string(forKey: "mockResultOn") {
            let parts = on.split(separator: ":", maxSplits: 1).map(String.init)
            let pages: [String: ResultPage] = ["skills": .skills, "updates": .updates, "proposals": .proposals,
                                               "activity": .activity, "mcp": .mcp, "docs": .docs]
            var subject: ResultSubject? = switch parts.first {
            case "skill": parts.count == 2 ? .skill(parts[1]) : nil
            case "update": parts.count == 2 ? .update(parts[1]) : nil
            case "page": parts.count == 2 ? pages[parts[1]].map { .page($0) } : nil
            default: nil
            }
            if case .update(let name)? = subject {
                for _ in 0..<300 where !model.updates.contains(where: { $0.name == name }) {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            var retained: AppliedUpdate?
            if case .update(let name)? = subject, let index = model.updates.firstIndex(where: { $0.name == name }) {
                retained = AppliedUpdate(candidate: model.updates[index], index: index)
                subject = .update(model.updates[index].id)
                model.updates.remove(at: index)
            }
            try? await Task.sleep(for: .milliseconds(300))
            model.showToast(words, undo: {}, on: subject, saying: words, retained: retained,
                            undoName: defaults.string(forKey: "mockUndoName"))
            model.toastDismissal?.cancel()
        }
        if let reason = defaults.string(forKey: "mockFailure") {
            guard Paths.isIsolatedStandInHome(model.home), model.demoConfirmAfter == 0 else { return false }
            if let name = defaults.string(forKey: "selectUpdate") {
                for _ in 0..<300 where model.currentUpdate?.name != name { try? await Task.sleep(for: .milliseconds(50)) }
                guard let row = model.currentUpdate, row.name == name else { return false }
                model.reportFailure(reason, on: .update(row.id), title: row.key.label, update: row, canRetry: true)
            } else { model.reportFailure(reason, on: .page(model.resultPage), title: L("無法完成")) }
        }
        if defaults.bool(forKey: "mockParting") {
            for _ in 0..<60 where model.proposal == nil { try? await Task.sleep(for: .milliseconds(50)) }
            model.mockParting()
        }
        let requested = defaults.string(forKey: "palettePickSkill")
        if let requested {
            guard Paths.isIsolatedStandInHome(model.home), defaults.bool(forKey: "snapshotHeadless"),
                  model.paletteShown, model.paletteAvailable, model.demoConfirmAfter == 0 else { return false }
            model.palettePreviewSkill = requested
        }
        try? await Task.sleep(for: .seconds(max(defaults.double(forKey: "snapshotDelay"), 6)))
        if let requested {
            guard !model.paletteShown, model.selection == .overview, model.selectedSkill == requested else { return false }
        }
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
         L("⌘S　儲存正在編輯的文件"), L("⌘Z　復原剛才的變更（畫面上出現復原時）")]
    }
}
