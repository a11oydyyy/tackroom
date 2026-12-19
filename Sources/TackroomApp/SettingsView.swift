import SwiftUI
import TackroomKit

/// General choices, where each agent's skills are read from (and moving an
/// agent's own folder), and the agent command line.
struct SettingsView: View {
    @ObservedObject var updates: AppUpdates
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section("一般") {
                LanguagePicker()
                AppearancePicker()
                VersionSwitcherPicker()
                Toggle(L("在選單列顯示 Tackroom 圖示"), isOn: $model.menuBarOn)
                    .controlHint(L("可將資料夾或 .zip 拖到圖示上安裝。"))
                Toggle(L("依對話紀錄統計常用 skill"), isOn: $model.usageCounting)
                    .controlHint(L("僅統計近 30 天各 skill 的使用次數，不保存或傳送對話內容。"))
                HStack {
                    let count = model.dismissed.keys.count
                    Swaps(on: count == 0) {
                        if count == 0 { Text(L("沒有已忽略的提醒")) }
                        else { Odometer.inline(L("已忽略的提醒：\(count) 個"), count) }
                    }
                    Spacer()
                    Button("全部恢復") { model.restoreAllDismissed() }.disabled(model.dismissed.keys.isEmpty)
                }
            }
            if updates.available {
                Section("Tackroom") {
                    HStack {
                        Text("Tackroom \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        Spacer()
                        Button(L("檢查更新…")) { updates.check() }
                            .disabled(!updates.canCheck)
                            .waitsWhile(model.isWriting) { model.waitReason }
                    }
                    Toggle(L("每天自動檢查 Tackroom 更新"),
                           isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                }
            }
            Section(L("Agent 輔助")) {
                SkillAssistantSettings()
            }
            Section {
                if let shared = model.sharedTarget {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(shared.name, systemImage: "folder.badge.person.crop").font(Typeface.heading)
                        Text(SharedSkills.folder).font(.caption.monospaced()).textSelection(.enabled)
                    }.padding(.vertical, 2)
                        .hint(L("在側邊欄的「共用目錄」納管 skill。關閉個別 agent 會保留共用入口。"))
                }
                ForEach(model.adapters) { adapter in
                    AgentFolderRow(adapter: adapter)
                }
            } header: {
                Text(L("Agent 資料夾"))
                    .hint(L("僅在 agent 安裝於非預設位置時才需更改。更改後 Tackroom 將從新資料夾讀取與寫入；舊資料夾中的檔案不會被搬移或刪除。"))
            }
            Section {
                CLIInstallRow()
            } header: {
                Text(L("Agent 命令列工具"))
                    .hint(L("Agent 可透過 `tackroom` 查詢 skill 及送出請求。"))
            }
            Section {
                Text(Paths.abbreviate(AdapterConfig.defaultURL.path))
                    .font(.caption).foregroundStyle(.secondary)
                    .hint(L("其他進階設定（例如新增 agent）可編輯 \(Paths.abbreviate(AdapterConfig.defaultURL.path))，再按「重新掃描」。"))
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 600)
    }
}

/// Links `~/.local/bin/tackroom` to the copy inside the app (no admin password needed).
struct CLIInstallRow: View {
    @EnvironmentObject private var model: AppModel
    @State private var message: String?
    /// The button turns to a checkmark once the link is made, then to 「重新安裝」.
    @State private var phase = WorkPhase.idle

    private var bundled: String? { Bundle.main.path(forResource: "tackroom", ofType: nil) }
    private var linkPath: String { Paths.expand("~/.local/bin/tackroom") }
    private var installed: Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath)) == bundled }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if installed { Text(L("已安裝：~/.local/bin/tackroom")).transition(.opacity) }
                Spacer()
                Button { install() } label: {
                    WorkSwap(phase: phase) { SwapText(installed ? L("重新安裝") : L("安裝")) }
                }
                .disabled(bundled == nil)
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary).transition(.opacity) }
            if bundled == nil {
                Text("須從 build/Tackroom.app 開啟才能安裝。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func install() {
        guard let bundled else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: (linkPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            // Replace only an older link to a Tackroom app; leave anything else alone.
            if let old = try? fm.destinationOfSymbolicLink(atPath: linkPath), old.contains("Tackroom.app/") {
                try fm.removeItem(atPath: linkPath)
            }
            guard !fm.fileExists(atPath: linkPath) else {
                message = L("~/.local/bin/tackroom 已存在其他檔案，未覆寫。")
                return
            }
            try fm.createSymbolicLink(atPath: linkPath, withDestinationPath: bundled)
            let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
            phase = .done
            withAnimation(Theme.ease) {
                message = path.contains("/.local/bin") ? L("完成。") : L("已完成。若終端機找不到 tackroom，請將 ~/.local/bin 加入 PATH。")
            }
            Task {
                try? await Task.sleep(for: WorkMotion.checkHold)
                phase = .idle
            }
        } catch {
            message = L("安裝失敗：\(error.localizedDescription)")
        }
    }
}

/// 跟隨系統／淺色／深色, stored under "appearance".
enum Appearance {
    static let choices: [(key: String, title: String)] = [("system", L("跟隨系統")), ("light", L("淺色")), ("dark", L("深色"))]

    @MainActor static func apply(_ key: String?) {
        switch key {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
    }
}

struct AppearancePicker: View {
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        Picker("外觀", selection: $appearance) {
            ForEach(Appearance.choices, id: \.key) { Text($0.title).tag($0.key) }
        }
        .whenChanged(of: appearance) { Appearance.apply(appearance) }
    }
}

/// 語言：跟隨系統／繁體中文／简体中文／English. macOS reads an app's language
/// once at launch, so the choice applies after Tackroom starts again.
struct LanguagePicker: View {
    @State private var chosen = AppLanguage.chosen
    private let atLaunch = AppLanguage.chosen

    var body: some View {
        Picker("語言", selection: $chosen) {
            ForEach(AppLanguage.choices, id: \.code) { Text($0.name).tag($0.code) }
        }
        .whenChanged(of: chosen) { AppLanguage.chosen = chosen }
        if chosen != atLaunch {
            HStack {
                Text("重新開啟 Tackroom 後套用。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("立即重新開啟") { Relaunch.now() }
            }
        }
    }
}

/// Starts a fresh copy of the app, then quits this one.
enum Relaunch {
    @MainActor static func now() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// View menu: 外觀 ▸ 跟隨系統／淺色／深色.
struct AppearanceMenu: View {
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        Picker("外觀", selection: Binding(get: { appearance }, set: { appearance = $0; Appearance.apply($0) })) {
            ForEach(Appearance.choices, id: \.key) { Text($0.title).tag($0.key) }
        }
    }
}

/// One agent: the folders it reads, and its own global folder, which can be
/// moved when the agent keeps its skills somewhere else.
struct AgentFolderRow: View {
    @EnvironmentObject private var model: AppModel
    let adapter: HarnessAdapter
    @State private var picking = false
    @State private var showAll = false

    var body: some View {
        let custom = AdapterConfig.mainDir(adapter.id)
        let main = adapter.mainDir
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                AgentLogo(adapter: adapter, size: 18)
                Text(adapter.name).font(Typeface.heading)
                Picker(L("顯示 agent"), selection: Binding(
                    get: { model.agentVisibility[adapter.id] },
                    set: { model.setVisibility($0, for: adapter.id) }
                )) {
                    Text(L("自動偵測")).tag(Bool?.none)
                    Text(L("顯示")).tag(Optional(true))
                    Text(L("隱藏")).tag(Optional(false))
                }
                .labelsHidden().fixedSize()
                Spacer()
                if custom != nil {
                    Button("恢復預設") { set(nil) }
                }
                if main != nil {
                    Button("更改…") { picking = true }
                }
            }
            if let main {
                // The path swapping in place confirms a change: no 「已儲存」 at the bottom.
                Swaps(on: main + (custom ?? "")) {
                    Text((custom != nil ? L("自訂：") : L("主要資料夾：")) + Paths.abbreviate(Paths.expand(main)))
                        .font(.caption.monospaced())
                        .foregroundStyle(custom != nil ? Theme.brand : .secondary)
                        .textSelection(.enabled)
                }
            }
            DisclosureGroup(isExpanded: $showAll) {
                ForEach(adapter.roots, id: \.self) { root in
                    Text("\(root.scope == .global ? L("全域") : L("專案"))\(root.role == .builtin ? L("（附帶）") : root.role == .legacy ? L("（舊位置）") : "")：\(root.path)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            } label: {
                Text("讀取的所有資料夾（\(adapter.roots.count)）").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { set(Paths.abbreviate(url.path)) }
        }
    }

    private func set(_ path: String?) {
        do {
            try AdapterConfig.setMainDir(adapter.id, to: path)
            model.agentFoldersChanged()
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
