import SwiftUI
import TackroomKit

/// 更新來源不一定是原始安裝途徑。接管的項目也可能有上游網址。
struct UpdateSource {
    let label: String
    let location: String?
    let repository: URL?

    var caption: String {
        guard location != nil else { return label }
        return (repository?.host?.lowercased() == "github.com" ? "GitHub" : "Git") + " · " + label
    }

    init(_ entry: LockEntry) {
        let remote = entry.remoteURL ?? ""
        if let raw = URLComponents(string: remote), raw.scheme == "file", let path = raw.url?.path {
            label = (path as NSString).lastPathComponent
            location = Paths.abbreviate(path)
            repository = nil
        } else if var parts = URLComponents(string: remote), let host = parts.host,
                  ["http", "https", "ssh"].contains(parts.scheme?.lowercased() ?? "") {
            parts.user = nil
            parts.password = nil
            parts.query = nil
            parts.fragment = nil
            let path = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let slug = path.hasSuffix(".git") ? String(path.dropLast(4)) : path
            label = host.lowercased() == "github.com" ? slug : host + "/" + slug
            location = parts.string
            repository = parts.scheme == "https" ? parts.url?.deletingPathExtensionIfGit : nil
        } else if remote.hasPrefix("git@"), let colon = remote.firstIndex(of: ":") {
            let host = remote.dropFirst(4).prefix(while: { $0 != ":" })
            let path = remote[remote.index(after: colon)...].prefix(while: { $0 != "?" && $0 != "#" })
            label = String(host) + "/" + path
            location = label
            repository = nil
        } else {
            label = L("未記錄")
            location = nil
            repository = nil
        }
    }

    func commitURL(_ revision: String) -> URL? {
        guard let repository, repository.host?.lowercased() == "github.com",
              repository.pathComponents.count == 3, (7...64).contains(revision.count),
              revision.allSatisfy(\.isHexDigit) else { return nil }
        return repository.appendingPathComponent("commit").appendingPathComponent(revision)
    }

    static func method(_ entry: LockEntry, name: String, projectID: UUID?, history: [ActivityEntry]) -> String {
        let date = ISO8601DateFormatter().date(from: entry.installedAt)
        for event in history where !event.undone && event.isAbout(name) {
            guard let date, abs(event.date.timeIntervalSince(date)) < 300 else { continue }
            switch event.op {
            case .adopt where projectID == nil: return L("接管既有 Skill")
            case .packImport where projectID == nil: return L("匯入技能包")
            case .installMany(_, let project) where project?.id == projectID:
                return entry.pack == nil ? L("批次安裝") : L("技能包")
            case .projectAdd(_, let project) where project.id == projectID: return L("專案安裝")
            case .add where projectID == nil: return entry.pack == nil ? L("直接安裝") : L("技能包")
            default: continue
            }
        }
        // 既有安裝也能稍後加入技能包，不能只憑今天的訂閱推斷當初的安裝方式。
        return L("未記錄")
    }

    static func affectedAgents(_ entry: LockEntry, name: String, sharedLoads: [String: Set<String>]) -> [String] {
        var ids = Set(entry.harnesses)
        if ids.remove(SharedSkills.id) != nil {
            for (agent, skills) in sharedLoads where skills.contains(name) { ids.insert(agent) }
        }
        ids.formUnion(entry.projectDeployments?.map(\.harness) ?? [])
        return ids.sorted()
    }
}

private extension URL {
    var deletingPathExtensionIfGit: URL { pathExtension == "git" ? deletingPathExtension() : self }
}

struct UpdateSlip<Status: View>: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    let update: UpdateCandidate
    let entry: LockEntry?
    let changed: Int
    let ready: Bool
    let high: Int
    let medium: Int
    @State private var showSource = Paths.standInHome() != nil && UserDefaults.standard.bool(forKey: "showUpdateSource")
    @ViewBuilder var status: Status
    @State private var showingAgents = false

    var body: some View {
        let source = entry.map(UpdateSource.init)
        let ids = entry.map { UpdateSource.affectedAgents($0, name: update.name, sharedLoads: model.sharedLoads) } ?? []
        let agents = ids.map { model.adapter($0)?.name ?? $0 }
        let agentNames = agents.joined(separator: L("、"))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                stub(source)
                RuleLine(vertical: true)
                    .stroke(Theme.selStroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: 1)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: update.name).font(Typeface.name(19)).tracking(-0.2)
                        .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if let source, let entry {
                        sourceRow(source)
                        if let project = update.project {
                            LeaderRow(item: .init(key: L("專案"), value: project.name))
                        }
                        LeaderRow(item: .init(key: L("安裝方式"), value: UpdateSource.method(entry, name: update.name,
                                                  projectID: update.project?.id, history: model.activity)))
                        if let date = ISO8601DateFormatter().date(from: entry.installedAt) {
                            LeaderRow(item: .init(key: L("安裝日期"), value: Postmark.day(date)))
                        }
                        LeaderRow(item: .init(key: L("影響"), value: agents.count == 1 ? L("1 個 agent") : L("\(agents.count) 個 agent"),
                                              action: agents.isEmpty ? nil : { showingAgents.toggle() },
                                              full: agents.isEmpty ? nil : agentNames))
                            .popover(isPresented: $showingAgents) {
                                Text(verbatim: agentNames).font(Typeface.body).padding(14).frame(maxWidth: 310)
                            }
                    }
                    if ready {
                        LeaderRow(item: .init(key: update.local == .unknown ? L("不同的檔案") : L("作者修改的檔案"),
                                              value: "\(changed)", keepsValue: true))
                        if high + medium > 0 {
                            LeaderRow(item: .init(key: L("高風險 / 需留意"), value: "\(high) / \(medium)",
                                                  tone: high > 0 ? Theme.red : Theme.amber, keepsValue: true))
                        }
                    }
                    status
                }
                .padding(.horizontal, 16).padding(.vertical, 17)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            if showSource, let entry, let source {
                Theme.line.frame(height: 0.5)
                VStack(alignment: .leading, spacing: 6) {
                    if let location = source.location { sourceField(L("來源"), location) }
                    if let ref = entry.ref { sourceField(L("分支或標籤"), ref) }
                    if let path = entry.path { sourceField(L("路徑"), path) }
                    if let pack = entry.pack { sourceField(L("技能包"), pack.alias ?? pack.sourceFolder ?? source.label) }
                    if let commit = update.fromCommit { sourceField(L("目前"), commit) }
                    sourceField(L("新版本"), update.toCommit)
                    Button(L("查看紀錄")) {
                        model.activitySearch = ""
                        model.activitySkill = update.name
                        model.selection = .activity
                    }.buttonStyle(.plain).foregroundStyle(Theme.brand)
                }
                .font(Typeface.data(11.5)).padding(16)
            }
        }
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.paper)
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5)))
    }

    private func sourceField(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).foregroundStyle(Theme.ink3).fixedSize()
            Text(verbatim: value).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func sourceRow(_ source: UpdateSource) -> some View {
        HStack(spacing: 5) {
            Button { showSource.toggle() } label: {
                HStack(spacing: 4) {
                    Text(verbatim: source.caption).lineLimit(1).truncationMode(.middle)
                    Image(systemName: showSource ? "chevron.up" : "chevron.down").font(.system(size: 9))
                }.contentShape(Rectangle())
            }
            .hint(source.location)
            if let repository = source.repository {
                Button { openURL(repository) } label: {
                    Image(systemName: "arrow.up.right").frame(width: 22, height: 20).contentShape(Rectangle())
                }
                .accessibilityLabel(L("開啟儲存庫")).hint(L("開啟儲存庫"))
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Theme.brand).buttonStyle(.plain).padding(.bottom, 3)
    }

    private func stub(_ source: UpdateSource?) -> some View {
        VStack(spacing: 4) {
            Text(L("目前"))
            if let commit = update.fromCommit { revision(commit, source) }
            else { Text(L("本機版")).foregroundStyle(Theme.ink) }
            if update.local == .unknown || update.hasLocalEdits {
                Text(update.local == .unknown ? L("無法對應上游版本") : L("含本機修改"))
                    .foregroundStyle(Theme.amber).lineLimit(2)
            }
            Text("↓").font(Typeface.data(12)).padding(.vertical, 5).accessibilityHidden(true)
            Text(L("新版本"))
            revision(update.toCommit, source)
        }
        .font(Typeface.data(10.5)).foregroundStyle(Theme.ink3)
        .multilineTextAlignment(.center).frame(width: 78).padding(.horizontal, 8)
    }

    @ViewBuilder private func revision(_ commit: String, _ source: UpdateSource?) -> some View {
        let text = Text(Words.shortCommit(commit)).font(Typeface.data(14)).foregroundStyle(Theme.ink)
        if let url = source?.commitURL(commit) {
            Button { openURL(url) } label: { text }.buttonStyle(.plain).hint(commit)
        } else {
            text.textSelection(.enabled).hint(commit)
        }
    }
}

/// 浮在內容上方，捲動區依實際高度預留尾端空間。
struct UpdateActions<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ActionDock { content }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 8) { content }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.card).shadow(color: .black.opacity(0.10), radius: 14, y: 8))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.hair, lineWidth: 0.5))
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 10).padding(.top, 10)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(colors: [.clear, Theme.pane.opacity(0.86), Theme.pane],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
    }
}
