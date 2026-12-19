import SwiftUI
import TackroomKit

struct PluginSkillActions: View {
    @EnvironmentObject private var model: AppModel
    let group: SkillGroup
    let plugin: SkillPlugin
    @State private var query: (plugin: SkillPlugin, status: AntigravityPluginStatus?)?
    @State private var checking = false

    var body: some View {
        if let placement = group.placements.first(where: { $0.plugin == plugin }) {
            actions(placement)
        }
    }

    private func actions(_ placement: Placement) -> some View {
            HStack(spacing: 8) {
                Label(details, systemImage: "lock").lineLimit(2)
                    .hint(details + "\n" + L("外掛更新會替換原件。建立獨立副本後即可自行修改。"))
                if plugin.harnessID == DefaultAdapters.antigravity.id, query?.plugin != plugin {
                    Button { checkStatus() } label: {
                        WorkLabel(.place(model.progress, WorkPlace.pluginStatus)) { Text(L("查詢狀態")) }
                    }
                    .disabled(checking)
                    .marksWork(.place(model.progress, WorkPlace.pluginStatus))
                }
                Spacer(minLength: 0)
                if let (name, entry) = model.lock.skills.first(where: {
                    $0.value.source == plugin.id && ($0.value.upstreamName ?? $0.key) == placement.declaredName
                }) {
                    Button(L("檢視獨立副本")) { model.open(skill: name) }
                    if entry.pluginChanged(placement) {
                        Button(L("同步獨立副本…")) {
                            model.propose { $0.planRefreshPluginCopy(placement) }
                        }
                    }
                } else {
                    Menu(L("建立獨立副本")) {
                        Button(L("僅存入 Tackroom")) { model.propose { $0.planPluginCopy(placement, harnesses: []) } }
                        ForEach(model.installedAdapters.filter { $0.writeDir != nil }) { agent in
                            Button(agent.name) {
                                model.propose { $0.planPluginCopy(placement, harnesses: [agent.id]) }
                            }
                        }
                    }
                    .fixedSize()
                }
            }
            .font(Typeface.aux)
            .foregroundStyle(Theme.ink2)
            .controlSize(.small)
            .disabled(model.isWriting)
    }

    private var details: String {
        let status = query?.plugin == plugin ? query?.status : nil
        let enabled = status?.enabled ?? plugin.enabled
        let state = enabled.map { $0 ? L("已開啟") : L("已停用") } ?? L("啟用狀態未知")
        return [model.adapter(plugin.harnessID)?.name ?? plugin.harnessID, status?.source ?? plugin.marketplace,
                status?.version ?? plugin.version ?? "", state].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func checkStatus() {
        let request = plugin
        let home = model.home
        checking = true
        Task {
            let result = await model.tracked(L("正在讀取外掛狀態…"), at: WorkPlace.pluginStatus) { AntigravityPluginStatus.read(request, home: home) }.value
            checking = false
            query = (request, result)
        }
    }
}

/// Keep the normal inventory scan filesystem-only. Look up an Antigravity user's
/// overrides on request, since plugin.json only describes installation defaults.
private struct AntigravityPluginStatus: Decodable {
    var enabled: Bool
    var version: String?
    var source: String?
    var path: String

    static func read(_ plugin: SkillPlugin, home: URL) -> Self? {
        guard Paths.standInHome() == nil, home == Paths.home,
              let executable = [home.appendingPathComponent(".local/bin/agy").path, "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
                .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.currentDirectoryURL = home
        process.arguments = ["plugin", "list", "--json"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let timer = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        do {
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timer)
            defer { timer.cancel() }
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let directory = Paths.realpath(plugin.directory) else { return nil }
            let list = try JSONDecoder().decode([Self].self, from: data)
            return list.first { Paths.realpath($0.path) == directory }
        } catch { return nil }
    }
}

extension AppModel {
    func pluginMatches(_ members: [InstallReview.Member], agents: Set<String>) -> [Placement] {
        let names = Set(members.map(\.name))
        return globalResults.filter { agents.contains($0.adapter.id) }.flatMap(\.placements)
            .filter { $0.plugin != nil && names.contains($0.declaredName) && !$0.copy.isBrokenLink }
    }
}

extension Placement {
    var hasPluginNamespace: Bool { plugin != nil && harnessID == DefaultAdapters.claudeCode.id }
}

struct PluginInstallWarning: View {
    @EnvironmentObject private var model: AppModel
    let matches: [Placement]
    let members: [InstallReview.Member]
    @Binding var agents: Set<String>
    @State private var comparison: Placement?
    @State private var query = ""

    var body: some View {
        let conflicts = matches.filter { !$0.hasPluginNamespace }
        let visible = matches.filter { query.isEmpty || $0.copy.name.localizedCaseInsensitiveContains(query)
            || (model.adapter($0.harnessID)?.name ?? $0.harnessID).localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 9) {
            if matches.count > conflicts.count {
                Label(L("Claude Code 使用「外掛名:技能名」，兩者可同時使用。"), systemImage: "checkmark.circle")
                    .foregroundStyle(Theme.ink2)
            }
            if !conflicts.isEmpty {
                Label(L("所選 agent 的外掛已提供同名 skill，安裝後可能重複載入。"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.amber)
                FlowRow(spacing: 8) {
                    ForEach(Set(conflicts.map(\.harnessID)).sorted(), id: \.self) { id in
                        Button {
                            agents.remove(id)
                        } label: {
                            let name = model.adapter(id)?.name ?? id
                            Text(L("略過 \(name)") + " · \(conflicts.filter { $0.harnessID == id }.count)")
                        }
                    }
                }
            }
            if matches.count > 6 { ReviewSearch(text: $query) }
            if visible.isEmpty { Text(L("沒有符合的項目")) }
            ReviewPages(items: visible, limit: 6) { page in
                ForEach(page) { placement in
                    HStack {
                        Text(model.adapter(placement.harnessID)?.name ?? placement.harnessID).foregroundStyle(Theme.ink2)
                        Text(placement.copy.name).lineLimit(1).truncationMode(.middle).hint(placement.copy.name, wash: false)
                        Spacer()
                        Button(L("比較差異")) { comparison = placement }
                            .buttonStyle(HoverTint(radius: 6, hPad: 6, height: 24)).foregroundStyle(Theme.brand)
                            .disabled(placement.copy.resolvedPath == nil)
                    }
                }
            }.id(query)
        }
        .font(Typeface.aux)
        .whenChanged(of: matches) { query = "" }
        .sheet(item: $comparison) { placement in
            if let old = placement.copy.resolvedPath, let new = members.first(where: { $0.name == placement.declaredName })?.skill.path {
                SkillComparison(old: old, new: new, left: L("外掛"))
            }
        }
    }
}

struct SkillComparison: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let old: String
    let new: String
    let left: String
    var right: String = L("安裝來源")
    var title: String?
    @State private var differences: [FileChange]?

    var body: some View {
        VStack {
            if let title {
                Text(verbatim: title).font(Typeface.heading).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                if let differences {
                    if differences.isEmpty { Text(L("內容相同")) }
                    ReviewPages(items: differences, limit: 4) { page in
                        ForEach(page) { change in
                            DiffCard(change: change, left: left, right: right)
                        }
                    }
                } else { ProgressLine(title: L("正在比較檔案…")).hostsWork(model.progress, WorkPlace.compare) }
            }
            PillButton(title: L("完成"), primary: true) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding()
        .frame(width: 620, height: 440)
        .task { differences = await model.tracked(L("正在比較檔案…"), at: WorkPlace.compare) { Differ.compare(old: old, new: new) }.value }
    }
}
