// tackroom — the command line for agents. Agents can look things up and make
// proposals; nothing here changes skills. The user approves in the app.
import Foundation
import TackroomKit

nonisolated(unsafe) var args = Array(CommandLine.arguments.dropFirst())

// The launcher accepts no common flags or executable arguments.
if args.starts(with: ["mcp", "run"]) {
    guard args.count == 3 else { fail(L("用法：tackroom mcp run <id>")) }
    do { try MCPLauncher.run(args[2]) }
    catch { fail(MCPLauncher.errorMessage(error)) }
}

// Text language: TACKROOM_LANG (zh-Hant, zh-Hans, en), else the language chosen
// in the app, else macOS's. Set before any text is looked up.
do {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let info = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    let appID = (NSDictionary(contentsOf: info)?["CFBundleIdentifier"] as? String) ?? "local.tackroom.app"
    let chosen = ProcessInfo.processInfo.environment["TACKROOM_LANG"]
        ?? (UserDefaults(suiteName: appID)?.persistentDomain(forName: appID)?["AppleLanguages"] as? [String])?.first
    if let chosen, !chosen.isEmpty {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [chosen]], forName: UserDefaults.argumentDomain)
    }
}

func usage() -> Never {
    print(L("""
    tackroom：查詢 skill，並向使用者提出改動（由使用者在 Tackroom app 核准）。

    查詢
      tackroom list [--project <資料夾>] [--json]      每個 agent 載入了哪些 skill
      tackroom status <skill> [--project <資料夾>] [--json]               某個 skill 在哪裡、誰在用、是否由 Tackroom 管理
      tackroom show <skill> [--file <相對路徑>] [--project <資料夾>] [--json]  讀取 skill 的檔案清單與文字
      tackroom roots [--project <資料夾>]              每個 agent 讀哪些資料夾
      tackroom hash <資料夾>                          skill 資料夾的內容指紋
      tackroom mcp serve                              啟動本機 MCP，供 agent 查詢與提案
      tackroom mcp list [--project <資料夾>] [--json]  各 agent 接了哪些 MCP（不會顯示任何金鑰的值）
      tackroom updates [--no-fetch] [--json]         檢查上游更新（--no-fetch 只比對已下載的版本）
      tackroom activity [--skill <名稱>] [--limit <筆數>] [--json]  查看最近的操作紀錄（預設 30 筆，最多 200 筆）
      tackroom usage [--json]                        最近 30 天每個 skill 被用了幾次（只數名字）

    提案（不會直接改動，只送到 Tackroom 等使用者核准）
      tackroom propose install <owner/repo|網址|資料夾> [--skill <名稱>]... [--for <agent>]... [--project <資料夾>] --reason "<原因>"
      tackroom propose enable <skill> --for <agent> --reason "<原因>"
      tackroom propose disable <skill> --for <agent> --reason "<原因>"
      tackroom propose remove <skill> [--project <資料夾>] --reason "<原因>"
      tackroom propose adopt <skill> --reason "<原因>"
      tackroom propose update <skill> [--version <版本代號>] --reason "<原因>"
      tackroom propose pin <skill> --reason "<原因>"
      tackroom propose unpin <skill> --reason "<原因>"
      tackroom propose tag <skill> --tag <標籤> --reason "<原因>"
      tackroom propose untag <skill> --tag <標籤> --reason "<原因>"
      tackroom propose-batch --reason "<原因>" [--json]  從標準輸入讀取 2 到 20 項變更的 JSON 陣列
      tackroom proposals [--json]                    提案與結果（pending / approved / rejected / failed）

    共用
      --as <agent>    提案者名稱（也可用環境變數 TACKROOM_AGENT），例如 codex、claude-code
    Agent 代號：\(DefaultAdapters.all.map(\.id).joined(separator: "、"))
    """))
    print(L("""

    解釋請求
      tackroom explain list [--json]
      tackroom explain show <id> [--json]
      tackroom explain answer <id> [--text "<說明>"] [--as <agent>] [--json]  未指定 --text 時從標準輸入讀取
    """))
    exit(2)
}

func take(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    let value = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return value
}

func takeAll(_ flag: String) -> [String] {
    var values: [String] = []
    while let v = take(flag) { values.append(v) }
    return values
}

func takeFlag(_ flag: String) -> Bool {
    guard let i = args.firstIndex(of: flag) else { return false }
    args.remove(at: i)
    return true
}

func printJSON(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("tackroom: " + message + "\n").utf8))
    exit(1)
}

func stateWord(_ s: LoadState) -> String {
    switch s {
    case .runtimeCandidate: return "runtime-candidate"
    case .loaded: return "loaded"
    case .loadedDuplicate: return "loaded-duplicate"
    case .shadowed: return "shadowed"
    case .hiddenByStub: return "hidden-by-stub"
    case .disabledStub: return "disabled-stub"
    case .disabledInConfig: return "disabled-in-config"
    case .notLoadable: return "not-loadable"
    }
}

guard !args.isEmpty else { usage() }
let command = args.removeFirst()
// Consume the free-form value first, even if it is literally "--json" or "--as".
let explanationText = command == "explain" && args.first == "answer" ? take("--text") : nil
let json = takeFlag("--json")
let projectPath = take("--project").map { path in
    guard !path.isEmpty, !path.hasPrefix("--") else { fail(L("--project 需要一個專案資料夾路徑")) }
    return URL(fileURLWithPath: path).standardizedFileURL.path
}
let explicitAgent = take("--as")
let agentName = explicitAgent ?? ProcessInfo.processInfo.environment["TACKROOM_AGENT"] ?? "agent"

func scan(forReading: Bool = false) -> [HarnessResult] {
    if let projectPath {
        var project = Project(name: (projectPath as NSString).lastPathComponent, path: projectPath)
        if let real = Paths.realpath(projectPath),
           let registered = ProjectList().load().first(where: { Paths.realpath($0.path) == real }) {
            project = registered
            project.path = projectPath
        }
        return Inventory.scan(adapters: AdapterConfig.load(), project: project, forReading: forReading)
    }
    return Inventory.scan(forReading: forReading)
}

switch command {
case "hash":
    print(Scanner.hashFolder(args.first ?? ".").0)

case "list":
    let results = scan()
    if json {
        var out: [String: [[String: String]]] = [:]
        for r in results {
            out[r.adapter.id] = r.placements.map {
                var record = ["name": $0.copy.name, "entry": $0.copy.entryPath, "state": stateWord($0.state),
                 "owner": $0.isHarnessOwned ? "agent" : "user", "scope": $0.scope.rawValue,
                 "model": $0.modelCanUse ? "yes" : "no"]
                if let plugin = $0.plugin {
                    record["plugin"] = plugin.id
                    record["pluginVersion"] = plugin.version
                    record["pluginEnabled"] = plugin.enabled.map(String.init) ?? "unknown"
                }
                return record
            }
        }
        printJSON(out)
    } else {
        for r in results {
            print(L("\(r.adapter.name)：載入 \(r.activeCount) 個"))
            for p in r.placements {
                print("  \(p.state.isActive ? "✓" : "–") \(p.copy.name)  [\(stateWord(p.state))] \(Paths.abbreviate(p.copy.entryPath))")
            }
        }
    }

case "status", "show":
    let file = command == "show" ? take("--file") : nil
    guard let name = args.first, !name.hasPrefix("--"), args.count == 1 else { usage() }
    let store = Store()
    let lock = store.readLock()
    let global = lock.skills[name]
    let results = command == "show" && projectPath == nil && global != nil ? [] : scan(forReading: command == "show")
    let stored = global.map { store.location(of: name, entry: $0) }
    let receipts = ProjectReceipts(store: store, registered: ProjectList().load())
    let group: SkillGroup
    if let scanned = Overview.groups(from: results, lock: lock, store: store).first(where: { $0.name == name }) {
        group = scanned
    } else {
        let empty = SkillGroup(name: name, description: "", placements: [], issues: [], stored: nil)
        let owner = projectPath.flatMap { receipts.owner(of: empty, at: $0) }
        guard global != nil || owner != nil else { fail(L("找不到 skill「\(name)」")) }
        let copy: SkillCopy?
        if let owner, command != "show" {
            let path = store.projectSnapshot(owner.project, name).path
            copy = Scanner.readEntry(path, name: name, acceptFlatMarkdown: false)
        } else {
            copy = command == "show" ? nil : global.flatMap { store.storedCopy(of: name, entry: $0) }
        }
        group = SkillGroup(name: name, description: copy?.description ?? "", placements: [], issues: [], stored: copy)
    }
    let owner = receipts.owner(of: group, at: projectPath)
    let projectScope = projectPath != nil && (group.hasProjectCopy || owner != nil)
    let placements = group.placements.filter { $0.scope == (projectScope ? .project : .global) }
    let placement = placements.first(where: { $0.state.isActive }) ?? placements.first
    let deployed = global.flatMap { record in placement.flatMap { store.deploymentSource($0, entry: record) } }
    let entry = projectScope ? (owner?.entry ?? (deployed == nil ? nil : global)) : global
    let storedPath = owner.map { store.projectSnapshot($0.project, name).path } ?? (projectScope ? deployed?.path : stored)
    if command == "show" {
        guard let path = storedPath ?? placement?.copy.entryPath else { fail(L("找不到這個 skill 的檔案。")) }
        let scope: RootScope = entry != nil ? (projectScope ? .project : .global) : placement?.scope ?? .global
        do {
            let keptIn = owner != nil || deployed?.inStore == true || (!projectScope && entry != nil && entry?.linkedPath == nil) ? store.root : nil
            let contents = try SkillReader.read(name: name, at: path, scope: scope, managed: entry != nil,
                                                file: file, storeRoot: keptIn)
            if json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try encoder.encode(contents), as: UTF8.self))
            } else {
                let scopeText = contents.scope == .project ? L("專案") : L("全域")
                let management = contents.managed ? L("已由 Tackroom 管理") : L("尚未納入 Tackroom 管理")
                print("\(contents.name)  [\(scopeText) · \(management)]  \(Paths.abbreviate(contents.path))")
                for item in contents.files {
                    let details = item.size.map { L("\($0) 位元組") } ?? L("已隱藏")
                    print("  \(item.path)  (\(details))")
                }
                print("\n" + contents.text)
                if let note = contents.note { print(note) }
            }
        } catch { fail(error.localizedDescription) }
        break
    }
    func copyRow(_ p: Placement) -> [String: Any] {
        let projectOwner = receipts.owner(of: p)
        let local = global.flatMap { store.managesGlobalCopy(p, entry: $0) || store.deploymentSource(p, entry: $0) != nil ? $0 : nil }
        let record = projectOwner?.entry ?? local
        return ["agent": p.harnessID, "path": p.copy.entryPath, "state": stateWord(p.state),
                "scope": p.scope.rawValue, "managed": record != nil, "source": record?.source ?? "",
                "managementProject": projectOwner?.project.path ?? (local != nil && p.scope == .project ? projectPath ?? "" : ""), "description": p.copy.description,
                "variant": global.map { store.isVariant(p, entry: $0) } ?? false,
                "hash": p.copy.contentHash ?? ""]
    }
    if json {
        printJSON([
            "name": name, "description": group.description, "managed": entry != nil,
            "source": entry?.source ?? "", "agents": group.activeHarnessIDs,
            "managementProject": owner?.project.path ?? (deployed != nil ? projectPath ?? "" : ""),
            "managementScope": projectScope ? "project" : "global",
            "globalManagement": ["managed": global != nil, "source": global?.source ?? "", "storedPath": stored ?? "",
                                 "sharedFolderEnabled": global?.harnesses.contains(SharedSkills.id) == true,
                                 "enabledAgents": global?.harnesses.filter { $0 != SharedSkills.id } ?? []] as [String: Any],
            "storedPath": storedPath ?? "",
            "copies": group.placements.map(copyRow),

        ] as [String: Any])
    } else {
        print("\(name)：\(group.description)")
        print(entry.map { L("由 Tackroom 管理，來源 \($0.source)") } ?? L("尚未納入 Tackroom 管理"))
        for p in group.placements { print("  \(p.harnessID)  [\(stateWord(p.state))] \(Paths.abbreviate(p.copy.entryPath))") }
    }

case "updates":
    let noFetch = takeFlag("--no-fetch")
    guard args.isEmpty, projectPath == nil else { usage() }
    let result = UpdateChecker().run(fetch: !noFetch, includeProjects: true)
    func localWord(_ l: LocalChange) -> String {
        switch l {
        case .none: return L("未修改")
        case .edited(let ws): return ws ? L("本機只改了空白") : L("本機有修改")
        case .unknown: return L("無法對應上游版本")
        }
    }
    let keys = result.scopedStatus.keys.sorted {
        ($0.project != nil ? 1 : 0, $0.project?.name ?? "", $0.project?.path ?? "", $0.name ?? "")
            < ($1.project != nil ? 1 : 0, $1.project?.name ?? "", $1.project?.path ?? "", $1.name ?? "")
    }
    let candidates = Dictionary(result.updates.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    if json {
        printJSON(keys.map { key -> [String: Any] in
            var row: [String: Any] = ["name": key.name as Any? ?? NSNull()]
            if let project = key.project {
                row["project"] = project.path
                row["projectName"] = project.name
            }
            switch result.scopedStatus[key]! {
            case .current: row["status"] = "current"
            case .skipped: row["status"] = "skipped"
            case .failed(let why): row["status"] = "failed"; row["reason"] = why
            case .update:
                row["status"] = "update"
                if let u = candidates[key] {
                    row["from"] = u.fromCommit ?? ""; row["to"] = u.toCommit; row["local"] = localWord(u.local)
                    row["version"] = u.newHash
                    row["renamedTo"] = u.renamedTo
                    let risks = u.authorRisks
                    row["risks"] = ["high": risks.filter { $0.severity == .high }.count,
                                    "medium": risks.filter { $0.severity == .medium }.count,
                                    "top": risks.prefix(5).map(\.text)] as [String: Any]
                }
            }
            return row
        })
    } else {
        if keys.isEmpty { print(L("沒有可以檢查更新的 skill（需要由 Tackroom 管理且有上游來源）")) }
        for key in keys {
            let name = key.label
            switch result.scopedStatus[key]! {
            case .current: print(L("\(name)：已是最新"))
            case .skipped: print(L("\(name)：上游新版已略過"))
            case .failed(let why): print(key.name == nil ? why : L("\(name)：無法檢查（\(why)）"))
            case .update:
                guard let u = candidates[key] else { continue }
                print(L("\(name)：有新版本 \(u.fromCommit ?? "?") → \(u.toCommit)，\(localWord(u.local))"))
            }
        }
    }

case "activity":
    let skill = take("--skill")
    var limit = 30
    if args.contains("--limit") {
        guard let raw = take("--limit"), let count = Int(raw), (1...200).contains(count) else {
            fail(L("--limit 須為 1 到 200 的整數。"))
        }
        limit = count
    }
    guard args.isEmpty, projectPath == nil, skill.map({ !$0.isEmpty && !$0.hasPrefix("--") }) != false else { usage() }
    let entries = Activity.recent(skill: skill, limit: limit)
    let dates = ISO8601DateFormatter()
    if json {
        printJSON(entries.map { entry -> [String: Any] in
            ["id": entry.id, "date": dates.string(from: entry.date), "actor": entry.actor, "title": entry.title,
             "undone": entry.undone, "skills": entry.skillNames, "canUndo": entry.canUndo]
        })
    } else {
        if entries.isEmpty { print(L("沒有符合的紀錄")) }
        for entry in entries {
            let note = entry.undone ? L("（已恢復）") : ""
            print("\(dates.string(from: entry.date))  \(entry.id)  [\(entry.actor)]  \(entry.title)\(note)")
        }
    }

case "mcp":
    if args == ["serve"] { MCPStdio.serve(explicitAgent: explicitAgent); break }
    // Read-only MCP overview. Never prints a secret value: only where one is.
    guard args.first == "list" || args.isEmpty else { usage() }
    let project = projectPath.map { Project(name: ($0 as NSString).lastPathComponent, path: $0) }
    let servers = MCPInventory.scan(project: project)
    if json {
        printJSON(servers.map { s -> [String: Any] in
            ["name": s.name, "agent": s.harnessID, "enabled": s.enabled, "scope": s.scope.rawValue,
             "plugin": s.plugin ?? "", "transport": s.transport.rawValue, "program": s.program ?? "",
             "address": s.address ?? "", "plaintext_secrets": s.plaintextSecrets, "variables": s.variables,
             "floating_package": s.floatingPackage ?? "", "file": Paths.abbreviate(s.file)]
        })
    } else {
        for adapter in AdapterConfig.load() {
            let mine = servers.filter { $0.harnessID == adapter.id }
            print(L("\(adapter.name)：\(mine.count) 個"))
            for s in mine {
                var notes: [String] = []
                if !s.enabled { notes.append(L("關著")) }
                if let p = s.plugin { notes.append("plugin \(p)") }
                if !s.plaintextSecrets.isEmpty { notes.append(L("明文金鑰：") + s.plaintextSecrets.joined(separator: "、")) }
                if let f = s.floatingPackage { notes.append(L("每次抓最新版 \(f)")) }
                let icon = s.enabled ? "✓" : "–"
                let programName = s.program.map { ($0 as NSString).lastPathComponent } ?? ""
                let target = s.address ?? programName
                let noteText = notes.isEmpty ? "" : "  （" + notes.joined(separator: "；") + "）"
                print("  \(icon) \(s.name)  [\(s.transport.rawValue)] \(target)\(noteText)")
            }
        }
    }

case "usage":
    // Times each skill was used in the last 30 days (names and counts only).
    let names = Set(scan().flatMap(\.placements).map(\.copy.name))
    let counts = UsageCounter.count(names: names, cache: UsageCounter.defaultCacheURL)
    if json { printJSON(counts) } else {
        for (name, n) in counts.sorted(by: { $0.value > $1.value }) { print("\(n)  \(name)") }
        if counts.isEmpty { print(L("最近 30 天沒有使用紀錄")) }
    }

case "roots":
    for r in scan() {
        print(r.adapter.name)
        for root in r.roots {
            var note = root.exists ? L("\(root.skillCount) 個") : L("不存在")
            if let same = root.sameFolderAs { note = L("與 \(Paths.abbreviate(same)) 是同一個資料夾") }
            if let e = root.error { note = e }
            print("  \(Paths.abbreviate(root.path))  (\(root.root.scope.rawValue), \(root.root.role.rawValue))  \(note)")
        }
    }

case "propose":
    guard !args.isEmpty else { usage() }
    let action = args.removeFirst()
    guard let reason = take("--reason"), !reason.isEmpty else { fail(L("請用 --reason 說明為什麼要這樣做")) }
    let targets = takeAll("--for")
    let skills = takeAll("--skill")
    let version = take("--version")
    let tag = take("--tag")
    let options = ProposalAction(rawValue: action)
    guard version == nil || options?.accepts("version") == true,
          tag == nil || options?.accepts("tag") == true else { usage() }
    guard args.count == 1, let subject = args.first, !subject.hasPrefix("--") else { usage() }
    let kind: Proposal.Kind
    do {
        kind = try proposalKind(action: action, subject: subject, targets: targets, skills: skills,
                                projectPath: projectPath, version: version, tag: tag)
    } catch ProposalArgumentError.usage { usage() }
    catch { fail(error.localizedDescription) }
    let proposal: Proposal
    do { proposal = try ProposalQueue().submit(Proposal(agent: agentName, kind: kind, reason: reason)) }
    catch { fail(error.localizedDescription) }
    if json {
        printJSON(["id": proposal.id, "status": proposal.status.rawValue])
    } else {
        print(L("已送出提案 \(proposal.id)：\(proposal.summary)"))
        print(L("請使用者在 Tackroom 核准。之後可用 `tackroom proposals` 查看結果。"))
    }

case "propose-batch":
    guard let reason = take("--reason"), !reason.isEmpty else { fail(L("請用 --reason 說明為什麼要這樣做")) }
    guard args.isEmpty, projectPath == nil else { usage() }
    let items: [Proposal]
    do {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let changes = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            fail(L("請從標準輸入提供 JSON 變更陣列。"))
        }
        let requests = try MCPStdio.batch(["reason": reason, "changes": changes], agent: agentName)
        items = try ProposalQueue().submitBatch(requests)
    } catch { fail(error.localizedDescription) }
    if json {
        printJSON(MCPStdio.batchIDs(items))
    } else if let batch = items.first?.batch {
        print(L("已送出批次請求 \(batch)。"))
        for item in items { print("  \(item.id)  \(item.summary)") }
        print(L("請使用者在 Tackroom 核准。之後可用 `tackroom proposals` 查看結果。"))
    }

case "proposals":
    let all: [Proposal]
    do { all = try ProposalQueue().refreshed() } catch { fail(error.localizedDescription) }
    if json {
        printJSON(all.map { p -> [String: Any] in
            var row: [String: Any] = ["id": p.id, "agent": p.agent, "summary": p.summary,
                                      "reason": p.itemReason ?? p.reason, "status": p.status.rawValue, "note": p.note ?? ""]
            row["batch"] = p.batch
            return row
        })
    } else if all.isEmpty {
        print(L("沒有提案"))
    } else {
        for p in all { print("\(p.id)  [\(p.status.rawValue)]  \(p.agent)：\(p.summary)" + (p.note.map { "（\($0)）" } ?? "")) }
    }

case "explain":
    guard projectPath == nil else { usage() }
    do { try runExplain(args, text: explanationText, agent: agentName, json: json) }
    catch { fail(error.localizedDescription) }

default:
    usage()
}
